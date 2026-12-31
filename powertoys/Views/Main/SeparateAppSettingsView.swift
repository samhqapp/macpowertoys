import SamUI
import SwiftUI

/// The settings page of a separate app, drawn from the data the app saved. See `SeparateAppPage`.
struct SeparateAppSettingsView: View {
    let toolID: String
    @State private var apps = SeparateApps.shared
    @State private var asked: (row: SeparateAppPage.Row, confirmation: SeparateAppPage.Confirmation)?

    static func anchor(_ section: String) -> String { "separate.\(section)" }

    var body: some View {
        if let tool = apps.tool(toolID) {
            VStack(alignment: .leading, spacing: SamLinearEditorialMetrics.blockGap) {
                if let page = tool.page {
                    ForEach(page.sections) { section in
                        VStack(alignment: .leading, spacing: SamLinearEditorialMetrics.blockGap) {
                            if let chart = section.chart { SeparateAppChartView(tool: tool, chart: chart) }
                            if !section.rows.isEmpty {
                                SamLinearAppletSection(section.title) {
                                    ForEach(section.rows) { row in line(row).accessibilityIdentifier("separate.\(toolID).\(row.id)") }
                                }
                            }
                        }
                        .id(Self.anchor(section.id))
                    }
                } else {
                    SamLinearAppletSection("Settings") {
                        SamLinearAppletRow("Not loaded yet", detail: "\(tool.name) shows its settings here after it has started once.") {
                            Button("Start") { Task { try? await apps.setRunning(true, tool) } }.buttonStyle(SamLinearButtonStyle(.push))
                        }
                    }
                }
            }
            .confirmationDialog(asked?.confirmation.title ?? "", isPresented: Binding(get: { asked != nil }, set: { if !$0 { asked = nil } }),
                                titleVisibility: .visible, presenting: asked) { asked in
                Button(asked.confirmation.button, role: .destructive) { apps.send(asked.confirmation.value, row: asked.row.id, tool: toolID) }
            } message: { Text($0.confirmation.message) }
        }
    }

    @ViewBuilder private func line(_ row: SeparateAppPage.Row) -> some View {
        let symbol = row.symbol.isEmpty ? nil : row.symbol
        if let step = row.step, case .number(let number, let minimum, let maximum, let unit) = row.control, minimum < maximum {
            let value = current(row, String(number))
            SamLinearAppletSliderRow(row.title, value: Binding(get: { Double(value.wrappedValue) ?? Double(number) }, set: { value.wrappedValue = String(Int($0.rounded())) }),
                                     in: Double(minimum)...Double(maximum), step: Double(step), systemImage: symbol) {
                let text = "\(Int($0.rounded()))"
                return unit == "%" ? text + unit : text
            }
            .disabled(!row.isEnabled)
        } else {
            SamLinearAppletRow(row.title, detail: row.detail.isEmpty ? nil : row.detail, systemImage: symbol) {
                control(row).disabled(!row.isEnabled)
            }
        }
    }

    /// What the user picked last, until the app has saved it.
    private func current(_ row: SeparateAppPage.Row, _ saved: String) -> Binding<String> {
        Binding(get: { apps.changes[toolID]?[row.id]?.value ?? saved }, set: { value in
            if let confirmation = row.confirmation, confirmation.value == value, value != saved { asked = (row, confirmation) }
            else { apps.send(value, row: row.id, tool: toolID) }
        })
    }

    @ViewBuilder private func control(_ row: SeparateAppPage.Row) -> some View {
        switch row.control {
        case .toggle(let isOn):
            let value = current(row, String(isOn))
            Toggle(row.title, isOn: Binding(get: { value.wrappedValue == "true" }, set: { value.wrappedValue = String($0) }))
                .labelsHidden().toggleStyle(SamLinearSwitchStyle())
        case .choice(let selected, let choices):
            // Up to three short words fit beside the title; more go in a menu. The menu bar row looks the same on every page.
            if row.id == SeparateAppPage.menuBarID || (choices.count <= 3 && choices.map(\.title.count).reduce(0, +) <= 24) {
                SamLinearSegmented(choices: choices.map { ($0.id, $0.title) }, selection: current(row, selected), accessibilityLabel: row.title)
            } else {
                SamLinearSelect(choices: choices.map { ($0.id, $0.title) }, selection: current(row, selected),
                                accessibilityLabel: row.title, width: SamMetrics.wideControlColumn)
            }
        case .number(let number, let minimum, let maximum, let unit):
            let value = current(row, String(number))
            SamStepperField(row.title, value: Binding(get: { Int(value.wrappedValue) ?? number }, set: { value.wrappedValue = String($0) }),
                            in: minimum...max(minimum, maximum), unit: unit.isEmpty ? nil : unit).fixedSize()
        case .text(let text, let prompt):
            SamLinearTextField(prompt, text: current(row, text)).frame(width: SamMetrics.wideControlColumn)
        case .value(let text):
            Text(text).linearText(color: SamLinearColor.appletSecondary)
        case .button(let title):
            Button(title) { if let tool = apps.tool(toolID) { apps.press(row.id, tool: tool) } }.buttonStyle(SamLinearButtonStyle(.push))
        case .shortcut(let saved):
            let value = current(row, saved)
            ShortcutRecorderField(separate: .init(title: row.title, shortcut: GlobalShortcut(text: value.wrappedValue) ?? .unset) {
                value.wrappedValue = $0.text
            })
        }
    }
}
