import Darwin
import Foundation
import Security

/// 临时签名没有可跨版本复用的团队身份，授权绑定管理员确认时运行的二进制。
public enum HelperClientIdentity {
    private static func cdHash(of code: SecCode) -> String? {
        var signed: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCheckValidity(code, [], nil) == errSecSuccess,
              SecCodeCopyStaticCode(code, [], &signed) == errSecSuccess, let signed,
              SecCodeCopySigningInformation(signed, [], &info) == errSecSuccess,
              let data = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data,
              data.count == 20 else { return nil }
        return data.map { String(format: "%02x", $0) }.joined()
    }

    public static func currentCDHash() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        return cdHash(of: code)
    }

    static func peerCDHash(fd: Int32) -> String? {
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0,
              size == MemoryLayout<audit_token_t>.size else { return nil }
        let attributes = [kSecGuestAttributeAudit as String: withUnsafeBytes(of: token) { Data($0) }]
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &code) == errSecSuccess,
              let code else { return nil }
        return cdHash(of: code)
    }
}

public enum FanHelperSocketError: Error, Sendable, Equatable {
    case invalidSocketPath
    case socketUnavailable(Int32)
    case ioFailed(String)
    case invalidResponse(String)

    public var isUnavailable: Bool {
        if case .socketUnavailable = self { return true }
        return false
    }

    public var message: String {
        switch self {
        case .invalidSocketPath:
            return "Invalid helper socket path"
        case .socketUnavailable(let err):
            return "Helper socket unavailable (errno=\(err))"
        case .ioFailed(let msg):
            return msg
        case .invalidResponse(let raw):
            return "Invalid helper response: \(raw)"
        }
    }
}

/// 轻量级 Unix Domain Socket 客户端（供主应用连接特权风扇助手）。
public enum FanHelperSocketClient {
    public static func send(
        _ command: FanHelperCommand,
        socketPath: String = FanHelperProtocol.socketPath,
        timeoutSeconds: Double = 4.0
    ) -> Result<FanHelperResponse, FanHelperSocketError> {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return .failure(.ioFailed("socket() failed: \(errno)"))
        }
        defer { close(fd) }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        applyTimeouts(fd: fd, seconds: timeoutSeconds)

        guard var addr = makeUnixAddress(path: socketPath) else {
            return .failure(.invalidSocketPath)
        }

        let connectRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if connectRes != 0 {
            let err = errno
            if err == ENOENT || err == ECONNREFUSED || err == EACCES || err == EPERM || err == ENOTSOCK {
                return .failure(.socketUnavailable(err))
            }
            return .failure(.ioFailed("connect() failed: \(err)"))
        }

        let payload = Array((command.encodeLine() + "\n").utf8)
        guard writeAll(fd: fd, bytes: payload) else {
            return .failure(.ioFailed("write() failed: \(errno)"))
        }

        guard let responseLine = readLine(fd: fd, maxBytes: 512) else {
            return .failure(.ioFailed("read() failed or timed out (errno=\(errno))"))
        }

        guard let parsed = FanHelperResponse.decode(line: responseLine) else {
            return .failure(.invalidResponse(responseLine))
        }
        return .success(parsed)
    }

    static func makeUnixAddress(path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        let utf8 = Array(path.utf8)
        guard !utf8.isEmpty, utf8.count < maxPathLen else { return nil }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for i in 0..<utf8.count {
                buf[i] = utf8[i]
            }
            buf[utf8.count] = 0
        }
        return addr
    }

    static func applyTimeouts(fd: Int32, seconds: Double) {
        let clamped = max(0.2, seconds)
        let sec = Int(clamped)
        let usec = Int32((clamped - Double(sec)) * 1_000_000)
        var tv = timeval(tv_sec: sec, tv_usec: usec)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    static func writeAll(fd: Int32, bytes: [UInt8]) -> Bool {
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeBytes { rawBuf -> Int in
                guard let base = rawBuf.baseAddress else { return -1 }
                return Darwin.write(fd, base.advanced(by: offset), bytes.count - offset)
            }
            if written > 0 {
                offset += written
            } else if written < 0 && errno == EINTR {
                continue
            } else {
                return false
            }
        }
        return true
    }

    static func readLine(fd: Int32, maxBytes: Int) -> String? {
        var data: [UInt8] = []
        data.reserveCapacity(64)
        var byte: UInt8 = 0
        while data.count < maxBytes {
            let n = Darwin.read(fd, &byte, 1)
            if n == 1 {
                if byte == 0x0A { // '\n'
                    break
                }
                data.append(byte)
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        guard !data.isEmpty else { return nil }
        return String(bytes: data, encoding: .utf8)
    }
}

/// Unix Domain Socket 服务端（供 `TarsierFanHelper` 在 `launchd` 按需拉起时监听并串行执行 SMC 指令）。
public final class FanHelperSocketServer {
    public typealias CommandExecutor = (FanHelperCommand) -> Result<Void, SMCWriteError>

    private let listeningFDs: [Int32]
    private let authorizedUID: uid_t
    private let authorizedCDHash: String
    private let ownsFDs: Bool
    private let boundSocketPath: String?
    private let idleTimeoutMs: Int32
    private let helperVersion: Int
    private let executor: CommandExecutor

    public init(
        listeningFDs: [Int32],
        authorizedUID: uid_t,
        authorizedCDHash: String,
        ownsFDs: Bool = false,
        boundSocketPath: String? = nil,
        idleTimeoutMs: Int32 = 15_000,
        helperVersion: Int = FanHelperProtocol.helperVersion,
        executor: @escaping CommandExecutor
    ) {
        self.listeningFDs = listeningFDs
        self.authorizedUID = authorizedUID
        self.authorizedCDHash = authorizedCDHash
        self.ownsFDs = ownsFDs
        self.boundSocketPath = boundSocketPath
        self.idleTimeoutMs = idleTimeoutMs
        self.helperVersion = helperVersion
        self.executor = executor
    }

    deinit {
        if ownsFDs {
            for fd in listeningFDs {
                close(fd)
            }
        }
        if let path = boundSocketPath {
            unlink(path)
        }
    }

    /// 创建绑定到指定路径的本地 Socket 服务端（主要用于单元测试与离线调试）。
    public static func bind(
        socketPath: String,
        authorizedUID: uid_t = geteuid(),
        authorizedCDHash: String? = HelperClientIdentity.currentCDHash(),
        idleTimeoutMs: Int32 = 15_000,
        helperVersion: Int = FanHelperProtocol.helperVersion,
        executor: @escaping CommandExecutor
    ) -> FanHelperSocketServer? {
        guard let authorizedCDHash else { return nil }
        unlink(socketPath)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }

        guard var addr = FanHelperSocketClient.makeUnixAddress(path: socketPath) else {
            close(fd)
            return nil
        }

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRes == 0 else {
            close(fd)
            return nil
        }

        guard chmod(socketPath, FanHelperProtocol.socketMode) == 0,
              Darwin.listen(fd, 16) == 0 else {
            close(fd)
            unlink(socketPath)
            return nil
        }

        return FanHelperSocketServer(
            listeningFDs: [fd],
            authorizedUID: authorizedUID,
            authorizedCDHash: authorizedCDHash,
            ownsFDs: true,
            boundSocketPath: socketPath,
            idleTimeoutMs: idleTimeoutMs,
            helperVersion: helperVersion,
            executor: executor
        )
    }

    /// 阻塞运行监听循环，直到空闲超时或 `shouldStop()` 返回 `true`。
    public func runLoop(shouldStop: () -> Bool = { false }) {
        signal(SIGPIPE, SIG_IGN)
        guard !listeningFDs.isEmpty else { return }

        var pollFDs = listeningFDs.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }

        while !shouldStop() {
            for i in pollFDs.indices {
                pollFDs[i].revents = 0
            }
            let ready = poll(&pollFDs, nfds_t(pollFDs.count), idleTimeoutMs)
            if ready == 0 {
                // 空闲超时：优雅退出，launchd 会保留 Socket 并在下次连接时自动重新拉起
                break
            }
            if ready < 0 {
                if errno == EINTR {
                    continue
                }
                break
            }

            for i in pollFDs.indices {
                if (pollFDs[i].revents & Int16(POLLIN)) != 0 {
                    let clientFD = Darwin.accept(pollFDs[i].fd, nil, nil)
                    if clientFD >= 0 {
                        handleClient(fd: clientFD)
                    }
                }
            }
        }
    }

    private func handleClient(fd: Int32) {
        defer { close(fd) }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        FanHelperSocketClient.applyTimeouts(fd: fd, seconds: 3.0)

        // 即使套接字权限被修改，也只接受系统返回的、与授权账户一致的对端身份。
        var euid: uid_t = 0
        var egid: gid_t = 0
        guard getpeereid(fd, &euid, &egid) == 0, euid == authorizedUID else {
            sendResponse(.error(FanHelperProtocol.unauthorizedClient), to: fd)
            return
        }

        guard HelperClientIdentity.peerCDHash(fd: fd) == authorizedCDHash else {
            sendResponse(.error(FanHelperProtocol.unauthorizedBuild), to: fd)
            return
        }

        guard let line = FanHelperSocketClient.readLine(fd: fd, maxBytes: FanHelperProtocol.maxLineBytes) else {
            sendResponse(.error("Empty or unreadable request"), to: fd)
            return
        }

        guard let command = FanHelperCommand.decode(line: line) else {
            sendResponse(.error("Invalid fan control command"), to: fd)
            return
        }

        if command == .ping {
            sendResponse(.ok(version: helperVersion), to: fd)
            return
        }

        switch executor(command) {
        case .success:
            sendResponse(.ok(version: helperVersion), to: fd)
        case .failure(let err):
            sendResponse(.error(err.message), to: fd)
        }
    }

    private func sendResponse(_ response: FanHelperResponse, to fd: Int32) {
        let bytes = Array((response.encodeLine() + "\n").utf8)
        _ = FanHelperSocketClient.writeAll(fd: fd, bytes: bytes)
    }
}
