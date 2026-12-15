import Foundation
import ObjectiveC

/// macOS 原生 PowerUI 受管充电上限（MCL）状态快照。
struct NativeMCLSnapshot: Sendable, Equatable {
    let isSupported: Bool
    /// 系统支持的限充档位（已排除 100%，按升序排列，例如 `[80, 85, 90, 95]`）。
    let availableLimits: [Int]
    /// `isMCLCurrentlyEnabled:` 原始状态值：`0` = 关闭，`1` = 启用中，`3` = 临时充满 100% 中。
    let rawEnabledState: UInt64
    let currentLimit: Int

    var isEnabled: Bool {
        rawEnabledState == 1 || rawEnabledState == 3
    }

    var isTemporarilyDisabled: Bool {
        rawEnabledState == 3
    }

    static let unsupported = NativeMCLSnapshot(
        isSupported: false,
        availableLimits: [],
        rawEnabledState: 0,
        currentLimit: 100
    )
}

protocol NativePowerUIBridge: Sendable {
    func readSnapshot() -> NativeMCLSnapshot
    func setLimit(_ percent: Int) -> Result<Void, Error>
    func disable() -> Result<Void, Error>
    func temporarilyDisable() -> Result<Void, Error>
    func resumeFromTemporaryDisable(targetLimit: Int) -> Result<Void, Error>
}

enum NativePowerUIError: LocalizedError {
    case frameworkUnavailable
    case operationFailed(String)

    var errorDescription: String? {
        switch self {
        case .frameworkUnavailable:
            return "PowerUI framework is not available on this macOS version."
        case .operationFailed(let detail):
            return detail
        }
    }
}

/// 通过 `dlopen` 动态桥接 macOS 原生 `PowerUI.framework`（`PowerUISmartChargeClient`）：
/// - 零编译期私有框架链接依赖，兼容 macOS 13–27；
/// - 在 macOS 26/27+ Apple Silicon 上无需管理员密码即可读写原生受管充电上限（MCL）与“临时充满 100%”。
final class SystemPowerUIBridge: NativePowerUIBridge, @unchecked Sendable {
    private let lock = NSLock()
    private var loaded = false
    private var frameworkHandle: UnsafeMutableRawPointer?
    private var clientClass: NSObject.Type?
    private var client: AnyObject?

    private typealias BoolNoArgFn = @convention(c) (AnyObject, Selector) -> ObjCBool
    private typealias GetUInt8ErrFn = @convention(c) (AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>?) -> UInt8
    private typealias SetUInt8ErrFn = @convention(c) (AnyObject, Selector, UInt8, AutoreleasingUnsafeMutablePointer<NSError?>?) -> ObjCBool
    private typealias GetUInt64ErrFn = @convention(c) (AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>?) -> UInt64
    private typealias BoolErrFn = @convention(c) (AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>?) -> ObjCBool
    private typealias ObjErrFn = @convention(c) (AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>?) -> AnyObject?

    private func ensureClientLocked() -> (NSObject.Type, AnyObject)? {
        if let cls = clientClass, let cli = client {
            return (cls, cli)
        }
        guard !loaded else { return nil }
        loaded = true

        guard let handle = dlopen("/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI", RTLD_LAZY) else {
            return nil
        }
        guard let cls = NSClassFromString("PowerUISmartChargeClient") as? NSObject.Type else {
            dlclose(handle)
            return nil
        }
        let allocSel = NSSelectorFromString("alloc")
        let initSel = NSSelectorFromString("initWithClientName:")
        guard cls.responds(to: allocSel),
              cls.instancesRespond(to: initSel) else {
            dlclose(handle)
            return nil
        }

        let rawObj = (cls as AnyObject).perform(allocSel).takeUnretainedValue()
        let initialized = rawObj.perform(initSel, with: "Tarsier").takeRetainedValue()
        self.frameworkHandle = handle
        self.clientClass = cls
        self.client = initialized
        return (cls, initialized)
    }

    func readSnapshot() -> NativeMCLSnapshot {
        lock.lock()
        defer { lock.unlock() }

        guard let (cls, cli) = ensureClientLocked() else {
            return .unsupported
        }

        let supportedSel = NSSelectorFromString("isMCLSupported")
        guard let supportedImp = class_getMethodImplementation(cls, supportedSel),
              cls.instancesRespond(to: supportedSel) else {
            return .unsupported
        }
        let isSupportedFn = unsafeBitCast(supportedImp, to: BoolNoArgFn.self)
        guard isSupportedFn(cli, supportedSel).boolValue else {
            return .unsupported
        }

        var limits: [Int] = []
        let availSel = NSSelectorFromString("availableChargeLimitsWithError:")
        if cls.instancesRespond(to: availSel),
           let imp = class_getMethodImplementation(cls, availSel) {
            let fn = unsafeBitCast(imp, to: ObjErrFn.self)
            var err: NSError? = nil
            if let arr = fn(cli, availSel, &err) as? [NSNumber], err == nil {
                limits = arr.map(\.intValue)
                    .filter { $0 >= 50 && $0 < 100 }
                    .sorted()
            }
        }
        guard !limits.isEmpty else {
            return .unsupported
        }

        var enabledRaw: UInt64 = 0
        let enabledSel = NSSelectorFromString("isMCLCurrentlyEnabled:")
        if cls.instancesRespond(to: enabledSel),
           let imp = class_getMethodImplementation(cls, enabledSel) {
            let fn = unsafeBitCast(imp, to: GetUInt64ErrFn.self)
            var err: NSError? = nil
            let val = fn(cli, enabledSel, &err)
            if err == nil {
                enabledRaw = val
            } else {
                return .unsupported
            }
        }

        var currentLimit = 100
        let limitSel = NSSelectorFromString("getMCLLimitWithError:")
        if cls.instancesRespond(to: limitSel),
           let imp = class_getMethodImplementation(cls, limitSel) {
            let fn = unsafeBitCast(imp, to: GetUInt8ErrFn.self)
            var err: NSError? = nil
            let val = fn(cli, limitSel, &err)
            if err == nil, val > 0 {
                currentLimit = Int(val)
            }
        }

        return NativeMCLSnapshot(
            isSupported: true,
            availableLimits: limits,
            rawEnabledState: enabledRaw,
            currentLimit: currentLimit
        )
    }

    func setLimit(_ percent: Int) -> Result<Void, Error> {
        lock.lock()
        defer { lock.unlock() }

        guard let (cls, cli) = ensureClientLocked() else {
            return .failure(NativePowerUIError.frameworkUnavailable)
        }
        let target = UInt8(min(100, max(50, percent)))
        if case .failure(let err) = invokeSetLimitLocked(cls: cls, cli: cli, limit: target) {
            return .failure(err)
        }
        if target < 100 {
            // 确保从“临时充满”或“关闭”状态切回已启用
            return invokeBoolErrLocked(cls: cls, cli: cli, selectorName: "enableMCL:")
        }
        return .success(())
    }

    func disable() -> Result<Void, Error> {
        lock.lock()
        defer { lock.unlock() }

        guard let (cls, cli) = ensureClientLocked() else {
            return .failure(NativePowerUIError.frameworkUnavailable)
        }
        if case .failure(let err) = invokeSetLimitLocked(cls: cls, cli: cli, limit: 100) {
            return .failure(err)
        }
        if case .failure(let err) = invokeBoolErrLocked(cls: cls, cli: cli, selectorName: "disableMCL:") {
            return .failure(err)
        }
        return .success(())
    }

    func temporarilyDisable() -> Result<Void, Error> {
        lock.lock()
        defer { lock.unlock() }

        guard let (cls, cli) = ensureClientLocked() else {
            return .failure(NativePowerUIError.frameworkUnavailable)
        }
        return invokeBoolErrLocked(cls: cls, cli: cli, selectorName: "temporarilyDisableMCL:")
    }

    func resumeFromTemporaryDisable(targetLimit: Int) -> Result<Void, Error> {
        lock.lock()
        defer { lock.unlock() }

        guard let (cls, cli) = ensureClientLocked() else {
            return .failure(NativePowerUIError.frameworkUnavailable)
        }
        if case .failure(let err) = invokeBoolErrLocked(cls: cls, cli: cli, selectorName: "enableMCL:") {
            return .failure(err)
        }
        let target = UInt8(min(99, max(50, targetLimit)))
        return invokeSetLimitLocked(cls: cls, cli: cli, limit: target)
    }

    // MARK: - Helpers

    private func invokeSetLimitLocked(cls: NSObject.Type, cli: AnyObject, limit: UInt8) -> Result<Void, Error> {
        let sel = NSSelectorFromString("setMCLLimit:error:")
        guard cls.instancesRespond(to: sel),
              let imp = class_getMethodImplementation(cls, sel) else {
            return .failure(NativePowerUIError.operationFailed("setMCLLimit:error: selector unavailable"))
        }
        let fn = unsafeBitCast(imp, to: SetUInt8ErrFn.self)
        var err: NSError? = nil
        let ok = fn(cli, sel, limit, &err).boolValue
        if ok && err == nil {
            return .success(())
        }
        return .failure(NativePowerUIError.operationFailed(err?.localizedDescription ?? "setMCLLimit(\(limit)) returned false"))
    }

    private func invokeBoolErrLocked(cls: NSObject.Type, cli: AnyObject, selectorName: String) -> Result<Void, Error> {
        let sel = NSSelectorFromString(selectorName)
        guard cls.instancesRespond(to: sel),
              let imp = class_getMethodImplementation(cls, sel) else {
            return .failure(NativePowerUIError.operationFailed("\(selectorName) selector unavailable"))
        }
        let fn = unsafeBitCast(imp, to: BoolErrFn.self)
        var err: NSError? = nil
        let ok = fn(cli, sel, &err).boolValue
        if ok && err == nil {
            return .success(())
        }
        return .failure(NativePowerUIError.operationFailed(err?.localizedDescription ?? "\(selectorName) returned false"))
    }
}
