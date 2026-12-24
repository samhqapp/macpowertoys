#if MPT_EXTRAS
import AppKit
import SamUI
import ServiceManagement

/// One row of a separate app's settings page, with what a change to it does.
struct SeparateAppSetting {
    let row: SeparateAppPage.Row
    var apply: (String) -> Void = { _ in }

    static func toggle(_ id: String, _ title: String, detail: String = "", symbol: String = "", isEnabled: Bool = true,
                       _ value: Bool, set: @escaping (Bool) -> Void) -> Self {
        Self(row: .init(id: id, title: title, detail: detail, symbol: symbol, isEnabled: isEnabled, control: .toggle(value))) { set($0 == "true") }
    }

    /// A switch that is one saved value and nothing else.
    static func toggle(_ title: String, detail: String = "", symbol: String = "", isEnabled: Bool = true, key: String, default standard: Bool) -> Self {
        toggle(key, title, detail: detail, symbol: symbol, isEnabled: isEnabled, UserDefaults.standard.object(forKey: key) as? Bool ?? standard) {
            UserDefaults.standard.set($0, forKey: key)
        }
    }

    static func choice(_ id: String, _ title: String, detail: String = "", symbol: String = "", isEnabled: Bool = true, _ value: String,
                       _ choices: [(String, String)], confirmation: SeparateAppPage.Confirmation? = nil, set: @escaping (String) -> Void) -> Self {
        Self(row: .init(id: id, title: title, detail: detail, symbol: symbol, isEnabled: isEnabled,
                        control: .choice(value, choices.map { .init(id: $0.0, title: $0.1) }), confirmation: confirmation)) { picked in
            guard choices.contains(where: { $0.0 == picked }) else { return }
            set(picked)
        }
    }

    static func number(_ id: String, _ title: String, symbol: String = "", isEnabled: Bool = true, _ value: Int, in range: ClosedRange<Int>,
                       unit: String = "", set: @escaping (Int) -> Void) -> Self {
        Self(row: .init(id: id, title: title, symbol: symbol, isEnabled: isEnabled,
                        control: .number(value, minimum: range.lowerBound, maximum: range.upperBound, unit: unit))) { text in
            if let number = Int(text) { set(min(max(number, range.lowerBound), range.upperBound)) }
        }
    }

    static func text(_ id: String, _ title: String, detail: String = "", symbol: String = "", _ value: String, prompt: String,
                     set: @escaping (String) -> Void) -> Self {
        Self(row: .init(id: id, title: title, detail: detail, symbol: symbol, control: .text(value, prompt: prompt)), apply: set)
    }

    static func value(_ title: String, detail: String = "", symbol: String = "", _ value: String) -> Self {
        Self(row: .init(id: title, title: title, detail: detail, symbol: symbol, control: .value(value)))
    }

    /// Keys another app already uses stay unchanged, and the row says so.
    static func shortcut(_ title: String, symbol: String = "", _ action: GlobalShortcutAction) -> Self {
        let manager = GlobalShortcutManager.shared
        let problem = if case .failed(let message) = manager.registrationStatus[action] { message } else { "" }
        return Self(row: .init(id: title, title: title, detail: problem, symbol: symbol, control: .shortcut(manager.shortcut(for: action).text))) {
            if let shortcut = GlobalShortcut(text: $0) { manager.setShortcut(shortcut, for: action) }
        }
    }

    static func button(_ title: String, detail: String = "", symbol: String = "", _ label: String, action: @escaping () -> Void) -> Self {
        Self(row: .init(id: title, title: title, detail: detail, symbol: symbol, control: .button(label))) { _ in action() }
    }
}

struct SeparateAppSettingGroup {
    let id: String
    let title: String
    let settings: [SeparateAppSetting]
}

/// The separate app's side of `SeparateAppPage`: it saves the page, applies what the user changes in MacPowerToys, and
/// sends every open of its window there. Without MacPowerToys on this Mac, the app opens its own window.
@MainActor
final class SeparateAppSettings {
    static let shared = SeparateAppSettings()
    private static let appliedKey = "settingsApplied"
    private let defaults = UserDefaults.standard
    private var watchers: [Any] = []
    private var publishing: Task<Void, Never>?
    private var tweaks: [String: Int] = [:]

    func start() {
        guard Companion.isActive, !AppRuntime.isRunningTests, watchers.isEmpty else { return }
        let again: @Sendable (Notification) -> Void = { _ in Task { @MainActor in Self.shared.publishSoon() } }
        watchers = [
            DefaultsWatcher(defaults, key: SeparateAppPage.changesKey) { Self.shared.applyChanges() },
            NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main, using: again),
            NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main, using: again),
        ]
        applyChanges()
        publishSoon()
    }

    /// Opens this app's page in the MacPowerToys window. False when MacPowerToys is not installed, or is too old to show it.
    static func openInMacPowerToys(section: String? = nil, activate: Bool = true, otherwise: (@MainActor () -> Void)? = nil) -> Bool {
        guard let tool = Companion.toolID, !AppRuntime.isRunningTests, let app = macPowerToys,
              let url = URL(string: "macpowertoys://open/main/tool/\(tool)" + (section.map { "/\($0)" } ?? "")
                              + (activate ? "" : "?" + SeparateAppPage.quiet)) else { return false }
        shared.publish()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activate
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: configuration) { _, error in
            guard let error else { return }
            Task { @MainActor in
                LogManager.shared.warning("MacPowerToys did not open: \(error.localizedDescription)", source: "SeparateAppSettings")
                otherwise?()
            }
        }
        return true
    }

    static var hasMacPowerToys: Bool { Companion.isActive && !AppRuntime.isRunningTests && macPowerToys != nil }

    private static var macPowerToys: URL? {
        let id = "com.surajmandal.macpowertoys"
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.bundleURL
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
              // Read from disk: `Bundle` keeps the Info.plist from before an update.
              let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) else { return nil }
        return info[SeparateAppPage.hostKey] as? Bool == true ? app : nil
    }

    // MARK: Page

    func publishSoon() {
        guard publishing == nil else { return }
        publishing = Task {
            try? await Task.sleep(for: .milliseconds(300))
            await LoginItemStatus.shared.refresh()
            if Companion.toolID == "mac-tweaks" { tweaks = await Self.readTweaks() }
            publishing = nil
            publish()
        }
    }

    private func publish() {
        let page = page(groups())
        guard page != SeparateAppPage.read(defaults), let data = try? JSONEncoder().encode(page) else { return }
        defaults.set(data, forKey: SeparateAppPage.key)
    }

    private func page(_ groups: [SeparateAppSettingGroup]) -> SeparateAppPage {
        let tool = Companion.toolID.flatMap { id in ToolRegistry.tool(for: id) } ?? FanTool.shared
        return SeparateAppPage(name: AppIdentity.displayName, summary: tool.description, category: tool.category.rawValue,
                               sections: groups.map { .init(id: $0.id, title: $0.title, rows: $0.settings.map(\.row)) },
                               applied: defaults.double(forKey: Self.appliedKey), symbol: tool.icon, glyph: Self.glyph)
    }

    private static let glyph = Companion.toolID.flatMap { $0 == FanPageView.pageID ? SidebarGlyph.fan : SidebarGlyph.assetName(for: $0) }
        .flatMap(SidebarGlyph.pixels)

    private func applyChanges() {
        let applied = defaults.double(forKey: Self.appliedKey)
        let pending = SeparateAppPage.pending(SeparateAppPage.changes(defaults), after: applied)
        guard let newest = pending.last?.change.stamp else { return }
        // Saved first: a change that crashes the app must not run again at every start.
        defaults.set(newest, forKey: Self.appliedKey)
        for (id, change) in pending {
            let setting = groups().lazy.flatMap(\.settings).first { $0.row.id == id && $0.row.isEnabled }
            setting?.apply(change.value)
        }
        publish()
        publishSoon()
    }

    // MARK: Rows

    private func groups() -> [SeparateAppSettingGroup] {
        let own: [SeparateAppSettingGroup] = switch Companion.toolID {
        case "logs": logs
        case "portman": portman
        case "mac-tweaks": macTweaks
        case "fan": fans
        case let id?: AppletHooks.find(id)?.separateSettings?() ?? []
        default: []
        }
        return own + [app]
    }

    private var app: SeparateAppSettingGroup {
        let look = AppAppearance(rawValue: defaults.string(forKey: AppAppearance.storageKey) ?? "") ?? .dark
        let login = LoginItemStatus.shared.status
        return SeparateAppSettingGroup(id: "app", title: "App", settings: [
            .choice("app.appearance", "Appearance", symbol: "circle.lefthalf.filled", look.rawValue, AppAppearance.allCases.map { ($0.rawValue, $0.title) }) {
                UserDefaults.standard.set($0, forKey: AppAppearance.storageKey)
                AppAppearance(rawValue: $0)?.apply()
            },
            .toggle("app.login", "Open at login", detail: login == .requiresApproval ? "Allow it in System Settings, Login Items" : "", symbol: "power",
                    login == .enabled || login == .requiresApproval) { on in
                Task {
                    do { try await LoginItemStatus.set(on) }
                    catch { LogManager.shared.warning("Could not change Login Items: \(error.localizedDescription)", source: "SeparateAppSettings") }
                    Self.shared.publishSoon()
                }
            },
            .value("Version", symbol: "info.circle", Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""),
        ])
    }

    private var logs: [SeparateAppSettingGroup] {
        [SeparateAppSettingGroup(id: "logs", title: "Logs", settings: [
            .button("Event log", detail: "Search, filter and export the events", symbol: "list.bullet.rectangle", "Open") {
                ToolActionRouter.shared.open(toolID: "logs", page: SeparateAppPage.windowPage)
            },
            .choice("logs.fontSize", "Detail text size", symbol: "textformat.size", String(defaults.object(forKey: "logs.fontSize") as? Int ?? 11),
                    [("10", "Small"), ("11", "Default"), ("12", "Large"), ("14", "Extra Large")]) {
                UserDefaults.standard.set(Int($0), forKey: "logs.fontSize")
            },
            .value("Retention", symbol: "calendar", "\(LogManager.retentionDays) days"),
            .value("System issues", symbol: "exclamationmark.triangle", "Not stored"),
        ])]
    }

    private var portman: [SeparateAppSettingGroup] {
        let defaults = defaults
        func number(_ title: String, symbol: String, key: String, _ standard: Double, in range: ClosedRange<Int>, unit: String) -> SeparateAppSetting {
            .number(key, title, symbol: symbol, Int(defaults.object(forKey: key) as? Double ?? standard), in: range, unit: unit) {
                defaults.set(Double($0), forKey: key)
            }
        }
        func port(_ title: String, symbol: String, key: String, _ value: Int, in range: ClosedRange<Int>) -> SeparateAppSetting {
            .number(key, title, symbol: symbol, value, in: range) { defaults.set($0, forKey: key) }
        }
        let first = defaults.object(forKey: "portman.scanLowerPort") as? Int ?? 3000, last = defaults.object(forKey: "portman.scanUpperPort") as? Int ?? 9999
        let mode = PortmanCleanupMode(rawValue: defaults.string(forKey: "portman.cleanupMode") ?? "") ?? .ask
        return [
            SeparateAppSettingGroup(id: "general", title: "General", settings: [
                .button("Open ports", detail: "The list under the menu bar icon", symbol: "network", "Show") {
                    ToolActionRouter.shared.open(toolID: "portman", page: SeparateAppPage.windowPage)
                },
                .choice("portman.editor", "Open folders in", symbol: "folder", defaults.string(forKey: "portman.editor") ?? "auto",
                        [("auto", "Automatic")] + PortmanEditor.installed.map { ($0.id, $0.name) } + [("finder", "Finder")]) {
                    defaults.set($0, forKey: "portman.editor")
                },
                .shortcut("Shortcut", symbol: "keyboard", .portman),
            ]),
            SeparateAppSettingGroup(id: "ports", title: "Ports & processes", settings: [
                .toggle("All listeners", detail: "Include other listening processes", symbol: "antenna.radiowaves.left.and.right",
                        key: "portman.showAllListeners", default: false),
                port("First port", symbol: "arrow.down.to.line", key: "portman.scanLowerPort", first, in: 1...max(1, min(last, 65535))),
                port("Last port", symbol: "arrow.up.to.line", key: "portman.scanUpperPort", last, in: max(1, min(first, 65535))...65535),
                .choice("portman.scanInterval", "Scan every", symbol: "arrow.clockwise",
                        String(Int(defaults.object(forKey: "portman.scanInterval") as? Double ?? 2)), [2, 5, 10, 30].map { ("\($0)", "\($0) seconds") }) {
                    defaults.set(Double($0), forKey: "portman.scanInterval")
                },
                .text("portman.protectedCommands", "Protected apps", detail: "Databases, Docker, and SSH stay protected.", symbol: "lock.shield",
                      defaults.string(forKey: "portman.protectedCommands") ?? "", prompt: "Process names") {
                    defaults.set($0, forKey: "portman.protectedCommands")
                },
            ]),
            SeparateAppSettingGroup(id: "cleanup", title: "Clean up", settings: [
                .choice("portman.cleanupMode", "Mode", symbol: "sparkles", mode.rawValue, [("off", "Off"), ("ask", "Ask"), ("automatic", "Auto")],
                        confirmation: .init(value: "automatic", title: "Stop eligible servers automatically?",
                                            message: "Portman will send stop requests for eligible servers, including long-running ones, without asking again.",
                                            button: "Enable Automatic")) { defaults.set($0, forKey: "portman.cleanupMode") },
                .toggle("Deleted folders", symbol: "folder.badge.minus", key: "portman.includeDeletedFolders", default: true),
                number("Idle for", symbol: "zzz", key: "portman.idleHours", 4, in: 1...72, unit: "hours"),
                number("Running for", symbol: "clock", key: "portman.runningDays", 3, in: 1...30, unit: "days"),
                number("Force quit after", symbol: "xmark.octagon", key: "portman.forceQuitSeconds", 3, in: 1...30, unit: "sec"),
            ]),
            SeparateAppSettingGroup(id: "integrations", title: "Integrations", settings: [
                .toggle("Coding sessions", detail: "Copy a resume command for a matching Claude Code or Codex session.", symbol: "terminal",
                        key: "portman.sessionLinksEnabled", default: false),
                .toggle("GitHub links", detail: "Find public pull requests and previews. Private repositories are excluded.", symbol: "link",
                        key: "portman.publicGitHubLinksEnabled", default: false),
            ]),
        ]
    }

    private static let tweakIDs = ["dialogs.expanded-save", "windows.scroll-animation"]

    @concurrent nonisolated private static func readTweaks() async -> [String: Int] {
        let fields = await tweakIDs.flatMap { TweakPreferences.fields(for: $0) }
        let store = TweakPreferenceStore()
        let originals = store.storedOriginalChoices(for: fields)
        return Dictionary(uniqueKeysWithValues: fields.map {
            ($0.identity, TweakPreferenceStore.readSelectedChoice(for: $0, userChanged: originals[$0.identity] != nil))
        })
    }

    private var macTweaks: [SeparateAppSettingGroup] {
        let window = Self.tweakIDs.flatMap { id in
            TweakPreferences.fields(for: id).map { field in
                SeparateAppSetting.choice(field.identity, field.label, symbol: id.hasPrefix("dialogs.") ? "doc.badge.ellipsis" : "macwindow",
                                          isEnabled: TweakPreferences.supportsWrites(for: id) && tweaks[field.identity] != nil,
                                          String(tweaks[field.identity] ?? -1), field.choices.enumerated().map { ("\($0.offset)", $0.element.label) }) {
                    guard let choice = Int($0) else { return }
                    do { try TweakPreferenceStore.shared.apply([field], selections: [field.identity: choice]) }
                    catch { LogManager.shared.warning("\(field.label): \(error.localizedDescription)", source: "SeparateAppSettings") }
                }
            }
        }
        return [
            SeparateAppSettingGroup(id: "input", title: "Input", settings: [
                .toggle("mic-lock", "Mic Lock", detail: "Bluetooth headphones no longer take over the microphone", symbol: "mic",
                        MicLockService.shared.isEnabled, set: MicLockService.shared.setEnabled),
            ]),
            SeparateAppSettingGroup(id: "window", title: "Window", settings: window),
            SeparateAppSettingGroup(id: "more", title: "All tweaks", settings: [
                .button("Dock, Finder, screenshots and more", detail: "Every change can be undone", symbol: "slider.horizontal.3", "Open") {
                    ToolActionRouter.shared.open(toolID: "mac-tweaks", page: SeparateAppPage.windowPage)
                },
            ]),
        ]
    }

    private var fans: [SeparateAppSettingGroup] {
        let alert = FanAlert.saved(), on = defaults.object(forKey: FanAlert.enabledKey) as? Bool ?? true
        let hold = FanHold.savedTarget(), fixed = FanFixed.saved() != nil
        var modes = FanCurvePreset.allCases.filter { $0 != .custom }.map { ($0.rawValue, $0.name) }
        modes += [("hold", "Hold \(Int(hold ?? FanHold.defaultTarget)) °C"), (FanCurvePreset.custom.rawValue, FanCurvePreset.custom.name)]
        if fixed { modes.append(("fixed", "Fixed speed")) }
        return [
            SeparateAppSettingGroup(id: "speed", title: "Fan speed", settings: [
                .choice("fan.mode", "Preset", symbol: "fan", fixed ? "fixed" : hold != nil ? "hold" : FanCurvePreset.saved().rawValue, modes) { picked in
                    if picked == "hold" { FanHold.save(hold ?? FanHold.defaultTarget) }
                    else { FanCurvePreset(rawValue: picked)?.pick() }
                },
                .button("Curve, sensor and fixed speed", detail: "Drag the curve and see the fans live", symbol: "chart.xyaxis.line", "Open") {
                    ToolActionRouter.shared.open(toolID: FanPageView.pageID, page: SeparateAppPage.windowPage)
                },
            ]),
            SeparateAppSettingGroup(id: "alerts", title: "Alerts", settings: [
                .toggle("Alert when hot", detail: "One notification when the sensor gets there", symbol: "bell.badge", key: FanAlert.enabledKey, default: true),
                .number(FanAlert.celsiusKey, "Alert at", symbol: "bell", isEnabled: on, alert.celsius, in: FanAlert.range, unit: "°C") {
                    UserDefaults.standard.set($0, forKey: FanAlert.celsiusKey)
                },
                .toggle("Switch fans to Max", detail: "Until it is \(Int(FanAlert.cooler)) °C cooler", symbol: "wind", isEnabled: on,
                        key: FanAlert.boostKey, default: true),
            ]),
            SeparateAppSettingGroup(id: "menu-bar", title: "Menu bar", settings: [
                .toggle(FanMonitor.menuBarKey, "Show in the menu bar", detail: "CPU temperature beside the fan icon", symbol: "menubar.rectangle",
                        defaults.bool(forKey: FanMonitor.menuBarKey)) { FanMonitor.shared.setMenuBar($0) },
            ]),
        ]
    }
}
#endif
