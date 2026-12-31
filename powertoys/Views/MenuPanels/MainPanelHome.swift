import SamUI
import SwiftUI

/// The first open of each panel tab after launch counts numbers up, grows bars, and draws charts in; later opens
/// show values as is.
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

/// The combined panel's Home: the metric bento, the Awake card, the top processes and the joined action bar. The bento
/// needs no permission. macOS has none for the process list either, so the user allows it here first.
struct TrayHomeView: View {
    static let owner = "main-tray-home"
    static let processesKey = "tray.topProcesses"
    let toolIDs: [String]
    @AppStorage(Self.processesKey) private var showsProcesses = false
    @State private var taskManager: MainPanelTaskManager?
    @Environment(\.samIsVisible) private var isVisible

    var body: some View {
        #if MPT_EXTRAS
        // Fans is only the fans; System Control and MacPowerToys have the readings.
        if Companion.isActive {
            ProPackage.gate(FanPageView.pageID, panel: true, AnyView(SamLinearList(style: .panel) { MainPanelFanControl() }))
        } else { metrics }
        #else
        metrics
        #endif
    }

    private var metrics: some View {
        VStack(spacing: TrayPopoverLayout.style.blockGap) {
            MainPanelHomeContent(readings: nil,
                                 processes: showsProcesses ? MainPanelProcessDisplay.rows(MenuPanelTopProcesses.shared) : [],
                                 actions: actions, taskManager: taskManager,
                                 allowProcesses: showsProcesses ? nil : { showsProcesses = true },
                                 hideProcesses: { showsProcesses = false }, rows: rows)
            if toolIDs.contains("awake") { AwakeErrorBanner() }
        }
        .modifier(MainPanelReveal(.home))
        .background { MainPanelReadingsFeed(model: .shared) }
        .task(id: isVisible) { if isVisible { taskManager = .installed() } }
        .modifier(MenuPanelProcessRefresh(allowed: showsProcesses))
        .modifier(MenuPanelMetricSampling(owner: Self.owner))
    }

    /// The Fan row, the Awake row, and a row for each other separate app in the combined menu.
    private var rows: [HomePart] {
        let awake = toolIDs.contains("awake") ? [HomePart("awake", name: "Awake", isRow: true) { AwakeControlRow() }] : []
        #if MPT_EXTRAS
        return [HomePart("fan", name: "Fan", isRow: true) { MainPanelFanControl() }] + awake
        #else
        let apps = CombinedMenuApps.rows(SeparateApps.shared.tools)
        let fan = apps.filter { $0.id == SeparateFanRow.toolID }.map { tool in
            HomePart(tool.id, name: "Fan", isRow: true) { SeparateFanRow(tool: tool) }
        }
        let others = apps.filter { $0.id != SeparateFanRow.toolID }.map { tool in
            HomePart("separate.\(tool.id)", name: tool.name, isRow: true) { SeparateAppMenuRow(tool: tool) }
        }
        return fan + awake + others
        #endif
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

/// A running sleep timer, so the panel never shows Awake on while the Mac is about to sleep.
struct MainPanelSleepTimerRow: View {
    @Environment(\.samIsVisible) private var visible
    var service = SleepTimerService.shared

    var body: some View {
        if service.deadline != nil {
            TimelineView(.animation(minimumInterval: 1, paused: !visible)) { context in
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

/// Set by the Awake page tile; the Awake row shows its mark once after the panel opens.
@MainActor @Observable
final class MainPanelAwakeMark {
    static let shared = MainPanelAwakeMark()
    var pending = false
}

/// Awake's own menu bar panel. "Keep display on" is on the Awake page.
struct AwakeTrayRow: View {
    var body: some View {
        VStack(alignment: .leading, spacing: TrayPopoverLayout.style.blockGap) {
            SamLinearList(style: .panel) { AwakeControlRow() }
            AwakeErrorBanner()
        }
    }
}

struct AwakeErrorBanner: View {
    var body: some View {
        if let error = AwakeService.shared.assertionError { SamLinearBanner(.warning, title: error) }
    }
}

/// The Awake row with its times, and the sleep timer under it while one runs.
struct AwakeControlRow: View {
    @Environment(\.samIsVisible) private var visible
    @State private var service = AwakeService.shared
    @Bindable private var mark = MainPanelAwakeMark.shared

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
        VStack(spacing: 0) {
            TimelineView(.animation(minimumInterval: 1, paused: !visible || service.configuration.expiresAt == nil)) { _ in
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
            }
            .samLinearRowMark(pending: $mark.pending)
            MainPanelSleepTimerRow()
        }
    }
}
