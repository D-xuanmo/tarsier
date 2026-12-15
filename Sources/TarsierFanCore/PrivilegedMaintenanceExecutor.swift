import Foundation

/// 持久化特权助手（`TarsierFanHelper`）的系统维护白名单执行器：
/// 所有命令均使用系统绝对路径 + 参数数组直接 `Process` 启动，绝不经过 shell 拼接。
public enum PrivilegedMaintenanceExecutor {
    public static func execute(_ command: FanHelperCommand) -> Result<Void, SMCWriteError> {
        let deadline = ProcessInfo.processInfo.systemUptime + FanHelperProtocol.maintenanceTimeout
        func runBinary(_ path: String, arguments: [String]) -> ToolProcess.CommandOutput {
            ToolProcess.run(path, arguments: arguments, timeout: deadline - ProcessInfo.processInfo.systemUptime)
        }
        switch command {
        case .flushDNS:
            let flush = runBinary("/usr/bin/dscacheutil", arguments: ["-flushcache"])
            guard flush.exitCode == 0 else {
                return .failure(SMCWriteError(message: flush.errorSummary(defaultMessage: "dscacheutil failed")))
            }
            let hup = runBinary("/usr/bin/killall", arguments: ["-HUP", "mDNSResponder"])
            guard hup.exitCode == 0 else {
                return .failure(SMCWriteError(message: hup.errorSummary(defaultMessage: "mDNSResponder reload failed")))
            }
            return .success(())

        case .restartCoreAudio:
            let res = runBinary("/usr/bin/killall", arguments: ["coreaudiod"])
            guard res.exitCode == 0 else {
                return .failure(SMCWriteError(message: res.errorSummary(defaultMessage: "Failed to restart coreaudiod")))
            }
            return .success(())

        case .restartBluetooth:
            let res = runBinary("/usr/bin/killall", arguments: ["bluetoothd"])
            guard res.exitCode == 0 else {
                return .failure(SMCWriteError(message: res.errorSummary(defaultMessage: "Failed to restart bluetoothd")))
            }
            return .success(())

        case .clearProxy(let serviceName):
            let ops = [
                "-setwebproxystate",
                "-setsecurewebproxystate",
                "-setsocksfirewallproxystate",
                "-setautoproxystate"
            ]
            var lastError: String? = nil
            for op in ops {
                let res = runBinary("/usr/sbin/networksetup", arguments: [op, serviceName, "off"])
                if res.exitCode != 0 {
                    lastError = res.errorSummary(defaultMessage: "networksetup \(op) failed")
                }
            }
            if let lastError {
                return .failure(SMCWriteError(message: lastError))
            }
            return .success(())

        default:
            return .failure(SMCWriteError(message: "Unsupported maintenance command"))
        }
    }
}

private extension ToolProcess.CommandOutput {
    func errorSummary(defaultMessage: String) -> String {
        let message = stderr.isEmpty ? stdout : stderr
        return message.isEmpty ? defaultMessage : message
    }
}
