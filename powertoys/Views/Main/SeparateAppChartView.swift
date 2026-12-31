import SamUI
import SwiftUI

/// The chart of a separate app's page: the line the user shapes, what the app measures now, and the last five minutes of it.
struct SeparateAppChartView: View {
    let tool: SeparateAppTool
    let chart: SeparateAppPage.Chart
    @State private var apps = SeparateApps.shared
    @State private var reading: SeparateAppPage.Reading?
    @State private var history = CurveHistory.Samples()
    /// When the last reading came. Without one for three asks, the app does not run.
    @State private var lastReading = ContinuousClock.now
    @State private var isSilent = false
    @Environment(\.samIsVisible) private var isVisible

    /// The app's chart with what the user changed here and the app has not saved yet.
    private var shown: SeparateAppPage.Chart {
        let changes = apps.changes[tool.id] ?? [:]
        var chart = chart
        if let points = changes[chart.id].flatMap({ RisingLine.points($0.value) }) { chart.points = points }
        if let target = changes[chart.targetID].flatMap({ Double($0.value) }) { chart.target?.value = target }
        return chart
    }

    var body: some View {
        let shown = shown
        SamLinearAppletGroup {
            VStack(spacing: 0) {
                CurveEditor(chart: shown, reading: isSilent ? nil : reading) { send(String($0), chart.targetID) }
                    save: { send(RisingLine.text($0), chart.id) }
                    .padding(.top, 12)
                CurveCaptionRow(text: shown.caption) {
                    if let target = shown.target {
                        SamStepperField(target.title, value: Binding(get: { Int(target.value) }, set: { send(String($0), chart.targetID) }),
                                        in: Int(target.minimum)...Int(target.maximum), unit: shown.unit).fixedSize()
                    } else if let reset = shown.reset {
                        Button(reset) { send("", chart.resetID) }
                            .buttonStyle(SamLinearButtonStyle(.inlineDestructive)).focusEffectDisabled()
                            .disabled(!shown.canReset && apps.changes[tool.id]?[chart.id] == nil)
                    }
                }
            }
            if let levels = shown.levels, levels.count == 2 {
                CurveHistory(title: "Last 5 minutes", value: isSilent ? "" : reading?.amountText ?? "", samples: history,
                             range: min(levels[0], history.lowest)...max(levels[1], levels[0] + 1))
            }
        }
        .accessibilityIdentifier("separate.\(tool.id).chart")
        .task(id: isVisible) { if isVisible { await watch() } }
        .onReceive(DistributedNotificationCenter.default().publisher(for: SeparateAppPage.readingNotification, object: tool.bundleID as NSString)) { note in
            guard let text = note.userInfo?[SeparateAppPage.readingKey] as? String,
                  let next = try? JSONDecoder().decode(SeparateAppPage.Reading.self, from: Data(text.utf8)) else { return }
            reading = next
            lastReading = .now
            isSilent = false
            if let amount = next.amount { history.add(amount) }
        }
        if isSilent {
            SamLinearBanner(.info, title: "\(tool.name) is off", message: "Turn it on to see live readings here.") {
                Button("Turn On") { Task { try? await apps.setRunning(true, tool) } }.buttonStyle(SamLinearButtonStyle(.push))
            }
        } else if let problem = reading?.problem, !problem.isEmpty {
            SamLinearBanner(.warning, title: tool.name, message: problem) {
                if let fixID = chart.fixID { Button("Fix") { send("", fixID) }.buttonStyle(SamLinearButtonStyle(.push)) }
            }
        }
    }

    private func send(_ value: String, _ id: String) { apps.send(value, row: id, tool: tool.id) }

    /// Asks the app for readings while this page is on screen.
    private func watch() async {
        lastReading = .now
        while !Task.isCancelled {
            DistributedNotificationCenter.default().postNotificationName(SeparateAppPage.watchNotification, object: tool.bundleID, userInfo: nil,
                                                                         deliverImmediately: true)
            isSilent = !apps.isRunning(tool) || lastReading.duration(to: .now) > .seconds(SeparateAppPage.watchInterval * 3)
            try? await Task.sleep(for: .seconds(SeparateAppPage.watchInterval))
        }
    }
}
