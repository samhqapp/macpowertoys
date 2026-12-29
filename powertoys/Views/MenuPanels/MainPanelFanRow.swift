import SamUI
import SwiftUI

/// The Fan row: RPM, the CPU thermometer, and the Auto, Curve, Max control. Curve follows the Fan page pick.
/// Only a click on a choice changes `selection`. It holds texts only, so MacPowerToys can draw it for the Fans app.
struct MainPanelFanRow<Setup: View>: View {
    let status: String
    var cpuCelsius: Int?
    var inputName = "CPU avg"
    var choices = ["Auto", "Curve", "Max"].map { ($0, $0) }
    @Binding var selection: String?
    let isChoiceEnabled: (String) -> Bool
    @ViewBuilder let setup: Setup
    /// The clicked choice, shown at once while the helper applies it; cleared when the service reports back.
    @State private var requested: String?

    private var shownSelection: Binding<String?> {
        Binding(get: { requested ?? selection }, set: { requested = $0; selection = $0 })
    }

    var body: some View {
        // No fixed title width: "Fan" is short, and the room keeps the RPM whole beside the fitted segments.
        SamLinearControlRow("Fan", systemImage: SidebarGlyph.fan, status: status, titleWidth: nil) {
            HStack(spacing: SamLinearMetrics.rowGap) {
                setup
                if let cpuCelsius { CPUThermometer(celsius: cpuCelsius, name: inputName) }
                SamLinearSegmented(choices: choices.map { (Optional($0.0), $0.1) }, selection: shownSelection, accessibilityLabel: "Fan preset",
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

/// The Fan row's place on a Mac without fans: "Temperature" left, the CPU average right, since there are no buttons.
struct MainPanelTemperatureRow: View {
    let reading: String

    var body: some View {
        SamLinearControlRow("Temperature", systemImage: "thermometer.medium", titleWidth: nil) {
            Text(reading).linearText(SamLinearMetrics.caption, color: SamLinearColor.panelMuted).lineLimit(1).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

/// A thermometer tinted by `CPUHeat`: gray while the CPU is at normal temperatures, then yellow, orange, and red.
/// A click opens the reading in a popover, since a tooltip needs a hover dwell.
struct CPUThermometer: View {
    let celsius: Int
    let name: String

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
        .samLinkPointer()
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

/// The warning key of the Fan row, 0.5 pt lower than its box so its ink sits on the "Fan" capitals.
struct FanProblemKey: View {
    let label: String
    let detail: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: SamLinearMetrics.caption))
                .foregroundStyle(SamColor.warn)
                .offset(y: 0.5)
                .frame(width: SamLinearMetrics.segment.height + 4, height: SamLinearMetrics.segment.height + 4)
        }
        .buttonStyle(SamLinearButtonStyle())
        .accessibilityLabel(label)
        .accessibilityHint(detail)
        .accessibilityIdentifier("fan-control.setup")
        .help(detail)
    }
}

/// The last reading of the Fans app, kept while the panel is closed, so the next open does not start with a dash.
@MainActor @Observable
final class SeparateFanReading {
    static let shared = SeparateFanReading()
    var last: SeparateAppPage.Reading?
}

/// The Fan row for the Fans app while its icon is in the MacPowerToys menu. The app sends the readings and applies the
/// choice, see `SeparateAppPage`.
struct SeparateFanRow: View {
    static let toolID = "fan"
    private static let runID = "fan.run"

    let tool: SeparateAppTool
    @State private var apps = SeparateApps.shared
    @State private var model = SeparateFanReading.shared
    @State private var showsProblem = false
    @Environment(\.samIsVisible) private var isVisible

    private var run: SeparateAppPage.Row? { tool.page?.sections.lazy.flatMap(\.rows).first { $0.id == Self.runID } }
    private var fixID: String? { tool.page?.sections.lazy.compactMap(\.chart).first?.fixID }

    var body: some View {
        Group {
            if !apps.isRunning(tool) {
                SamLinearControlRow("Fan", systemImage: SidebarGlyph.fan, status: "Off", titleWidth: nil) {
                    Button("Turn On") { apps.start(tool) }.buttonStyle(SamLinearKeyButtonStyle.compact)
                }
            } else if let run, case .choice(let saved, let choices) = run.control {
                MainPanelFanRow(status: model.last?.amountText ?? "— RPM", cpuCelsius: model.last?.x.map { Int($0.rounded()) },
                                inputName: model.last?.title ?? "CPU avg", choices: choices.map { ($0.id, $0.title) },
                                selection: Binding(get: { apps.changes[tool.id]?[run.id]?.value ?? saved },
                                                   set: { if let picked = $0 { apps.send(picked, row: run.id, tool: tool.id) } }),
                                isChoiceEnabled: { _ in run.isEnabled }) {
                    if let problem = model.last?.problem, !problem.isEmpty {
                        FanProblemKey(label: "\(tool.name) needs attention", detail: problem) { showsProblem = true }
                            .samPopover(isPresented: $showsProblem) { popover(problem) }
                    }
                }
            } else {
                MainPanelTemperatureRow(reading: model.last?.x.map { CPUHeat.help(Int($0.rounded()), name: model.last?.title ?? "CPU avg") } ?? "—")
            }
        }
        .contextMenu { Button("\(tool.name) Settings…") { ToolActionRouter.shared.openFromPanel(toolID: tool.id) } }
        .accessibilityIdentifier("tray.separate.\(tool.id)")
        .task(id: isVisible) { if isVisible { await watch() } else { showsProblem = false } }
        .onReceive(DistributedNotificationCenter.default().publisher(for: SeparateAppPage.readingNotification, object: tool.bundleID as NSString)) { note in
            guard isVisible, let text = note.userInfo?[SeparateAppPage.readingKey] as? String,
                  let next = try? JSONDecoder().decode(SeparateAppPage.Reading.self, from: Data(text.utf8)), next != model.last else { return }
            model.last = next
        }
    }

    /// Asks for readings only while the row is on screen. The app stops its sensors soon after the asking stops.
    private func watch() async {
        while !Task.isCancelled {
            DistributedNotificationCenter.default().postNotificationName(SeparateAppPage.watchNotification, object: tool.bundleID, userInfo: nil,
                                                                         deliverImmediately: true)
            try? await Task.sleep(for: .seconds(SeparateAppPage.watchInterval))
        }
    }

    private func popover(_ problem: String) -> some View {
        VStack(alignment: .leading, spacing: SamLinearMetrics.appletRowGap) {
            Label(tool.name, systemImage: SidebarGlyph.fan).linearText(SamLinearMetrics.body, weight: .semibold)
            Text(problem).linearText(SamLinearMetrics.caption, color: SamLinearColor.secondary).fixedSize(horizontal: false, vertical: true)
            if let fixID {
                Button("Fix") {
                    showsProblem = false
                    apps.press(fixID, tool: tool)
                }
                .buttonStyle(SamLinearButtonStyle(.pushProminent))
            }
        }
        .padding(SamLinearMetrics.appletRowPadding)
        .frame(width: AttentionBell.listWidth, alignment: .leading)
        .samAppAppearance()
    }
}
