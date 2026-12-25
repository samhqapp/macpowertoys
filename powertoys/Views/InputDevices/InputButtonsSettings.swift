import AppKit
import SamUI
import SwiftUI
import UniformTypeIdentifiers

/// Buttons and clicks, most used first: side buttons, middle click, per-app rules, then Advanced.
struct InputButtonsSettings: View {
    @State private var manager = InputDevicesManager.shared
    @State private var showsAdvanced = false

    private var buttons: InputButtonSettings { manager.settings.buttons ?? InputButtonSettings() }

    var body: some View {
        VStack(alignment: .leading, spacing: SamMetrics.cardGap) {
            accessibility
            SamLinearAppletSection("Side buttons") {
                ForEach(InputButtonSettings.buttons, id: \.0) { button, name in
                    actionRows(name, fallback: "Default", rule: setting(\.general[button]))
                }
            }
            SamLinearAppletSection("Middle click on the trackpad") {
                toggleRow("Click with three fingers", "hand.tap", detail: "Hold the click and move to middle drag.",
                          setting(\.threeFingerClick))
                toggleRow("Tap with three fingers", "hand.point.up.braille", setting(\.threeFingerTap))
                toggleRow("Force Click", "hand.point.down",
                          detail: "Press harder on a Force Touch trackpad. If Look Up also opens, turn it off in Trackpad settings.",
                          setting(\.forceClick))
            }
            appRules
            SamLinearAppletSection("Advanced") {
                SamLinearDisclosureRow("More options", systemImage: "slider.horizontal.3", isExpanded: $showsAdvanced)
                if showsAdvanced { advanced }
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

    private var appRules: some View {
        SamLinearAppletSection("Different in one app") {
            ForEach(buttons.apps.keys.sorted(), id: \.self) { app in
                SamLinearAppletRow(Self.appName(app), systemImage: "app") {
                    Button("Remove") { change { $0.apps[app] = nil } }.buttonStyle(SamLinearButtonStyle(.soft))
                }
                ForEach(InputButtonSettings.buttons, id: \.0) { button, name in
                    actionRows(name, fallback: "Same as other apps", rule: Binding(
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

    @ViewBuilder
    private var advanced: some View {
        SamLinearAppletRow("Click with a key held for middle click", systemImage: "keyboard") {
            SamLinearSelect(choices: InputClickModifier.allCases.map { ($0, $0.title) },
                            selection: setting(\.modifierClick), accessibilityLabel: "Middle click key")
        }
        toggleRow("Block ghost double clicks", "cursorarrow.click.2", detail: "For a worn mouse that clicks twice.",
                  setting(\.clickFilter))
        if buttons.clickFilter {
            SamLinearAppletSliderRow("Shortest gap between clicks", value: setting(\.clickFilterMilliseconds),
                                     in: InputButtonSettings.filterRange, step: 5, systemImage: "timer") {
                "\(Int($0)) ms"
            }
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                SamLinearAppletRow("Clicks blocked since opening", value: manager.blockedClicks.formatted())
            }
        }
        ForEach(mice, id: \.key) { mouse in
            SamLinearAppletRow("\(mouse.name) buttons", systemImage: "computermouse") {
                Toggle("\(mouse.name) has its own buttons", isOn: Binding(
                    get: { buttons.mice[mouse.key] != nil },
                    set: { on in change { $0.mice[mouse.key] = on ? $0.general : nil } }
                ))
                .toggleStyle(SamLinearSwitchStyle())
            }
            .help("Give this mouse its own button actions.")
            if buttons.mice[mouse.key] != nil {
                ForEach(InputButtonSettings.buttons, id: \.0) { button, name in
                    actionRows(name, fallback: "Default", rule: Binding(
                        get: { buttons.mice[mouse.key]?[button] },
                        set: { value in change { $0.mice[mouse.key, default: [:]][button] = value } }
                    ))
                }
            }
        }
    }

    /// The action select for one button, and the recorder under it when the action is a shortcut. `nil` inherits.
    @ViewBuilder
    private func actionRows(_ name: String, fallback: String, rule: Binding<InputButtonAction?>) -> some View {
        let current = rule.wrappedValue
        var recorded: String?
        if case .shortcut(let text) = current { recorded = text }
        var choices: [(InputButtonAction?, String)] = [(nil, fallback)]
        if fallback != "Default" { choices.append((.system, "Default")) }
        choices += InputButtonAction.fixed.filter { $0 != .system }.map { ($0, $0.title) }
        choices.append((.shortcut(recorded ?? ""), "Shortcut"))
        return Group {
            SamLinearAppletRow(name) {
                SamLinearSelect(choices: choices, selection: rule, accessibilityLabel: "\(name) action")
            }
            if let recorded {
                SamLinearAppletRow("Keys for \(name.lowercased())", systemImage: "command") {
                    ShortcutRecorderField(separate: .init(
                        title: name,
                        shortcut: GlobalShortcut(text: recorded) ?? .unset,
                        record: { rule.wrappedValue = .shortcut($0.text) }
                    ))
                }
            }
        }
    }

    private func toggleRow(_ label: String, _ glyph: String, detail: String? = nil, _ isOn: Binding<Bool>) -> some View {
        SamLinearAppletRow(label, detail: detail, systemImage: glyph) {
            Toggle(label, isOn: isOn).toggleStyle(SamLinearSwitchStyle())
        }
    }

    private var mice: [(key: String, name: String)] {
        var seen = Set<String>()
        return manager.devices.compactMap { device in
            guard device.kind == .mouse,
                  let key = InputDeviceDescriptor.mouseKey(vendor: device.vendorID, product: device.productID,
                                                           serial: device.serialNumber, location: device.locationID),
                  seen.insert(key).inserted else { return nil }
            return (key, device.name)
        }
    }

    private func change(_ edit: (inout InputButtonSettings) -> Void) {
        manager.update { settings in
            var buttons = settings.buttons ?? InputButtonSettings()
            edit(&buttons)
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
