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
    }

    struct Section: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let title: String
        let rows: [Row]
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

    /// The page that opens a tool's own working window, for the rows that name one. Every other way in ends at the
    /// tool's page in MacPowerToys.
    static let windowPage = "window"
    /// The query on a link that a separate app passes on from the background: MacPowerToys opens it behind the front app.
    static let quiet = "quiet"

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
