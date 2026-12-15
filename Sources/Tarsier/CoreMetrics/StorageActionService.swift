import Foundation
import AppKit

/// 路径删除守卫判定结果
enum PathProtectionVerdict: Equatable, Sendable {
    case allowed
    case protected(reasonZh: String, reasonEn: String)

    var isAllowed: Bool {
        if case .allowed = self { return true }
        return false
    }

    @MainActor
    var localizedReason: String? {
        switch self {
        case .allowed: return nil
        case .protected(let zh, let en): return L10n.t(zh, en)
        }
    }
}

/// 统一存储操作结果
enum StorageActionOutcome: Equatable, Sendable {
    case succeeded(detailZh: String, detailEn: String)
    case protectedPath(reasonZh: String, reasonEn: String)
    case busyOrLocked(path: String, message: String)
    case permissionDenied(path: String, message: String)
    case notFound(path: String)
    case failed(message: String)

    var isSuccess: Bool {
        if case .succeeded = self { return true }
        return false
    }

    @MainActor
    var localizedMessage: String {
        switch self {
        case .succeeded(let zh, let en):
            return L10n.t(zh, en)
        case .protectedPath(let zh, let en):
            return L10n.t(zh, en)
        case .busyOrLocked(_, let msg):
            return L10n.t("目标正被其他进程占用：\(msg)", "Target is currently in use: \(msg)")
        case .permissionDenied(_, let msg):
            return L10n.t("权限不足，无法操作该路径：\(msg)", "Permission denied: \(msg)")
        case .notFound:
            return L10n.t("目标路径已不存在", "Target path no longer exists")
        case .failed(let msg):
            return msg
        }
    }
}

// MARK: - Cleanup Plan Models (预留给二期空间清理与三期应用卸载统一预览确认流)

struct CleanupItem: Identifiable, Sendable, Equatable {
    var id: String { path }
    var path: String
    var displayName: String
    var sizeBytes: UInt64
    var category: String
    var isSelected: Bool = true
}

struct CleanupPlan: Sendable, Equatable {
    var titleZh: String
    var titleEn: String
    var items: [CleanupItem]
    var moveToTrash: Bool = true

    var selectedBytes: UInt64 {
        items.filter(\.isSelected).reduce(0) { $0 &+ $1.sizeBytes }
    }
}

/// 跨模块存储安全守卫与执行层：
/// 统一把关系统关键路径保护、默认可恢复删除（Trash First）、外接卷安全推出与占锁错误归类。
enum StorageActionService {

    /// 规范化文件路径（去除冗余斜杠与尾部斜杠，根路径 `/` 除外）
    static func normalizedPath(_ raw: String) -> String {
        // 文件系统返回的空格和换行属于文件名，不能按输入框文本清理。
        guard !raw.isEmpty else { return "" }
        let standardized = URL(fileURLWithPath: raw).standardizedFileURL.path
        if standardized.count > 1 && standardized.hasSuffix("/") {
            return String(standardized.dropLast())
        }
        return standardized
    }

    /// 检查路径是否允许移至废纸篓（硬编码保护核心系统与顶级用户目录）
    static func evaluateTrashSafety(
        path: String,
        volumeMountPaths: [String] = [],
        homeDirectory: String = NSHomeDirectory()
    ) -> PathProtectionVerdict {
        let norm = normalizedPath(path)
        let normHome = normalizedPath(homeDirectory)

        guard !norm.isEmpty else {
            return .protected(reasonZh: "无效路径", reasonEn: "Invalid path")
        }

        // 1. 挂载点根路径（含 `/` 与外接盘根路径）严禁删除
        if norm == "/" || volumeMountPaths.map(normalizedPath).contains(norm) {
            return .protected(
                reasonZh: "磁盘或挂载卷根目录受系统保护，无法删除",
                reasonEn: "Volume mount root is protected and cannot be deleted"
            )
        }

        // 2. macOS 关键系统前缀（`/usr/local` 除外，允许清理 Homebrew 等用户安装物）
        let protectedPrefixes = [
            "/System",
            "/bin",
            "/sbin",
            "/dev",
            "/private/etc",
            "/private/var/db",
            "/Library/Apple"
        ]
        for prefix in protectedPrefixes {
            if norm == prefix || norm.hasPrefix(prefix + "/") {
                return .protected(
                    reasonZh: "受 macOS 系统保护的核心路径，禁止删除",
                    reasonEn: "Protected macOS system path cannot be deleted"
                )
            }
        }
        if norm == "/usr" || (norm.hasPrefix("/usr/") && norm != "/usr/local" && !norm.hasPrefix("/usr/local/")) {
            return .protected(
                reasonZh: "受 macOS 系统保护的 /usr 目录，禁止删除",
                reasonEn: "Protected macOS /usr directory cannot be deleted"
            )
        }

        // 3. 顶级系统/用户容器目录本身（允许删除其子项，禁止删除目录本身）
        let exactProtectedRoots: Set<String> = [
            "/Applications",
            "/Library",
            "/Users",
            "/Volumes",
            "/private",
            "/private/var",
            "/private/tmp",
            "/usr/local",
            normHome,
            normHome + "/Library",
            normHome + "/Desktop",
            normHome + "/Documents",
            normHome + "/Downloads",
            normHome + "/Applications",
            normHome + "/Movies",
            normHome + "/Music",
            normHome + "/Pictures",
            normHome + "/Public"
        ]
        if exactProtectedRoots.contains(norm) {
            return .protected(
                reasonZh: "顶级系统或个人根文件夹受保护，请进入目录选择具体子项",
                reasonEn: "Top-level system or home folder is protected — open it to select specific items"
            )
        }

        return .allowed
    }

    @MainActor
    static func revealInFinder(path: String) {
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @MainActor
    static func copyPath(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    /// 将文件或目录安全移至废纸篓（默认可恢复）
    static func moveToTrash(path: String, volumeMountPaths: [String] = []) -> StorageActionOutcome {
        let norm = normalizedPath(path)
        let verdict = evaluateTrashSafety(path: norm, volumeMountPaths: volumeMountPaths)
        if case .protected(let zh, let en) = verdict {
            return .protectedPath(reasonZh: zh, reasonEn: en)
        }

        let fm = FileManager.default
        // 使用 lstat 判断是否存在，避免悬空符号链接被 fileExists 误判不存在
        var st = stat()
        guard lstat(norm, &st) == 0 else {
            let code = errno
            if code == ENOENT { return .notFound(path: norm) }
            let message = String(cString: strerror(code))
            if code == EACCES || code == EPERM { return .permissionDenied(path: norm, message: message) }
            return .failed(message: message)
        }

        do {
            try fm.trashItem(at: URL(fileURLWithPath: norm), resultingItemURL: nil)
            let name = (norm as NSString).lastPathComponent
            return .succeeded(
                detailZh: "已移至废纸篓：\(name)",
                detailEn: "Moved to Trash: \(name)"
            )
        } catch let error as NSError {
            let msg = error.localizedDescription
            let code = error.code
            if error.domain == NSCocoaErrorDomain && (code == NSFileWriteNoPermissionError || code == NSFileReadNoPermissionError) {
                return .permissionDenied(path: norm, message: msg)
            }
            if error.domain == NSPOSIXErrorDomain && (code == Int(EACCES) || code == Int(EPERM)) {
                return .permissionDenied(path: norm, message: msg)
            }
            if error.domain == NSPOSIXErrorDomain && (code == Int(EBUSY) || code == Int(ETXTBSY)) {
                return .busyOrLocked(path: norm, message: msg)
            }
            if msg.localizedCaseInsensitiveContains("in use") || msg.localizedCaseInsensitiveContains("busy") || msg.contains("正在使用") {
                return .busyOrLocked(path: norm, message: msg)
            }
            return .failed(message: msg)
        }
    }

    /// 安全推出外接卷 / 磁盘镜像
    @MainActor
    static func ejectVolume(at mountPath: String) -> StorageActionOutcome {
        let norm = normalizedPath(mountPath)
        guard !norm.isEmpty, norm != "/" else {
            return .protectedPath(reasonZh: "系统根卷无法推出", reasonEn: "The root system volume cannot be ejected")
        }

        let url = URL(fileURLWithPath: norm)
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: url)
            let name = (norm as NSString).lastPathComponent
            return .succeeded(
                detailZh: "已安全推出：\(name)",
                detailEn: "Safely ejected: \(name)"
            )
        } catch let error as NSError {
            let msg = error.localizedDescription
            if error.code == Int(EBUSY)
                || msg.localizedCaseInsensitiveContains("in use")
                || msg.localizedCaseInsensitiveContains("busy")
                || msg.contains("正在使用") {
                return .busyOrLocked(path: norm, message: msg)
            }
            return .failed(message: msg)
        }
    }
}
