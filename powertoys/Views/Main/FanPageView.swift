#if MPT_EXTRAS
import SamUI
import SwiftUI

/// Fans as a Pro tool: the name, icon and price its license pages show. Its page is `FanPageView`.
struct FanTool: Tool {
    static let shared = FanTool()
    let id = FanPageView.pageID
    let name = FanPageView.title
    let description = "Fan speed, temperature and presets."
    let icon = "fan"
    let logoAsset = "FanLogo"
    let category = ToolCategory.system
    let manual = FanPageView.manual
}

/// The Fan page: the picked fan curve as one large chart. Drag a point to move it,
/// double-click a point to type exact values, double-click empty space to add a point.
struct FanPageView: View {
    static let pageID = "fan"
    static let title = "Fans"
    nonisolated static var isAvailable: Bool { Companion.shows("fan") }
    private static let owner = "fan-page"

    @State private var service = FanControlService.shared
    @AppStorage(FanCurve.storageKey) private var curveData: Data?
    @AppStorage(FanCurvePreset.storageKey) private var presetName: String?
    @AppStorage(FanHold.storageKey) private var holdCelsius: Double?
    @AppStorage(FanFixed.storageKey) private var fixedText: String?
    @AppStorage(FanFixed.sameKey) private var fixedSame = true
    @AppStorage(FanAlert.sensorKey) private var alertSensorName: String?
    @AppStorage(FanAlert.celsiusKey) private var alertCelsius = FanAlert.defaultCelsius
    @AppStorage(FanAlert.boostKey) private var alertBoost = true
    @AppStorage(FanAlert.enabledKey) private var alertEnabled = true
    @AppStorage(FanMonitor.menuBarKey) private var showsMenuBar = false
    @State private var howToOpen = false

    static let manual = [ToolManualSection(title: title, steps: [
        SamLinearChecklistStep("square.grid.2x2", "Pick a preset: Quiet, Balanced, Cool, Hold, or Custom."),
        SamLinearChecklistStep("hand.draw", "On Custom, drag the points to set your own curve. Double-click a point to type exact values."),
        SamLinearChecklistStep("plus.circle", "Right-click the line to add or remove a point."),
        SamLinearChecklistStep("thermometer.medium", "On Hold, drag the line or type 40-70 °C to pick the heat the fans keep."),
        SamLinearChecklistStep("cpu", "Under the chart, pick what the fans react to: Automatic, an average, any CPU or GPU core, a proximity sensor, the NAND, the battery, the palm rest, or the airflow. Type a name or an SMC key such as TC0P to search."),
        SamLinearChecklistStep("fan", "Drag a fan's slider to run it at one fixed speed. Pick a preset to go back."),
        SamLinearChecklistStep("bell", "Under Alerts, pick a sensor and a heat. You get one notification when it gets there. Turn off Alert when hot to stop it."),
        SamLinearChecklistStep("menubar.rectangle", "Turn on Show in the menu bar to see the temperature beside a fan icon."),
    ], notes: [
        "When the hottest core stays at 90 °C for 10 seconds, the fans run at full speed.",
        "Quit puts the fans back on Auto.",
    ])]

    private var preset: FanCurvePreset { FanCurvePreset(rawValue: presetName ?? "") ?? .custom }
    private var custom: FanCurve { curveData.flatMap { try? JSONDecoder().decode(FanCurve.self, from: $0) } ?? .standard }
    private var curve: FanCurve { preset.curve ?? custom }
    /// The target the chart shows: the user's Hold.
    private var hold: Double? { holdCelsius.map { min(max($0, FanHold.range.lowerBound), FanHold.range.upperBound) } }
    private var holdRange: String { "\(Int(FanHold.range.lowerBound))-\(Int(FanHold.range.upperBound)) °C" }
    private var display: FanControlPresentation { service.display }
    private var nowCelsius: Double? { display.cpuCelsius.map(Double.init) }
    private static let sensorMenuWidth: CGFloat = 300
    @State private var history = CurveHistory.Samples()
    private static let moreSensorsSection = "More sensors"

    /// The chart's big reading: the followed sensor, its °C, and the fans' RPM with their place on the chart's 0-100%.
    private var readout: FanReadout? {
        display.cpuCelsius.map { celsius in
            FanReadout(sensor: display.inputName, celsius: celsius,
                       detail: display.curvePercent.map { "\(display.rpm) · \($0)%" } ?? display.status)
        }
    }

    var body: some View {
        Group {
            if service.hasNoFans { temperatureBody } else { fanBody }
        }
        .transformEnvironment(\.samLinearControlLook) { if $0 == nil { $0 = .quietRaised } }
        .onAppear { service.start(owner: Self.owner) }
        .task {
            while !Task.isCancelled {
                if let rpm = service.display.averageRPM { history.add(rpm) }
                try? await Task.sleep(for: .seconds(SeparateAppPage.watchInterval))
            }
        }
        .onDisappear { service.stop(owner: Self.owner) }
        .accessibilityIdentifier("fan.page")
    }

    /// A Mac without fans (MacBook Air): one note, then the live CPU and GPU averages and the hottest core.
    private var temperatureBody: some View {
        let temperatures = service.display.temperatures
        return SamLinearEditorialBody {
            SamLinearToolHeader(Self.title, detail: "This Mac has no fans. Here is how warm the chip runs.") { size in
                FanPageIcon(size: size)
            } actions: { EmptyView() }
            SamLinearBanner(.info, title: "This Mac has no fans",
                            message: "It cools itself without fans. When it gets very hot, macOS slows the chip a little.") { EmptyView() }
            SamLinearAppletSection("Temperature") {
                SamLinearAppletRow("CPU average", value: FanControlPresentation.reading(temperatures?.cpu), systemImage: "cpu")
                SamLinearAppletRow("GPU average", value: FanControlPresentation.reading(temperatures?.gpu), systemImage: "display")
                SamLinearAppletRow("Hottest core", value: FanControlPresentation.reading(temperatures?.hottest, heat: false),
                                   systemImage: "thermometer.medium")
            }
        } footer: { EmptyView() }
    }

    private var fanBody: some View {
        SamLinearEditorialBody {
            SamLinearToolHeader(Self.title, detail: "Set how fast the fans spin as the CPU heats up.") { size in
                FanPageIcon(size: size)
            } actions: { EmptyView() }
            // The chart shows the saved mode, so the page must say when the fans do not follow it.
            ForEach(AttentionItem.current.filter { $0.id.hasPrefix("fan-") }) { item in
                SamLinearBanner(.warning, title: item.title, message: item.line) {
                    if let other = item.other {
                        Button(other.title, action: other.run).buttonStyle(SamLinearButtonStyle())
                    }
                    Button("Fix", action: item.fix).buttonStyle(SamLinearButtonStyle(.push))
                }
            }
            if display.ignoresPagePicks, FanControlService.savedPreset == .auto {
                SamLinearBanner(.info, title: "Fans are on Auto", message: "macOS runs the fans. Your pick on this page starts in Curve mode.") {
                    Button("Use Curve") { service.select(.curve) }.buttonStyle(SamLinearButtonStyle(.push))
                        .disabled(!display.canSelect(.curve))
                }
            }
            SamLinearAppletGroup {
                VStack(spacing: 0) {
                    if let fixed = FanFixed.parse(fixedText) {
                        FanCurveEditor(curve: FanChart.fixedCurve(fixed, ranges: service.fanRanges), nowCelsius: nowCelsius, readout: readout,
                                       rpmRange: display.rpmRange, isFixed: true) { _ in }
                            .padding(.top, 12)
                        CurveCaptionRow(text: "Each fan holds its own speed. Full speed from \(Int(FanCurve.lockedEnd.celsius)) °C is fixed.") {
                            EmptyView()
                        }
                    } else if let hold {
                        FanCurveEditor(curve: FanHold.displayCurve(target: hold), nowCelsius: nowCelsius, readout: readout,
                                       rpmRange: display.rpmRange, hold: hold, setHold: { FanHold.save($0) }) { _ in }
                            .padding(.top, 12)
                        CurveCaptionRow(text: "Keeps \(display.sensor.noun) near \(Int(hold)) °C. Drag the line or type \(holdRange).") {
                            SamStepperField("Hold at", value: Binding(get: { Int(hold) }, set: { FanHold.save(Double($0)) }),
                                                in: Int(FanHold.range.lowerBound)...Int(FanHold.range.upperBound), unit: "°C")
                                .fixedSize()
                        }
                    } else {
                        FanCurveEditor(curve: curve, nowCelsius: nowCelsius, readout: readout, rpmRange: display.rpmRange) { $0.save() }
                            .padding(.top, 12)
                        CurveCaptionRow(text: "Drag a point to change the curve. Full speed from \(Int(FanCurve.lockedEnd.celsius)) °C is fixed.") {
                            Button("Reset Curve") { FanCurve.standard.save() }
                                .buttonStyle(SamLinearButtonStyle(.inlineDestructive)).focusEffectDisabled()
                                .disabled(preset != .custom || curveData == nil)
                                .help("Go back to the standard curve")
                        }
                    }
                }
                if let range = display.rpmRange {
                    CurveHistory(title: "Last 5 minutes", value: display.rpm, samples: history,
                                 range: min(range.lowerBound, history.lowest)...range.upperBound)
                }
                SamLinearAppletRow("Fans react to", systemImage: "thermometer.medium") {
                    sensorSelect(display.sensor, label: "Fans react to") { service.select(sensor: $0) }
                }
                fixedRows
            }
            FanPresetCards(preset: preset, hold: holdCelsius == nil ? nil : hold, custom: custom, fixed: fixedText != nil)
            alertsSection
            SamLinearAppletGroup {
                SamLinearAppletRow("Show in the menu bar", detail: "CPU temperature beside the fan icon", systemImage: "menubar.rectangle") {
                    Toggle("Show in the menu bar", isOn: Binding(get: { showsMenuBar }, set: { FanMonitor.shared.setMenuBar($0) }))
                        .toggleStyle(SamLinearSwitchStyle())
                }
            }
        } footer: { ToolHowToUse(manual: Self.manual, isExpanded: $howToOpen) }
    }

    /// The heat alert. Off, the other rows stay as set but nothing is sent and no boost starts.
    private var alertsSection: some View {
        SamLinearAppletSection("Alerts") {
            SamLinearAppletRow("Alert when hot", detail: "One notification when the sensor gets there", systemImage: "bell.badge") {
                Toggle("Alert when hot", isOn: $alertEnabled).toggleStyle(SamLinearSwitchStyle())
                    .onChange(of: alertEnabled) { FanMonitor.shared.start() }
            }
            SamLinearAppletRow("Sensor", systemImage: "thermometer.medium") {
                sensorSelect(alertSensorName.flatMap(FanSensor.init(rawValue:)) ?? FanAlert().sensor,
                             label: "Alert sensor") { alertSensorName = $0.rawValue }
                    .disabled(!alertEnabled)
            }
            SamLinearAppletRow("Alert at", systemImage: "bell") {
                SamStepperField("Alert at", value: $alertCelsius, in: FanAlert.range, unit: "°C").fixedSize()
                    .disabled(!alertEnabled)
            }
            SamLinearAppletRow("Switch fans to Max", detail: "Until it is \(Int(FanAlert.cooler)) °C cooler", systemImage: "wind") {
                Toggle("Switch fans to Max", isOn: $alertBoost).toggleStyle(SamLinearSwitchStyle())
                    .disabled(!alertEnabled)
            }
        }
    }

    /// One slider per fan, each over its own F<n>Mn-F<n>Mx, then "Same speed for both". A drag turns Fixed on.
    @ViewBuilder private var fixedRows: some View {
        let ranges = service.fanRanges
        ForEach(ranges.indices, id: \.self) { index in
            SamLinearAppletSliderRow(Self.fanName(index, count: ranges.count), value: fixedBinding(index, ranges: ranges),
                                     in: ranges[index], step: 10, systemImage: "fan") { "\(Int($0.rounded()))" }
        }
        if ranges.count > 1 {
            let label = ranges.count == 2 ? "Same speed for both" : "Same speed for all"
            SamLinearAppletRow(label, systemImage: "link") {
                Toggle(label, isOn: Binding(get: { fixedSame }, set: { same in
                    fixedSame = same
                    if same, FanFixed.parse(fixedText) != nil {
                        FanFixed.set(0, rpm: FanFixed.shown(0, ranges: ranges, now: nil), ranges: ranges, now: service.actualRPM)
                    }
                })).toggleStyle(SamLinearSwitchStyle())
            }
        }
    }

    static func fanName(_ index: Int, count: Int) -> String {
        switch (count, index) {
        case (1, _): "Fan"
        case (2, 0): "Left fan"
        case (2, _): "Right fan"
        default: "Fan \(index + 1)"
        }
    }

    private func fixedBinding(_ index: Int, ranges: [ClosedRange<Double>]) -> Binding<Double> {
        // `fixedText` is read so a saved change redraws the slider.
        Binding(get: { _ = fixedText; return FanFixed.shown(index, ranges: ranges, now: service.actualRPM(index)) },
                set: { FanFixed.set(index, rpm: $0, ranges: ranges, now: service.actualRPM) })
    }

    /// Every sensor this Mac reads, with its reading and last minute. A sensor with no reading is left out, not grayed
    /// (owner, 2026-12-05), unless it is the current pick. Main rows come first, then every other sensor in one
    /// "More sensors" section at the end (owner pick, 2026-12-05).
    private func sensorSelect(_ selection: FanSensor, label: String, pick: @escaping (FanSensor) -> Void) -> some View {
        let temperatures = display.temperatures
        let ordered = display.sensors.filter(\.isMain) + display.sensors.filter { !$0.isMain }
        return SamLinearSelect(choices: ordered.compactMap { sensor in
            let celsius = temperatures?.celsius(sensor)
            guard sensor == .automatic || sensor == selection || celsius != nil else { return nil }
            return SamLinearSelectChoice(sensor, sensor.name, systemImage: sensor.symbol, detail: sensor.detail,
                                         reading: celsius.map { "\(Int($0)) °C" }, trend: display.history[sensor],
                                         trendColor: celsius.map { FanHeat.color($0).opacity(0.85) },
                                         section: sensor.isMain ? sensor.section : Self.moreSensorsSection)
        }, selection: Binding(get: { selection }, set: pick), accessibilityLabel: label, menuWidth: Self.sensorMenuWidth)
    }
}

/// The five picks under the chart, each with a small picture
/// of what it does. A curve card picks its curve and turns Hold off; Hold sets its target.
private struct FanPresetCards: View {
    let preset: FanCurvePreset
    let hold: Double?
    let custom: FanCurve
    /// Fixed speed is on, so no card is the active pick.
    let fixed: Bool
    private static let gap: CGFloat = 8

    var body: some View {
        let curvePick = hold == nil && !fixed
        HStack(spacing: Self.gap) {
            ForEach([FanCurvePreset.quiet, .balanced, .cool], id: \.self) { pick in
                card(pick.name, selected: curvePick && preset == pick, shape: .curve(pick.curve ?? custom)) { pick.pick() }
            }
            let target = hold ?? FanHold.savedTarget() ?? FanHold.defaultTarget
            card("Hold \(Int(target)) °C", selected: hold != nil, shape: .hold(target)) { FanHold.save(target) }
            card(FanCurvePreset.custom.name, selected: curvePick && preset == .custom, shape: .curve(custom)) {
                FanCurvePreset.custom.pick()
            }
        }
    }

    private func card(_ name: String, selected: Bool, shape: FanMiniChart.Shape,
                      pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 6) {
                FanMiniChart(shape: shape, tint: selected ? SamLinearColor.accent : SamLinearColor.secondary)
                    .frame(height: 30)
                Text(name)
                    .linearText(SamLinearMetrics.caption, weight: .medium,
                                color: selected ? SamLinearColor.ink : SamLinearColor.secondary)
                    .lineLimit(1).fixedSize()
            }
            .padding(Self.gap)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(SamLinearButtonStyle(.plain, radius: SamLinearMetrics.appletGroupRadius))
        .background(RoundedRectangle(cornerRadius: SamLinearMetrics.appletGroupRadius).fill(SamLinearColor.fillGroup))
        .overlay(RoundedRectangle(cornerRadius: SamLinearMetrics.appletGroupRadius)
            .strokeBorder(selected ? SamLinearColor.accent : SamLinearColor.line, lineWidth: selected ? 1.5 : 1))
        .focusEffectDisabled()
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A card's picture on the full 30-90 °C scale: the curve with a soft fill; Hold also shades its ±2 °C band.
private struct FanMiniChart: View {
    enum Shape { case curve(FanCurve), hold(Double) }
    let shape: Shape
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            let plot = CurvePlot(rect: CGRect(origin: .zero, size: geo.size).insetBy(dx: 2, dy: 2), domain: FanCurve.temperatureRange)
            let points: [CGPoint] = switch shape {
            case .curve(let curve): plot.samples(curve.line)
            case .hold(let target): plot.samples(FanHold.displayCurve(target: target).line)
            }
            ZStack(alignment: .topLeading) {
                if case .hold(let target) = shape {
                    Rectangle().fill(tint.opacity(0.12))
                        .frame(width: plot.x(target + FanHold.band) - plot.x(target - FanHold.band), height: plot.rect.height)
                        .position(x: plot.x(target), y: plot.rect.midY)
                }
                plot.area(points).fill(tint.opacity(0.12))
                Path { $0.addLines(points) }.stroke(tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The chart's heat colors at a temperature. The steps are where `CPUHeat` changes.
enum FanHeat {
    static let steps = [46.0, 57, 68, 76]
    static func color(_ celsius: Double) -> Color { CurveHeat.color(celsius, steps: steps) }
}

/// The chart's big reading, such as "CPU average", "61 °C", and "3,040 RPM · 38%".
struct FanReadout: Equatable {
    let sensor: String
    let celsius: Int
    let detail: String
}

/// The fan chart as data, for `CurveEditor` here and on this app's page in MacPowerToys. Temperature across (30-90 °C
/// average), speed up (0% at each fan's minimum, 100% at its maximum).
enum FanChart {
    static let id = "fan.curve", fixID = "fan.curve.fix"
    static let targetID = SeparateAppPage.Chart.targetID(id), resetID = SeparateAppPage.Chart.resetID(id)

    static func chart(_ curve: FanCurve, rpmRange: ClosedRange<Double>?, hold: Double? = nil, isFixed: Bool = false, noun: String = "the CPU",
                      canReset: Bool = false) -> SeparateAppPage.Chart {
        let full = Int(FanCurve.lockedEnd.celsius), range = FanHold.range
        let caption = if isFixed { "Each fan holds its own speed. Full speed from \(full) °C is fixed." }
            else if let hold { "Keeps \(noun) near \(Int(hold)) °C. Drag the line or type \(Int(range.lowerBound))-\(Int(range.upperBound)) °C." }
            else { "Drag a point to change the curve. Full speed from \(full) °C is fixed." }
        return SeparateAppPage.Chart(
            id: id, title: "Fan curve", valueName: "Temperature", levelName: "Speed", points: curve.line.points, end: curve.line.end,
            endCaption: "Full speed from \(full) °C",
            endHelp: "Locked: the fans always run at full speed from a \(full) °C CPU average, and when one core stays at \(Int(FanInput.hotCelsius)) °C for \(Int(FanInput.hotSeconds)) s.",
            minimum: FanCurve.temperatureRange.lowerBound, maximum: FanCurve.temperatureRange.upperBound, ceiling: FanCurve.userCeiling,
            maxPoints: FanCurve.maxPoints, ticks: Array(stride(from: 40.0, through: 80.0, by: 10)), unit: "°C", heat: FanHeat.steps,
            levels: rpmRange.map { [$0.lowerBound, $0.upperBound] }, levelUnit: "RPM",
            target: hold.map { .init(value: $0, minimum: range.lowerBound, maximum: range.upperBound, band: FanHold.band, title: "Hold", shape: FanHold.rise) },
            isFixed: isFixed, caption: caption, reset: hold == nil && !isFixed ? "Reset Curve" : nil, canReset: canReset, fixID: fixID)
    }

    /// Fixed's picture: flat at the fans' average place in their range, then the locked full-speed end.
    static func fixedCurve(_ fixed: [Double], ranges: [ClosedRange<Double>]) -> FanCurve {
        let shares = ranges.indices.map { index in
            (FanFixed.target(fixed, fan: index, minimum: ranges[index].lowerBound, maximum: ranges[index].upperBound)
                - ranges[index].lowerBound) / (ranges[index].upperBound - ranges[index].lowerBound)
        }
        let share = shares.isEmpty ? 0 : shares.reduce(0, +) / Double(shares.count)
        return FanCurve(points: [.init(celsius: FanCurve.userCeiling, speed: share)])
    }

    /// What `FanPageView` and the page in MacPowerToys show live.
    static func reading(_ display: FanControlPresentation) -> SeparateAppPage.Reading {
        SeparateAppPage.Reading(x: display.cpuCelsius.map(Double.init), title: display.inputName,
                                detail: display.curvePercent.map { "\(display.rpm) · \($0)%" } ?? display.status,
                                amount: display.averageRPM, amountText: display.rpm,
                                problem: display.hasError ? display.detail : "")
    }
}

/// `CurveEditor` on a `FanCurve`. With `hold` set it shows Hold's picture: the curve with its target, dragged as a whole.
struct FanCurveEditor: View {
    let curve: FanCurve
    let nowCelsius: Double?
    let readout: FanReadout?
    /// The fans' RPM at 0% and 100%, for the card; without it the card shows the percent.
    var rpmRange: ClosedRange<Double>?
    var hold: Double?
    var isFixed = false
    /// Saves a Hold target picked by a click or drag on the chart.
    var setHold: (Double) -> Void = { _ in }
    let save: (FanCurve) -> Void
    static let height = CurveEditor.height

    var body: some View {
        CurveEditor(chart: FanChart.chart(curve, rpmRange: rpmRange, hold: hold, isFixed: isFixed),
                    reading: readout.map { .init(x: nowCelsius ?? Double($0.celsius), title: $0.sensor, detail: $0.detail, amountText: "") },
                    setTarget: setHold) { save(FanCurve(line: $0)) }
    }
}

/// The page icon, the same art in Light and Dark.
struct FanPageIcon: View {
    let size: CGFloat

    var body: some View {
        Image(nsImage: (NSImage(named: "FanLogo") ?? NSImage()).smoothed())
            .resizable().scaledToFit()
            .toolIconTile(size: size)
            .accessibilityHidden(true)
    }
}

#endif
