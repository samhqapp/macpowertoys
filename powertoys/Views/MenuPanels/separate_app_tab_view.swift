import AppKit
import SamUI
import SwiftUI

/// The newest tab of one separate app. It starts with the copy the app saved, so the first open shows it at once, and
/// takes live updates only while the tab is on screen.
@MainActor @Observable
final class SeparateAppTabModel {
    private static var models: [String: SeparateAppTabModel] = [:]
    static func of(_ bundleID: String) -> SeparateAppTabModel {
        if let model = models[bundleID] { return model }
        let model = SeparateAppTabModel(bundleID: bundleID, defaults: UserDefaults(suiteName: bundleID))
        models[bundleID] = model
        return model
    }

    private(set) var tab: SeparateAppTab?
    @ObservationIgnored private let bundleID: String
    @ObservationIgnored private var saved: DefaultsWatcher?
    @ObservationIgnored private var images: [String: NSImage] = [:]

    init(bundleID: String, defaults: UserDefaults?, tab: SeparateAppTab? = nil) {
        self.bundleID = bundleID
        self.tab = tab ?? defaults.flatMap(SeparateAppTab.read)
        saved = defaults.map { defaults in
            DefaultsWatcher(defaults, key: SeparateAppTab.key) { [weak self] in
                if let next = SeparateAppTab.read(defaults) { self?.take(next) }
            }
        }
    }

    /// Asks for `page` every few seconds until the task ends, and then tells the app that nobody looks any more.
    func watch(_ page: String) async {
        while !Task.isCancelled {
            ask(page)
            try? await Task.sleep(for: .seconds(SeparateAppPage.watchInterval))
        }
    }

    func ask(_ page: String) {
        DistributedNotificationCenter.default().postNotificationName(
            SeparateAppPage.watchNotification, object: bundleID, userInfo: [SeparateAppTab.pageKey: page], deliverImmediately: true)
    }

    func receive(_ note: Notification) {
        guard let text = note.userInfo?[SeparateAppTab.tabKey] as? String,
              let next = try? JSONDecoder().decode(SeparateAppTab.self, from: Data(text.utf8)) else { return }
        // A drawing that is still on its way comes with the saved copy a moment later.
        if let whole = next.filled(from: tab) ?? next.filled(from: saved.flatMap { SeparateAppTab.read($0.defaults) }) { take(whole) }
    }

    private func take(_ next: SeparateAppTab) { if next != tab { tab = next } }

    func image(_ key: String) -> NSImage? {
        if let image = images[key] { return image }
        guard let image = tab?.pictures[key].flatMap(NSImage.init(data:)) else { return nil }
        if images.count > 12 { images.removeAll() }
        images[key] = image
        return image
    }
}

/// What the person does in the tab before anything goes to the app: the open row, the field with its text, the light.
@MainActor @Observable
final class SeparateAppTabState {
    var open: String?
    /// The ID of the tool whose field or question is open.
    var asked: String?
    var draft = ""

    /// The row or spot under the pointer. The light starts the moment the pointer arrives.
    private(set) var hot: String?
    /// Grows each time the pointer comes back from a place without a light, so the ring glides only from spot to spot.
    private(set) var visit = 0
    @ObservationIgnored private var dark = ContinuousClock.now
    @ObservationIgnored private var row: String?
    @ObservationIgnored private var spot: (picture: String, mark: String)?

    func point(row mark: String, _ over: Bool) {
        // The next row can report first.
        if over { row = mark } else if row == mark { row = nil }
        move()
    }
    func point(spot mark: String?, in picture: String) {
        if let mark { spot = (picture, mark) } else if spot?.picture == picture { spot = nil }
        move()
    }
    /// Lets go of what is no longer there. SwiftUI may never report that the pointer left its view.
    func keep(_ marks: Set<String>) {
        if let row, !marks.contains(row) { self.row = nil }
        if let spot, !marks.contains(spot.mark) { self.spot = nil }
        move()
    }
    func clear() { (row, spot, asked) = (nil, nil, nil); move() }

    private func move() {
        let next = row ?? spot?.mark
        guard next != hot else { return }
        // One row can report the end before the next one reports the start, in the same frame.
        if next == nil { dark = .now } else if hot == nil, dark.duration(to: .now) > .milliseconds(40) { visit += 1 }
        hot = next
    }

    func toggle(_ id: String) {
        open = open == id ? nil : id
        asked = nil
    }
    func ask(_ tool: SeparateAppTab.Tool) {
        asked = asked == tool.id ? nil : tool.id
        draft = tool.edit?.text ?? ""
    }
}

extension SeparateAppTab.Ink {
    var color: Color {
        Color(nsColor: NSColor(name: nil) { look in
            let value = look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            let part = { (shift: UInt32) in CGFloat(value >> shift & 255) / 255 }
            return NSColor(srgbRed: part(24), green: part(16), blue: part(8), alpha: part(0))
        })
    }
}

/// The tab of a separate app in the MacPowerToys menu, see `SeparateAppTab`.
struct SeparateAppTabView: View {
    let tool: SeparateAppTool
    let model: SeparateAppTabModel
    /// A test sets the page it draws.
    @State private var page: String?
    @State private var state = SeparateAppTabState()
    @State private var apps = SeparateApps.shared
    @Environment(\.samIsVisible) private var isVisible
    private let isOn: Bool?
    private static let settings = "settings"

    init(tool: SeparateAppTool, model: SeparateAppTabModel, page: String? = nil, state: SeparateAppTabState? = nil, isOn: Bool? = nil) {
        self.tool = tool; self.model = model; self.isOn = isOn
        _page = State(initialValue: page)
        if let state { _state = State(initialValue: state) }
    }

    private var isRunning: Bool { isOn ?? apps.isRunning(tool) }
    private var shown: SeparateAppTab.Page? {
        guard let tab = model.tab else { return nil }
        return page == Self.settings ? tab.settings : tab.pages.first { $0.id == page } ?? tab.pages.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: TrayPopoverLayout.style.blockGap) {
            if !isRunning {
                SamLinearList(style: .panel) {
                    SamLinearControlRow(tool.name, systemImage: "power", status: "Off", titleWidth: nil) {
                        // Also puts the app back in Login Items when turning it off took it out.
                        Button("Turn On") { Task { try? await apps.setRunning(true, tool) } }.buttonStyle(SamLinearKeyButtonStyle.compact)
                            .disabled(apps.switching.contains(tool.id))
                    }
                }
            } else if let tab = model.tab, let shown {
                bar(tab)
                if let strip = tab.strip, state.open != strip.row || !marks.contains(strip.row) { SeparateAppStrip(strip: strip, act: act) }
                ForEach(Array(shown.parts.enumerated()), id: \.offset) { _, part in
                    SeparateAppPartView(part: part, spots: spots, model: model, state: state, act: act, press: press, saved: saved)
                }
                .id(shown.id)
            } else {
                SeparateAppQuietLine(text: "Reading")
            }
        }
        .environment(\.samLinearPanelStyle, .fillSteps)
        .focusEffectDisabled()
        .accessibilityIdentifier("tray.separate.\(tool.id)")
        .onChange(of: marks) { _, marks in state.keep(marks) }
        .onChange(of: page) { state.clear() }
        .onChange(of: isVisible) { _, visible in
            guard !visible else { return }
            state.clear()
            if page == Self.settings { page = nil }
        }
        .task(id: isVisible && isRunning ? page ?? model.tab?.pages.first?.id ?? "-" : nil) {
            if isVisible, isRunning { await model.watch(page ?? model.tab?.pages.first?.id ?? "-") }
        }
        .onChange(of: isVisible) { _, visible in if !visible { model.ask("") } }
        .onDisappear { model.ask("") }
        .onReceive(DistributedNotificationCenter.default().publisher(for: SeparateAppPage.readingNotification, object: tool.bundleID as NSString)) {
            if isVisible { model.receive($0) }
        }
    }

    /// Every spot on the page: the light on one dims the others, also on another picture.
    private var spots: Set<String> {
        Set((shown?.parts ?? []).flatMap { part -> [String] in if case .picture(let picture) = part { picture.spots.map(\.mark) } else { [] } })
    }

    private var marks: Set<String> {
        Set((shown?.parts ?? []).flatMap { part -> [String] in
            switch part {
            case .picture(let picture): picture.spots.map(\.mark)
            case .card(_, let rows): rows.filter { $0.state == .ready }.map(\.place)
            default: []
            }
        })
    }

    @ViewBuilder private func bar(_ tab: SeparateAppTab) -> some View {
        if page == Self.settings {
            HStack(spacing: 4) {
                SamLinearIconButton(systemImage: "chevron.left", help: "Back", size: SamLinearMetrics.iconTab) { page = nil }
                Text(tab.settings.title).linearText(weight: .medium)
            }
        } else {
            HStack(spacing: 6) {
                SamLinearSegmented(choices: tab.pages.map { ($0.id, $0.title) },
                                   selection: Binding(get: { shown?.id ?? "" }, set: { page = $0 }), accessibilityLabel: "\(tool.name) pages",
                                   width: TrayPopoverLayout.bodyWidth - SamLinearMetrics.iconTab - 6)
                SamLinearIconButton(systemImage: "gearshape", help: tab.settings.title, size: SamLinearMetrics.iconTab) { page = Self.settings }
            }
        }
    }

    private func act(_ value: String, _ id: String) { apps.send(value, row: id, tool: tool.id) }
    /// The button may open a window of the app. The menu closes first, like a native one, so it never covers that window.
    private func press(_ id: String) {
        DiagnosticsMenuPanels.shared.closeMenuPanels()
        apps.press(id, tool: tool)
    }
    /// What the person picked last, until the app has saved it.
    private func saved(_ id: String, _ value: String) -> String { apps.changes[tool.id]?[id]?.value ?? value }
}

/// What runs now, while its own row is closed.
private struct SeparateAppStrip: View {
    let strip: SeparateAppTab.Strip
    let act: (String, String) -> Void

    var body: some View {
        SamLinearList(style: .panel) {
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(strip.title).linearText(weight: .medium)
                        Text(strip.detail).linearText(SamLinearMetrics.caption, color: SamLinearColor.panelMuted)
                    }
                    Spacer(minLength: 0)
                    SeparateAppAmount(amount: strip.amount)
                    Button(strip.button.title) { act("", strip.button.id) }.buttonStyle(SamLinearKeyButtonStyle.compact)
                        .disabled(!strip.button.isEnabled)
                }
                SeparateAppBar(fraction: strip.fraction, ink: strip.ink)
            }
            .padding(.horizontal, 12).padding(.top, 5).padding(.bottom, 7)
        }
    }
}
