import AppKit
import SamUI
import SwiftUI
import UniformTypeIdentifiers

/// Buttons and clicks, most used first: the buttons of each mouse, middle click, per-app rules, then Advanced.
struct InputButtonsSettings: View {
    @State private var manager = InputDevicesManager.shared
    @State private var showsAdvanced: Bool
    @State private var listener: InputButtonListener
    /// The mouse whose buttons are on screen; nil is all mice.
    @State private var mouseID: String?
    @State private var selected: Int?
    @State private var hovered: Int?
    /// Counts the times a row was asked for, so asking for the same one scrolls to it again.
    @State private var reveals = 0
    @State private var renaming: Int?
    @State private var newName = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Every action select has this width, so they line up in any row; "Same as other apps" fits.
    private static let actionWidth: CGFloat = 168

    /// The defaults are the page as it opens; a render check starts it further on.
    init(mouseID: String? = nil, selected: Int? = nil, renaming: Int? = nil, showsAdvanced: Bool = false,
         listener: InputButtonListener? = nil) {
        _renaming = State(initialValue: renaming)
        _mouseID = State(initialValue: mouseID)
        _selected = State(initialValue: selected)
        _reveals = State(initialValue: selected == nil ? 0 : 1)
        _showsAdvanced = State(initialValue: showsAdvanced)
        _listener = State(initialValue: listener ?? InputButtonListener())
    }

    private var buttons: InputButtonSettings { manager.settings.buttons ?? InputButtonSettings() }

    private var profiles: [InputMouseProfile] {
        buttons.profiles(connected: manager.devices.compactMap { device in
            device.mouseKey.map { InputMouseProfile(id: $0, name: device.name, controls: device.controls) }
        })
    }

    var body: some View {
        let profiles = profiles
        let mouse = profiles.first { $0.id == mouseID }
        let everyButton = buttons.listed(mouse: nil, controls: profiles.map(\.controls))
        let shown = mouse.map { buttons.listed(mouse: $0.id, controls: [$0.controls]) } ?? everyButton
        VStack(alignment: .leading, spacing: SamMetrics.cardGap) {
            accessibility
            if !everyButton.isEmpty, !profiles.isEmpty { profilePicker(profiles, current: mouse?.id) }
            mouseButtons(shown, mouse: mouse)
            SamLinearAppletSection("Middle click on the trackpad") {
                toggleRow("Click with three fingers", "hand.tap", detail: "Hold the click and move to middle drag.",
                          setting(\.threeFingerClick))
                toggleRow("Tap with three fingers", "hand.point.up.braille", setting(\.threeFingerTap))
                toggleRow("Force Click", "hand.point.down",
                          detail: "Press harder on a Force Touch trackpad. If Look Up also opens, turn it off in Trackpad settings.",
                          setting(\.forceClick))
            }
            appRules(everyButton, mouse: mouse?.id)
            SamLinearAppletSection("Advanced") {
                SamLinearDisclosureRow("More options", systemImage: "slider.horizontal.3", isExpanded: $showsAdvanced.animation(SamMotion.reveal))
                if showsAdvanced { advanced(profiles).transition(.samReveal) }
            }
        }
        .inputDevicesWatch()
    }

    @ViewBuilder
    private var accessibility: some View {
        if buttons.isActive, let problem = PermissionCenter.shared.accessibilityProblem {
            SamLinearBanner(.warning, title: "Input Control is off", message: problem) {
                Button("Fix") { manager.fixAccessibility() }.buttonStyle(SamLinearButtonStyle(.soft))
            }
            .permissionWatch(.accessibility)
        }
    }

    // MARK: Mouse buttons

    /// Each mouse as a segment; a select takes over when the names do not fit.
    private func profilePicker(_ profiles: [InputMouseProfile], current: String?) -> some View {
        let choices = [(String?.none, "All mice")] + profiles.map { (Optional($0.id), $0.name) }
        let selection = Binding(get: { current }, set: { show(mouse: $0) })
        return ViewThatFits(in: .horizontal) {
            SamLinearSegmented(choices: choices, selection: selection, accessibilityLabel: "Mouse", sizing: .fitted)
            SamLinearSelect(choices: choices, selection: selection, accessibilityLabel: "Mouse")
        }
    }

    private func show(mouse: String?) {
        mouseID = mouse
        selected = nil
        renaming = nil
    }

    @ViewBuilder
    private func mouseButtons(_ shown: [Int], mouse: InputMouseProfile?) -> some View {
        SamLinearAppletSection(mouse.map { "Buttons on \($0.name)" } ?? (shown.isEmpty ? "Mouse buttons" : "Buttons on every mouse")) {
            if shown.isEmpty {
                SamLinearAppletRow("No extra buttons found", detail: "If your mouse has one, detect it under More options.",
                                   systemImage: "computermouse") {}
            }
            if shown.contains(where: { $0 != 2 }) {
                InputMouseDiagram(buttons: shown, selected: selected, hovered: $hovered,
                                  name: { keyName($0, mouse: mouse?.id) }) { button in
                    if selected == button { selected = nil } else { reveal(button) }
                }
            }
            ForEach(shown, id: \.self) { button in
                buttonRows(button, mouse: mouse)
            }
        }
    }

    private func keyName(_ button: Int, mouse: String?) -> String {
        let name = buttons.name(of: button, mouse: mouse)
        guard name == InputButtonSettings.defaultName(of: button) else { return name }
        return switch button {
        case 2: "3 Wheel"
        case 3: "4 Back"
        case 4: "5 Forward"
        case InputButtonSettings.tiltLeft: "Tilt left"
        case InputButtonSettings.tiltRight: "Tilt right"
        default: name
        }
    }

    @ViewBuilder
    private func buttonRows(_ button: Int, mouse: InputMouseProfile?) -> some View {
        let name = buttons.name(of: button, mouse: mouse?.id)
        let rule = Binding(
            get: { mouse.map { buttons.mice[$0.id]?[button] } ?? buttons.general[button] },
            set: { action in change(mouse) { $0.set(action, button: button, mouse: mouse?.id) } }
        )
        actionRows(name, fallback: mouse == nil ? "Default" : "Same as all mice", rule: rule, isRenaming: renaming == button) {
            rowActions(button, name: name, mouse: mouse)
        } field: {
            if renaming == button {
                SamLinearTextField(InputButtonSettings.defaultName(of: button), text: $newName, autofocus: true) { saveName(button, mouse) }
                    .onExitCommand { renaming = nil }
            }
        }
        .modifier(InputButtonRowLook(isSelected: selected == button, isHovered: hovered == button))
        .onHover { inside in
            if inside { hovered = button } else if hovered == button { hovered = nil }
        }
        .contextMenu { Button("Rename") { rename(button, name) } }
        .background { InputRowReveal(request: selected == button ? reveals : 0, isAnimated: !reduceMotion) }
    }

    /// Rename and remove show with the pointer on the row; their room is kept, so the row never moves.
    @ViewBuilder
    private func rowActions(_ button: Int, name: String, mouse: InputMouseProfile?) -> some View {
        let key = mouse?.id ?? InputButtonSettings.everyMouse
        let isVisible = hovered == button || selected == button || renaming == button
        HStack(spacing: SamLinearSpace.hair) {
            // Not beside the check mark, where it would read as Cancel.
            if renaming != button, buttons.found[key]?.contains(max(button, InputButtonSettings.tiltLeft)) == true {
                SamLinearIconButton(systemImage: "xmark", help: "Remove \(name)", size: SamLinearMetrics.appletRowAction) {
                    if selected == button { selected = nil }
                    change(mouse) { $0.remove(button, mouse: mouse?.id) }
                }
            }
            if !InputButtonSettings.standard.contains(button) {
                SamLinearIconButton(systemImage: renaming == button ? "checkmark" : "pencil",
                                    help: renaming == button ? "Save the name" : "Rename \(name)",
                                    size: SamLinearMetrics.appletRowAction) {
                    if renaming == button { saveName(button, mouse) } else { rename(button, name) }
                }
            }
        }
        .opacity(isVisible ? 1 : 0)
    }

    private func rename(_ button: Int, _ name: String) {
        newName = name
        renaming = button
    }

    private func saveName(_ button: Int, _ mouse: InputMouseProfile?) {
        change(mouse) { $0.rename(button, to: newName, mouse: mouse?.id) }
        renaming = nil
    }

    /// Lists a pressed button under the mouse that sent it, then shows its row.
    private func heard(_ button: Int, from sender: String?, _ profiles: [InputMouseProfile]) {
        let current = profiles.first { $0.id == mouseID }
        let mouse = current == nil ? nil : profiles.first { $0.id == sender } ?? current
        if mouse?.id != mouseID { show(mouse: mouse?.id) }
        let controls = mouse.map { [$0.controls] } ?? profiles.map(\.controls)
        if !buttons.listed(mouse: mouse?.id, controls: controls).contains(button) {
            change(mouse) { $0.add(button, mouse: mouse?.id) }
        }
        reveal(button)
    }

    private func reveal(_ button: Int) {
        selected = button
        reveals += 1
    }

    // MARK: Apps

    private func appRules(_ shown: [Int], mouse: String?) -> some View {
        SamLinearAppletSection("Change for a specific app") {
            ForEach(buttons.apps.keys.sorted(), id: \.self) { app in
                SamLinearAppletRow(Self.appName(app), systemImage: "app") {
                    Button("Remove") { change { $0.apps[app] = nil } }.buttonStyle(SamLinearButtonStyle(.soft))
                }
                let set = Set((buttons.apps[app] ?? [:]).keys)
                ForEach(shown + set.subtracting(shown).sorted(), id: \.self) { button in
                    actionRows(buttons.name(of: button, mouse: mouse), fallback: "Same as other apps", rule: Binding(
                        get: { buttons.apps[app]?[button] },
                        set: { value in change { $0.apps[app, default: [:]][button] = value } }
                    ))
                }
            }
            SamLinearAppletRow("Add an app", systemImage: "plus") {
                Button("Choose…") { addApp() }.buttonStyle(SamLinearButtonStyle(.soft))
            }
        }
    }

    // MARK: Advanced

    @ViewBuilder
    private func advanced(_ profiles: [InputMouseProfile]) -> some View {
        InputDetectRow(listener: listener) { heard($0, from: $1, profiles) }
        SamLinearAppletRow("Click with a key held for middle click", systemImage: "keyboard") {
            SamLinearSelect(choices: InputClickModifier.allCases.map { ($0, $0.title) },
                            selection: setting(\.modifierClick), accessibilityLabel: "Middle click key", width: Self.actionWidth)
        }
        toggleRow("Block ghost double clicks", "cursorarrow.click.2", detail: "For a worn mouse that clicks twice.",
                  setting(\.clickFilter))
        if buttons.clickFilter {
            SamLinearAppletSliderRow("Shortest gap (ms)", value: setting(\.clickFilterMilliseconds),
                                     in: InputButtonSettings.filterRange, step: 5, systemImage: "timer") {
                "\(Int($0))"
            }
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                SamLinearAppletRow("Clicks blocked since opening", value: manager.blockedClicks.formatted())
            }
        }
    }

    // MARK: Rows

    private func actionRows(_ name: String, fallback: String, rule: Binding<InputButtonAction?>) -> some View {
        actionRows(name, fallback: fallback, rule: rule) { EmptyView() } field: { EmptyView() }
    }

    /// The action select for one button, and the recorder under it when the action is a shortcut. `nil` inherits.
    /// `actions` sit before the select; `field` takes its place while the button is renamed.
    private func actionRows(_ name: String, fallback: String, rule: Binding<InputButtonAction?>, isRenaming: Bool = false,
                            @ViewBuilder actions: () -> some View, @ViewBuilder field: () -> some View) -> some View {
        let current = rule.wrappedValue
        var recorded: String?
        if case .shortcut(let text) = current { recorded = text }
        var choices: [(InputButtonAction?, String)] = [(nil, fallback)]
        if fallback != "Default" { choices.append((.system, "Default")) }
        choices += InputButtonAction.fixed.filter { $0 != .system }.map { ($0, $0.title) }
        choices.append((.shortcut(recorded ?? ""), "Shortcut"))
        return VStack(spacing: 0) {
            SamLinearAppletRow(name) {
                HStack(spacing: SamLinearSpace.tight) {
                    actions()
                    SamLinearSelect(choices: choices, selection: rule, accessibilityLabel: "\(name) action", width: Self.actionWidth)
                        .opacity(isRenaming ? 0 : 1)
                        .overlay { field() }
                }
            }
            if let recorded {
                SamLinearAppletRow("Keys for \(name.lowercased())", systemImage: "command") {
                    ShortcutRecorderField(separate: .init(
                        title: name,
                        shortcut: GlobalShortcut(text: recorded) ?? .unset,
                        record: { rule.wrappedValue = .shortcut($0.text) }
                    ))
                }
                .overlay(alignment: .top) {
                    SamLinearColor.lineSoft.frame(height: 1)
                        .padding(.leading, SamLinearEditorialMetrics.rowGlyph + 2 * SamLinearMetrics.appletRowPadding)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
        }
    }

    private func toggleRow(_ label: String, _ glyph: String, detail: String? = nil, _ isOn: Binding<Bool>) -> some View {
        SamLinearAppletRow(label, detail: detail, systemImage: glyph) {
            Toggle(label, isOn: isOn).toggleStyle(SamLinearSwitchStyle())
        }
    }

    // MARK: Settings

    /// A change for one mouse keeps its name, so it can be listed while it is away.
    private func change(_ mouse: InputMouseProfile? = nil, _ edit: (inout InputButtonSettings) -> Void) {
        manager.update { settings in
            var buttons = settings.buttons ?? InputButtonSettings()
            edit(&buttons)
            if let mouse { buttons.names[mouse.id] = mouse.name }
            settings.buttons = buttons
        }
    }

    private func setting<Value>(_ path: WritableKeyPath<InputButtonSettings, Value>) -> Binding<Value> {
        Binding(get: { buttons[keyPath: path] }, set: { value in change { $0[keyPath: path] = value } })
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        guard panel.runModal() == .OK, let url = panel.url, let app = Bundle(url: url)?.bundleIdentifier else { return }
        change { $0.apps[app] = $0.apps[app] ?? [:] }
    }

    private static func appName(_ bundleID: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.deletingPathExtension().lastPathComponent
            ?? bundleID
    }
}

/// Scrolls the page just far enough to show its row when `request` changes. SwiftUI's `scrollTo` leaves the row under the
/// page's bottom fade; this keeps it clear.
private struct InputRowReveal: NSViewRepresentable {
    /// 0 asks for nothing.
    let request: Int
    let isAnimated: Bool
    private static let margin: CGFloat = 28

    final class Mark: NSView { var request = 0 }

    func makeNSView(context: Context) -> Mark { Mark() }

    func updateNSView(_ view: Mark, context: Context) {
        guard request != view.request else { return }
        view.request = request
        guard request > 0 else { return }
        // A row that was just added has its place after this update.
        DispatchQueue.main.async {
            guard let clip = view.enclosingScrollView?.contentView else { return }
            let row = view.convert(view.bounds, to: clip.documentView).insetBy(dx: 0, dy: -Self.margin)
            var target = clip.bounds
            target.origin.y = min(max(target.minY, row.maxY - target.height), row.minY)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = isAnimated ? SamMotion.springPage : 0
                clip.animator().setBoundsOrigin(clip.constrainBoundsRect(target).origin)
            }
        }
    }
}

/// The fill of a button's row, edge to edge like every row hover: accent once picked, the hover step while the pointer
/// is on the row or on its part of the drawing.
private struct InputButtonRowLook: ViewModifier {
    let isSelected: Bool
    let isHovered: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    SamLinearColor.accent.opacity(isSelected ? 0.1 : 0)
                    SamLinearColor.hover.opacity(isHovered && !isSelected ? 1 : 0)
                }
                .animation(reduceMotion ? nil : SamMotion.animation(SamMotion.selection), value: isSelected)
                .animation(reduceMotion ? nil : SamMotion.animation(SamMotion.hoverIn), value: isHovered)
            }
    }
}

/// Keyboard cleaning: one button, and how to get out.
struct InputCleaningCard: View {
    @State private var cleaning = KeyboardCleaning.shared

    var body: some View {
        SamLinearAppletSection("Keyboard cleaning") {
            SamLinearAppletRow(cleaning.isLocked ? "Keyboard is locked" : "Lock the keyboard",
                               detail: "Unlock with the mouse, or hold Esc for 3 seconds. Unlocks itself after 5 minutes. The power and Touch ID key stays on.",
                               systemImage: cleaning.isLocked ? "lock" : "keyboard") {
                Button(cleaning.isLocked ? "Unlock" : "Lock") {
                    cleaning.isLocked ? cleaning.unlock() : cleaning.lock()
                }
                .buttonStyle(SamLinearButtonStyle(.soft))
            }
        }
        if let message = cleaning.errorMessage { SamBanner(message, tone: .error) }
    }
}
