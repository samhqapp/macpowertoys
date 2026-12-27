import SamUI
import SwiftUI

struct InputScrollDeviceBar: View {
    @State private var manager = InputDevicesManager.shared
    var body: some View {
        SamLinearAppletGroup {
            SamLinearAppletRow("Scroll device", systemImage: "computermouse") { scrollDeviceSelect }
                .help(InputEventOverride.automaticHelp)
        }
    }

    private var scrollDeviceSelect: some View {
        SamLinearSelect(
            choices: InputEventOverride.allCases.map { ($0, $0.title) },
            selection: Binding(
                get: { manager.settings.eventOverride },
                set: { value in manager.update { $0.eventOverride = value } }
            ),
            accessibilityLabel: "Scroll device"
        )
    }
}

struct InputDevicesSettingsContent: View {
    @Environment(\.toolSettingsPage) private var page
    @State private var manager = InputDevicesManager.shared
    /// The mouse whose own scrolling the Mouse page can set, and its name.
    var mouse: (key: String, name: String)?

    var body: some View {
        VStack(alignment: .leading, spacing: SamMetrics.cardGap) {
            if page != "device", page != "buttons", page != "cleaning" { linearScrollControl }
            if page == nil || page == "mouse" {
                if let mouse {
                    if manager.settings.scrollControlEnabled {
                        ownScrolling(mouse)
                        mouseProfile
                    }
                } else { mouseProfile }
            }
            if page == nil || (page == "trackpad" && manager.settings.scrollControlEnabled) { trackpadProfile }
            if page == nil || page == "device" { InputScrollDeviceBar() }
            if page == nil || page == "buttons" { InputButtonsSettings() }
            if page == nil || page == "cleaning" { InputCleaningCard() }
        }
        .inputDevicesWatch()
    }

    private var linearScrollControl: some View {
        VStack(alignment: .leading, spacing: SamLinearMetrics.appletSectionGap) {
            SamLinearAppletSection("Scrolling") {
                SamLinearAppletRow("Use custom scrolling", systemImage: "scroll") {
                    Toggle("Use custom scrolling", isOn: setting(
                        get: { $0.scrollControlEnabled },
                        set: { $0.scrollControlEnabled = $1 }
                    ))
                    .toggleStyle(SamLinearSwitchStyle())
                }
                .help("Apply these profiles in every app.")
            }
            if let problem = PermissionCenter.shared.accessibilityProblem {
                SamLinearBanner(.warning, title: "Input Control is off", message: problem) {
                    Button("Fix") { manager.fixAccessibility() }.buttonStyle(SamLinearButtonStyle(.soft))
                }
                .permissionWatch(.accessibility)
            }
            if let errorMessage = manager.errorMessage {
                SamBanner(errorMessage, tone: .error)
            }
        }
    }

    /// One mouse can leave the shared profile and scroll its own way.
    private func ownScrolling(_ mouse: (key: String, name: String)) -> some View {
        let profile = setting(get: { $0.mice?[mouse.key] ?? $0.mouse }, set: { $0.mice = ($0.mice ?? [:]).merging([mouse.key: $1]) { _, new in new } })
        let isOwn = manager.settings.mice?[mouse.key] != nil
        return SamLinearAppletSection("\(mouse.name) scrolling") {
            SamLinearAppletRow("Own scroll settings", detail: isOwn ? "The other mice keep the shared settings below." : "Uses the shared settings below.",
                               systemImage: "computermouse") {
                Toggle("Own scroll settings", isOn: setting(get: { $0.mice?[mouse.key] != nil }, set: { settings, on in
                    settings.mice = settings.mice ?? [:]
                    settings.mice?[mouse.key] = on ? settings.mouse : nil
                }))
                .toggleStyle(SamLinearSwitchStyle())
            }
            if isOwn {
                InputScrollProfileRows(title: mouse.name, scrollControlEnabled: manager.settings.scrollControlEnabled, profile: profile)
            }
        }
    }

    private var mouseProfile: some View {
        InputScrollProfileCard(
            title: mouse == nil ? "Mouse" : "All other mice",
            deviceCount: deviceCount(of: .mouse),
            scrollControlEnabled: manager.settings.scrollControlEnabled,
            profile: profileBinding(\.mouse)
        )
    }

    private var trackpadProfile: some View {
        InputScrollProfileCard(
            title: "Trackpad",
            deviceCount: deviceCount(of: .trackpad),
            scrollControlEnabled: manager.settings.scrollControlEnabled,
            profile: profileBinding(\.trackpad)
        )
    }

    private func deviceCount(of kind: InputDeviceDescriptor.Kind) -> Int {
        manager.devices.filter { $0.kind == kind }.count
    }

    private func setting<Value>(
        get: @escaping (InputDevicesSettings) -> Value,
        set: @escaping (inout InputDevicesSettings, Value) -> Void
    ) -> Binding<Value> {
        Binding(
            get: { get(manager.settings) },
            set: { value in manager.update { set(&$0, value) } }
        )
    }

    private func profileBinding(
        _ keyPath: WritableKeyPath<InputDevicesSettings, InputScrollProfile>
    ) -> Binding<InputScrollProfile> {
        setting(get: { $0[keyPath: keyPath] }, set: { $0[keyPath: keyPath] = $1 })
    }
}

extension View {
    /// Refreshes the device list when this view comes on screen and on every HID add or remove while it stays there.
    func inputDevicesWatch() -> some View {
        background(InputDevicesWatcher().samLiveUpdates())
    }
}

private struct InputDevicesWatcher: View {
    @Environment(\.samIsVisible) private var isVisible
    @State private var id = UUID()
    @State private var manager = InputDevicesManager.shared

    var body: some View {
        Color.clear
            .onChange(of: isVisible, initial: true) { _, visible in
                manager.watchDevices(id, visible: visible)
            }
            .onDisappear { manager.watchDevices(id, visible: false) }
    }
}
