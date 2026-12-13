import IOKit
import IOKit.ps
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

/// The combined panel's Home (DESIGN.md v15): the metric bento, the Fan and Awake card, the top processes,
/// and the joined action bar. 1 s sampling and the process refresh run only while Home is visible.
struct TrayHomeView: View {
    static let owner = "main-tray-home"
    let toolIDs: [String]
    @State private var taskManager: MainPanelTaskManager?
    @Environment(\.samIsVisible) private var isVisible

    var body: some View {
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

/// The Home layout from prepared values only, so tests can render it with fixed data.
struct MainPanelHomeContent<Controls: View>: View {
    let readings: MainPanelReadings
    let processes: [MainPanelProcessDisplay]
    let actions: [SamLinearAction]
    var taskManager: MainPanelTaskManager?
    @ViewBuilder let controls: Controls
    /// Tracked by PID: rows reorder on every refresh.
    @State private var selectedPID: Int32?
    @Environment(\.samIsVisible) private var isVisible

    var body: some View {
        VStack(alignment: .leading, spacing: TrayPopoverLayout.style.blockGap) {
            MainPanelBento(readings: readings)
            controls
            VStack(spacing: 0) {
                SamLinearPanelHeader.processes()
                SamLinearList(style: .panel) {
                    ForEach(0..<MainPanelProcessDisplay.rowCount, id: \.self) { index in
                        if index < processes.count {
                            processRow(processes[index])
                        } else {
                            Color.clear.frame(height: SamLinearMetrics.processRow)
                        }
                    }
                }
            }
            if !actions.isEmpty { SamLinearActionBar(actions) }
        }
        .onChange(of: processes.map(\.pid)) { _, pids in
            if let selectedPID, !pids.contains(selectedPID) { self.selectedPID = nil }
        }
        .onChange(of: isVisible) { _, visible in if !visible { selectedPID = nil } }
    }

    private func processRow(_ row: MainPanelProcessDisplay) -> some View {
        Button { selectedPID = row.pid } label: {
            SamLinearProcessRow(row.name, icon: row.icon, cpu: row.cpu, memory: row.memory, selected: row.pid == selectedPID)
        }
        .buttonStyle(SamLinearPlainRowStyle())
        .contextMenu {
            Button("Quit Process…") { MainPanelProcessQuit.confirm(name: row.name, pid: row.pid, started: row.started) }
            if let taskManager {
                Button(taskManager.menuTitle) {
                    MainMenuBarController.shared.closePanel()
                    taskManager.open()
                }
            } else {
                Button("Get Task Manager…") {
                    MainMenuBarController.shared.closePanel()
                    ToolActionRouter.shared.open(toolID: AppsBySamView.pageID)
                }
            }
        }
    }
}

/// One top-process row as the panel draws it. Rows hold their slot while the first reading loads.
struct MainPanelProcessDisplay {
    static let rowCount = 5
    let name: String
    let icon: Image?
    let cpu: String
    let memory: String
    var pid: Int32 = 0
    var started: UInt64 = 0

    static func rows(_ model: MenuPanelTopProcesses) -> [Self] {
        model.rows.prefix(rowCount).map { row in
            Self(name: row.displayName, icon: row.appBundlePath.flatMap { model.icons.images[$0] }.map(Image.init(nsImage:)),
                 cpu: row.cpuValueText, memory: row.memoryText, pid: row.process.pid, started: row.process.started)
        }
    }
}

/// Home samples every second while visible. While the panel exists but Home is hidden, a background owner
/// samples every 5 seconds, so the charts open with up to 5 minutes of history.
struct MenuPanelMetricSampling: ViewModifier {
    static let metrics: Set<SystemMonitorMetric> = {
        let hardware = MainPanelHardware.current
        return Set<SystemMonitorMetric>([.cpu, .memory, .disk, .network])
            .union(hardware.hasGPU ? [.gpu] : []).union(hardware.hasBattery ? [.battery] : [])
    }()
    static let backgroundOwner = "main-panel-background"
    static let backgroundInterval: TimeInterval = 5

    static func setBackground(_ enabled: Bool) {
        if enabled {
            SystemMonitorService.shared.startDetailed(owner: backgroundOwner, metrics: metrics, interval: backgroundInterval)
        } else {
            SystemMonitorService.shared.stopDetailed(owner: backgroundOwner)
        }
    }

    let owner: String
    @Environment(\.samIsVisible) private var isVisible

    func body(content: Content) -> some View {
        content
            .onChange(of: isVisible, initial: true) {
                if isVisible {
                    SystemMonitorService.shared.startDetailed(owner: owner, metrics: Self.metrics)
                } else {
                    SystemMonitorService.shared.stopDetailed(owner: owner)
                }
            }
            .onDisappear { SystemMonitorService.shared.stopDetailed(owner: owner) }
    }
}

/// Formats each new sample off the main thread. Samples arrive once a second, under the 4 per second UI limit.
/// Hidden Home reads no sample, so background samples never wake the view.
private struct MainPanelReadingsFeed: View {
    let model: MainPanelReadingsModel
    @Environment(\.samIsVisible) private var isVisible

    var body: some View {
        let service = SystemMonitorService.shared
        Color.clear.task(id: isVisible ? service.snapshot?.id : nil) {
            guard isVisible, let sample = service.snapshot else { return }
            let history = service.history
            let hardware = MainPanelHardware.current
            let previous = model.readings
            let prepared = await Task.detached(priority: .userInitiated) {
                MainPanelReadings(sample: sample, history: history, hardware: hardware, previous: previous)
            }.value
            guard !Task.isCancelled, prepared != model.readings else { return }
            model.readings = prepared
        }
    }
}

/// Home's readings outlive the view tree, so the opener formats the newest background sample before the first
/// frame. Without this, a panel closed for minutes showed its old values, then jumped (or empty tiles, then filled).
@Observable
final class MainPanelReadingsModel {
    static let shared = MainPanelReadingsModel()
    var readings = MainPanelReadings(hardware: .current)

    func prepareForOpening() {
        let service = SystemMonitorService.shared
        guard let sample = service.snapshot else { return }
        let prepared = MainPanelReadings(sample: sample, history: service.history, hardware: .current, previous: readings)
        if prepared != readings { readings = prepared }
    }
}

/// Hardware the Home tiles need, probed once per launch so the layout never changes after the first frame.
nonisolated struct MainPanelHardware: Equatable, Sendable {
    var hasBattery: Bool
    var hasGPU: Bool
    var cores: Int
    var chip: String?

    static let current = MainPanelHardware(hasBattery: probeBattery(), hasGPU: probeGPU(),
                                           cores: ProcessInfo.processInfo.activeProcessorCount, chip: probeChip())

    private static func probeBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        return sources.contains { source in
            let values = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
            return values?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
        }
    }

    private static func probeGPU() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        let statistics = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [String: Any]
        return ["Device Utilization %", "GPU Core Utilization", "GPU Activity(%)", "GPU Busy"]
            .contains { statistics?[$0] is NSNumber }
    }

    private static func probeChip() -> String? {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &bytes, &size, nil, 0) == 0 else { return nil }
        let name = String(cString: bytes)
        return name.hasPrefix("Apple") ? name : nil
    }
}

/// Every Home text and chart value, prepared off the main thread. A missing reading shows a dash.
nonisolated struct MainPanelReadings: Equatable, Sendable {
    static let historySeconds = 60
    static let dash = "—"

    var hasBattery: Bool
    var hasGPU: Bool
    var cores: String
    var cpu = MainPanelReadings.dash, cpuUser = MainPanelReadings.dash, cpuSystem = MainPanelReadings.dash
    var cpuHistory: [Double] = [], cpuRange: ClosedRange<Double> = 0...10
    var gpu = MainPanelReadings.dash, gpuName: String
    var gpuHistory: [Double] = [], gpuRange: ClosedRange<Double> = 0...10
    var memory = MainPanelReadings.dash, memoryUsed = "", memoryTotal = "", memoryFraction = 0.0
    var diskFree = MainPanelReadings.dash, diskFreeUnit = "GB free", diskUsed = "", diskFraction = 0.0
    var battery = MainPanelReadings.dash, batteryCaption = "", batteryFraction = 0.0, batterySymbol = "battery.100percent"
    var down = MainPanelReadings.dash, downUnit = "KB/s", up = MainPanelReadings.dash
    var downHistory: [Double] = [], upHistory: [Double] = [], networkRange: ClosedRange<Double> = 0...1_024

    init(hardware: MainPanelHardware) {
        hasBattery = hardware.hasBattery
        hasGPU = hardware.hasGPU
        cores = "\(hardware.cores) cores"
        gpuName = hardware.chip ?? ""
    }

    /// Charts draw eased samples on a ceiling that eases from `previous`; the text shows the raw current reading.
    init(sample: SystemMonitorSample, history: SystemMonitorHistory, hardware: MainPanelHardware, previous: Self? = nil) {
        self.init(hardware: hardware)
        cpu = Self.percent(sample.cpuUsage)
        cpuUser = Self.percent(sample.cpuDetails?.user)
        cpuSystem = Self.percent(sample.cpuDetails?.system)
        cpuHistory = Self.recent(history, .cpu, \.cpuUsage)
        cpuRange = Self.percentRange(cpuHistory, previous: previous?.cpuRange)
        gpu = Self.percent(sample.gpuUsage)
        gpuHistory = Self.recent(history, .gpu, \.gpuUsage)
        gpuRange = Self.percentRange(gpuHistory, previous: previous?.gpuRange)
        if let used = sample.memoryUsed, let total = sample.memoryTotal, total > 0 {
            memory = Self.percent(sample.memoryUsage)
            memoryUsed = ByteCountFormatter.string(fromByteCount: used, countStyle: .memory) + " used"
            memoryTotal = ByteCountFormatter.string(fromByteCount: total, countStyle: .memory)
            memoryFraction = Double(used) / Double(total)
        }
        if let used = sample.diskUsed, let total = sample.diskTotal, total > 0 {
            (diskFree, diskFreeUnit) = Self.split(TrayPopoverLayout.compactDiskBytes(max(0, total - used), fractionLength: 0))
            diskFreeUnit += " free"
            diskUsed = TrayPopoverLayout.compactDiskBytes(used, fractionLength: 0) + " used"
            diskFraction = Double(used) / Double(total)
        }
        if let percent = sample.batteryPercent {
            battery = "\(percent)"
            batteryFraction = Double(percent) / 100
            let charging = sample.batteryCharging == true
            // On a power adapter macOS can hold the charge, such as at 80%; that read "Charging" before.
            batteryCaption = charging ? "Charging"
                : sample.batteryDetails?.onACPower == true ? (percent >= 100 ? "Charged" : "Not charging")
                : sample.batteryDetails?.timeRemaining.map(Self.timeLeft) ?? "Estimating"
            batterySymbol = charging ? "battery.100percent.bolt"
                : "battery.\([0, 25, 50, 75, 100].min { abs($0 - percent) < abs($1 - percent) } ?? 100)percent"
        }
        if let download = sample.networkDownload { (down, downUnit) = Self.rate(download) }
        if let upload = sample.networkUpload { up = Self.rate(upload).0 + " " + Self.rate(upload).1 }
        downHistory = Self.recent(history, .network, \.networkDownload)
        upHistory = Self.recent(history, .network, \.networkUpload)
        networkRange = 0...SamChartSmoothing.ceiling(peak: Self.peak(downHistory + upHistory),
                                                         previous: previous?.networkRange.upperBound, minimum: 10_000)
    }

    static func percent(_ value: Double?) -> String {
        guard let value, value.isFinite else { return dash }
        return "\(Int(min(max(value, 0), 100).rounded()))"
    }

    /// Bytes per second as a decimal value and unit, such as `2.4` and `MB/s`. Three digits at most, such as `128`:
    /// the upload text `128.4 KB/s` did not fit beside the Network label and was cut to `128.4 K…`.
    static func rate(_ bytesPerSecond: Double) -> (String, String) {
        let bytes = Int64(max(0, bytesPerSecond).rounded())
        let text = TrayPopoverLayout.compactDiskBytes(bytes)
        let (value, unit) = split((Double(split(text).0) ?? 0) >= 100
                                  ? TrayPopoverLayout.compactDiskBytes(bytes, fractionLength: 0) : text)
        return (value, unit + "/s")
    }

    static func timeLeft(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        return String(format: "%d:%02d left", minutes / 60, minutes % 60)
    }

    /// A stable 5, 10, 20, 25, 50, or 100 percent top that never clips a sample and settles down slowly.
    static func percentRange(_ values: [Double], previous: ClosedRange<Double>? = nil) -> ClosedRange<Double> {
        0...SamChartSmoothing.ceiling(peak: peak(values), previous: previous?.upperBound, minimum: 5, maximum: 100)
    }

    private static func peak(_ values: [Double]) -> Double { values.filter(\.isFinite).max() ?? 0 }

    private static func split(_ text: String) -> (String, String) {
        let parts = text.split(separator: " ", maxSplits: 1).map(String.init)
        return (parts.first ?? dash, parts.count > 1 ? parts[1] : "")
    }

    /// The last 60 samples, eased over the whole kept history so a drawn point never changes. A missing reading
    /// stays a gap in its own slot instead of shifting later points left.
    private static func recent(_ history: SystemMonitorHistory, _ metric: SystemMonitorMetric,
                               _ value: KeyPath<SystemMonitorSample, Double?>) -> [Double] {
        let raw = history.samples(for: metric).map { $0[keyPath: value] ?? .nan }
        return Array(SamChartSmoothing.eased(raw).suffix(historySeconds))
    }
}

/// Fixed tile heights that keep both bento columns equal. A missing Battery or GPU tile gives its height to
/// the column's chart tile (CPU on the left, Network on the right), so the two columns still end on one line.
nonisolated struct MainPanelBentoLayout: Equatable {
    let cpu: CGFloat, cpuChart: CGFloat, network: CGFloat, networkChart: CGFloat, height: CGFloat

    init(hasBattery: Bool, hasGPU: Bool) {
        let style = TrayPopoverLayout.style
        let gap = style.bentoGap
        let left = style.tallTile + gap + SamLinearMetrics.shortTile
            + (hasBattery ? gap + SamLinearMetrics.shortTile : 0)
        let right = (hasGPU ? style.tile + gap : 0) + 2 * style.tile + gap
        height = max(left, right)
        cpu = style.tallTile + height - left
        cpuChart = SamLinearMetrics.tallChart + height - left
        network = style.tile + height - right
        networkChart = SamLinearMetrics.chart + height - right
    }
}

struct MainPanelBento: View {
    let readings: MainPanelReadings

    var body: some View {
        let layout = MainPanelBentoLayout(hasBattery: readings.hasBattery, hasGPU: readings.hasGPU)
        SamLinearBento(style: .instrument) {
            SamLinearTile(height: layout.cpu, chart: SamLinearChart(
                [SamLinearSeries(readings.cpuHistory, color: SamLinearColor.cpu)], range: readings.cpuRange,
                height: layout.cpuChart, slots: MainPanelReadings.historySeconds), tint: SamLinearColor.cpu) {
                SamLinearTileLabel("CPU", systemImage: "cpu", color: SamLinearColor.cpu, meta: readings.cores)
                SamLinearTileValue(readings.cpu, unit: "%", color: SamLinearColor.cpuText, pace: .cpu)
                SamLinearTileSplit([("User", readings.cpuUser, "%"), ("System", readings.cpuSystem, "%")])
            }
            SamLinearTile(height: SamLinearMetrics.shortTile, usage: SamLinearUsage(
                readings.diskFraction, color: SamLinearColor.disk, caption: readings.diskUsed, pace: .disk), tint: SamLinearColor.disk) {
                SamLinearTileLabel("Disk", systemImage: "internaldrive", color: SamLinearColor.disk) {
                    SamLinearInlineValue(readings.diskFree, unit: readings.diskFreeUnit, color: SamLinearColor.disk, pace: .disk)
                }
            }
            if readings.hasBattery {
                SamLinearTile(height: SamLinearMetrics.shortTile, usage: SamLinearUsage(
                    readings.batteryFraction, color: SamLinearColor.battery, caption: readings.batteryCaption, pace: .battery),
                    tint: SamLinearColor.battery) {
                    SamLinearTileLabel("Battery", systemImage: readings.batterySymbol, color: SamLinearColor.battery) {
                        SamLinearInlineValue(readings.battery, unit: "%", color: SamLinearColor.battery, pace: .battery)
                    }
                }
            }
        } trailing: {
            if readings.hasGPU {
                SamLinearTile(chart: SamLinearChart(
                    [SamLinearSeries(readings.gpuHistory, color: SamLinearColor.gpu)], range: readings.gpuRange,
                    slots: MainPanelReadings.historySeconds, order: 1), tint: SamLinearColor.gpu) {
                    SamLinearTileLabel("GPU", systemImage: "display", color: SamLinearColor.gpu, meta: readings.gpuName)
                    SamLinearTileValue(readings.gpu, unit: "%", color: SamLinearColor.gpu, pace: .gpu)
                }
            }
            SamLinearTile(usage: SamLinearUsage(readings.memoryFraction, color: SamLinearColor.memory),
                              tint: SamLinearColor.memory) {
                SamLinearTileLabel("Memory", systemImage: "memorychip", color: SamLinearColor.memory,
                                       meta: readings.memoryTotal)
                SamLinearTileValue(readings.memory, unit: "%", note: readings.memoryUsed, color: SamLinearColor.memory, pace: .memory)
            }
            SamLinearTile(height: layout.network, chart: SamLinearChart(
                [SamLinearSeries(readings.downHistory, color: SamLinearColor.networkDown),
                 SamLinearSeries(readings.upHistory, color: SamLinearColor.networkUp, filled: false)],
                range: readings.networkRange, height: layout.networkChart, slots: MainPanelReadings.historySeconds, order: 2),
                tint: SamLinearColor.networkDown) {
                SamLinearTileLabel("Network", systemImage: "network", color: SamLinearColor.networkDown) {
                    HStack(spacing: SamMetrics.spacing[0]) {
                        Image(systemName: "arrow.up").font(.system(size: SamLinearMetrics.rowStatusGlyph, weight: .medium))
                            .foregroundStyle(SamLinearColor.secondary).accessibilityHidden(true)
                        SamLinearNumberText(readings.up, pace: .network).font(.system(size: SamLinearMetrics.caption)).monospacedDigit()
                            .foregroundStyle(SamLinearColor.networkUp)
                    }
                    .accessibilityLabel("Upload \(readings.up)")
                }
                SamLinearTileValue(readings.down, unit: readings.downUnit,
                                       glyph: ("arrow.down", SamLinearColor.networkDown), color: SamLinearColor.networkDown, pace: .network)
            }
        }
    }
}

/// One card with the Fan row and the Awake row. A Mac without fans shows a Temperature row in the Fan row's place,
/// decided at launch, so the first frame already has it.
private struct MainPanelControlCard: View {
    let showsAwake: Bool

    var body: some View {
        SamLinearList(style: .panel) {
            if FanControlService.shared.hasNoFans {
                FanTemperatureRow(owner: TrayHomeView.owner)
            } else {
                FanControlView(owner: TrayHomeView.owner)
            }
            if showsAwake {
                MainPanelAwakeControl()
                MainPanelSleepTimerRow()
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

private struct MainPanelAwakeControl: View {
    @Bindable private var mark = MainPanelAwakeMark.shared

    var body: some View {
        let service = AwakeService.shared
        MainPanelAwakeRow(isOn: Binding(get: { service.configuration.mode != .passive },
                                        set: { service.setMode($0 ? .indefinite : .passive) }),
                          status: service.panelStatus)
            .samLinearRowMark(pending: $mark.pending)
    }
}

/// Top processes refresh only while Home is visible: a CPU baseline, a first reading 0.5 s later, then every 2 s.
enum MainPanelProcessCadence {
    static let baseline: Duration = .milliseconds(500)
    static let interval: Duration = .seconds(2)

    static func run(refresh: () async -> Void, sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async {
        await refresh()
        var delay = baseline
        while !Task.isCancelled {
            do { try await sleep(delay) } catch { return }
            guard !Task.isCancelled else { return }
            await refresh()
            delay = interval
        }
    }
}

/// Runs the top-process cadence while Home is visible; hiding, closing, or a tab change cancels it.
private struct MenuPanelProcessRefresh: ViewModifier {
    @Environment(\.samIsVisible) private var isVisible

    func body(content: Content) -> some View {
        content.task(id: isVisible) {
            guard isVisible else { return }
            await MainPanelProcessCadence.run {
                await MenuPanelTopProcesses.shared.refresh(limit: MainPanelProcessDisplay.rowCount)
            }
        }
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
