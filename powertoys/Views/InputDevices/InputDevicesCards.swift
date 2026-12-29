import SamUI
import SwiftUI

enum InputControlState {
    case disabled
    case permissionNeeded
    case passthrough
    case active
    case unavailable

    static func state(
        settings: InputDevicesSettings,
        permissionGranted: Bool,
        interceptionActive: Bool,
        kind: InputDeviceDescriptor.Kind
    ) -> InputControlState {
        guard settings.scrollControlEnabled else { return .disabled }
        guard permissionGranted else { return .permissionNeeded }
        let profile = InputScrollPolicy.profile(for: kind, settings: settings)
        guard profile.enabled else { return .passthrough }
        return interceptionActive ? .active : .unavailable
    }

    var title: String {
        switch self {
        case .disabled: "Off"
        case .permissionNeeded: "No access"
        case .passthrough: "Not changed"
        case .active: "On"
        case .unavailable: "Not working"
        }
    }

    var status: SamStatus.State {
        switch self {
        case .disabled, .passthrough: .offline
        case .permissionNeeded, .unavailable: .warning
        case .active: .online
        }
    }
}

struct InputStateLabel: View {
    let state: InputControlState

    var body: some View {
        SamStatus(state.title, state: state.status)
    }
}

/// HID exposes a count, not a physical layout. Place auxiliary buttons in banks on the thumb side.
private struct InputDevicePortrait: View {
    let device: InputDeviceDescriptor

    var body: some View {
        let pad = device.kind == .trackpad
        let magic = !pad && (device.name.localizedCaseInsensitiveContains("Magic Mouse")
            || (device.vendorID == 0x05ac && [0x030d, 0x0269, 0x0323].contains(device.productID)))
        let width: CGFloat = pad ? 108 : magic ? 57 : 68
        let height: CGFloat = pad ? (device.isBuiltIn ? 67 : 79) : 112
        let shell = RoundedRectangle(cornerRadius: pad ? 8 : width * 0.49, style: .continuous)
        ZStack {
            shell.fill(.gray.gradient)
                .offset(y: 2)
                .shadow(color: .black.opacity(0.22), radius: 4, y: 4)
            shell.fill(LinearGradient(colors: [.white, Color(white: 0.93), Color(white: 0.78)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(shell.strokeBorder(.white.opacity(0.8), lineWidth: 1))
            if pad {
                shell.inset(by: device.isBuiltIn ? 1 : 3)
                    .fill(LinearGradient(colors: [Color(white: 0.95), Color(white: 0.83)],
                                         startPoint: .top, endPoint: .bottom))
            } else if magic {
                Ellipse().fill(.white.opacity(0.45)).frame(width: 40, height: 73).offset(y: -14)
                Image(systemName: "apple.logo").font(.system(size: 12)).foregroundStyle(.gray).offset(y: 31)
            } else {
                mouseButtons(count: device.buttonCount ?? 2)
            }
        }
        .frame(width: width, height: height)
    }

    @ViewBuilder private func mouseButtons(count: Int) -> some View {
        if count >= 2 {
            Rectangle().fill(.gray).frame(width: 1, height: 41).offset(y: -35)
            Capsule().fill(.gray).frame(width: 64, height: 1).offset(y: -15)
        }
        if count >= 3 {
            Capsule().fill(.black.gradient).frame(width: 10, height: 23)
                .overlay(Capsule().fill(.gray.gradient).frame(width: 6, height: 18))
                .offset(y: -33)
        }
        if count > 3 {
            let extra = count - 3
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(5), spacing: 1), count: min(3, 1 + (extra - 1) / 4)), spacing: 2) {
                ForEach(0..<min(12, extra), id: \.self) { _ in
                    Capsule().fill(.gray.gradient).frame(width: 5, height: extra > 2 ? 8 : 15)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .offset(x: -30, y: 6)
            if extra > 12 {
                Text("+\(extra - 12)").font(.caption2).foregroundStyle(.black).offset(y: 27)
            }
        }
    }
}

struct InputDeviceCard: View {
    let device: InputDeviceDescriptor?
    let kind: InputDeviceDescriptor.Kind
    let profile: InputScrollProfile
    let state: InputControlState
    let eventOverride: InputEventOverride
    @State private var showsAdvanced = false
    private static let mainRows: Set = ["Model", "Connection", "Battery", "Scroll speed"]

    init(
        device: InputDeviceDescriptor?,
        kind: InputDeviceDescriptor.Kind,
        profile: InputScrollProfile,
        state: InputControlState,
        eventOverride: InputEventOverride = .automatic
    ) {
        self.device = device
        self.kind = kind
        self.profile = profile
        self.state = state
        self.eventOverride = eventOverride
    }

    init(device: InputDeviceDescriptor, profile: InputScrollProfile, state: InputControlState,
         eventOverride: InputEventOverride = .automatic) {
        self.init(device: device, kind: device.kind, profile: profile, state: state, eventOverride: eventOverride)
    }

    @ViewBuilder
    var body: some View {
        if device == nil {
            SamLinearAppletGroup {
                SamLinearAppletRow("No \(kind.rawValue.lowercased()) detected") { EmptyView() }
            }
        } else {
            if let device {
                HStack(alignment: .top, spacing: 16) {
                    InputDevicePortrait(device: device)
                        .frame(width: 116, height: 140)
                        .accessibilityHidden(true)
                    deviceContent
                }
            }
        }
    }

    private var deviceContent: some View {
        SamLinearAppletSection(device?.name ?? kind.rawValue) {
            let note = device?.scrollProfileNote(for: eventOverride)
            let rows = self.rows
            SamLinearAppletRow(note == nil ? "Custom scrolling" : "Mouse profile", detail: note) {
                InputStateLabel(state: state)
            }
            ForEach(rows.filter { Self.mainRows.contains($0.label) }, id: \.label) { row in
                SamLinearAppletRow(row.label, value: row.value)
            }
            SamLinearAppletRow("Scroll profile", value: profile.enabled ? "Enabled" : "Off")
            let advanced = rows.filter { !Self.mainRows.contains($0.label) }
            if !advanced.isEmpty {
                AdvancedRow(isExpanded: $showsAdvanced)
                if showsAdvanced {
                    ForEach(advanced, id: \.label) { row in SamLinearAppletRow(row.label, value: row.value).transition(.samReveal) }
                }
            }
        }
    }

    var rows: [Row] {
        guard let device else {
            return []
        }
        return [
            device.modelNumber.map { Row(label: "Model", value: $0) },
            device.vendorName.map { Row(label: "Vendor", value: $0) },
            device.vendorID > 0 || device.productID > 0
                ? Row(label: "Device ID", value: String(format: "%04X:%04X", device.vendorID, device.productID), monospaced: true) : nil,
            device.locationID > 0 ? Row(label: "Location", value: String(format: "%08X", device.locationID), monospaced: true) : nil,
            device.firmwareVersion.map { Row(label: "Firmware", value: $0, monospaced: true) },
            device.serialNumber.flatMap { $0.isEmpty ? nil : Row(label: "Serial", value: $0, monospaced: true) },
            device.connectionSummary.components(separatedBy: " · ").first.map { Row(label: "Connection", value: $0) },
            device.batteryPercent.map { Row(label: "Battery", value: "\($0)%") },
            device.buttonCount.flatMap { $0 > 0 ? Row(label: "Buttons", value: $0.formatted()) : nil },
            device.maxInputReportSize.flatMap { $0 > 0 ? Row(label: "Input report", value: "\($0) bytes") : nil },
            device.pointerResolutionDPI.map {
                Row(label: "Resolution", value: $0.formatted(.number.precision(.fractionLength(0))) + " dpi")
            },
            device.pollingRateHz.map {
                Row(label: "Polling", value: $0.formatted(.number.precision(.fractionLength(0))) + " Hz")
            },
            device.systemTrackingSpeed.map {
                Row(label: "Tracking", value: $0.formatted(.number.precision(.fractionLength(2))))
            },
            Row(label: "Scroll speed", value: profile.speed.formatted(.number.precision(.fractionLength(2))) + "×")
        ].compactMap { $0 }
    }

    struct Row {
        let label: String
        let value: String
        var monospaced = false
    }

}

nonisolated struct InputKeyboardDetails: Equatable, Sendable {
    let keyRepeat: String
    let functionKeys: String

    init(keyRepeat: Int?, standardFunctionKeys: Bool?) {
        if let keyRepeat {
            self.keyRepeat = keyRepeat <= 2 ? "Fast" : keyRepeat >= 6 ? "Slow" : "Medium"
        } else {
            self.keyRepeat = "System default"
        }
        switch standardFunctionKeys {
        case true: functionKeys = "Standard F keys"
        case false: functionKeys = "Media keys"
        case nil: functionKeys = "System default"
        }
    }

    static func load() -> Self {
        let global = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain) ?? [:]
        return Self(
            keyRepeat: global["KeyRepeat"] as? Int,
            standardFunctionKeys: global["com.apple.keyboard.fnState"] as? Bool
        )
    }
}

struct InputKeyboardCard: View {
    @State private var details = InputKeyboardDetails(keyRepeat: nil, standardFunctionKeys: nil)

    var body: some View {
        SamLinearAppletSection("Keyboard") {
            SamLinearAppletRow("Control") { SamStatus("System managed", state: .online) }
            SamLinearAppletRow("Connection", value: "Managed by macOS")
            SamLinearAppletRow("Key repeat", value: details.keyRepeat)
            SamLinearAppletRow("Function keys", value: details.functionKeys)
        }
        .task {
            let loaded = await Task.detached(priority: .utility) {
                InputKeyboardDetails.load()
            }.value
            guard !Task.isCancelled else { return }
            details = loaded
        }
    }
}

struct InputScrollProfileCard: View {
    let title: String
    let deviceCount: Int
    let scrollControlEnabled: Bool
    @Binding var profile: InputScrollProfile

    var body: some View {
        SamLinearAppletSection(title) {
            InputScrollProfileRows(title: title, scrollControlEnabled: scrollControlEnabled,
                                   detail: InputScrollProfileRows.deviceDetail(deviceCount), profile: $profile)
        }
    }
}

/// The seven profile rows, shared by the settings card (applet rows) and the menu-bar panel (control rows).
struct InputScrollProfileRows: View {
    let title: String
    let scrollControlEnabled: Bool
    var panel = false
    var detail: String?
    @Binding var profile: InputScrollProfile

    var settingsEnabled: Bool { scrollControlEnabled && profile.enabled }
    var horizontalSettingsEnabled: Bool { settingsEnabled && profile.horizontalEnabled }

    static func deviceDetail(_ count: Int) -> String {
        switch count {
        case 0: "No device"
        case 1: "1 connected"
        default: "\(count) connected"
        }
    }

    var body: some View {
        let name = title.lowercased()
        row("Use this profile", "power", detail: detail, help: "Use these settings when you scroll with a \(name).",
            enabled: scrollControlEnabled) {
            Toggle("Use \(name) profile", isOn: $profile.enabled).toggleStyle(SamLinearSwitchStyle())
        }
        row("Direction", "arrow.up.arrow.down", help: "Keep the macOS scroll direction or reverse it.", enabled: settingsEnabled) {
            SamLinearSegmented(choices: [(false, "System"), (true, "Reversed")], selection: $profile.reverseVertical,
                                   accessibilityLabel: "\(title) scroll direction", sizing: .fitted)
        }
        speedRow
            .help("1 is the macOS speed. A higher number scrolls faster.")
            .disabled(!settingsEnabled)
        switchRow("Smoothing", "water.waves", $profile.smooth,
                  help: "Makes a mouse wheel scroll smoothly instead of in jumps.", enabled: settingsEnabled)
        switchRow("Horizontal scrolling", "arrow.left.arrow.right", $profile.horizontalEnabled,
                  help: "Lets this device scroll left and right.", enabled: settingsEnabled)
        switchRow("Reverse horizontal", "arrow.uturn.left", $profile.reverseHorizontal,
                  help: "Swaps left and right.", enabled: horizontalSettingsEnabled)
        switchRow("Shift scrolls sideways", "shift", $profile.shiftScrollsHorizontally,
                  help: "Hold Shift and use the wheel to move sideways.", enabled: horizontalSettingsEnabled)
    }

    @ViewBuilder
    private var speedRow: some View {
        if panel {
            SamLinearControlRow("Scroll speed", systemImage: "speedometer", titleWidth: nil) {
                SamLinearSlider("\(title) scroll speed", value: $profile.speed, in: 0.35...3, step: 0.05)
                SamLinearNumberText(profile.speed.formatted(.number.precision(.fractionLength(2))) + "×", pace: .process)
                    .linearText(SamLinearMetrics.control, color: SamLinearColor.secondary).monospacedDigit()
                    .frame(width: SamLinearMetrics.cpuColumn, alignment: .trailing)
            }
        } else {
            SamLinearAppletSliderRow("Scroll speed", value: $profile.speed, in: 0.35...3, step: 0.05,
                                         systemImage: "speedometer") {
                $0.formatted(.number.precision(.fractionLength(2)))
            }
        }
    }

    private func switchRow(_ label: String, _ glyph: String, _ isOn: Binding<Bool>, help: String, enabled: Bool) -> some View {
        row(label, glyph, help: help, enabled: enabled) {
            Toggle("\(title) \(label.lowercased())", isOn: isOn).toggleStyle(SamLinearSwitchStyle())
        }
    }

    private func row<Control: View>(_ label: String, _ glyph: String, detail: String? = nil, help: String, enabled: Bool,
                                    @ViewBuilder control: () -> Control) -> some View {
        let content = control()
        return Group {
            if panel {
                SamLinearControlRow(label, systemImage: glyph, titleWidth: nil) { content }
            } else {
                SamLinearAppletRow(label, detail: detail, systemImage: glyph) { content }
            }
        }
        .help(help)
        .disabled(!enabled)
    }
}
