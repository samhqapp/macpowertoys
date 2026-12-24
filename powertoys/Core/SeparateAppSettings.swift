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
                       unit: String = "", step: Int? = nil, set: @escaping (Int) -> Void) -> Self {
        Self(row: .init(id: id, title: title, symbol: symbol, isEnabled: isEnabled,
                        control: .number(value, minimum: range.lowerBound, maximum: range.upperBound, unit: unit), step: step)) { text in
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
    var chart: SeparateAppPage.Chart?
    /// What the chart changes, by the ID the change arrives under.
    var chartChanges: [String: (String) -> Void] = [:]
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
    private var sending: Task<Void, Never>?
    private var lastWatch = ContinuousClock.now

    func start() {
        guard Companion.isActive, !AppRuntime.isRunningTests, watchers.isEmpty else { return }
        let again: @Sendable (Notification) -> Void = { _ in Task { @MainActor in Self.shared.publishSoon() } }
        watchers = [
            DefaultsWatcher(defaults, key: SeparateAppPage.changesKey) { Self.shared.applyChanges() },
            NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main, using: again),
            NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main, using: again),
        ]
        if Companion.toolID == FanPageView.pageID {
            watchers.append(DistributedNotificationCenter.default().addObserver(
                forName: SeparateAppPage.watchNotification, object: Bundle.main.bundleIdentifier, queue: .main) { _ in
                MainActor.assumeIsolated { Self.shared.sendReadings() }
            })
        }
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

    // MARK: Live readings

    /// Answers MacPowerToys while it shows this app's chart, and stops the sensors soon after it stops asking.
    private func sendReadings() {
        lastWatch = .now
        guard sending == nil else { return }
        let service = FanControlService.shared, owner = "separate-page"
        service.start(owner: owner)
        sending = Task {
            var count = 0
            while !Task.isCancelled, lastWatch.duration(to: .now) < .seconds(SeparateAppPage.watchInterval * 3) {
                var reading = FanChart.reading(service.display)
                if let item = Self.fanProblem { reading.problem = "\(item.title). \(item.line)" }
                if let data = try? JSONEncoder().encode(reading) {
                    DistributedNotificationCenter.default().postNotificationName(
                        SeparateAppPage.readingNotification, object: Bundle.main.bundleIdentifier,
                        userInfo: [SeparateAppPage.readingKey: String(decoding: data, as: UTF8.self)], deliverImmediately: true)
                }
                // The sensors and the speed range on the page come from the first reads.
                if count < 3 { publish() }
                count += 1
                try? await Task.sleep(for: .seconds(count < 3 ? 1 : SeparateAppPage.watchInterval))
            }
            service.stop(owner: owner)
            sending = nil
        }
    }

    private static var fanProblem: AttentionItem? { AttentionItem.current.first { $0.id.hasPrefix("fan-") } }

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
                               sections: groups.map { .init(id: $0.id, title: $0.title, rows: $0.settings.map(\.row), chart: $0.chart) },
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
        for (id, value) in pending.map({ ($0.id, $0.change.value) }) {
            let groups = groups()
            if let change = groups.lazy.compactMap({ $0.chartChanges[id] }).first { change(value) }
            else { groups.lazy.flatMap(\.settings).first { $0.row.id == id && $0.row.isEnabled }?.apply(value) }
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
        // Only a tool with one icon that is all its own can move it: Agent Control's belongs to Agents too.
        let applet = Companion.toolID.flatMap { AppletHooks.find($0) }
        let movesIcon = applet?.panel != nil && applet?.hidesIcon == nil && Self.hasMacPowerToys
        let menuBar = SeparateAppSetting.choice(
            SeparateAppPage.menuBarID, "Menu bar icon", detail: "Combined puts it in the MacPowerToys menu", symbol: "menubar.rectangle",
            defaults.string(forKey: SeparateAppPage.menuBarID) ?? MenuBarDisplayMode.separate.rawValue, MenuBarDisplayMode.allCases.map { ($0.rawValue, $0.title) }) {
            UserDefaults.standard.set($0, forKey: SeparateAppPage.menuBarID)
            IndividualMenuBarController.shared.refresh()
        }
        return SeparateAppSettingGroup(id: "app", title: "App", settings: (movesIcon ? [menuBar] : []) + [
            .choice("app.appearance", "Appearance", symbol: "circle.lefthalf.filled", look.rawValue, AppAppearance.allCases.map { ($0.rawValue, $0.title) }) {
                UserDefaults.standard.set($0, forKey: AppAppearance.storageKey)
                AppAppearance(rawValue: $0)?.apply()
            },
            .toggle(SeparateAppPage.loginID, "Open at login", detail: login == .requiresApproval ? "Allow it in System Settings, Login Items" : "", symbol: "power",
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
        let service = FanControlService.shared, display = service.display, defaults = defaults
        let alert = FanAlert.saved(), on = defaults.object(forKey: FanAlert.enabledKey) as? Bool ?? true
        let hold = FanHold.savedTarget(), fixed = FanFixed.saved(), ranges = service.fanRanges, preset = FanCurvePreset.saved()
        var modes = FanCurvePreset.allCases.filter { $0 != .custom }.map { ($0.rawValue, $0.name) }
        modes += [("hold", "Hold \(Int(hold ?? FanHold.defaultTarget)) °C"), (FanCurvePreset.custom.rawValue, FanCurvePreset.custom.name)]
        if fixed != nil { modes.append(("fixed", "Fixed speed")) }
        let holdRange = Int(FanHold.range.lowerBound)...Int(FanHold.range.upperBound)
        let curve = fixed.map { FanChart.fixedCurve($0, ranges: ranges) } ?? hold.map(FanHold.displayCurve) ?? FanCurve.load()
        let chart = service.hasNoFans ? nil : FanChart.chart(
            curve, rpmRange: display.rpmRange ?? ranges.first, hold: fixed == nil ? hold : nil, isFixed: fixed != nil,
            noun: FanSensor.saved().noun, canReset: preset == .custom && defaults.data(forKey: FanCurve.storageKey) != nil)
        var speed: [SeparateAppSetting] = [
            .choice("fan.run", "Fans run on", detail: "Auto leaves them to macOS", symbol: "fanblades", FanControlService.savedPreset.rawValue,
                    FanPreset.allCases.map { ($0.rawValue, $0.rawValue) }) { picked in FanPreset(rawValue: picked).map(service.select) },
            .choice("fan.mode", "Curve", symbol: "chart.xyaxis.line", fixed != nil ? "fixed" : hold != nil ? "hold" : preset.rawValue, modes) { picked in
                if picked == "hold" { FanHold.save(hold ?? FanHold.defaultTarget) }
                else { FanCurvePreset(rawValue: picked)?.pick() }
            },
        ]
        if fixed == nil, let hold {
            speed.append(.number("fan.hold", "Hold at", symbol: "scope", Int(hold), in: holdRange, unit: "°C") { FanHold.save(Double($0)) })
        }
        speed.append(sensorChoice("fan.sensor", "Fans react to", FanSensor.saved()) { service.select(sensor: $0) })
        for index in ranges.indices {
            let low = Int(ranges[index].lowerBound.rounded(.up)), high = Int(ranges[index].upperBound)
            guard low < high else { continue }
            speed.append(.number("fan.fixed.\(index)", FanPageView.fanName(index, count: ranges.count), symbol: "fan",
                                 Int(FanFixed.shown(index, ranges: ranges, now: service.actualRPM(index))), in: low...high, unit: "RPM", step: 10) {
                FanFixed.set(index, rpm: Double($0), ranges: ranges, now: service.actualRPM)
            })
        }
        if ranges.count > 1 {
            speed.append(.toggle(FanFixed.sameKey, ranges.count == 2 ? "Same speed for both" : "Same speed for all", symbol: "link", FanFixed.same()) { same in
                defaults.set(same, forKey: FanFixed.sameKey)
                if same, FanFixed.saved() != nil {
                    FanFixed.set(0, rpm: FanFixed.shown(0, ranges: ranges, now: nil), ranges: ranges, now: service.actualRPM)
                }
            })
        }
        // A MacPowerToys from before charts still needs a way to the curve.
        speed.append(.button("Fans window", detail: "The same page in its own window", symbol: "macwindow", "Open") {
            ToolActionRouter.shared.open(toolID: FanPageView.pageID, page: SeparateAppPage.windowPage)
        })
        return [
            SeparateAppSettingGroup(id: "speed", title: "Fan speed", settings: service.hasNoFans ? [] : speed, chart: chart, chartChanges: [
                FanChart.id: { RisingLine.points($0).map { FanCurve(line: $0).save() } },
                FanChart.targetID: { Double($0).map { FanHold.save($0) } },
                FanChart.resetID: { _ in FanCurve.standard.save() },
                FanChart.fixID: { _ in Self.fanProblem?.fix() },
            ]),
            SeparateAppSettingGroup(id: "alerts", title: "Alerts", settings: [
                .toggle("Alert when hot", detail: "One notification when the sensor gets there", symbol: "bell.badge", key: FanAlert.enabledKey, default: true),
                sensorChoice(FanAlert.sensorKey, "Sensor", isEnabled: on, alert.sensor) { UserDefaults.standard.set($0.rawValue, forKey: FanAlert.sensorKey) },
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

    /// The sensors this Mac reads now, main ones first. The current pick stays listed when it reads nothing.
    private func sensorChoice(_ id: String, _ title: String, isEnabled: Bool = true, _ current: FanSensor,
                              pick: @escaping (FanSensor) -> Void) -> SeparateAppSetting {
        let display = FanControlService.shared.display
        let sensors = display.sensors.filter(\.isMain) + display.sensors.filter { !$0.isMain }
        var shown = sensors.filter { $0 == .automatic || $0 == current || display.temperatures == nil || display.temperatures?.celsius($0) != nil }
        if !shown.contains(current) { shown.append(current) }
        return .choice(id, title, symbol: "thermometer.medium", isEnabled: isEnabled, current.rawValue, shown.map { ($0.rawValue, $0.name) }) {
            FanSensor(rawValue: $0).map(pick)
        }
    }
}
#endif
