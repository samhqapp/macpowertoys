import Foundation

/// The tab of a separate app in the MacPowerToys menu as data, for the same reason as `SeparateAppPage`: MacPowerToys
/// draws the tab without holding any of the app's code or texts. What a person does there goes back to the app as a
/// change under the ID of the button, field or switch.
nonisolated struct SeparateAppTab: Codable, Equatable, Sendable {
    /// One color for each look, as 0xRRGGBBAA.
    struct Ink: Codable, Equatable, Sendable { let light, dark: UInt32 }

    struct Amount: Codable, Equatable, Sendable {
        var value: String
        var unit = ""
    }

    /// A place on a picture. It lights together with the row that has the same mark.
    struct Spot: Codable, Equatable, Sendable {
        let mark: String
        /// The ring around it, in the picture's points.
        let x, y, width, height, radius: Double
        let ink: Ink
        let amount: Amount
        let name: String
    }

    struct Picture: Codable, Equatable, Sendable {
        /// The key of the drawing in `pictures`.
        let image: String
        let width, height: Double
        /// Where the names under the spots stand, in points from the top.
        let namesAt: Double
        let spots: [Spot]
        /// What VoiceOver says.
        let label: String
    }

    struct Button: Codable, Equatable, Sendable {
        let id, title: String
        var symbol = ""
        var isEnabled = true
        /// Shown for a moment after a click, such as "Copied".
        var done: String?
    }

    /// Three short readings beside each other.
    struct Stop: Codable, Equatable, Sendable {
        let title: String
        let amount: Amount
        var detail = ""
    }

    struct Fact: Codable, Equatable, Sendable {
        let title, value: String
        var isWarning = false
    }

    struct Meter: Codable, Equatable, Sendable {
        let title: String
        let amount: Amount
        let fraction: Double
        let ink: Ink
        var caption = ""
    }

    /// Something that runs inside a row, with its bars.
    struct Trial: Codable, Equatable, Sendable {
        let title, detail: String
        let button: Button
        let meters: [Meter]
        let facts: [Fact]
        let note: String
    }

    struct Log: Codable, Equatable, Sendable {
        let title, empty: String
        /// When, what, how much.
        let lines: [[String]]
    }

    /// What an open row shows.
    enum Detail: Codable, Equatable, Sendable {
        case text(String, String)
        case stops([Stop])
        case facts([Fact])
        case trial(Trial)
        case log(Log)
    }

    /// A text field that opens under the row, with a menu of ready answers. A typed text goes back under the tool's ID,
    /// a picked answer under `choiceID`.
    struct Edit: Codable, Equatable, Sendable {
        let prompt, text: String
        var choiceID = ""
        var choicePrompt = ""
        var picked = ""
        var choices: [SeparateAppPage.Choice] = []
    }

    /// A small button at the end of a row: a glyph, or its title when it has none.
    struct Tool: Codable, Equatable, Sendable {
        let id, title: String
        var symbol = ""
        /// Looks like the row's own text and not like a button.
        var isQuiet = false
        var isEnabled = true
        var edit: Edit?
        var confirmation: SeparateAppPage.Confirmation?
    }

    struct Row: Codable, Equatable, Identifiable, Sendable {
        enum State: String, Codable, Sendable { case ready, busy, gone }

        let id: String
        var mark: String?
        var symbol = ""
        let title: String
        var detail = ""
        var detailIsWarning = false
        var amount: Amount?
        var state = State.ready
        /// The row hangs from the last row without a branch, on a line of this color.
        var branch: Ink?
        var opens: [Detail] = []
        var tools: [Tool] = []
        var control: SeparateAppPage.Control?
        var isEnabled = true

        /// What lights and opens the row: a click on its spot does it too.
        var place: String { mark ?? id }
    }

    struct Chart: Codable, Equatable, Sendable {
        let title: String
        /// The newest reading, or why there is none.
        var amount: Amount?
        var waiting = ""
        /// One value for each reading, oldest first. A gap is a reading that failed.
        let values: [Double?]
        /// How many readings the whole width holds.
        let room: Int
        let low, high: Double
        let unit: String
        /// A dashed line, with its text under the chart.
        var limit: Double?
        let limitText: String
        let from, to, empty: String
        let ink: Ink
    }

    enum Part: Codable, Equatable, Sendable {
        case picture(Picture)
        case card(String, [Row])
        /// Readings that lead to each other from left to right.
        case path([Stop])
        case chart(Chart)
        case note(String, isWarning: Bool)
        /// One quiet line where a card could be.
        case quiet(String)
        case button(Button)
    }

    struct Page: Codable, Equatable, Identifiable, Sendable {
        let id, title: String
        let parts: [Part]
    }

    /// What runs now, on top of every page but the one with its row open.
    struct Strip: Codable, Equatable, Sendable {
        /// The `place` of the row that shows the same thing in full.
        let row: String
        let title, detail: String
        let amount: Amount
        let fraction: Double
        let ink: Ink
        let button: Button
    }

    var pages: [Page]
    /// Behind the gear.
    var settings: Page
    var strip: Strip?
    /// PNG drawings by key, at twice their size. Only the saved copy has them; a live update names them.
    var pictures: [String: Data] = [:]

    // MARK: On the way

    /// The app's newest tab, saved so the menu opens with it at once. No dot, see `SeparateAppPage.key`.
    static let key = "menuTab"
    /// In `SeparateAppPage.watchNotification`: the page on screen, or "" when the tab goes away.
    static let pageKey = "page"
    /// In `SeparateAppPage.readingNotification`: the tab without its pictures.
    static let tabKey = "tab"

    static func read(_ defaults: UserDefaults) -> Self? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }

    /// The drawings that this tab shows and `pictures` does not hold.
    var missingPictures: Set<String> {
        Set(pages.flatMap(\.parts).compactMap { part -> String? in if case .picture(let picture) = part { picture.image } else { nil } }).subtracting(pictures.keys)
    }

    /// This tab with the drawings of the one before it. Nil when it needs a drawing that neither has.
    func filled(from old: Self?) -> Self? {
        var next = self
        next.pictures.merge(old?.pictures ?? [:]) { new, _ in new }
        let used = Set(missingPictures).union(pictures.keys)
        next.pictures = next.pictures.filter { used.contains($0.key) }
        return next.missingPictures.isEmpty ? next : nil
    }

    var rows: [Row] {
        (pages + [settings]).flatMap(\.parts).flatMap { part -> [Row] in if case .card(_, let rows) = part { rows } else { [] } }
    }
}
