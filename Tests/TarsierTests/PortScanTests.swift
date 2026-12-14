import Combine
import Darwin
import Foundation
import Testing
@testable import Tarsier

struct PortScanTests {
    @Test func systemTableRespectsProcessBoundariesAndAddresses() {
        let output = """
        ,state,
        service.agent.21,,
        tcp4 *:8080<->*:*,Listen,
        helper, with spaces.22,,
        tcp6 ::1.5443<->*.*,Listen,
        udp4 *:5353<->*:*,,
        udp6 fe80::1%en0.5010<->fe80::2%en0.53,,
        udp6 *.*<->*.*,,
        tcp4 127.0.0.1:5100<->127.0.0.1:5101,CloseWait,
        other.23,,
        tcp4 *:22<->*:*,Listen,
        """
        let table = SystemConnectionTable.parse(output, processNames: [22: "Helper"])
        #expect(!table.incomplete)
        #expect(table.connections.map(\.localEndpoint) == ["[::1]:5443", "0.0.0.0:5353", "[fe80::1%en0]:5010", "127.0.0.1:5100"])
        #expect(table.connections.map(\.state) == ["LISTEN", "LISTEN", "ACTIVE", "CLOSE_WAIT"])
        #expect(table.connections.first { $0.localPort == 5010 }?.remoteEndpoint == "[fe80::2%en0]:53")
        #expect(table.connections.allSatisfy { $0.pid == 22 && $0.processName == "Helper" && !$0.canRelease })
    }

    @Test func systemTableHandlesQuicAndUnknownFamilySocketsWithoutDroppingOwner() {
        let output = """
        ,state,
        browser.10,,
        quic4 192.168.1.5:55000<->142.250.1.1:443,,
        helper.22,,
        tcp?  ?<->?,Closed,
        quic4 192.168.1.5:51234<->17.253.69.3:443,,
        udp? ?<->?,,
        quic6 fe80::1%en0.51235<->fe80::2%en0.443,,
        tcp4 *:8443<->*:*,Listen,
        """
        let table = SystemConnectionTable.parse(output, processNames: [22: "Helper"])
        #expect(!table.incomplete)
        #expect(table.connections.map(\.proto) == ["UDP", "UDP", "TCP"])
        #expect(table.connections.map(\.localPort) == [51234, 51235, 8443])
        #expect(table.connections.map(\.state) == ["ACTIVE", "ACTIVE", "LISTEN"])
        #expect(table.connections.allSatisfy { $0.pid == 22 && $0.processName == "Helper" })

        let orphanUnknown = SystemConnectionTable.parse(",state,\ntcp?  ?<->?,Closed,", processNames: [22: "Helper"])
        #expect(orphanUnknown.incomplete)
        #expect(orphanUnknown.connections.isEmpty)

        let nameless = SystemConnectionTable.parse(",state,\n.99,,\ntcp4 *:9090<->*:*,Listen,", processNames: [:])
        #expect(!nameless.incomplete)
        #expect(nameless.connections.map(\.processName) == ["PID 99"])
    }

    @Test func incompleteSystemOutputCannotReassignConnectionsToPreviousProcess() {
        let output = """
        ,state,
        first.42,,
        tcp4 *:80<->*:*,Listen,
        tcp6 ::1.99999<->*.*,Listen,
        invalid.pid,,
        tcp4 *:9000<->*:*,Listen,
        """
        let table = SystemConnectionTable.parse(output, processNames: [42: "First"])
        #expect(table.incomplete)
        #expect(table.connections.map(\.localPort) == [80])
        #expect(SystemConnectionTable.parse("", processNames: [:]).incomplete)
        #expect(SystemConnectionTable.parse(",state,", processNames: [:]).incomplete)
        #expect(!SystemConnectionTable.parse(",state,", processNames: [42: "First"], onlyPID: 42).incomplete)
        #expect(SystemConnectionTable.parse("first.42,,\ntcp4 *:80<->*:*,Listen,", processNames: [:]).connections.isEmpty)
    }

    @Test func searchPreservesIPv6AndMatchesBothEndpoints() {
        let scan = PortScanResult(connections: [
            PortConnection(proto: "TCP", localAddress: "::1", localPort: 8080, remoteAddress: "*",
                           remotePort: 0, state: "LISTEN", pid: 443, processName: "TestServer"),
            PortConnection(proto: "UDP", localAddress: "127.0.0.1", localPort: 5100, remoteAddress: "2001:db8::2",
                           remotePort: 443, state: "ACTIVE", pid: 500, processName: "Client")
        ])
        for query in ["::1", "[::1]:8080", "443", "testSERVER", " :8080 "] {
            #expect(scan.filtered(query, listeningOnly: true).map(\.pid) == [443])
        }
        for query in ["2001:DB8::2", "[2001:db8::2]:443", ":443", "127.0.0.1:5100"] {
            #expect(scan.filtered(query, listeningOnly: false).map(\.pid) == [500])
            #expect(scan.filtered(query, listeningOnly: true).isEmpty)
        }
        #expect(scan.filtered(":", listeningOnly: false, proto: "TCP").count == 1)
        #expect(scan.filtered("::1", listeningOnly: false, proto: "UDP").isEmpty)
    }

    @Test func verifiedSocketWinsWithoutMergingDifferentOwnersOrProtocols() {
        let socket = PortConnection(proto: "TCP", localAddress: "127.0.0.1", localPort: 7777,
                                    remoteAddress: "*", remotePort: 0, state: "LISTEN", pid: 31, processName: "A")
        var reported = socket
        reported.isSystemReported = true
        var shared = reported
        shared.pid = 32
        var udp = socket
        udp.proto = "UDP"
        let result = PortScanResult(connections: [socket, reported, shared, udp])
        #expect(result.listenPortCount == 3)
        #expect(result.connections.filter(\.canRelease).count == 2)
        #expect(result.connections.filter(\.isSystemReported).map(\.pid) == [32])
    }

    @Test(.timeLimit(.minutes(1))) @MainActor func refreshFindsNewListenersAbsentFromPublishedProcesses() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let monitor = SystemMonitor(historyStore: HistoryStore(dbURL: dir.appendingPathComponent("history.sqlite")))
        let pid = getpid()
        monitor.processes = ProcessCollector().collectProcesses().filter { $0.pid != pid }
        try #require(!monitor.processes.isEmpty)
        let scanner = PortAndFileLockScanner()
        let before = scanner.scanConnections(forPid: pid, processName: "test")
        let previousIDs = Set(before.connections.map(\.id))

        var sockets: [Int32] = []
        defer { sockets.forEach { _ = Darwin.close($0) } }
        for host in ["127.0.0.1", "::1"] {
            for type in [SOCK_STREAM, SOCK_DGRAM] {
                var hints = addrinfo()
                hints.ai_flags = AI_NUMERICHOST
                hints.ai_socktype = type
                var addresses: UnsafeMutablePointer<addrinfo>?
                let status = getaddrinfo(host, "0", &hints, &addresses)
                try #require(status == 0)
                let address = try #require(addresses)
                defer { freeaddrinfo(address) }
                for _ in 0..<5 {
                    let fd = socket(address.pointee.ai_family, type, 0)
                    try #require(fd >= 0)
                    sockets.append(fd)
                    let bound = Darwin.bind(fd, address.pointee.ai_addr, address.pointee.ai_addrlen)
                    try #require(bound == 0)
                    if type == SOCK_STREAM {
                        let listening = Darwin.listen(fd, 1)
                        try #require(listening == 0)
                    }
                }
            }
        }
        let direct = scanner.scanConnections(forPid: pid, processName: "test")
        let expected = direct.filtered("", listeningOnly: true).filter { !previousIDs.contains($0.id) }
        for host in ["127.0.0.1", "::1"] {
            for proto in ["TCP", "UDP"] {
                let matches = expected.filter { $0.localAddress == host && $0.proto == proto }
                try #require(matches.count >= 5)
            }
        }
        func refresh() async throws -> [PortConnection] {
            var updates = monitor.connectionsState.$scan.dropFirst().values.makeAsyncIterator()
            monitor.refreshConnectionsNow()
            let update = await updates.next()
            let result = try #require(update)
            return result.filtered("", listeningOnly: true).filter { $0.pid == pid }
        }
        let rows = try await refresh()
        #expect(Set(rows.map(\.id)).isSuperset(of: expected.map(\.id)))
        #expect(rows.allSatisfy { $0.canRelease })
        sockets.forEach { _ = Darwin.close($0) }
        sockets.removeAll()
        let remaining = try await refresh()
        #expect(Set(remaining.map(\.id)).isDisjoint(with: expected.map(\.id)))
    }
}
