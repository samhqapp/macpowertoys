#if MPT_EXTRAS
import Foundation
import Observation
import Security
import ServiceManagement

/// Installs the privileged helper daemon (fan presets) with SMJobBless. macOS asks for an
/// admin password once, copies the helper to /Library/PrivilegedHelperTools, and loads it as a launch daemon.
/// An app update keeps a running helper from `oldestUsableVersion` on, so fans keep their preset with no new prompt.
@Observable
@MainActor
final class FanHelperService {
    nonisolated enum Status: Equatable, Sendable {
        case unknown
        /// This build is not signed by the team, so SMJobBless and the helper's caller check would refuse it.
        case unsupported
        case notInstalled
        case outdated
        /// The helper file exists but did not answer the version check; reinstalling reloads it.
        case notResponding
        case ready
    }

    #if MPT_DEMO
    static let shared = FanHelperService(refreshOnInit: true) { _ in .ready }
    #else
    static let shared = FanHelperService(refreshOnInit: !AppRuntime.isRunningTests)
    #endif

    private(set) var status = Status.unknown
    @ObservationIgnored private let readStatus: @Sendable (Status) -> Status
    @ObservationIgnored private var statusGeneration = 0
    nonisolated static let legacyLoginItemIdentifier = "com.surajmandal.macpowertoys.nettoys-helper"

    init(refreshOnInit: Bool, readStatus: (@Sendable (Status) -> Status)? = nil) {
        self.readStatus = readStatus ?? Self.readStatus(previous:)
        if refreshOnInit { Task { await refresh() } }
    }

    var isEnabled: Bool { status == .ready }
    /// Only a missing or older helper asks for the password. A helper that did not answer shows an error and a
    /// Retry, never a new prompt.
    var canInstall: Bool { [.notInstalled, .outdated].contains(status) }

    /// `recheck` asks the running helper again even when it answered earlier in this launch.
    func refresh(recheck: Bool = false) async {
        let generation = statusGeneration
        let previous = recheck ? .unknown : status
        let next = await Task.detached(priority: .utility) { [readStatus] in readStatus(previous) }.value
        guard generation == statusGeneration else { return }
        if status != next { status = next }
    }

    /// Shows the macOS admin password prompt and installs the helper. Returns an error message, or nil on success.
    func install() async -> String? {
        guard !AppRuntime.isRunningTests else { return "Tests never install the fan helper." }
        if DemoMode.blocks("fan.helper.install") { return nil }
        guard status != .unsupported else { return Self.unsupportedMessage }
        statusGeneration &+= 1
        let message = await Task.detached(priority: .userInitiated) { Self.bless() }.value
        if let message { LogManager.shared.warning("Fan helper install failed: \(message)", source: "FanHelper") }
        statusGeneration &+= 1
        status = .unknown
        await refresh()
        if message == nil, status != .ready { return "The fan helper was installed but did not answer. Try again." }
        return message
    }

    nonisolated static let unsupportedMessage = "This build is not signed by the MacPowerToys team, so fans stay read only."

    nonisolated private static func readStatus(previous: Status) -> Status {
        guard isTeamSigned() else { return .unsupported }
        guard FileManager.default.fileExists(atPath: MacPowerToysHelperContract.installedPath) else { return .notInstalled }
        // A helper confirmed in this launch stays confirmed; only an install changes it.
        if previous == .ready { return .ready }
        guard bundledHelperVersion() != nil else { return .unsupported }
        guard let running = FanCommand.helperVersion() else {
            return status(silent: helperVersion(at: URL(fileURLWithPath: MacPowerToysHelperContract.installedPath)))
        }
        return status(running: running)
    }

    /// The first helper that answers the separate apps. An older one refuses their
    /// calls, so its silence means it needs the update.
    nonisolated static let separateAppsVersion = 5
    nonisolated static func status(silent installed: Int?) -> Status {
        installed.map { $0 < separateAppsVersion } == true ? .outdated : .notResponding
    }

    /// Raise it when fans need a newer helper; until the user approves that one, fans stay on Auto.
    nonisolated static let oldestUsableVersion = 3
    /// The first helper with `setSandboxRecovery`. Only turning recovery on asks for it.
    nonisolated static let sandboxRecoveryVersion = 4

    nonisolated static func status(running: Int) -> Status { running >= oldestUsableVersion ? .ready : .outdated }

    nonisolated private static func isTeamSigned() -> Bool {
        var code: SecCode?
        var requirement: SecRequirement?
        guard let clients = MacPowerToysHelperContract.clientRequirement(in: helperInfo(at: bundledHelper)),
              SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(clients as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    nonisolated private static let bundledHelper = Bundle.main.bundleURL
        .appendingPathComponent("Contents/Library/LaunchServices/" + MacPowerToysHelperContract.label)

    nonisolated static func bundledHelperVersion() -> Int? { helperVersion(at: bundledHelper) }

    nonisolated private static func helperVersion(at url: URL) -> Int? {
        (helperInfo(at: url)?["CFBundleVersion"] as? String).flatMap(Int.init)
    }

    /// The Info.plist inside the helper's program file.
    nonisolated private static func helperInfo(at url: URL) -> [String: Any]? {
        CFBundleCopyInfoDictionaryForURL(url as CFURL) as? [String: Any]
    }

    nonisolated static let installPrompt = "MacPowerToys needs your approval once to install its helper, which controls fan speed and restarts stuck system services."

    // SMJobBless is deprecated since macOS 13 but still installs helpers; SMAppService needs a Login Items trip.
    // Touch ID: SecurityAgent allows biometry only for a notarized requester (`make install NOTARIZE=1`).
    nonisolated private static func bless() -> String? {
        if DemoMode.blocks("fan.helper.bless") { return "The demo build does not install the fan helper." }
        var authorization: AuthorizationRef?
        guard AuthorizationCreate(nil, nil, [], &authorization) == errAuthorizationSuccess, let authorization else {
            return "macOS could not start the fan helper install."
        }
        defer { AuthorizationFree(authorization, []) }
        let icon = Bundle.main.path(forResource: Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String, ofType: "icns")
        // C copies that outlive every AuthorizationItem pointing at them.
        let strings = [kSMRightBlessPrivilegedHelper, kAuthorizationEnvironmentPrompt, installPrompt,
                       kAuthorizationEnvironmentIcon, icon ?? ""].map { strdup($0)! }
        defer { strings.forEach { free($0) } }
        var right = AuthorizationItem(name: strings[0], valueLength: 0, value: nil, flags: 0)
        var environment = [
            AuthorizationItem(name: strings[1], valueLength: strlen(strings[2]), value: strings[2], flags: 0),
            AuthorizationItem(name: strings[3], valueLength: strlen(strings[4]), value: strings[4], flags: 0)
        ]
        let created = withUnsafeMutablePointer(to: &right) { rightPointer in
            environment.withUnsafeMutableBufferPointer { items in
                var rights = AuthorizationRights(count: 1, items: rightPointer)
                var context = AuthorizationEnvironment(count: icon == nil ? 1 : 2, items: items.baseAddress)
                return AuthorizationCopyRights(authorization, &rights, &context,
                                               [.interactionAllowed, .extendRights, .preAuthorize], nil)
            }
        }
        if created == errAuthorizationCanceled { return "Fan helper install was canceled." }
        guard created == errAuthorizationSuccess else {
            return "macOS did not authorize the fan helper install (\(created))."
        }
        var error: Unmanaged<CFError>?
        guard SMJobBless(kSMDomainSystemLaunchd, MacPowerToysHelperContract.label as CFString, authorization, &error) else {
            return error?.takeRetainedValue().localizedDescription ?? "macOS could not install the fan helper."
        }
        return nil
    }

    /// Older builds registered the helper as an SMAppService daemon and as a NetToys login item. Remove both
    /// once, so only the blessed daemon runs. Safe to call on every launch.
    /// `@concurrent`: each `status` is a blocking call to smd (about 65 ms at launch), so it must not run on the main actor.
    @concurrent nonisolated static func retireLegacyRegistrations() async {
        guard !AppRuntime.isRunningTests else { return }
        if DemoMode.blocks("fan.helper.retire") { return }
        let items = [SMAppService.daemon(plistName: MacPowerToysHelperContract.legacyDaemonPlistName),
                     SMAppService.loginItem(identifier: legacyLoginItemIdentifier)]
        for item in items where item.status == .enabled || item.status == .requiresApproval {
            do { try await item.unregister() } catch {
                await LogManager.shared.warning("Old helper registration stays: \(error.localizedDescription)",
                                                source: "FanHelper")
            }
        }
    }
}
#endif
