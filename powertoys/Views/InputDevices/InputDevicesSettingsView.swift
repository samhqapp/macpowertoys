import SamUI
import SwiftUI

struct InputScrollDeviceBar: View {
    @State private var manager = InputDevicesManager.shared
    var body: some View {
        SamLinearAppletGroup {
            SamLinearAppletRow("Scroll device", systemImage: "computermouse") { scrollDeviceSelect }
                .help("Automatic separates continuous trackpad events from mouse wheel steps.")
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

    var body: some View {
        VStack(alignment: .leading, spacing: SamMetrics.cardGap) {
            if page != "device" { linearScrollControl }
            if page == nil || page == "mouse" { mouseProfile }
            if page == nil || page == "trackpad" { trackpadProfile }
            if page == nil || page == "device" { InputScrollDeviceBar() }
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
                SamLinearBanner(.warning, title: "Scrolling is off", message: problem) {
                    Button("Fix") { manager.fixAccessibility() }.buttonStyle(SamLinearButtonStyle(.soft))
                }
                .permissionWatch(.accessibility)
            }
            if let errorMessage = manager.errorMessage {
                SamBanner(errorMessage, tone: .error)
            }
        }
    }

    private var mouseProfile: some View {
        InputScrollProfileCard(
            title: "Mouse",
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

    var body: some View {
        Color.clear
            .onChange(of: isVisible, initial: true) { _, visible in
                InputDevicesManager.current?.watchDevices(id, visible: visible)
            }
            .onDisappear { InputDevicesManager.current?.watchDevices(id, visible: false) }
    }
}
