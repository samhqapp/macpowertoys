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
                                isChoiceEnabled: { !display.isChanging && display.canSelect(FanPreset(rawValue: $0)) }) {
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

    private var setupButton: some View {
        FanProblemKey(label: !display.hasError ? "Set up fan control" : "Fan control issue", detail: detail) { showsSetup = true }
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
    private var presetBinding: Binding<String?> {
        Binding(
            get: { activePreset?.rawValue },
            set: { if let preset = $0.flatMap(FanPreset.init(rawValue:)), display.canSelect(preset) { service.select(preset) } }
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
#endif
