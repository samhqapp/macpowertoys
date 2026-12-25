import Foundation
import IndieCrumbCore
import IndieCrumbCrash
import IndieCrumbCrashUI
import IndieCrumbFeedback
import IndieCrumbUsage

/// The daily count to IndieCrumb: Settings "Share anonymous usage", on by default in every build. The update check
/// never reads it. PRIVACY.md lists what is sent: change it, the help text and the site policy with any new field.
enum DailyCounts {
    static let storageKey = "app.shareDailyCounts"

    private static let core = IndieCrumb(endpoint: URL(string: "https://crumb.samhq.app")!,
                                         key: "ic_pub_c72a4c8bc723ee3f44cc057c104e94e2",
                                         enabled: UserDefaults.standard.object(forKey: storageKey) as? Bool ?? true)
    private static let usage = Usage(core)
    private static let crashes = CrashReporter(core)

    /// Test hosts share the app's bundle id: they must not count launches, catch crashes, or show the crash alert.
    static var runsInThisProcess: Bool { !AppRuntime.isRunningTests }

    /// Pings when due and checks every hour; sends nothing while the switch is off.
    static func start() {
        guard runsInThisProcess else { return }
        usage.start()
    }

    /// After a crash, the next launch asks; a report is sent only when the person presses Send.
    @MainActor static func askAboutCrashes() {
        guard runsInThisProcess else { return }
        CrashAsk.start(crashes, core: core, commit: Bundle.main.object(forInfoDictionaryKey: "MPTSourceCommit") as? String)
    }

    /// Opens the Problem Report window for the newest crash a helper app saved in its own IndieCrumb folder, after
    /// the app already told the person in its own alert. Nothing is sent unless they press Send. False when none waits.
    @MainActor static func reportHelperCrash(directory: URL, appName: String) -> Bool {
        let helper = IndieCrumb(endpoint: core.endpoint, key: core.key, enabled: core.isEnabled, directory: directory)
        return CrashAsk.report(CrashReporter(helper), core: helper, appName: appName)
    }

    static func setEnabled(_ on: Bool) { core.isEnabled = on }

    /// Sent only after the person pressed Send Report.
    static func sendReport(_ text: String) { Task { _ = try? await core.sendFeedback(kind: .bug, text: text) } }
}
