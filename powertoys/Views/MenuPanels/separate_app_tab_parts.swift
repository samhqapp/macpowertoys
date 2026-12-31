import AppKit
import SamUI
import SwiftUI

private enum TabMotion {
    /// The spring starts softly and keeps its speed when the pointer goes on, so a fast pass is one faint wave.
    static let light = Animation.smooth(duration: 0.24)
}

struct SeparateAppPartView: View {
    let part: SeparateAppTab.Part
    let spots: Set<String>
    let model: SeparateAppTabModel
    let state: SeparateAppTabState
    let act: (_ value: String, _ id: String) -> Void
    let press: (_ id: String) -> Void
    let saved: (_ id: String, _ value: String) -> String

    var body: some View {
        switch part {
        case .picture(let picture): SeparateAppPictureView(picture: picture, pageSpots: spots, image: model.image(picture.image), state: state)
        case .card(let title, let rows): SeparateAppCard(title: title, rows: rows, state: state, act: act, press: press, saved: saved)
        case .path(let stops): SeparateAppPath(stops: stops)
        case .chart(let chart): SeparateAppTrace(chart: chart)
        case .note(let text, let isWarning): SeparateAppNote(text: text, isWarning: isWarning).padding(.horizontal, 4)
        case .quiet(let text): SeparateAppQuietLine(text: text)
        case .button(let button): SeparateAppWideButton(button: button) { act("", button.id) }
        }
    }
}

// MARK: Small parts

struct SeparateAppQuietLine: View {
    let text: String
    var body: some View {
        Text(text).linearText(SamLinearMetrics.control, color: SamLinearColor.panelMuted).frame(maxWidth: .infinity).padding(.vertical, 8)
    }
}

struct SeparateAppAmount: View {
    let amount: SeparateAppTab.Amount
    var size: CGFloat = 15
    var gap: CGFloat = 3

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: gap) {
            Text(amount.value).linearText(size, weight: .semibold)
            if !amount.unit.isEmpty { Text(amount.unit).linearText(SamLinearMetrics.caption, color: SamLinearColor.secondary) }
        }
        .lineLimit(1).fixedSize()
        .accessibilityElement(children: .combine)
    }
}

struct SeparateAppBar: View {
    let fraction: Double
    let ink: SeparateAppTab.Ink

    var body: some View {
        GeometryReader { room in
            Capsule().fill(ink.color).frame(width: room.size.width * min(max(fraction, 0), 1))
        }
        .frame(height: 5).background(SamLinearColor.barTrack, in: Capsule()).clipShape(Capsule())
        .animation(.linear(duration: 0.12), value: fraction)
        .accessibilityHidden(true)
    }
}

private struct SeparateAppNote: View {
    let text: String
    var isWarning = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if isWarning { Image(systemName: "exclamationmark.triangle").font(.system(size: SamLinearMetrics.caption)).accessibilityHidden(true) }
            Text(text).font(.system(size: SamLinearMetrics.caption)).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(isWarning ? SamLinearColor.warning : SamLinearColor.panelMuted)
    }
}

private struct SeparateAppWideButton: View {
    let button: SeparateAppTab.Button
    let press: () -> Void
    @State private var isDone = false

    var body: some View {
        SamLinearActionBar([SamLinearAction(isDone ? button.done ?? button.title : button.title,
                                            systemImage: isDone ? "checkmark" : button.symbol, id: "tray.separate.\(button.id)") {
            press()
            isDone = button.done != nil
        }])
        .disabled(!button.isEnabled)
        .task(id: isDone) {
            guard isDone else { return }
            try? await Task.sleep(for: .seconds(1.5))
            isDone = false
        }
    }
}

// MARK: The picture

/// The app's own drawing with its names, and one ring that glides to the spot under the pointer.
struct SeparateAppPictureView: View {
    let picture: SeparateAppTab.Picture
    let pageSpots: Set<String>
    let image: NSImage?
    let state: SeparateAppTabState

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let image { Image(nsImage: image).resizable().frame(width: picture.width, height: picture.height) }
            let spots = Self.unique(picture.spots), shifts = Self.shifts(spots, width: picture.width)
            ForEach(spots, id: \.mark) {
                SpotLabel(spot: $0, top: picture.namesAt, shift: shifts[$0.mark] ?? 0, pageSpots: pageSpots, state: state)
            }
            SpotRing(spots: spots, state: state)
        }
        .frame(width: picture.width, height: picture.height, alignment: .topLeading)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            guard case .active(let point) = phase else { return state.point(spot: nil, in: picture.image) }
            state.point(spot: near(point), in: picture.image)
        }
        .onTapGesture { if let mark = near($0) { state.toggle(mark) } }
        .accessibilityElement().accessibilityLabel(picture.label)
        // The drawing reaches the edges of the menu.
        .padding(.horizontal, (TrayPopoverLayout.bodyWidth - picture.width) / 2)
        .padding(.bottom, -2)
    }

    /// How far each text moves to its side, so the texts of two spots close together never touch.
    static func shifts(_ spots: [SeparateAppTab.Spot], width: Double) -> [String: CGFloat] {
        let spots = spots.sorted { $0.x < $1.x }
        let middles = spots.map { $0.x + $0.width / 2 }, widths = spots.map(SpotLabel.width)
        var places = middles
        // Two that touch both give way, which can push the next one.
        for _ in 0..<12 {
            for index in places.indices.dropFirst() {
                let missing = (widths[index - 1] + widths[index]) / 2 + 5 - (places[index] - places[index - 1])
                if missing > 0 { places[index - 1] -= missing / 2; places[index] += missing / 2 }
            }
            for index in places.indices { places[index] = min(max(places[index], widths[index] / 2 + 4), width - widths[index] / 2 - 4) }
        }
        return Dictionary(spots.indices.map { (spots[$0].mark, places[$0] - middles[$0]) }, uniquingKeysWith: { first, _ in first })
    }

    /// The first spot of each mark. An app can send one twice for a moment, such as when a device comes out.
    static func unique(_ spots: [SeparateAppTab.Spot]) -> [SeparateAppTab.Spot] {
        var seen: Set<String> = []
        return spots.filter { seen.insert($0.mark).inserted }
    }

    /// The nearest spot within 14 pt to its side, so the light goes from one straight to the next.
    private func near(_ point: CGPoint) -> String? {
        let distance = { (spot: SeparateAppTab.Spot) in abs(point.x - spot.x - spot.width / 2) - spot.width / 2 }
        return picture.spots.min { distance($0) < distance($1) }.flatMap { distance($0) < 14 ? $0.mark : nil }
    }
}

private struct SpotLabel: View {
    let spot: SeparateAppTab.Spot
    let top: Double
    let shift: CGFloat
    let pageSpots: Set<String>
    let state: SeparateAppTabState

    /// Small enough that the texts of two neighbors both fit under their own spots.
    private static let size: CGFloat = 13, gap: CGFloat = 2

    /// The width of its two texts, as `body` draws them.
    static func width(_ spot: SeparateAppTab.Spot) -> CGFloat {
        func width(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).width
        }
        let unit = spot.amount.unit.isEmpty ? 0 : gap + width(spot.amount.unit, SamLinearMetrics.caption)
        return max(width(spot.amount.value, size, .semibold) + unit, width(spot.name, SamLinearMetrics.caption)).rounded(.up)
    }

    var body: some View {
        let hot = state.hot.flatMap { pageSpots.contains($0) ? $0 : nil }
        let isHot = hot == spot.mark, isDim = hot != nil && !isHot
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: spot.radius).stroke(spot.ink.color, lineWidth: 1.5)
                .frame(width: spot.width, height: spot.height)
                .opacity(isHot ? 0 : isDim ? 0.2 : 0.6)
                .offset(x: spot.x, y: spot.y)
            VStack(spacing: 0) {
                SamLinearColor.ink.opacity(0.34).frame(width: 1, height: 8)
                VStack(spacing: 0) {
                    SeparateAppAmount(amount: spot.amount, size: Self.size, gap: Self.gap).padding(.top, 2)
                    Text(spot.name).linearText(SamLinearMetrics.caption, color: SamLinearColor.secondary).fixedSize()
                }
                .offset(x: shift)
            }
            .opacity(isDim ? 0.4 : 1)
            .frame(width: 90)
            .offset(x: spot.x + spot.width / 2 - 45, y: top)
        }
        .animation(TabMotion.light, value: hot)
        .allowsHitTesting(false)
    }
}

private struct SpotRing: View {
    let spots: [SeparateAppTab.Spot]
    let state: SeparateAppTabState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let spot = spots.first { $0.mark == state.hot }
        ZStack(alignment: .topLeading) {
            Color.clear
            if let spot {
                RoundedRectangle(cornerRadius: spot.radius).stroke(spot.ink.color, lineWidth: 2)
                    .frame(width: spot.width, height: spot.height)
                    .offset(x: spot.x, y: spot.y)
                    // With Reduce Motion each spot has its own ring, and they fade over each other.
                    .id(reduceMotion ? spot.mark : "\(state.visit)")
                    .transition(.opacity)
            }
        }
        .animation(TabMotion.light, value: spot?.mark)
        .allowsHitTesting(false)
    }
}

// MARK: Cards and rows

private struct SeparateAppCard: View {
    let title: String
    let rows: [SeparateAppTab.Row]
    let state: SeparateAppTabState
    let act: (String, String) -> Void
    let press: (String) -> Void
    let saved: (String, String) -> String

    /// A row with the rows that branch off it.
    private struct Family: Identifiable {
        let main: SeparateAppTab.Row
        var branches: [SeparateAppTab.Row] = []
        var id: String { main.id }
    }
    private var families: [Family] {
        rows.reduce(into: []) { families, row in
            if row.branch != nil, !families.isEmpty { families[families.count - 1].branches.append(row) } else { families.append(Family(main: row)) }
        }
    }

    var body: some View {
        SamLinearList(style: .panel) {
            if !title.isEmpty {
                Text(title).linearText(SamLinearMetrics.caption, weight: .medium, color: SamLinearColor.panelMuted)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.top, 5).padding(.bottom, 3)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(families) { family in
                if family.branches.isEmpty { row(family.main) } else { tree(family) }
            }
        }
    }

    private func row(_ row: SeparateAppTab.Row, isBranch: Bool = false) -> some View {
        SeparateAppRow(row: row, isBranch: isBranch, state: state, act: act, open: press, saved: saved)
    }

    private func tree(_ family: Family) -> some View {
        let shape = RoundedRectangle(cornerRadius: SamLinearPanelStyle.rowRadius)
        return VStack(spacing: 0) {
            row(family.main).padding(.horizontal, -4)
            VStack(spacing: 0) { ForEach(family.branches) { row($0, isBranch: true) } }.padding(.leading, 29)
        }
        .backgroundPreferenceValue(BranchMiddles.self) { middles in
            GeometryReader { room in
                BranchLine(ends: family.branches.compactMap { row in
                    guard let ink = row.branch, let middle = middles[row.id] else { return nil }
                    // On half a point, so a line 1 pt wide fills whole pixels on every display.
                    return (room[middle].y.rounded(.down) + 0.5, ink)
                })
            }
        }
        .padding(.bottom, 4)
        .background(SamLinearColor.insetTile, in: shape)
        .overlay { shape.strokeBorder(SamLinearColor.panelLine, lineWidth: 1).allowsHitTesting(false) }
        .padding(.horizontal, 4).padding(.vertical, 2)
    }
}

private struct BranchMiddles: PreferenceKey {
    static let defaultValue: [String: Anchor<CGPoint>] = [:]
    static func reduce(value: inout [String: Anchor<CGPoint>], nextValue: () -> [String: Anchor<CGPoint>]) { value.merge(nextValue()) { $1 } }
}

/// The trunk and its branches as one path with one stroke, so the line is equally thick everywhere. Its color goes from
/// branch to branch.
private struct BranchLine: View {
    let ends: [(y: CGFloat, ink: SeparateAppTab.Ink)]
    private static let x: CGFloat = 17.5, top: CGFloat = 38, reach: CGFloat = 13, radius: CGFloat = 7

    var body: some View {
        if let last = ends.last {
            let height = last.y + 4
            LinearGradient(stops: ends.flatMap { end in
                [.init(color: end.ink.color, location: max(0, end.y - 12) / height), .init(color: end.ink.color, location: min(1, (end.y + 4) / height))]
            }, startPoint: .top, endPoint: .bottom)
            .frame(width: Self.x + Self.reach + 4, height: height)
            .mask {
                Path { path in
                    path.move(to: CGPoint(x: Self.x, y: Self.top))
                    path.addLine(to: CGPoint(x: Self.x, y: last.y - Self.radius))
                    for end in ends {
                        path.move(to: CGPoint(x: Self.x, y: end.y - Self.radius))
                        path.addArc(tangent1End: CGPoint(x: Self.x, y: end.y), tangent2End: CGPoint(x: Self.x + Self.reach, y: end.y), radius: Self.radius)
                        path.addLine(to: CGPoint(x: Self.x + Self.reach, y: end.y))
                    }
                }
                .stroke(style: StrokeStyle(lineWidth: 1, lineCap: .butt, lineJoin: .round))
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

private struct SeparateAppRow: View {
    let row: SeparateAppTab.Row
    let isBranch: Bool
    let state: SeparateAppTabState
    let act: (String, String) -> Void
    /// For a button that may open a window of the app.
    let open: (String) -> Void
    let saved: (String, String) -> String

    private var isReady: Bool { row.state == .ready }
    private var isOpen: Bool { isReady && !row.opens.isEmpty && state.open == row.place }
    /// A row that is one button. A row with its own buttons has a chevron instead.
    private var isButton: Bool { !row.opens.isEmpty && row.tools.isEmpty }
    /// Where the texts start.
    private var inset: CGFloat { row.symbol.isEmpty ? 12 : isBranch ? 30 : 41 }
    /// The box around a branch is 4 pt narrower than the card, so its amounts end below the one of the main row.
    private var end: CGFloat { isBranch ? 8 : 12 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if isButton {
                    Button { state.toggle(row.place) } label: { line }.buttonStyle(RowStyle(mark: isReady ? row.place : nil, state: state))
                        .disabled(!isReady)
                        .onHover { if isReady { state.point(row: row.place, $0) } }
                        .accessibilityHint(isOpen ? "Closes the details" : "Opens the details")
                } else { line }
            }
            .anchorPreference(key: BranchMiddles.self, value: .center) { isBranch ? [row.id: $0] : [:] }
            if let tool = row.tools.first(where: { $0.id == state.asked }) { ask(tool) }
            if isOpen { Details(details: row.opens, inset: inset, end: end, isBranch: isBranch, act: act) }
        }
        .opacity(row.state == .gone ? 0.6 : 1)
        .accessibilityIdentifier("tray.separate.row.\(row.id)")
    }

    private var line: some View {
        HStack(spacing: isBranch ? 9 : 11) {
            if !row.symbol.isEmpty {
                Image(systemName: row.symbol).font(.system(size: isBranch ? 11 : 14)).foregroundStyle(SamLinearColor.secondary)
                    .frame(width: isBranch ? 14 : 18, height: 18).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).linearText(isBranch ? SamLinearMetrics.control : SamLinearMetrics.body, weight: isButton && !isBranch ? .medium : .regular)
                if !row.detail.isEmpty {
                    Text(row.detail).linearText(SamLinearMetrics.caption, color: row.detailIsWarning ? SamLinearColor.warning : SamLinearColor.panelMuted)
                }
            }
            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            trailing
        }
        .padding(.leading, isBranch ? 7 : 12).padding(.trailing, end).padding(.vertical, isBranch ? 3 : 5)
        .frame(minHeight: isBranch ? 30 : isButton ? 42 : 32)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var trailing: some View {
        if row.state == .busy { ProgressView().controlSize(.small).accessibilityLabel("Reading") }
        if let amount = row.amount {
            if isButton { SeparateAppAmount(amount: amount, size: isBranch ? 13 : 15) }
            else {
                Text([amount.value, amount.unit].filter { !$0.isEmpty }.joined(separator: " "))
                    .linearText(SamLinearMetrics.control, color: SamLinearColor.secondary).multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if let control = row.control { self.control(control).disabled(!row.isEnabled) }
        if !row.tools.isEmpty {
            HStack(spacing: 0) {
                ForEach(row.tools, id: \.id) { tool($0) }
                if !row.opens.isEmpty {
                    SamLinearIconButton(systemImage: isOpen ? "chevron.down" : "chevron.right", help: isOpen ? "Close" : "Open", size: 26) { state.toggle(row.place) }
                        .disabled(!isReady)
                }
            }
            .padding(.trailing, row.tools.contains { !$0.symbol.isEmpty || $0.isQuiet } || !row.opens.isEmpty ? -6 : 0)
        }
    }

    // MARK: Buttons of the row

    @ViewBuilder private func tool(_ tool: SeparateAppTab.Tool) -> some View {
        Group {
            if !tool.symbol.isEmpty {
                SamLinearIconButton(systemImage: tool.symbol, help: tool.title, size: 26) { press(tool) }
            } else if tool.isQuiet {
                Button { press(tool) } label: { Text(tool.title).linearText().padding(.horizontal, 6).padding(.vertical, 3) }
                    .buttonStyle(SamLinearButtonStyle(radius: 6))
            } else {
                Button(tool.title) { press(tool) }.buttonStyle(SamLinearKeyButtonStyle.compact)
            }
        }
        .disabled(!tool.isEnabled)
        .accessibilityIdentifier("tray.separate.tool.\(tool.id)")
    }

    private func press(_ tool: SeparateAppTab.Tool) {
        if tool.edit == nil, tool.confirmation == nil { act("", tool.id) } else { state.ask(tool) }
    }

    @ViewBuilder private func ask(_ tool: SeparateAppTab.Tool) -> some View {
        let cancel = Button("Cancel") { state.asked = nil }.buttonStyle(SamLinearKeyButtonStyle.compact)
        VStack(alignment: .leading, spacing: 8) {
            if let edit = tool.edit {
                if !edit.choices.isEmpty {
                    SamLinearSelect(choices: edit.choices.map { ($0.id, $0.title) }, selection: Binding(get: { edit.picked }, set: {
                        act($0, edit.choiceID)
                        state.asked = nil
                    }), accessibilityLabel: edit.choicePrompt, placeholder: edit.choicePrompt)
                }
                SamLinearTextField(edit.prompt, text: Binding(get: { state.draft }, set: { state.draft = $0 }), autofocus: true) { save(tool) }
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    cancel
                    Button("Save") { save(tool) }.buttonStyle(SamLinearKeyButtonStyle.compact).disabled(draft.isEmpty)
                }
            } else if let question = tool.confirmation {
                VStack(alignment: .leading, spacing: 2) {
                    Text(question.title).linearText(weight: .semibold)
                    Text(question.message).linearText(SamLinearMetrics.control, color: SamLinearColor.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    cancel
                    Button { act(question.value, tool.id); state.asked = nil } label: { Text(question.button).foregroundStyle(SamLinearColor.destructiveText) }
                        .buttonStyle(SamLinearKeyButtonStyle.compact)
                }
            }
        }
        .padding(.leading, inset).padding(.trailing, 12).padding(.top, 4).padding(.bottom, 10)
        .background { EscapeCancels { state.asked = nil } }
        .transition(.samRevealInPanel)
    }

    private var draft: String { state.draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func save(_ tool: SeparateAppTab.Tool) {
        guard !draft.isEmpty else { return }
        act(draft, tool.id)
        state.asked = nil
    }

    @ViewBuilder private func control(_ control: SeparateAppPage.Control) -> some View {
        switch control {
        case .toggle(let isOn):
            Toggle(row.title, isOn: Binding(get: { saved(row.id, String(isOn)) == "true" }, set: { act(String($0), row.id) }))
                .labelsHidden().toggleStyle(SamLinearSwitchStyle())
        case .choice(let picked, let choices):
            SamLinearSegmented(choices: choices.map { ($0.id, $0.title) },
                               selection: Binding(get: { saved(row.id, picked) }, set: { act($0, row.id) }), accessibilityLabel: row.title, sizing: .snug)
        case .button(let title):
            Button(title) { open(row.id) }.buttonStyle(SamLinearKeyButtonStyle.compact)
        case .value(let text):
            Text(text).linearText(SamLinearMetrics.control, color: SamLinearColor.secondary)
        case .shortcut, .number, .text:
            EmptyView()
        }
    }
}

/// While it is in a window, Escape cancels what the tab asks and the menu stays open. The panel has its own monitor for
/// that key, and macOS calls two monitors in no fixed order. The panel passes the key on while it has a child window
/// (`SamMenuPresenter.escape`), so an empty one stands here for as long as the question does.
struct EscapeCancels: NSViewRepresentable {
    let cancel: () -> Void

    func makeNSView(context: Context) -> Key { Key() }
    func updateNSView(_ view: Key, context: Context) { view.cancel = cancel }
    static func dismantleNSView(_ view: Key, coordinator: ()) { view.letGo() }

    final class Key: NSView {
        var cancel: () -> Void = {}
        private var monitor: Any?
        private var stand: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            letGo()
            guard let window else { return }
            let stand = NSWindow(contentRect: NSRect(origin: window.frame.origin, size: NSSize(width: 1, height: 1)), styleMask: .borderless,
                                 backing: .buffered, defer: true)
            stand.isReleasedWhenClosed = false
            stand.alphaValue = 0
            stand.ignoresMouseEvents = true
            window.addChildWindow(stand, ordered: .below)
            self.stand = stand
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, window.isVisible, window.isKeyWindow || event.window === window, event.keyCode == 53,
                      event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
                      // An open list of answers closes first.
                      window.childWindows?.count == 1 else { return event }
                self.cancel()
                return nil
            }
        }

        func letGo() {
            monitor.map(NSEvent.removeMonitor)
            monitor = nil
            guard let stand else { return }
            stand.parent?.removeChildWindow(stand)
            stand.orderOut(nil)
            self.stand = nil
        }
    }
}

/// The fill of a row under the pointer, or with the keyboard focus. Only its opacity changes, from the first moment.
private struct RowStyle: ButtonStyle {
    let mark: String?
    let state: SeparateAppTabState

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background { Light(mark: mark, state: state, isPressed: configuration.isPressed) }
    }

    private struct Light: View {
        let mark: String?
        let state: SeparateAppTabState
        let isPressed: Bool
        @Environment(\.isFocused) private var isFocused
        var body: some View {
            let isHot = mark != nil && (state.hot == mark || isFocused && SamFocusPolicy.shared.showsFocus)
            RoundedRectangle(cornerRadius: SamLinearPanelStyle.rowRadius).fill(isPressed ? SamLinearColor.pressed : SamLinearColor.selection)
                .opacity(isHot || isPressed ? 1 : 0)
                .animation(TabMotion.light, value: isHot)
                .padding(.horizontal, 4).padding(.vertical, 1)
        }
    }
}

// MARK: An open row

private struct Details: View {
    let details: [SeparateAppTab.Detail]
    let inset: CGFloat
    let end: CGFloat
    let isBranch: Bool
    let act: (String, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(details.enumerated()), id: \.offset) { _, detail in
                switch detail {
                case .text(let title, let body): text(title, body)
                case .stops(let stops): self.stops(stops)
                case .facts(let facts): self.facts(facts)
                case .trial(let trial): self.trial(trial)
                case .log(let log): self.log(log)
                }
            }
        }
        .padding(.leading, inset).padding(.trailing, end).padding(.top, 3).padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.samRevealInPanel)
    }

    private func text(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).linearText(weight: .semibold)
            Text(body).linearText(SamLinearMetrics.control, color: SamLinearColor.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func stops(_ stops: [SeparateAppTab.Stop]) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(Array(stops.enumerated()), id: \.offset) { _, stop in
                VStack(alignment: .leading, spacing: 1) {
                    Text(stop.title).linearText(SamLinearMetrics.caption, color: SamLinearColor.panelMuted)
                    SeparateAppAmount(amount: stop.amount, size: 14)
                    if !stop.detail.isEmpty {
                        Text(stop.detail).linearText(SamLinearMetrics.caption, color: SamLinearColor.panelMuted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func facts(_ facts: [SeparateAppTab.Fact]) -> some View {
        // The values start below the second of three stops, or after the longest title.
        let font = NSFont.systemFont(ofSize: SamLinearMetrics.control)
        let titles = facts.map { ($0.title as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 1 }.reduce(isBranch ? 82 : 89, max)
        return VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(facts.enumerated()), id: \.offset) { _, fact in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(fact.title).linearText(SamLinearMetrics.control, color: SamLinearColor.panelMuted).frame(width: titles, alignment: .leading)
                    Text(fact.value).linearText(SamLinearMetrics.control, color: fact.isWarning ? SamLinearColor.warning : SamLinearColor.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func trial(_ trial: SeparateAppTab.Trial) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // Room above the button, so it does not sit on what stands over it.
            if details.count > 1 { SamLinearColor.line.frame(height: 1).padding(.top, 6).padding(.bottom, 4) }
            HStack(spacing: 10) {
                text(trial.title, trial.detail).frame(maxWidth: .infinity, alignment: .leading)
                Button(trial.button.title) { act("", trial.button.id) }.buttonStyle(SamLinearKeyButtonStyle.compact).fixedSize()
                    // The key and the box of a branch have nearly the same fill.
                    .overlay { if isBranch { RoundedRectangle(cornerRadius: SamLinearPanelStyle.tileRadius).strokeBorder(SamLinearColor.ink.opacity(0.16), lineWidth: 1).allowsHitTesting(false) } }
                    .disabled(!trial.button.isEnabled).accessibilityIdentifier("tray.separate.tool.\(trial.button.id)")
            }
            ForEach(Array(trial.meters.enumerated()), id: \.offset) { _, meter in
                VStack(alignment: .trailing, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(meter.title).linearText(SamLinearMetrics.control, color: SamLinearColor.secondary)
                        Spacer(minLength: 0)
                        SeparateAppAmount(amount: meter.amount)
                    }
                    SeparateAppBar(fraction: meter.fraction, ink: meter.ink)
                    if !meter.caption.isEmpty { Text(meter.caption).linearText(SamLinearMetrics.caption, color: SamLinearColor.panelMuted) }
                }
                .accessibilityElement(children: .combine)
            }
            facts(trial.facts)
            SeparateAppNote(text: trial.note)
        }
        .padding(.top, details.count > 1 ? 0 : 10)
    }

    private func log(_ log: SeparateAppTab.Log) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(log.title).linearText(SamLinearMetrics.caption, weight: .medium, color: SamLinearColor.panelMuted)
            if log.lines.isEmpty { Text(log.empty).linearText(SamLinearMetrics.control, color: SamLinearColor.secondary) }
            ForEach(Array(log.lines.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(line.first ?? "").foregroundStyle(SamLinearColor.panelMuted).frame(width: 104, alignment: .leading)
                    Text(line.dropFirst().first ?? "").fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Text(line.dropFirst(2).first ?? "").fixedSize()
                }
                .font(.system(size: SamLinearMetrics.caption)).foregroundStyle(SamLinearColor.ink).monospacedDigit()
                .accessibilityElement(children: .combine)
            }
        }
    }
}

// MARK: Readings that lead to each other

private struct SeparateAppPath: View {
    let stops: [SeparateAppTab.Stop]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(stops.enumerated()), id: \.offset) { index, stop in
                if index > 0 {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(SamLinearColor.tertiary)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(stop.title).linearText(SamLinearMetrics.caption, color: SamLinearColor.panelMuted).lineLimit(1).fixedSize()
                    SeparateAppAmount(amount: stop.amount, size: 17)
                }
                .padding(.horizontal, 9).padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(SamLinearColor.fillGroup, in: RoundedRectangle(cornerRadius: SamLinearPanelStyle.groupRadius))
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// One line over the last readings, newest at the right end.
private struct SeparateAppTrace: View {
    let chart: SeparateAppTab.Chart
    private static let height: CGFloat = 84

    var body: some View {
        SamLinearList(style: .panel) {
            VStack(alignment: .leading, spacing: 0) {
                Text(chart.title).linearText(SamLinearMetrics.caption, color: SamLinearColor.panelMuted)
                Group {
                    if let amount = chart.amount { SeparateAppAmount(amount: amount, size: 28) }
                    else { Text(chart.waiting).linearText(15, weight: .medium, color: SamLinearColor.secondary) }
                }
                .frame(height: 36).padding(.bottom, 6)
                plot
                HStack { Text(chart.from); Spacer(); Text(chart.to) }.linearText(SamLinearMetrics.caption, color: SamLinearColor.panelMuted).padding(.top, 4)
                HStack(spacing: 6) {
                    Rule().stroke(SamLinearColor.panelMuted, style: StrokeStyle(lineWidth: 1, dash: [3, 3])).frame(width: 14, height: 1)
                        .opacity(chart.limit == nil ? 0 : 1).frame(width: chart.limit == nil ? 0 : 14)
                    Text(chart.limitText).linearText(SamLinearMetrics.caption, color: SamLinearColor.panelMuted)
                }
                .padding(.top, 8)
            }
            .padding(.horizontal, 12).padding(.vertical, 5)
        }
    }

    private var plot: some View {
        GeometryReader { room in
            let size = room.size
            ZStack(alignment: .topLeading) {
                ForEach([0, 0.5, 1], id: \.self) { SamLinearColor.line.frame(height: 1).offset(y: $0 * (size.height - 1)) }
                if let limit = chart.limit {
                    // Beside the lower text of the scale and not through it.
                    let top = y(limit, size), crosses = top > size.height - 18
                    Rule().stroke(SamLinearColor.panelMuted, style: StrokeStyle(lineWidth: 1, dash: [3, 3])).frame(height: 1)
                        .padding(.leading, crosses ? 40 : 0).offset(y: top)
                }
                ForEach(Array(runs(size).enumerated()), id: \.offset) { _, run in
                    Path { path in
                        path.addLines(run + [CGPoint(x: run[run.count - 1].x, y: size.height), CGPoint(x: run[0].x, y: size.height)])
                        path.closeSubpath()
                    }
                    .fill(chart.ink.color.opacity(0.13))
                    Path { $0.addLines(run) }.stroke(chart.ink.color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
                if chart.values.allSatisfy({ $0 == nil }) {
                    Text(chart.empty).linearText(SamLinearMetrics.control, color: SamLinearColor.panelMuted).frame(width: size.width, height: size.height)
                }
                // Each stands on its own line.
                scale(chart.high).offset(y: -15)
                scale(chart.low).offset(y: size.height - 16)
            }
        }
        .frame(height: Self.height).padding(.top, 14)
        .accessibilityElement().accessibilityLabel(chart.title).accessibilityValue(chart.amount.map { "\($0.value) \($0.unit)" } ?? chart.waiting)
    }

    private func scale(_ value: Double) -> some View {
        Text("\(Int(value)) \(chart.unit)").linearText(SamLinearMetrics.caption, color: SamLinearColor.panelMuted)
    }
    private func y(_ value: Double, _ size: CGSize) -> CGFloat {
        size.height * (1 - (min(max(value, chart.low), chart.high) - chart.low) / max(1, chart.high - chart.low))
    }
    /// The line without its gaps. One reading alone is a short dash.
    private func runs(_ size: CGSize) -> [[CGPoint]] {
        let step = size.width / CGFloat(max(1, chart.room - 1)), start = chart.room - chart.values.count
        var runs: [[CGPoint]] = [], last = false
        for (index, value) in chart.values.enumerated() {
            guard let value else { last = false; continue }
            let point = CGPoint(x: CGFloat(start + index) * step, y: y(value, size))
            if last { runs[runs.count - 1].append(point) } else { runs.append([point]) }
            last = true
        }
        return runs.map { $0.count > 1 ? $0 : [CGPoint(x: $0[0].x - step / 2, y: $0[0].y), CGPoint(x: $0[0].x, y: $0[0].y)] }
    }
}

private struct Rule: Shape {
    func path(in rect: CGRect) -> Path { Path { $0.move(to: CGPoint(x: 0, y: rect.midY)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) } }
}
