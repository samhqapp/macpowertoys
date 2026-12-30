import Foundation

/// The settings of a separate app (`Companion`) as data, so MacPowerToys can show them on that app's page without holding
/// any of its code. The app saves its page in its own defaults. MacPowerToys draws it and saves each change beside it;
/// the app applies the change and saves its page again.
nonisolated struct SeparateAppPage: Codable, Equatable, Sendable {
    struct Choice: Codable, Equatable, Sendable {
        let id: String
        let title: String
    }

    /// A change travels as text: "true" or "false", a choice ID, a number, or the typed text. A button sends "", and a
    /// shortcut sends `GlobalShortcut.text`.
    enum Control: Codable, Equatable, Sendable {
        case shortcut(String)
        case toggle(Bool)
        case choice(String, [Choice])
        case number(Int, minimum: Int, maximum: Int, unit: String)
        case text(String, prompt: String)
        case value(String)
        case button(String)
    }

    /// The question before MacPowerToys sends `value`.
    struct Confirmation: Codable, Equatable, Sendable {
        let value: String
        let title: String
        let message: String
        let button: String
    }

    struct Row: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let title: String
        var detail = ""
        var symbol = ""
        var isEnabled = true
        let control: Control
        var confirmation: Confirmation?
        /// A `number` that is dragged on a slider in steps of this size.
        var step: Int?
    }

    /// A line the user shapes by dragging its points, with the app's live reading on it. New points arrive at the app under
    /// `id` as `RisingLine.text`, a dragged target under `targetID`, and the reset button under `resetID`.
    struct Chart: Codable, Equatable, Sendable {
        /// One value the whole line moves with. `shape` is the line around it, with x as the distance from `value`.
        struct Target: Codable, Equatable, Sendable {
            var value: Double
            let minimum, maximum, band: Double
            let title: String
            let shape: [RisingLine.Point]
        }

        let id: String
        let title: String
        /// What the user types for one point.
        let valueName, levelName: String
        var points: [RisingLine.Point]
        /// The fixed end of the line, with what it says above it and in its help.
        let end: RisingLine.Point
        let endCaption, endHelp: String
        let minimum, maximum, ceiling: Double
        let maxPoints: Int
        let ticks: [Double]
        let unit: String
        /// The four x values where the color steps up from cool.
        let heat: [Double]
        /// The real values at level 0 and 1, such as 1,350 and 5,777 RPM.
        var levels: [Double]?
        let levelUnit: String
        var target: Target?
        /// The line shows what runs now and cannot be dragged.
        var isFixed = false
        let caption: String
        var reset: String?
        var canReset = false

        /// The change that repairs what `Reading.problem` names.
        var fixID: String?

        var targetID: String { Self.targetID(id) }
        var resetID: String { Self.resetID(id) }
        static func targetID(_ id: String) -> String { id + ".target" }
        static func resetID(_ id: String) -> String { id + ".reset" }
        var line: RisingLine { RisingLine(points: points, end: end, minimum: minimum, ceiling: ceiling) }
        func line(target: Double) -> RisingLine {
            RisingLine(points: (self.target?.shape ?? []).map { .init(x: target + $0.x, level: $0.level) }, end: end,
                       minimum: minimum, ceiling: ceiling)
        }
    }

    /// What the app measures now, sent only while MacPowerToys shows its chart.
    struct Reading: Codable, Equatable, Sendable {
        /// The dot on the line.
        var x: Double?
        let title: String
        let detail: String
        /// The history under the chart, one value per reading.
        var amount: Double?
        let amountText: String
        /// Why the app cannot follow the line now, or "".
        var problem = ""
    }

    struct Section: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let title: String
        let rows: [Row]
        /// Drawn over the rows. A MacPowerToys from before charts leaves it out.
        var chart: Chart?
    }

    struct Change: Codable, Equatable, Sendable {
        let value: String
        let stamp: Double
    }

    var name: String
    var summary: String
    /// A `ToolCategory` raw value.
    var category: String
    var sections: [Section]
    /// The stamp of the newest change the app has applied.
    var applied: Double = 0
    /// The one-color glyph for the sidebar: an SF Symbol, and the tool's own drawing when it has one.
    var symbol: String?
    var glyph: Data?
    /// The help text of a button that opens the app's own window, in the MacPowerToys menu while that menu holds the app.
    var menuButton: String?
    /// Such as "$9.99/yr", for Marketplace.
    var price: String?
    /// The app has a tab of its own in the MacPowerToys menu, see `SeparateAppTab`.
    var hasTab: Bool?

    /// A button or symbol name with nothing to see in it counts as none.
    static func named(_ text: String?) -> String? {
        text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    /// The page that opens a tool's own working window, for the rows that name one. Every other way in ends at the
    /// tool's page in MacPowerToys.
    static let windowPage = "window"
    /// The query on a link that a separate app passes on from the background: MacPowerToys opens it behind the front app.
    static let quiet = "quiet"

    /// The row where the user picks a `MenuBarDisplayMode` for the app's menu bar icon, and the row for its login item.
    static let menuBarID = "app.menu-bar", loginID = "app.login"
    /// The saved value of the menu bar row and the values the app knows. Nil when the app cannot move its icon.
    var menuBar: (value: String, choices: [String])? {
        for case .choice(let value, let choices) in sections.flatMap(\.rows).filter({ $0.id == Self.menuBarID }).map(\.control) {
            return (value, choices.map(\.id))
        }
        return nil
    }
    /// The row of an app that can show its live reading beside its icon.
    static let menuBarReadingID = "fan.menuBarTemperature"
    var showsReading: Bool { sections.contains { $0.rows.contains { $0.id == Self.menuBarReadingID && $0.control == .toggle(true) } } }
    /// The MacPowerToys menu holds the app: a tab when it has one, and a row on Home otherwise.
    var isInCombinedMenu: Bool { menuBar.flatMap { MenuBarDisplayMode(rawValue: $0.value) }?.includes(.combined) == true }
    var opensAtLogin: Bool { sections.contains { $0.rows.contains { $0.id == Self.loginID && $0.control == .toggle(true) } } }
    /// The first thing the page can open, such as a list of all processes.
    var firstButton: Row? {
        sections.lazy.flatMap(\.rows).first { if case .button = $0.control { $0.isEnabled } else { false } }
    }

    /// Live readings travel as distributed notifications, never through a file: MacPowerToys asks every few seconds while the
    /// chart is on screen, and the app answers until the asking stops. Both carry the app's bundle ID as their object.
    static let watchNotification = Notification.Name("com.surajmandal.macpowertoys.separate.watch")
    static let readingNotification = Notification.Name("com.surajmandal.macpowertoys.separate.reading")
    static let readingKey = "reading"
    static let watchInterval = 5.0

    // No dots: macOS sends another program's change only for a key without one.
    static let key = "settingsPage", changesKey = "settingsChanges"
    /// In the Info.plist of a MacPowerToys that can show these pages.
    static let hostKey = "MPTShowsSeparateApps"

    static func read(_ defaults: UserDefaults) -> Self? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }

    static func changes(_ defaults: UserDefaults) -> [String: Change] {
        defaults.data(forKey: changesKey).flatMap { try? JSONDecoder().decode([String: Change].self, from: $0) } ?? [:]
    }

    /// The changes the app has not applied yet, oldest first.
    static func pending(_ changes: [String: Change], after applied: Double) -> [(id: String, change: Change)] {
        changes.filter { $0.value.stamp > applied }.map { (id: $0.key, change: $0.value) }.sorted { $0.change.stamp < $1.change.stamp }
    }
}

/// Calls back on the main actor when a key without a dot changes in any program's defaults.
nonisolated final class DefaultsWatcher: NSObject, @unchecked Sendable {
    let defaults: UserDefaults
    private let key: String
    private let onChange: @MainActor @Sendable () -> Void

    init(_ defaults: UserDefaults, key: String, onChange: @escaping @MainActor @Sendable () -> Void) {
        self.defaults = defaults
        self.key = key
        self.onChange = onChange
        super.init()
        defaults.addObserver(self, forKeyPath: key, options: [], context: nil)
    }

    deinit { defaults.removeObserver(self, forKeyPath: key) }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        let onChange = onChange
        Task { @MainActor in onChange() }
    }
}
