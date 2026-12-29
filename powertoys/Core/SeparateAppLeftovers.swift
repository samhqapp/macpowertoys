import Foundation

/// What a separate app can leave running after it has quit. Companion One keeps "Restart a stuck sandbox service" on in
/// the root helper, and a closed app runs none of its own code when MacPowerToys turns it off or uninstalls it. So
/// MacPowerToys asks the helper itself. These two calls are all it holds of the helper.
nonisolated enum SeparateAppLeftovers {
    static let companionOne = "com.surajmandal.macpowertoys.companion-one"
    // The helper's contract is not part of MacPowerToys, so its values stand here again. A test keeps them equal.
    static let helper = "com.surajmandal.macpowertoys.helper"
    static let helperPath = "/Library/PrivilegedHelperTools/" + helper
    static let helperRequirement = "identifier \"\(helper)\" and anchor apple generic and certificate leaf[subject.OU] = \"GF57JXJF5A\""

    /// The first helper that can remove itself.
    static let selfRemovalVersion = 7
    /// Folders in the user's Library that an app fills under another name than its own.
    static let supportFolders = [companionOne: ["Application Support/MPTCompanion", "Application Support/MacPowerToys/CompanionOne"]]

    /// Turns sandbox recovery off in the root helper. Returns "" when it is off or no helper is installed, else the
    /// reason. Tests never reach the real helper.
    static func stopSandboxRecovery() async -> String {
        if DemoMode.blocks("separate.sandbox-recovery") || AppRuntime.isRunningTests { return "" }
        guard FileManager.default.fileExists(atPath: helperPath) else { return "" }
        return await Task.detached(priority: .userInitiated) { askHelper { $0.setSandboxRecovery(false, reply: $1) } }.value
    }

    /// Asks the helper to delete its own files and stop. Only an administrator can delete them otherwise. Returns "" when
    /// they are gone, else the reason.
    static func removeHelper() async -> String {
        if DemoMode.blocks("separate.remove-helper") || AppRuntime.isRunningTests { return "" }
        guard FileManager.default.fileExists(atPath: helperPath) else { return "" }
        let reason = await Task.detached(priority: .userInitiated) { askHelper { $0.removeHelper(reply: $1) } }.value
        return reason.isEmpty && FileManager.default.fileExists(atPath: helperPath) ? "The helper did not delete its file." : reason
    }

    /// The version of the installed helper, read from its file. Nil when none is installed, 0 when it names none.
    static func helperVersion() -> Int? {
        guard FileManager.default.fileExists(atPath: helperPath) else { return nil }
        let info = CFBundleCopyInfoDictionaryForURL(URL(fileURLWithPath: helperPath) as CFURL) as? [String: Any]
        return (info?["CFBundleVersion"] as? String).flatMap(Int.init) ?? 0
    }

    /// Blocks for up to 10 s.
    private static func askHelper(_ send: (SandboxRecoverySwitch, @escaping @Sendable (String) -> Void) -> Void) -> String {
        let connection = NSXPCConnection(machServiceName: helper, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: SandboxRecoverySwitch.self)
        connection.setCodeSigningRequirement(helperRequirement)
        connection.resume()
        defer { connection.invalidate() }
        let answer = HelperAnswer()
        // The error handler covers a helper that stops, refuses the connection, or is too old to know the call.
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ answer.finish($0.localizedDescription) })
                as? SandboxRecoverySwitch else { return "The helper is unavailable." }
        send(proxy) { answer.finish($0) }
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

/// The two calls of the root helper that MacPowerToys makes. The helper's own protocol declares the same selectors.
@objc nonisolated protocol SandboxRecoverySwitch {
    func setSandboxRecovery(_ on: Bool, reply: @escaping (String) -> Void)
    func removeHelper(reply: @escaping (String) -> Void)
}
