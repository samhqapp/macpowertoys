import SamUI
import SwiftUI

/// The first open of each panel tab after launch counts numbers up, grows bars, and draws charts in; later opens
/// show values as is (DESIGN.md "Panel motion").
struct MainPanelReveal: ViewModifier {
    @MainActor static var pending: Set<String> = Set(TrayTab.allCases.map(\.panelID))
    let tab: TrayTab
    @State private var reveal: Double
    @Environment(\.samIsVisible) private var isVisible

    init(_ tab: TrayTab) {
        self.tab = tab
        _reveal = State(initialValue: Self.pending.contains(tab.panelID) && !SamMotion.reducesMotion ? 0 : 1)
    }

    func body(content: Content) -> some View {
        content
            .environment(\.samLinearReveal, reveal)
            .onChange(of: isVisible, initial: true) {
                guard isVisible, reveal < 1 else { return }
                Self.pending.remove(tab.panelID)
                withAnimation(SamMotion.animation(SamMotion.panelReveal)) { reveal = 1 }
            }
    }
}

/// The combined panel's Home: the Awake card and the joined action bar. The Fans app adds the metric bento, the Fan
/// row and the top processes.
struct TrayHomeView: View {
    static let owner = "main-tray-home"
    let toolIDs: [String]
    #if MPT_EXTRAS
    @State private var taskManager: MainPanelTaskManager?
    @Environment(\.samIsVisible) private var isVisible
    #endif

    var body: some View {
        #if MPT_EXTRAS
        if FanPageView.isAvailable { metrics } else { tools }
        #else
        tools
        #endif
    }

    #if MPT_EXTRAS
    private var metrics: some View {
        MainPanelHomeContent(readings: MainPanelReadingsModel.shared.readings,
                             processes: MainPanelProcessDisplay.rows(MenuPanelTopProcesses.shared),
                             actions: actions, taskManager: taskManager) {
            MainPanelControlCard(showsAwake: toolIDs.contains("awake"))
        }
        .modifier(MainPanelReveal(.home))
        .background { MainPanelReadingsFeed(model: .shared) }
        .task(id: isVisible) { if isVisible { taskManager = .installed() } }
        .modifier(MenuPanelProcessRefresh())
        .modifier(MenuPanelMetricSampling(owner: Self.owner))
    }
    #endif

    private var tools: some View {
        MainPanelToolsHome(showsAwake: toolIDs.contains("awake"), actions: actions).modifier(MainPanelReveal(.home))
    }

    private var actions: [SamLinearAction] {
        let items: [(id: String, title: String, action: ToolActionID)] = [
            ("color-picker", "Pick Color", .colorPickerPick),
            ("text-extractor", "Extract Text", .textExtractorCapture),
            ("ruler", "Ruler", .rulerOpen),
        ]
        return items.filter { toolIDs.contains($0.id) }.map { item in
            SamLinearAction(item.title, systemImage: ToolGlyph(rawValue: item.id)?.symbol ?? "circle",
                                id: "tray.action.\(item.id)") {
                ToolActionRouter.shared.execute(ToolActionRequest(action: item.action))
            }
        }
    }
}

/// Home without the metric tiles, from prepared values only.
struct MainPanelToolsHome: View {
    let showsAwake: Bool
    let actions: [SamLinearAction]

    var body: some View {
        VStack(alignment: .leading, spacing: TrayPopoverLayout.style.blockGap) {
            if showsAwake { AwakeTrayRow() }
            if !actions.isEmpty { SamLinearActionBar(actions) }
            if !showsAwake && actions.isEmpty {
                Text("Turn on Awake, Color Picker, Ruler or Text Extractor to use them here.")
                    .linearText(SamLinearMetrics.control, color: SamLinearColor.secondary)
            }
        }
    }
}

/// A running sleep timer, so the panel never shows Awake on while the Mac is about to sleep.
struct MainPanelSleepTimerRow: View {
    var service = SleepTimerService.shared

    var body: some View {
        if service.deadline != nil {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                SamLinearControlRow("Sleep timer", systemImage: "timer",
                                    status: "Sleeps in \(AwakeService.duration(service.remaining(at: context.date) ?? 0))",
                                    titleWidth: nil) {
                    Button("Cancel") { service.cancel() }
                        .buttonStyle(SamLinearKeyButtonStyle.compact)
                        .accessibilityIdentifier("awake.sleep-timer.panel-cancel")
                }
            }
        }
    }
}

/// The Awake switch row. On keeps the Mac awake with no end time; the Awake applet sets timed modes.
struct MainPanelAwakeRow: View {
    @Binding var isOn: Bool
    let status: String

    var body: some View {
        SamLinearControlRow("Awake", systemImage: ToolGlyph.awake.symbol, status: status) {
            Toggle("Awake", isOn: $isOn)
                .toggleStyle(SamLinearSwitchStyle())
                .accessibilityIdentifier("awake.toggle")
        }
    }
}

/// Set by the Awake page tile; the Awake row shows its mark once after the panel opens.
@MainActor @Observable
final class MainPanelAwakeMark {
    static let shared = MainPanelAwakeMark()
    var pending = false
}

struct MainPanelAwakeControl: View {
    @Bindable private var mark = MainPanelAwakeMark.shared

    var body: some View {
        let service = AwakeService.shared
        MainPanelAwakeRow(isOn: Binding(get: { service.configuration.mode != .passive },
                                        set: { service.setMode($0 ? .indefinite : .passive) }),
                          status: service.panelStatus)
            .samLinearRowMark(pending: $mark.pending)
    }
}

struct AwakeTrayRow: View {
    @State private var service = AwakeService.shared

    private var quickMode: Binding<AwakeQuickMode?> {
        Binding(
            get: {
                let mode = AwakeQuickMode(configuration: service.configuration)
                return mode == .custom ? nil : mode
            },
            set: { mode in
                guard let mode else { return }
                switch mode {
                case .off: service.setMode(.passive)
                case .thirtyMinutes: service.setMode(.timed, duration: 30 * 60)
                case .oneHour: service.setMode(.timed, duration: 60 * 60)
                case .indefinite: service.setMode(.indefinite)
                case .custom: break
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: TrayPopoverLayout.style.blockGap) {
            SamLinearList(style: .panel) {
                SamLinearControlRow("Awake", systemImage: ToolGlyph.awake.symbol, status: service.panelStatus) {
                    SamLinearSegmented(
                        choices: [
                            (AwakeQuickMode?.some(.off), "Off"),
                            (AwakeQuickMode?.some(.thirtyMinutes), "30 min"),
                            (AwakeQuickMode?.some(.oneHour), "1 h"),
                            (AwakeQuickMode?.some(.indefinite), "∞"),
                        ],
                        selection: quickMode,
                        accessibilityLabel: "Awake duration",
                        sizing: .snug
                    )
                }
                MainPanelSleepTimerRow()
                SamLinearControlRow("Keep display on", systemImage: "display", titleWidth: nil) {
                    Toggle("Keep display on", isOn: Binding(
                        get: { service.configuration.keepDisplayOn },
                        set: service.setKeepDisplayOn
                    ))
                    .toggleStyle(SamLinearSwitchStyle())
                    .accessibilityIdentifier("awake.keep-display-on")
                }
            }
            if let assertionError = service.assertionError {
                SamLinearBanner(.warning, title: assertionError)
            }
        }
    }
}
