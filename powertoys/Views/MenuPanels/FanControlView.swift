#if MPT_EXTRAS
import AppKit
import SamUI
import SwiftUI

struct FanControlView: View {
    let owner: String

    @State private var service = FanControlService.shared
    @State private var showsSetup = false
    @Environment(\.samIsVisible) private var isVisible

    private var display: FanControlPresentation { service.display }
    private var detail: String { display.detail }

    var body: some View {
        MainPanelFanRow(status: display.rpm, cpuCelsius: display.cpuCelsius, inputName: display.inputName, selection: presetBinding,
                                isChoiceEnabled: { !display.isChanging && display.canSelect($0) }) {
            if display.hasError || (display.hasCompletedRead && !display.canControl) {
                setupButton
            }
        }
        .accessibilityHint(detail)
        .onChange(of: isVisible, initial: true) {
            if isVisible { service.start(owner: owner) }
            else {
                service.stop(owner: owner)
                showsSetup = false
            }
        }
        .onDisappear { service.stop(owner: owner) }
        .onChange(of: display.canControl) { _, canControl in
            if canControl { showsSetup = false }
        }
        .samPopover(isPresented: $showsSetup) { setupPopover }
    }

    private static let glyphOpticalOffset: CGFloat = 0.5

    private var setupButton: some View {
        Button { showsSetup = true } label: {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: SamLinearMetrics.caption))
                .foregroundStyle(SamColor.warn)
                // The symbol box sits 0.5 pt above the row's cap center; this centers its ink on the "Fan" caps.
                .offset(y: Self.glyphOpticalOffset)
                .frame(width: SamLinearMetrics.segment.height + 4, height: SamLinearMetrics.segment.height + 4)
        }
        .buttonStyle(SamLinearButtonStyle())
        .accessibilityLabel(!display.hasError ? "Set up fan control" : "Fan control issue")
        .accessibilityHint(detail)
        .accessibilityIdentifier("fan-control.setup")
        .help(detail)
    }

    private var setupPopover: some View {
        VStack(alignment: .leading, spacing: SamLinearMetrics.appletRowGap) {
            Label(!display.hasError ? "Enable fan control" : "Fan control issue", systemImage: SidebarGlyph.fan)
                .linearText(SamLinearMetrics.body, weight: .semibold)
            Text(detail)
                .linearText(SamLinearMetrics.caption, color: SamLinearColor.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // The build's signature cannot change while it runs, so no key here could ever act on it.
            if !display.isUnsupportedBuild {
                HStack(spacing: SamLinearMetrics.pushButtonGap) {
                    if display.canRestoreAutomatic && !display.canControl {
                        Button("Restore Auto") { service.select(.auto) }
                            .buttonStyle(SamLinearButtonStyle(.push))
                            .disabled(display.isChanging)
                            .help("Return fan control to macOS")
                    }
                    Button("Retry") {
                        showsSetup = false
                        service.retry()
                    }
                    .buttonStyle(SamLinearButtonStyle(.pushProminent))
                    .disabled(display.isChanging)
                }
            }
        }
        .padding(SamLinearMetrics.appletRowPadding)
        .frame(width: AttentionBell.listWidth, alignment: .leading)
        .samAppAppearance()
    }

    private var activePreset: FanPreset? {
        display.activePreset
    }

    nonisolated static func reportedPreset(_ snapshot: FanSnapshot?, selectedPreset: FanPreset?) -> FanPreset? {
        FanControlPresentation.reportedPreset(snapshot, selectedPreset: selectedPreset)
    }

    /// Only a user choice writes: reading the binding never selects, and a choice the helper cannot apply does nothing.
    private var presetBinding: Binding<FanPreset?> {
        Binding(
            get: { activePreset },
            set: { if let preset = $0, display.canSelect(preset) { service.select(preset) } }
        )
    }

}

/// The Fan row's place on a Mac without fans: "Temperature" left, the CPU average right, since there are no buttons.
struct FanTemperatureRow: View {
    let owner: String

    @State private var service = FanControlService.shared
    @Environment(\.samIsVisible) private var isVisible

    var body: some View {
        MainPanelTemperatureRow(reading: service.display.temperatureLine)
            .onChange(of: isVisible, initial: true) {
                if isVisible { service.start(owner: owner) } else { service.stop(owner: owner) }
            }
            .onDisappear { service.stop(owner: owner) }
    }
}

struct MainPanelTemperatureRow: View {
    let reading: String

    var body: some View {
        SamLinearControlRow("Temperature", systemImage: "thermometer.medium", titleWidth: nil) {
            Text(reading).linearText(SamLinearMetrics.caption, color: SamLinearColor.panelMuted).lineLimit(1).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

/// The Fan row: RPM, the CPU thermometer, and the Auto, Curve, Max control. Curve follows the Fan page pick.
/// Only a click on a choice changes `selection`.
struct MainPanelFanRow<Setup: View>: View {
    let status: String
    var cpuCelsius: Int?
    var inputName = FanInput.cpuName
    @Binding var selection: FanPreset?
    let isChoiceEnabled: (FanPreset) -> Bool
    @ViewBuilder let setup: Setup
    /// The clicked choice, shown at once while the helper applies it; cleared when the service reports back.
    @State private var requested: FanPreset?

    private var shownSelection: Binding<FanPreset?> {
        Binding(get: { requested ?? selection }, set: { requested = $0; selection = $0 })
    }

    private var choices: [(FanPreset?, String)] { FanPreset.allCases.map { (Optional($0), $0.rawValue) } }

    var body: some View {
        // No fixed title width: "Fan" is short, and the room keeps the RPM whole beside the fitted segments.
        SamLinearControlRow("Fan", systemImage: SidebarGlyph.fan, status: status, titleWidth: nil) {
            HStack(spacing: SamLinearMetrics.rowGap) {
                setup
                if let cpuCelsius { CPUThermometer(celsius: cpuCelsius, name: inputName) }
                SamLinearSegmented(choices: choices, selection: shownSelection, accessibilityLabel: "Fan preset",
                                       sizing: .snug, isChoiceEnabled: { $0.map(isChoiceEnabled) ?? false || $0 == requested })
                    .onChange(of: selection) { requested = nil }
                    .task(id: requested) {
                        // A command that fails never reports back, so the pill returns to the real state.
                        guard requested != nil else { return }
                        try? await Task.sleep(for: .seconds(3))
                        requested = nil
                    }
                    .help("Auto follows macOS. Curve follows the pick on the Fan page, full speed at an 80 °C CPU average. Max runs fans at their hardware maximum.")
            }
        }
    }
}

/// A thermometer tinted by `CPUHeat`: gray while the CPU is at normal temperatures, then yellow, orange, and red.
/// A click opens the reading in a popover, since a tooltip needs a hover dwell.
struct CPUThermometer: View {
    let celsius: Int
    var name = FanInput.cpuName

    @State private var showsReading = false
    @Environment(\.samIsVisible) private var isVisible

    private var reading: String { CPUHeat.help(celsius, name: name) }

    var body: some View {
        Button { showsReading.toggle() } label: {
            Image(systemName: "thermometer.medium")
                .font(.system(size: SamLinearMetrics.rowStatusGlyph))
                .foregroundStyle(Self.color(CPUHeat(celsius: Double(celsius))))
                .frame(width: SamLinearMetrics.segment.height, height: SamLinearMetrics.segment.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .pointerStyle(.link)
        .help(reading)
        .accessibilityLabel(reading)
        .accessibilityIdentifier("fan-control.thermometer")
        .samPopover(isPresented: $showsReading) {
            Text(reading)
                .linearText(SamLinearMetrics.control, weight: .medium, color: SamLinearColor.secondary)
                .padding(SamLinearMetrics.appletRowPadding)
        }
        .onChange(of: isVisible) { if !isVisible { showsReading = false } }
    }

    static func color(_ heat: CPUHeat) -> Color {
        switch heat {
        case .normal: SamLinearColor.panelMuted
        case .warm: SamLinearColor.temperatureWarm
        case .hot: SamLinearColor.temperatureHot
        case .veryHot: SamLinearColor.temperatureVeryHot
        case .nearLimit: SamLinearColor.temperatureCritical
        }
    }
}
#endif
