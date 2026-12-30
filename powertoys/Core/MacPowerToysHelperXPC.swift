#if MPT_EXTRAS
import Foundation

/// The privileged helper, installed once with SMJobBless. The label is also the Mach service, the
/// helper's code-signing identifier, and its file name in Contents/Library/LaunchServices and
/// /Library/PrivilegedHelperTools. The same requirement strings sit in the app's
/// SMPrivilegedExecutables and the helper's SMAuthorizedClients.
nonisolated enum MacPowerToysHelperContract {
    static let label = "com.surajmandal.macpowertoys.helper"
    static let machServiceName = label
    static let installedPath = "/Library/PrivilegedHelperTools/" + label
    /// Written by the helper while sandboxd recovery is on; anyone may read it.
    static let recoveryStatusPath = "/var/run/" + label + ".recovery.json"
    static let teamIdentifier = "GF57JXJF5A"
    static let teamRequirement = "anchor apple generic and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
    static let helperRequirement = signedRequirement(label)
    /// Who may install and call the helper, read from the helper's own signed Info.plist. Nil when it is missing or is
    /// anything but one list of bundle IDs and our team, and then nobody may.
    static func clientRequirement(in helperInfo: [String: Any]?) -> String? {
        let team = " and " + teamRequirement, app = #"identifier "[A-Za-z0-9.-]+""#
        guard let all = helperInfo?["SMAuthorizedClients"] as? [String], all.count == 1, all[0].hasSuffix(team),
              all[0].dropLast(team.count).range(of: #"\A\(\#(app)( or \#(app))*\)\z"#, options: .regularExpression) != nil else { return nil }
        return all[0]
    }
    /// The SMAppService daemon that older builds registered. Its plist stays in the bundle only so the
    /// launch migration can unregister it.
    static let legacyDaemonPlistName = "com.surajmandal.macpowertoys.nettoys-neighbor.plist"

    private static func signedRequirement(_ identifier: String) -> String {
        "identifier \"\(identifier)\" and \(teamRequirement)"
    }
}

@objc nonisolated protocol MacPowerToysHelperXPCProtocol {
    /// Replies with the helper's CFBundleVersion. The data is always nil; the selector stays for older helpers.
    func neighborSnapshot(reply: @escaping (Data?, String) -> Void)
    /// Writes one fan SMC key: `Ftst` (0 or 1), `F<n>Md` (0 or 1), or `F<n>Tg` (between `F<n>Mn` and `F<n>Mx`).
    /// The helper reads the key back and replies "" on success or the reason. The app owns every preset rule;
    /// this call stays the same when they change, so a logic change never needs a new helper.
    func writeFanKey(_ key: String, value: Double, reply: @escaping (String) -> Void)
    /// Restarts coreaudiod. Takes no input, so no caller can choose a command or path. Replies "" on success.
    /// No app calls it now; it stays because removing it changes the root helper, which needs a new approval.
    func restartAudio(reply: @escaping (String) -> Void)
    /// Turns recovery of a stuck sandboxd on or off. The helper owns the check, the limits and the target, and keeps
    /// the choice after a restart. Replies "" on success.
    func setSandboxRecovery(_ on: Bool, reply: @escaping (String) -> Void)
    /// Deletes the helper's own files and stops it, when the last app that uses it is removed. Takes no input: the helper
    /// owns the list of files. Replies "" when they are gone.
    func removeHelper(reply: @escaping (String) -> Void)
}

/// What the helper last saw while sandboxd recovery is on.
nonisolated struct SandboxRecoveryStatus: Codable, Equatable, Sendable {
    let state: String
    let threads: Int?
    let checked: Double
    let lastRestart: Double?

    /// nil when recovery is off, or when the helper has not checked for two minutes.
    static func read(now: Date = Date()) -> Self? {
        guard let data = FileManager.default.contents(atPath: MacPowerToysHelperContract.recoveryStatusPath),
              let status = try? JSONDecoder().decode(Self.self, from: data),
              now.timeIntervalSince1970 - status.checked < 120 else { return nil }
        return status
    }
}
#endif
