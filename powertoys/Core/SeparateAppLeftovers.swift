import Foundation

/// What a separate app can leave running after it has quit. Companion One keeps "Restart a stuck sandbox service" on in
/// the root helper, and a closed app runs none of its own code when MacPowerToys turns it off or uninstalls it. So
/// MacPowerToys asks the helper itself. This one call is all it holds of the helper.
nonisolated enum SeparateAppLeftovers {
    static let companionOne = "com.surajmandal.macpowertoys.companion-one"
    // The helper's contract is not part of MacPowerToys, so its values stand here again. A test keeps them equal.
    static let helper = "com.surajmandal.macpowertoys.helper"
    static let helperPath = "/Library/PrivilegedHelperTools/" + helper
    static let helperRequirement = "identifier \"\(helper)\" and anchor apple generic and certificate leaf[subject.OU] = \"GF57JXJF5A\""

    /// Turns sandbox recovery off in the root helper. Returns "" when it is off or no helper is installed, else the
    /// reason. Tests never reach the real helper.
    static func stopSandboxRecovery() async -> String {
        if DemoMode.blocks("separate.sandbox-recovery") || AppRuntime.isRunningTests { return "" }
        guard FileManager.default.fileExists(atPath: helperPath) else { return "" }
        return await Task.detached(priority: .userInitiated) { askHelper() }.value
    }

    /// Blocks for up to 10 s.
    private static func askHelper() -> String {
        let connection = NSXPCConnection(machServiceName: helper, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: SandboxRecoverySwitch.self)
        connection.setCodeSigningRequirement(helperRequirement)
        connection.resume()
        defer { connection.invalidate() }
        let answer = HelperAnswer()
        // The error handler covers a helper that stops, refuses the connection, or is too old to know the call.
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ answer.finish($0.localizedDescription) })
                as? SandboxRecoverySwitch else { return "The helper is unavailable." }
        proxy.setSandboxRecovery(false) { answer.finish($0) }
        return answer.wait()
    }

    nonisolated private final class HelperAnswer: @unchecked Sendable {
        private let lock = NSLock()
        private let done = DispatchSemaphore(value: 0)
        private var text: String?

        func finish(_ value: String) {
            lock.lock()
            guard text == nil else { lock.unlock(); return }
            text = value
            lock.unlock()
            done.signal()
        }

        func wait() -> String {
            guard done.wait(timeout: .now() + 10) == .success else { return "The helper did not answer." }
            lock.lock()
            defer { lock.unlock() }
            return text ?? "The helper did not answer."
        }
    }
}

/// The one call of the root helper that MacPowerToys makes. The helper's own protocol declares the same selector.
@objc nonisolated protocol SandboxRecoverySwitch {
    func setSandboxRecovery(_ on: Bool, reply: @escaping (String) -> Void)
}
