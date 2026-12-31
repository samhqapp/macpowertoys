import SamUI
import SwiftUI

/// The Input Devices tab in Home's language: a Mouse and Trackpad tile pair, the scrolling switch, one floating
/// group per profile with a disclosure row, and the Open key. Rows use Home's 32 pt row and hover fill step.
struct InputDevicesTrayView: View {
    @State private var manager = InputDevicesManager.shared
    @AppStorage("tray.inputDevices.mouse.expanded") private var mouseExpanded = false
    @AppStorage("tray.inputDevices.trackpad.expanded") private var trackpadExpanded = false
    @AppStorage("tray.inputDevices.scrollDevice.expanded") private var scrollDeviceExpanded = false
    var showsOpenKey = true

    var body: some View {
        VStack(alignment: .leading, spacing: TrayPopoverLayout.style.blockGap) {
            SamLinearBento(style: .instrument) {
                InputDeviceKindTile(kind: .mouse, devices: devices(.mouse), state: state(.mouse))
            } trailing: {
                InputDeviceKindTile(kind: .trackpad, devices: devices(.trackpad), state: state(.trackpad))
            }
            scrollingGroup
            accessibilityBanner
            if let errorMessage = manager.errorMessage { SamLinearBanner(.warning, title: errorMessage) }
            InputPanelProfileGroup(title: "Mouse", kind: .mouse, deviceCount: devices(.mouse).count,
                                   scrollControlEnabled: manager.settings.scrollControlEnabled,
                                   profile: profileBinding(\.mouse), isExpanded: $mouseExpanded)
            InputPanelProfileGroup(title: "Trackpad", kind: .trackpad, deviceCount: devices(.trackpad).count,
                                   scrollControlEnabled: manager.settings.scrollControlEnabled,
                                   profile: profileBinding(\.trackpad), isExpanded: $trackpadExpanded)
            scrollDeviceGroup
            cleaningGroup
            if showsOpenKey {
                SamLinearActionBar([SamLinearAction("Open Input Control", systemImage: TrayTab.inputDevices.symbol,
                                                            id: "tray.action.input-devices") {
                    ToolActionRouter.shared.openFromPanel(toolID: TrayTab.inputDevices.rawValue)
                }])
            }
        }
        .modifier(MainPanelReveal(.inputDevices))
        .inputDevicesWatch()
    }

    private var cleaningGroup: some View {
        let cleaning = KeyboardCleaning.shared
        return SamLinearList(style: .panel) {
            SamLinearControlRow(cleaning.isLocked ? "Keyboard is locked" : "Clean keyboard",
                                systemImage: cleaning.isLocked ? "lock" : "keyboard", titleWidth: nil) {
                Button(cleaning.isLocked ? "Unlock" : "Lock") {
                    cleaning.isLocked ? cleaning.unlock() : cleaning.lock()
                }
                .buttonStyle(SamLinearKeyButtonStyle.compact)
            }
            .help("Blocks every key while you wipe. Hold Esc for 3 seconds to unlock.")
        }
    }

    private var scrollingGroup: some View {
        SamLinearList(style: .panel) {
            SamLinearControlRow("Use custom scrolling", systemImage: "scroll", titleWidth: nil) {
                Toggle("Use custom scrolling", isOn: Binding(
                    get: { manager.settings.scrollControlEnabled },
                    set: { value in manager.update { $0.scrollControlEnabled = value } }
                ))
                .toggleStyle(SamLinearSwitchStyle())
            }
            .help("Apply these profiles in every app.")
        }
    }

    @ViewBuilder
    private var accessibilityBanner: some View {
        if let problem = PermissionCenter.shared.accessibilityProblem {
            SamLinearBanner(.warning, title: "Input Control is off", message: problem) {
                Button("Fix") { manager.fixAccessibility() }.buttonStyle(SamLinearKeyButtonStyle.compact)
            }
            .permissionWatch(.accessibility)
        }
    }

    private var scrollDeviceGroup: some View {
        SamLinearList(style: .panel) {
            SamLinearDisclosureRow("Scroll device", systemImage: "computermouse",
                                       detail: scrollDeviceExpanded ? nil : manager.settings.eventOverride.title,
                                       isExpanded: $scrollDeviceExpanded)
            if scrollDeviceExpanded {
                SamLinearControlRow("Use profile", systemImage: "slider.horizontal.3", titleWidth: nil) {
                    SamLinearSelect(
                        choices: InputEventOverride.allCases.map { ($0, $0.title) },
                        selection: Binding(
                            get: { manager.settings.eventOverride },
                            set: { value in manager.update { $0.eventOverride = value } }
                        ),
                        accessibilityLabel: "Scroll device"
                    )
                }
                .help(InputEventOverride.automaticHelp)
                .transition(.samRevealInPanel)
            }
        }
    }

    private func devices(_ kind: InputDeviceDescriptor.Kind) -> [InputDeviceDescriptor] {
        manager.devices.filter { $0.kind == kind }
    }

    private func state(_ kind: InputDeviceDescriptor.Kind) -> InputControlState {
        InputControlState.state(settings: manager.settings, permissionGranted: manager.permissionGranted,
                                interceptionActive: manager.interceptionActive, kind: kind)
    }

    private func profileBinding(_ keyPath: WritableKeyPath<InputDevicesSettings, InputScrollProfile>) -> Binding<InputScrollProfile> {
        Binding(get: { manager.settings[keyPath: keyPath] }, set: { value in manager.update { $0[keyPath: keyPath] = value } })
    }
}

/// A Home-style short tile for one device kind: the control state, then the lowest battery as a bar, or the
/// device name when no device reports a battery.
struct InputDeviceKindTile: View {
    let kind: InputDeviceDescriptor.Kind
    let devices: [InputDeviceDescriptor]
    let state: InputControlState

    private var color: Color { kind == .mouse ? SamLinearColor.cpu : SamLinearColor.gpu }
    private var battery: Int? { devices.compactMap(\.batteryPercent).min() }
    private var summary: String {
        switch devices.count {
        case 0: "Not connected"
        case 1: devices[0].name
        default: "\(devices.count) connected"
        }
    }

    var body: some View {
        SamLinearTile(height: SamLinearMetrics.shortTile, usage: battery.map {
            SamLinearUsage(Double($0) / 100, color: $0 <= 20 ? SamLinearColor.warning : SamLinearColor.battery,
                               caption: summary, pace: .battery)
        }, tint: color) {
            if let battery {
                SamLinearTileLabel(kind.rawValue, systemImage: kind.icon, color: color) {
                    SamLinearInlineValue(String(battery), unit: "%", color: SamLinearColor.battery, pace: .battery)
                }
            } else {
                SamLinearTileLabel(kind.rawValue, systemImage: kind.icon, color: color, meta: devices.isEmpty ? "" : state.title)
                Spacer(minLength: 0)
                Text(summary).linearText(SamLinearMetrics.caption, color: SamLinearColor.panelMuted)
                    .lineLimit(1).truncationMode(.middle).help(summary)
                    .padding(.bottom, SamLinearMetrics.usageRowBottom - 2)
            }
        }
        .help(devices.isEmpty ? summary : "\(summary), \(state.title)")
    }
}

/// One profile as a floating group: the disclosure row (direction and speed while closed), then the profile rows.
struct InputPanelProfileGroup: View {
    let title: String
    let kind: InputDeviceDescriptor.Kind
    let deviceCount: Int
    let scrollControlEnabled: Bool
    @Binding var profile: InputScrollProfile
    @Binding var isExpanded: Bool

    var body: some View {
        SamLinearList(style: .panel) {
            SamLinearDisclosureRow(title, systemImage: kind.icon,
                                       detail: Self.detail(profile, expanded: isExpanded, deviceCount: deviceCount,
                                                           scrollControlEnabled: scrollControlEnabled),
                                       isExpanded: $isExpanded)
            if isExpanded {
                InputScrollProfileRows(title: title, scrollControlEnabled: scrollControlEnabled, panel: true, profile: $profile)
                    .transition(.samRevealInPanel)
            }
        }
    }

    static func detail(_ profile: InputScrollProfile, expanded: Bool, deviceCount: Int, scrollControlEnabled: Bool) -> String {
        if expanded { return InputScrollProfileRows.deviceDetail(deviceCount) }
        let summary = "\(profile.reverseVertical ? "Reversed" : "System") \(profile.speed.formatted(.number.precision(.fractionLength(2))))×"
        return scrollControlEnabled && profile.enabled ? summary : "Off · \(summary)"
    }
}
