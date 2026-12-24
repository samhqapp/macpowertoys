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
            SamLinearAppletGroup {
                VStack(spacing: 0) {
                    if let fixed = FanFixed.parse(fixedText) {
                        FanCurveEditor(curve: fixedCurve(fixed), nowCelsius: nowCelsius, readout: readout,
                                       rpmRange: display.rpmRange) { _ in }
                            .allowsHitTesting(false)
                            .padding(.top, 12)
                        FanCaptionRow(text: "Each fan holds its own speed. Full speed from \(Int(FanCurve.lockedEnd.celsius)) °C is fixed.") {
                            EmptyView()
                        }
                    } else if let hold {
                        FanCurveEditor(curve: FanHold.displayCurve(target: hold), nowCelsius: nowCelsius, readout: readout,
                                       rpmRange: display.rpmRange, hold: hold, setHold: { FanHold.save($0) }) { _ in }
                            .padding(.top, 12)
                        FanCaptionRow(text: "Keeps \(display.sensor.noun) near \(Int(hold)) °C. Drag the line or type \(holdRange).") {
                            SamStepperField("Hold at", value: Binding(get: { Int(hold) }, set: { FanHold.save(Double($0)) }),
                                                in: Int(FanHold.range.lowerBound)...Int(FanHold.range.upperBound), unit: "°C")
                                .fixedSize()
                        }
                    } else {
                        FanCurveEditor(curve: curve, nowCelsius: nowCelsius, readout: readout, rpmRange: display.rpmRange) { $0.save() }
                            .padding(.top, 12)
                        FanCaptionRow(text: "Drag a point to change the curve. Full speed from \(Int(FanCurve.lockedEnd.celsius)) °C is fixed.") {
                            Button("Reset Curve") { FanCurve.standard.save() }
                                .buttonStyle(SamLinearButtonStyle(.inlineDestructive)).focusEffectDisabled()
                                .disabled(preset != .custom || curveData == nil)
                                .help("Go back to the standard curve")
                        }
                    }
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
                    if same, FanFixed.parse(fixedText) != nil { setFixed(0, rpm: fixedRPM(0, ranges: ranges), ranges: ranges) }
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

    /// The saved Fixed speed, else the fan's speed now, so a slider starts where the fan is.
    private func fixedRPM(_ index: Int, ranges: [ClosedRange<Double>]) -> Double {
        let range = ranges[index]
        if let fixed = FanFixed.parse(fixedText) {
            return FanFixed.target(fixed, fan: index, minimum: range.lowerBound, maximum: range.upperBound)
        }
        let now = service.snapshot?.fans.first { $0.index == index }?.actualRPM ?? range.lowerBound
        return min(max(now, range.lowerBound), range.upperBound).rounded()
    }

    private func fixedBinding(_ index: Int, ranges: [ClosedRange<Double>]) -> Binding<Double> {
        Binding(get: { fixedRPM(index, ranges: ranges) }, set: { setFixed(index, rpm: $0, ranges: ranges) })
    }

    private func setFixed(_ index: Int, rpm: Double, ranges: [ClosedRange<Double>]) {
        let values = ranges.indices.map { fan in
            fan == index || fixedSame ? min(max(rpm, ranges[fan].lowerBound), ranges[fan].upperBound) : fixedRPM(fan, ranges: ranges)
        }
        FanFixed.save(values)
    }

    /// Fixed's picture: flat at the fans' average place in their range, then the locked full-speed end.
    private func fixedCurve(_ fixed: [Double]) -> FanCurve {
        let ranges = service.fanRanges
        let shares = ranges.indices.map { index in
            (FanFixed.target(fixed, fan: index, minimum: ranges[index].lowerBound, maximum: ranges[index].upperBound)
                - ranges[index].lowerBound) / (ranges[index].upperBound - ranges[index].lowerBound)
        }
        let share = shares.isEmpty ? 0 : shares.reduce(0, +) / Double(shares.count)
        return FanCurve(points: [.init(celsius: FanCurve.userCeiling, speed: share)])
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

/// The chart's big reading, such as "CPU average", "61 °C", and "3,040 RPM · 38%".
struct FanReadout: Equatable {
    let sensor: String
    let celsius: Int
    let detail: String
}

extension VerticalAlignment {
    private enum CapCenter: AlignmentID {
        static func defaultValue(in d: ViewDimensions) -> CGFloat { d[VerticalAlignment.center] }
    }
    /// The middle of a text's capital letters; a control aligns its own middle to it.
    static let capCenter = VerticalAlignment(CapCenter.self)
}

/// The one-line caption under the chart: a `tertiary` hint on the left, one control on the right, both centered on
/// the hint's capital letters.
private struct FanCaptionRow<Trailing: View>: View {
    let text: String
    @ViewBuilder let trailing: Trailing
    private static var capHeight: CGFloat { NSFont.systemFont(ofSize: SamLinearMetrics.caption).capHeight }

    var body: some View {
        HStack(alignment: .capCenter) {
            Text(text).linearText(SamLinearMetrics.caption, color: SamLinearColor.tertiary).lineLimit(1)
                .alignmentGuide(.capCenter) { $0[.firstTextBaseline] - Self.capHeight / 2 }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, SamLinearMetrics.appletRowPadding)
        .padding(.top, 14)
        .padding(.bottom, 12)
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
            let plot = FanPlot(rect: CGRect(origin: .zero, size: geo.size).insetBy(dx: 2, dy: 2))
            let points: [CGPoint] = switch shape {
            case .curve(let curve): plot.samples(curve)
            case .hold(let target): plot.samples(FanHold.displayCurve(target: target))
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

/// Temperature across (30-90 °C average) and speed up (0-1) inside one rectangle.
private struct FanPlot {
    let rect: CGRect
    static let domain = FanCurve.temperatureRange

    func x(_ celsius: Double) -> CGFloat {
        rect.minX + rect.width * (celsius - Self.domain.lowerBound) / (Self.domain.upperBound - Self.domain.lowerBound)
    }

    func celsius(_ x: CGFloat) -> Double {
        Self.domain.lowerBound + Double((x - rect.minX) / rect.width) * (Self.domain.upperBound - Self.domain.lowerBound)
    }

    func y(_ speed: Double) -> CGFloat { rect.maxY - rect.height * speed }
    func point(_ celsius: Double, _ speed: Double) -> CGPoint { CGPoint(x: x(celsius), y: y(speed)) }

    func samples(_ curve: FanCurve) -> [CGPoint] {
        stride(from: Self.domain.lowerBound, through: Self.domain.upperBound, by: 0.25).map { point($0, curve.speed(at: $0)) }
    }

    /// `addLines` would start a new subpath, so the fill adds each sample to the bottom-left start instead.
    func area(_ points: [CGPoint]) -> Path {
        Path { path in
            path.move(to: CGPoint(x: points.first?.x ?? rect.minX, y: rect.maxY))
            points.forEach { path.addLine(to: $0) }
            path.addLine(to: CGPoint(x: points.last?.x ?? rect.maxX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

/// The "Heat line" colors: cool blue through the `CPUHeat` steps to very hot red. The stops
/// sit where those steps fall on the 30-90 °C average scale.
enum FanHeat {
    static func color(_ celsius: Double) -> Color {
        switch CPUHeat(celsius: celsius) {
        case .normal: SamLinearColor.temperatureCool
        case .warm: SamLinearColor.temperatureWarm
        case .hot: SamLinearColor.temperatureHot
        case .veryHot: SamLinearColor.temperatureVeryHot
        case .nearLimit: SamLinearColor.temperatureCritical
        }
    }

    static let gradient = LinearGradient(stops: [
        .init(color: SamLinearColor.temperatureCool, location: 0.1), .init(color: SamLinearColor.temperatureWarm, location: 0.36),
        .init(color: SamLinearColor.temperatureHot, location: 0.54), .init(color: SamLinearColor.temperatureVeryHot, location: 0.7),
    ], startPoint: .leading, endPoint: .trailing)
}

/// Where a chart chip goes so it never covers another label or point: above its dot, else below, left, right, or a
/// far-side diagonal, kept inside the chart. With no clear spot it takes the one with the least overlap.
enum FanChipPlacement {
    static let gap: CGFloat = 4

    static func center(size: CGSize, dot: CGPoint, dotRadius: CGFloat, avoiding obstacles: [CGRect], in bounds: CGRect) -> CGPoint {
        let up = dot.y - dotRadius - gap - size.height / 2, down = dot.y + dotRadius + gap + size.height / 2
        let side = dotRadius + gap + size.width / 2
        let candidates = [CGPoint(x: dot.x, y: up), CGPoint(x: dot.x, y: down),
                          CGPoint(x: dot.x - side, y: dot.y), CGPoint(x: dot.x + side, y: dot.y),
                          CGPoint(x: dot.x - size.width / 2, y: down), CGPoint(x: dot.x - size.width / 2, y: up),
                          CGPoint(x: dot.x + size.width / 2, y: down), CGPoint(x: dot.x + size.width / 2, y: up)]
        let blocked = obstacles + [CGRect(x: dot.x - dotRadius, y: dot.y - dotRadius, width: dotRadius * 2, height: dotRadius * 2)]
        let placed = candidates.map { clamp(rect(size, at: $0), into: bounds) }
        let overlaps = placed.map { chip in blocked.reduce(0) { total, rect in
            let cut = chip.intersection(rect.insetBy(dx: -gap / 2, dy: -gap / 2))
            return total + (cut.isNull ? 0 : cut.width * cut.height)
        } }
        let best = overlaps.firstIndex(of: 0) ?? overlaps.indices.min { overlaps[$0] < overlaps[$1] }!
        return CGPoint(x: placed[best].midX, y: placed[best].midY)
    }

    static func rect(_ size: CGSize, at center: CGPoint) -> CGRect {
        CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }

    private static func clamp(_ rect: CGRect, into bounds: CGRect) -> CGRect {
        rect.offsetBy(dx: min(max(rect.minX, bounds.minX), bounds.maxX - rect.width) - rect.minX,
                      dy: min(max(rect.minY, bounds.minY), bounds.maxY - rect.height) - rect.minY)
    }
}

/// The hover and drag tooltip: the point's °C over the fans' RPM there, in the chip look.
private struct FanCard: View {
    let celsius: String
    let speed: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(celsius).linearText(SamLinearMetrics.caption, weight: .medium)
            Text(speed).linearText(SamLinearMetrics.caption, color: SamLinearColor.secondary)
        }
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: SamLinearMetrics.radius).fill(SamLinearColor.button)
            .shadow(color: SamLinearColor.quietKnobShadow, radius: 3, y: 1))
        .overlay(RoundedRectangle(cornerRadius: SamLinearMetrics.radius).strokeBorder(SamLinearColor.buttonRing, lineWidth: 1))
        .fixedSize()
        .allowsHitTesting(false)
    }
}

/// Hold's target: a thin dashed `ink` line and its label left of it at the top, or right of it at the bottom when
/// the left side has no room (targets near 40 °C).
private struct FanHoldTarget: View {
    let plot: FanPlot
    let target: Double
    private static let labelWidth: CGFloat = 84
    private static let labelGap: CGFloat = 8

    static func flipped(_ plot: FanPlot, target: Double) -> Bool {
        plot.x(target - FanHold.band) - labelGap - labelWidth < plot.rect.minX + 4
    }

    /// Where the label sits, so the readout and the tooltip can avoid it.
    static func labelRect(_ plot: FanPlot, target: Double) -> CGRect {
        flipped(plot, target: target)
            ? CGRect(x: plot.x(target + FanHold.band) + labelGap, y: plot.rect.maxY - 18, width: labelWidth, height: 16)
            : CGRect(x: plot.x(target - FanHold.band) - labelGap - labelWidth, y: plot.rect.minY + 2, width: labelWidth, height: 16)
    }

    var body: some View {
        let flipped = Self.flipped(plot, target: target)
        ZStack(alignment: .topLeading) {
            Path { $0.move(to: plot.point(target, 0)); $0.addLine(to: plot.point(target, 1)) }
                .stroke(SamLinearColor.ink.opacity(SamLinearMetrics.curveTargetOpacity),
                        style: StrokeStyle(lineWidth: SamLinearMetrics.curveTarget, dash: SamLinearMetrics.curveTargetDash))
            Text("Target \(Int(target)) °C").linearText(SamLinearMetrics.caption, weight: .medium, color: SamLinearColor.secondary)
                .fixedSize().frame(width: 0, alignment: flipped ? .leading : .trailing)
                .position(x: flipped ? plot.x(target + FanHold.band) + Self.labelGap : plot.x(target - FanHold.band) - Self.labelGap,
                          y: flipped ? plot.rect.maxY - 10 : plot.rect.minY + 10)
        }
        .allowsHitTesting(false)
    }
}

/// The big reading in a chart corner: the sensor, its °C, and the fans' RPM and percent.
private struct FanReadoutView: View {
    let readout: FanReadout
    let rect: CGRect
    let trailing: Bool

    var body: some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 1) {
            Text(readout.sensor).linearText(SamLinearMetrics.caption, weight: .medium, color: SamLinearColor.tertiary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text("\(readout.celsius)")
                    .font(.system(size: SamLinearMetrics.chartReadoutValue, weight: .semibold))
                    .tracking(SamLinearMetrics.chartReadoutTracking).monospacedDigit()
                    .foregroundStyle(SamLinearColor.ink)
                Text("°C").linearText(SamLinearMetrics.chartReadoutUnit, weight: .medium, color: SamLinearColor.secondary)
            }
            Text(readout.detail).linearText(SamLinearMetrics.caption, color: SamLinearColor.tertiary)
        }
        .fixedSize()
        .frame(width: rect.width, height: rect.height, alignment: trailing ? .topTrailing : .topLeading)
        .position(x: rect.midX, y: rect.midY)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

/// The page icon: Midnight in Light, Porcelain in Dark, like Portman.
struct FanPageIcon: View {
    let size: CGFloat

    var body: some View {
        Image("FanLogo")
            .resizable().scaledToFit()
            .toolIconTile(size: size)
            .accessibilityHidden(true)
    }
}

/// Temperature across (30-90 °C average), speed up (0% at each fan's minimum, 100% at its maximum). With `hold` set it
/// shows Hold's picture: the curve with its target, dragged as a whole. The readout holds the numbers at rest; a card
/// shows the curve's °C and RPM under the pointer while hovering or dragging.
struct FanCurveEditor: View {
    let curve: FanCurve
    let nowCelsius: Double?
    let readout: FanReadout?
    /// The fans' RPM at 0% and 100%, for the card; without it the card shows the percent.
    var rpmRange: ClosedRange<Double>?
    var hold: Double?
    /// Saves a Hold target picked by a click or drag on the chart.
    var setHold: ((Double) -> Void)?
    let save: (FanCurve) -> Void

    @State private var draft: FanCurve?
    @State private var holdDraft: Double?
    @State private var dragging: Int?
    @State private var hovered: Int?
    @State private var editing: Int?
    @State private var selected: Int?
    @State private var pointer: CGPoint?
    @State private var keyMonitor: Any?
    @State private var captionWidth = FanLockedEnd.estimatedCaptionWidth
    @State private var cardSize = CGSize(width: 70, height: 34)
    static let chipMargin: CGFloat = 8

    private static let domain = FanCurve.temperatureRange

    /// What a chip must not cover: the user's points, the locked end with its caption, and the axis labels.
    static func obstacles(plot: CGRect, knobs: [CGPoint], captionWidth: CGFloat) -> [CGRect] {
        let lock = CGPoint(x: plot.minX + plot.width * (FanCurve.lockedEnd.celsius - domain.lowerBound)
                               / (domain.upperBound - domain.lowerBound),
                           y: plot.maxY - plot.height * FanCurve.lockedEnd.speed)
        let knobRects = knobs.map { CGRect(x: $0.x - knob / 2, y: $0.y - knob / 2, width: knob, height: knob) }
        let lockSize = FanLockedEnd.size
        let percentLabels = [0.0, 0.5, 1.0].map { speed in
            CGRect(x: plot.minX + SamLinearMetrics.appletRowPadding, y: plot.maxY - plot.height * speed - 15, width: 30, height: 14)
        }
        return knobRects + percentLabels + [
            CGRect(x: lock.x - lockSize / 2, y: lock.y - lockSize / 2, width: lockSize, height: lockSize),
            CGRect(x: lock.x - lockSize - captionWidth, y: plot.minY - 18, width: captionWidth, height: 14),
            CGRect(x: plot.minX, y: plot.maxY + 5, width: plot.width, height: 14),
        ]
    }
    /// The plot runs to the card's left and right edges; its labels sit inside, `appletRowPadding` from each edge.
    static let inset = EdgeInsets(top: 22, leading: 0, bottom: 22, trailing: 0)
    static let height: CGFloat = 240
    private static let hitTarget: CGFloat = 24
    private static let knob = SamLinearMetrics.curveKnob

    private var shown: FanCurve { draft ?? curve }
    private var target: Double? { holdDraft ?? hold }
    /// The curve on screen: a dragged Hold target's curve, else the dragged or saved curve.
    private var drawn: FanCurve { holdDraft.map { FanHold.displayCurve(target: $0) } ?? shown }

    /// Top left under the 100% line. When the curve would cross that box (a Hold near 40 °C or a steep curve) or the
    /// box would touch the target label, it moves to the bottom right.
    fileprivate static func readoutLayout(plot: FanPlot, curve: FanCurve, target: Double?, width: CGFloat) -> (rect: CGRect, trailing: Bool) {
        let size = SamLinearMetrics.chartReadoutBox
        let left = CGRect(x: SamLinearMetrics.appletRowPadding, y: plot.rect.minY + 10, width: size.width, height: size.height)
        let crosses = stride(from: left.minX, through: left.maxX + 12, by: 2).contains { x in
            plot.y(curve.speed(at: plot.celsius(x))) < left.maxY + 8
        }
        let label = target.map { FanHoldTarget.labelRect(plot, target: $0) } ?? .null
        if !crosses && !left.insetBy(dx: -8, dy: -4).intersects(label) { return (left, false) }
        return (CGRect(x: width - SamLinearMetrics.appletRowPadding - size.width, y: plot.rect.maxY - 12 - size.height,
                       width: size.width, height: size.height), true)
    }

    var body: some View {
        GeometryReader { geo in
            let plot = CGRect(x: Self.inset.leading, y: Self.inset.top,
                              width: geo.size.width - Self.inset.leading - Self.inset.trailing,
                              height: geo.size.height - Self.inset.top - Self.inset.bottom)
            let layout = Self.readoutLayout(plot: FanPlot(rect: plot), curve: drawn, target: target, width: geo.size.width)
            ZStack(alignment: .topLeading) {
                FanCurveGrid(plot: FanPlot(rect: plot), readout: readout == nil ? nil : layout.rect)
                if let target { FanHoldTarget(plot: FanPlot(rect: plot), target: target) }
                hoverLayer(plot: plot)
                FanCurveLine(plot: FanPlot(rect: plot), curve: drawn)
                if let target {
                    holdKnob(at: position(.init(celsius: target, speed: 0.5), plot))
                } else {
                    ForEach(shown.points.indices, id: \.self) { index in knob(index, plot: plot) }
                }
                // Hold reaches full speed at target + 4 °C, so the "Full speed from 80 °C" caption would mislead there.
                FanLockedEnd(point: position(FanCurve.lockedEnd, plot), plot: plot, showsCaption: hold == nil) { captionWidth = $0 }
                if let readout { FanReadoutView(readout: readout, rect: layout.rect, trailing: layout.trailing) }
                if let now = nowPoint(plot), let nowCelsius { FanCurveNow(point: now, color: FanHeat.color(nowCelsius)) }
                if let tip = tip(plot) {
                    card(tip, plot: plot, readout: readout.map { _ in layout.rect }, bounds: CGRect(origin: .zero, size: geo.size))
                }
            }
            .coordinateSpace(name: Self.space)
            .popover(isPresented: editingBinding, attachmentAnchor: .rect(.rect(anchor(plot))), arrowEdge: .top) {
                if let editing, curve.points.indices.contains(editing) {
                    FanPointEditor(curve: curve, index: editing, save: save) { self.editing = nil }.samOpaquePopover()
                }
            }
        }
        .frame(height: Self.height)
        // The line runs edge to edge; clip its round caps at the card's sides, never the labels above.
        .mask(Rectangle().padding(.vertical, -40))
        .task {
            // Screenshot checks open a point's popover without a click: `MPTDiagnosticFanEditPoint` is the 1-based point.
            try? await Task.sleep(for: .milliseconds(600))
            let point = UserDefaults.standard.integer(forKey: "MPTDiagnosticFanEditPoint")
            if hold == nil, curve.points.indices.contains(point - 1) { editing = point - 1 }
        }
        .onAppear { keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: deleteKey) }
        .onDisappear {
            keyMonitor.map(NSEvent.removeMonitor)
            keyMonitor = nil
            selected = nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(hold.map { "Hold \(Int($0)) °C, give or take \(Int(FanHold.band)) °C" } ?? "Fan curve")
    }

    private var editingBinding: Binding<Bool> {
        Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })
    }

    /// Tracks the pointer for the card. On Hold the whole chart moves the target: press or drag anywhere, release to
    /// save. On a curve, double-click or right-click adds a point.
    @ViewBuilder
    private func hoverLayer(plot: CGRect) -> some View {
        let layer = Color.clear.contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .named(Self.space)) {
                if case .active(let location) = $0 { pointer = location } else { pointer = nil }
            }
        if hold != nil {
            layer.gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                .onChanged { holdDraft = holdTarget(at: $0.location, plot: plot) }
                .onEnded { _ in
                    if let holdDraft { setHold?(holdDraft) }
                    holdDraft = nil
                })
        } else {
            layer.onTapGesture(count: 2) { addPoint(at: $0, plot: plot) }
                .contextMenu {
                    Button("Add point here") { if let pointer { addPoint(at: pointer, plot: plot) } }
                        .disabled(pointer.map { !canAdd(at: $0, plot: plot) } ?? true)
                }
        }
    }

    /// The point the card describes: the dragged point or target, the hovered point, else the curve under the pointer.
    private func tip(_ plot: CGRect) -> (point: FanCurve.Point, onKnob: Bool)? {
        if let dragging, shown.points.indices.contains(dragging) { return (shown.points[dragging], true) }
        if let holdDraft { return (.init(celsius: holdDraft, speed: 0.5), true) }
        if hold == nil, let hovered, shown.points.indices.contains(hovered) { return (shown.points[hovered], true) }
        guard let pointer, editing == nil, plot.insetBy(dx: 0, dy: -Self.inset.top).contains(pointer) else { return nil }
        let celsius = min(max(FanPlot(rect: plot).celsius(pointer.x).rounded(), Self.domain.lowerBound), Self.domain.upperBound)
        return (.init(celsius: celsius, speed: drawn.speed(at: celsius)), false)
    }

    private func speedText(_ speed: Double) -> String {
        rpmRange.map { "\(Int(($0.lowerBound + ($0.upperBound - $0.lowerBound) * speed).rounded()).formatted()) RPM" }
            ?? "\(Int((speed * 100).rounded()))%"
    }

    /// The card beside its point, kept inside the chart and off the labels, the other points, and the readout. A
    /// pointer on the line also gets a small dot there.
    private func card(_ tip: (point: FanCurve.Point, onKnob: Bool), plot: CGRect, readout: CGRect?, bounds: CGRect) -> some View {
        let at = position(tip.point, plot)
        let knobs = hold == nil ? shown.points.map { position($0, plot) }.filter { $0 != at } : []
        let label = target.map { [FanHoldTarget.labelRect(FanPlot(rect: plot), target: $0)] } ?? []
        let obstacles = Self.obstacles(plot: plot, knobs: knobs, captionWidth: hold == nil ? captionWidth : 0)
            + label + (readout.map { [$0] } ?? [])
        return ZStack(alignment: .topLeading) {
            if !tip.onKnob {
                Circle().fill(FanHeat.color(tip.point.celsius))
                    .overlay(Circle().strokeBorder(SamLinearColor.window, lineWidth: SamLinearMetrics.curveKnobRing))
                    .frame(width: Self.knob, height: Self.knob)
                    .position(at)
            }
            FanCard(celsius: "\(Int(tip.point.celsius)) °C", speed: speedText(tip.point.speed))
                .onGeometryChange(for: CGSize.self, of: { $0.size }) { cardSize = $0 }
                .position(FanChipPlacement.center(size: cardSize, dot: at, dotRadius: Self.knob / 2, avoiding: obstacles,
                                                  in: bounds.insetBy(dx: Self.chipMargin, dy: 0)))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func anchor(_ plot: CGRect) -> CGRect {
        guard let editing, curve.points.indices.contains(editing) else { return .zero }
        let p = position(curve.points[editing], plot)
        return CGRect(x: p.x - Self.knob / 2, y: p.y - Self.knob / 2, width: Self.knob, height: Self.knob)
    }

    private func position(_ point: FanCurve.Point, _ plot: CGRect) -> CGPoint {
        let span = Self.domain.upperBound - Self.domain.lowerBound
        return CGPoint(x: plot.minX + plot.width * (point.celsius - Self.domain.lowerBound) / span,
                       y: plot.maxY - plot.height * point.speed)
    }

    private func value(at location: CGPoint, _ plot: CGRect) -> FanCurve.Point {
        let span = Self.domain.upperBound - Self.domain.lowerBound
        let celsius = Self.domain.lowerBound + span * Double((location.x - plot.minX) / plot.width)
        return .init(celsius: celsius.rounded(), speed: (Double((plot.maxY - location.y) / plot.height) * 100).rounded() / 100)
    }

    private func nowPoint(_ plot: CGRect) -> CGPoint? {
        nowCelsius.map { now in
            position(.init(celsius: min(max(now, Self.domain.lowerBound), Self.domain.upperBound), speed: shown.speed(at: now)), plot)
        }
    }

    private func knob(_ index: Int, plot: CGRect) -> some View {
        let point = shown.points[index]
        let active = dragging == index || hovered == index || editing == index || selected == index
        return Circle().fill(SamLinearColor.window)
            .overlay(Circle().strokeBorder(FanHeat.color(point.celsius), lineWidth: SamLinearMetrics.curveKnobRing))
            .frame(width: active ? Self.knob + 2 : Self.knob, height: active ? Self.knob + 2 : Self.knob)
            .frame(width: Self.hitTarget, height: Self.hitTarget)
            .contentShape(Circle())
            .onHover { hovered = $0 ? index : (hovered == index ? nil : hovered) }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
                .onChanged { move(index, to: $0.location, plot: plot) }
                .onEnded { _ in
                    if let draft { save(draft) }
                    draft = nil
                    dragging = nil
                    selected = index
                })
            .simultaneousGesture(TapGesture(count: 1).onEnded { selected = index })
            .simultaneousGesture(TapGesture(count: 2).onEnded { editing = index })
            .contextMenu {
                Button("Edit…") { editing = index }
                Button("Remove point", role: .destructive) { remove(index) }.disabled(curve.points.count <= 1)
            }
            .position(position(point, plot))
            .accessibilityElement()
            .accessibilityLabel("Point \(index + 1): \(Int(point.celsius)) °C, \(Int((point.speed * 100).rounded()))%")
            .accessibilityAction(named: "Edit") { editing = index }
    }

    private static let space = "fan-curve"

    /// Hold's handle at the target, 50%: the same white knob as a curve point, drawn only; the chart takes the drag.
    private func holdKnob(at point: CGPoint) -> some View {
        Circle().fill(SamLinearColor.window)
            .overlay(Circle().strokeBorder(FanHeat.color(target ?? 0), lineWidth: SamLinearMetrics.curveKnobRing))
            .frame(width: holdDraft == nil ? Self.knob : Self.knob + 2, height: holdDraft == nil ? Self.knob : Self.knob + 2)
            .position(point)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// The whole degree under the pointer, kept inside `FanHold.range`.
    private func holdTarget(at location: CGPoint, plot: CGRect) -> Double {
        min(max(value(at: location, plot).celsius, FanHold.range.lowerBound), FanHold.range.upperBound)
    }

    /// A dragged point stays between its neighbors: at least 1 °C apart, below the locked end, and never faster than
    /// the next point or slower than the one before, so the curve keeps rising.
    private func move(_ index: Int, to location: CGPoint, plot: CGRect) {
        var points = curve.points
        guard points.indices.contains(index) else { return }
        let target = value(at: location, plot)
        let low = index > 0 ? points[index - 1] : nil
        let high = index < points.count - 1 ? points[index + 1] : FanCurve.lockedEnd
        let celsius = min(max(target.celsius, (low?.celsius ?? Self.domain.lowerBound - 1) + 1), high.celsius - 1)
        let speed = min(max(target.speed, low?.speed ?? 0), high.speed)
        points[index] = .init(celsius: celsius, speed: speed)
        dragging = index
        draft = FanCurve(points: points)
    }

    private func remove(_ index: Int) {
        let current = FanCurve.load()
        guard current.points.count > 1, current.points.indices.contains(index) else { return }
        var points = current.points
        points.remove(at: index)
        save(FanCurve(points: points))
        selected = nil
        hovered = nil
    }

    /// Delete or Backspace removes the hovered or selected point, unless a text field or the point editor has the keys.
    private func deleteKey(_ event: NSEvent) -> NSEvent? {
        guard [51, 117].contains(event.keyCode),
              event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.function, .numericPad]).isEmpty,
              editing == nil, !(event.window?.firstResponder is NSText),
              let index = hovered ?? selected, FanCurve.load().points.count > 1 else { return event }
        remove(index)
        return nil
    }

    /// New points go only inside the plot, below the locked end, at a free temperature.
    private func canAdd(at location: CGPoint, plot: CGRect) -> Bool {
        let celsius = value(at: location, plot).celsius
        return plot.insetBy(dx: -4, dy: -4).contains(location) && curve.points.count < FanCurve.maxPoints
            && celsius <= FanCurve.userCeiling && !curve.points.contains { $0.celsius == celsius }
    }

    private func addPoint(at location: CGPoint, plot: CGRect) {
        guard canAdd(at: location, plot: plot) else { return }
        let target = value(at: location, plot)
        let next = FanCurve(points: curve.points + [.init(celsius: target.celsius, speed: curve.speed(at: target.celsius))])
        save(next)
        editing = next.points.firstIndex { $0.celsius == target.celsius }
    }

}

/// Three thin guides at 0, 50 and 100%, and 10 pt `tertiary` labels for speed and for 40-80 °C. A % label near the
/// readout leaves, since the readout already says the speed.
private struct FanCurveGrid: View {
    let plot: FanPlot
    let readout: CGRect?
    private static let labelSize: CGFloat = 10
    private static let celsiusLabels = Array(stride(from: 40.0, through: 80.0, by: 10))
    private static let speeds = [0.0, 0.5, 1.0]

    private func percentRect(_ speed: Double) -> CGRect {
        CGRect(x: plot.rect.minX + SamLinearMetrics.appletRowPadding, y: plot.y(speed) - 15, width: 30, height: 14)
    }

    private func shows(_ rect: CGRect) -> Bool {
        guard let readout else { return true }
        let near = rect.minY < readout.maxY + 16 && rect.maxY > readout.minY - 4
        return !(near && rect.maxX > readout.minX - 8 && rect.minX < readout.maxX + 8)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Path { path in
                for speed in Self.speeds {
                    path.move(to: plot.point(FanPlot.domain.lowerBound, speed)); path.addLine(to: plot.point(FanPlot.domain.upperBound, speed))
                }
            }
            .stroke(SamLinearColor.line.opacity(SamLinearMetrics.curveGridOpacity), lineWidth: SamLinearMetrics.curveGrid)
            ForEach(Self.speeds, id: \.self) { speed in
                let rect = percentRect(speed)
                if shows(rect) {
                    label("\(Int(speed * 100))%").frame(width: rect.width, height: rect.height, alignment: .leading)
                        .position(x: rect.midX, y: rect.midY)
                }
            }
            ForEach(Self.celsiusLabels, id: \.self) { celsius in
                label(celsius == Self.celsiusLabels.last ? "\(Int(celsius)) °C" : "\(Int(celsius))")
                    .position(x: plot.x(celsius), y: plot.rect.maxY + 12)
            }
        }
        .allowsHitTesting(false)
    }

    private func label(_ text: String) -> some View {
        Text(text).linearText(Self.labelSize, color: SamLinearColor.tertiary).monospacedDigit().fixedSize()
    }
}

/// The curve as a thin line in the heat colors, over the same colors fading from 16% to clear by 60% down.
private struct FanCurveLine: View {
    let plot: FanPlot
    let curve: FanCurve

    var body: some View {
        let points = plot.samples(curve)
        ZStack {
            plot.area(points).fill(FanHeat.gradient)
                .mask(LinearGradient(stops: [.init(color: .white.opacity(SamLinearMetrics.curveFillTop), location: SamLinearMetrics.curveFillStops.top),
                                             .init(color: .white.opacity(0), location: SamLinearMetrics.curveFillStops.end)],
                                     startPoint: .top, endPoint: .bottom))
            Path { $0.addLines(points) }
                .stroke(FanHeat.gradient, style: StrokeStyle(lineWidth: SamLinearMetrics.curveLine, lineCap: .round, lineJoin: .round))
        }
        .allowsHitTesting(false)
    }
}

/// The fixed end of every curve: full speed from an 80 °C CPU average. An ink dot with a lock, unlike the
/// user's white points, and its label to the left above the plot; it never moves.
private struct FanLockedEnd: View {
    let point: CGPoint
    let plot: CGRect
    var showsCaption = true
    var measured: (CGFloat) -> Void = { _ in }
    static let size = SamLinearMetrics.curveLock
    static let captionGap: CGFloat = 16
    static let estimatedCaptionWidth: CGFloat = 130

    var body: some View {
        ZStack(alignment: .topLeading) {
            if showsCaption {
                Text("Full speed from \(Int(FanCurve.lockedEnd.celsius)) °C")
                    .linearText(SamLinearMetrics.caption, color: SamLinearColor.secondary)
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }, action: measured)
                    .frame(width: 0, alignment: .trailing)
                    .position(x: point.x - Self.captionGap, y: plot.minY - 11)
                    .allowsHitTesting(false)
            }
            Image(systemName: "lock.fill")
                .font(.system(size: SamLinearMetrics.curveLockGlyph, weight: .bold))
                .foregroundStyle(SamLinearColor.window)
                .frame(width: Self.size, height: Self.size)
                .background(Circle().fill(SamLinearColor.ink.opacity(SamLinearMetrics.curveLockOpacity)))
                .position(point)
                .help("Locked: the fans always run at full speed from a \(Int(FanCurve.lockedEnd.celsius)) °C CPU average, and when one core stays at \(Int(FanInput.hotCelsius)) °C for \(Int(FanInput.hotSeconds)) s.")
        }
        .accessibilityElement()
        .accessibilityLabel("Locked end point: full speed from \(Int(FanCurve.lockedEnd.celsius)) °C")
    }
}

/// The followed sensor's reading on the curve: a dot filled in its heat color with a `window` ring and a soft glow.
private struct FanCurveNow: View {
    let point: CGPoint
    let color: Color
    static let size = SamLinearMetrics.curveNow

    var body: some View {
        Circle().fill(color).overlay(Circle().strokeBorder(SamLinearColor.window, lineWidth: SamLinearMetrics.curveNowRing))
            .shadow(color: color.opacity(0.4), radius: SamLinearMetrics.curveNowGlow)
            .frame(width: Self.size, height: Self.size)
            .position(point)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The double-click popover: exact temperature and speed for one point, each clamped so the curve keeps rising.
private struct FanPointEditor: View {
    let curve: FanCurve
    let index: Int
    let save: (FanCurve) -> Void
    let close: () -> Void

    private var point: FanCurve.Point { curve.points[index] }
    private var low: FanCurve.Point? { index > 0 ? curve.points[index - 1] : nil }
    private var high: FanCurve.Point? { index < curve.points.count - 1 ? curve.points[index + 1] : nil }

    private var celsiusRange: ClosedRange<Int> {
        let lower = low.map { Int($0.celsius) + 1 } ?? Int(FanCurve.temperatureRange.lowerBound)
        let upper = high.map { Int($0.celsius) - 1 } ?? Int(FanCurve.userCeiling)
        return lower...max(lower, upper)
    }

    private var speedRange: ClosedRange<Int> {
        let lower = low.map { Int(($0.speed * 100).rounded()) } ?? 0
        return lower...max(lower, high.map { Int(($0.speed * 100).rounded()) } ?? 100)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SamLinearMetrics.sectionCaptionBelow) {
            SamLinearAppletGroup {
                SamLinearAppletRow("Temperature") {
                    SamStepperField("Temperature", value: binding(\.celsius, scale: 1), in: celsiusRange, unit: "°C")
                }
                SamLinearAppletRow("Speed") {
                    SamStepperField("Speed", value: binding(\.speed, scale: 100), in: speedRange, step: 5, unit: "%")
                }
            }
            HStack {
                if curve.points.count > 1 {
                    Button("Remove point", role: .destructive) {
                        var points = curve.points
                        points.remove(at: index)
                        save(FanCurve(points: points))
                        close()
                    }
                    .buttonStyle(SamLinearButtonStyle(.destructive))
                }
                Spacer(minLength: 0)
                Button("Done", action: close).buttonStyle(SamLinearButtonStyle(.soft)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(SamLinearMetrics.panelRowInset + 2)
        .frame(width: 300)
        .background(SamLinearColor.window)
        .environment(\.samLinearControlLook, .quietRaised)
        .samFocusPolicy()
        .samAppAppearance()
    }

    private func binding(_ key: WritableKeyPath<FanCurve.Point, Double>, scale: Double) -> Binding<Int> {
        Binding(get: { Int((point[keyPath: key] * scale).rounded()) }, set: { value in
            var points = curve.points
            points[index][keyPath: key] = Double(value) / scale
            save(FanCurve(points: points))
        })
    }
}
#endif
