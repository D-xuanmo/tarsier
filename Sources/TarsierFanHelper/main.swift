import Darwin
import Foundation
import TarsierFanCore

@_silgen_name("launch_activate_socket")
private func c_launch_activate_socket(
    _ name: UnsafePointer<CChar>,
    _ fds: UnsafeMutablePointer<UnsafeMutablePointer<Int32>?>,
    _ cnt: UnsafeMutablePointer<Int>
) -> Int32

private var gShouldStop: sig_atomic_t = 0

private func handleTerminationSignal(_: Int32) {
    gShouldStop = 1
}

private func installSignalHandlers() {
    var sa = sigaction()
    sa.__sigaction_u.__sa_handler = handleTerminationSignal
    sigemptyset(&sa.sa_mask)
    sa.sa_flags = 0
    sigaction(SIGTERM, &sa, nil)
    sigaction(SIGINT, &sa, nil)
    signal(SIGPIPE, SIG_IGN)
}

private func runLaunchDaemon(authorizedUID: uid_t, authorizedCDHash: String) -> Int32 {
    installSignalHandlers()

    var fdsPtr: UnsafeMutablePointer<Int32>?
    var fdCount: Int = 0
    let err = FanHelperProtocol.socketListenerKey.withCString { keyPtr in
        c_launch_activate_socket(keyPtr, &fdsPtr, &fdCount)
    }
    guard err == 0, let ptr = fdsPtr, fdCount > 0 else {
        fputs("launch_activate_socket failed: \(err)\n", stderr)
        return 1
    }
    let fds = Array(UnsafeBufferPointer(start: ptr, count: fdCount))
    free(ptr)

    let writer = SMCFanWriter()
    let batteryWriter = SMCBatteryWriter()
    let server = FanHelperSocketServer(
        listeningFDs: fds,
        authorizedUID: authorizedUID,
        authorizedCDHash: authorizedCDHash,
        ownsFDs: false,
        idleTimeoutMs: 15_000,
        helperVersion: FanHelperProtocol.helperVersion
    ) { command in
        if command.isMaintenanceCommand {
            return PrivilegedMaintenanceExecutor.execute(command)
        }
        if command.isBatteryCommand {
            return batteryWriter.execute(command)
        }
        return writer.execute(command)
    }
    server.runLoop(shouldStop: { gShouldStop != 0 })
    batteryWriter.close()
    writer.close()
    return 0
}

private func runStandaloneSocketDaemon(socketPath: String) -> Int32 {
    installSignalHandlers()
    let writer = SMCFanWriter()
    let batteryWriter = SMCBatteryWriter()
    guard let server = FanHelperSocketServer.bind(
        socketPath: socketPath,
        idleTimeoutMs: 15_000,
        helperVersion: FanHelperProtocol.helperVersion,
        executor: { command in
            if command.isMaintenanceCommand {
                return PrivilegedMaintenanceExecutor.execute(command)
            }
            if command.isBatteryCommand {
                return batteryWriter.execute(command)
            }
            return writer.execute(command)
        }
    ) else {
        fputs("Failed to bind socket at \(socketPath)\n", stderr)
        return 1
    }
    server.runLoop(shouldStop: { gShouldStop != 0 })
    batteryWriter.close()
    writer.close()
    return 0
}

private func runCLI(arguments: [String]) -> Int32 {
    guard let first = arguments.first else {
        fputs("Usage: TarsierFanHelper [--version | --daemon <uid> <cdhash> | auto [idx] | set-percent <pct> | set-rpm <idx> <rpm> | set-all-rpm <r0,r1>]\n", stderr)
        return 2
    }

    switch first {
    case "--version":
        print("\(FanHelperProtocol.helperVersion)")
        return 0
    case "--daemon":
        guard let authorization = FanHelperProtocol.daemonAuthorization(arguments: arguments) else {
            fputs("Missing or invalid client authorization. Reinstall the fan helper.\n", stderr)
            return 2
        }
        return runLaunchDaemon(authorizedUID: authorization.uid, authorizedCDHash: authorization.cdHash)
    case "--socket":
        guard arguments.count >= 2 else {
            fputs("Missing socket path after --socket\n", stderr)
            return 2
        }
        return runStandaloneSocketDaemon(socketPath: arguments[1])
    default:
        guard let command = FanHelperCommand.decode(arguments: arguments) else {
            fputs("Invalid fan control command.\n", stderr)
            return 2
        }
        if command == .ping {
            print("OK \(FanHelperProtocol.helperVersion)")
            return 0
        }
        let outcome: Result<Void, SMCWriteError>
        if command.isMaintenanceCommand {
            outcome = PrivilegedMaintenanceExecutor.execute(command)
        } else if command.isBatteryCommand {
            let batteryWriter = SMCBatteryWriter()
            outcome = batteryWriter.execute(command)
        } else {
            let writer = SMCFanWriter()
            outcome = writer.execute(command)
        }
        switch outcome {
        case .success:
            return 0
        case .failure(let error):
            fputs("\(error.message)\n", stderr)
            return 1
        }
    }
}

let args = Array(CommandLine.arguments.dropFirst())
Foundation.exit(runCLI(arguments: args))
