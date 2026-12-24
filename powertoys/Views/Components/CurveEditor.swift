import AppKit
import SamUI
import SwiftUI

/// The "Heat line" colors: cool blue through warm and hot to red, by the chart's four `heat` steps.
enum CurveHeat {
    static func color(_ value: Double, steps: [Double]) -> Color {
        let colors = [SamLinearColor.temperatureCool, SamLinearColor.temperatureWarm, SamLinearColor.temperatureHot,
                      SamLinearColor.temperatureVeryHot, SamLinearColor.temperatureCritical]
        return colors[min(steps.prefix { value >= $0 }.count, colors.count - 1)]
    }

    static let gradient = LinearGradient(stops: [
        .init(color: SamLinearColor.temperatureCool, location: 0.1), .init(color: SamLinearColor.temperatureWarm, location: 0.36),
        .init(color: SamLinearColor.temperatureHot, location: 0.54), .init(color: SamLinearColor.temperatureVeryHot, location: 0.7),
    ], startPoint: .leading, endPoint: .trailing)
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
struct CurveCaptionRow<Trailing: View>: View {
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

/// The x axis across and the level up (0-1) inside one rectangle.
struct CurvePlot {
    let rect: CGRect
    let domain: ClosedRange<Double>

    func x(_ value: Double) -> CGFloat {
        rect.minX + rect.width * (value - domain.lowerBound) / (domain.upperBound - domain.lowerBound)
    }

    func value(_ x: CGFloat) -> Double {
        domain.lowerBound + Double((x - rect.minX) / rect.width) * (domain.upperBound - domain.lowerBound)
    }

    func y(_ level: Double) -> CGFloat { rect.maxY - rect.height * level }
    func point(_ value: Double, _ level: Double) -> CGPoint { CGPoint(x: x(value), y: y(level)) }

    func samples(_ line: RisingLine) -> [CGPoint] {
        stride(from: domain.lowerBound, through: domain.upperBound, by: (domain.upperBound - domain.lowerBound) / 240)
            .map { point($0, line.level(at: $0)) }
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

/// Where a chart chip goes so it never covers another label or point: above its dot, else below, left, right, or a
/// far-side diagonal, kept inside the chart. With no clear spot it takes the one with the least overlap.
enum CurveChipPlacement {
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

/// The hover and drag tooltip: the point's value over the level there, in the chip look.
private struct CurveCard: View {
    let value: String
    let level: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).linearText(SamLinearMetrics.caption, weight: .medium)
            Text(level).linearText(SamLinearMetrics.caption, color: SamLinearColor.secondary)
        }
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: SamLinearMetrics.radius).fill(SamLinearColor.button)
            .shadow(color: SamLinearColor.quietKnobShadow, radius: 3, y: 1))
        .overlay(RoundedRectangle(cornerRadius: SamLinearMetrics.radius).strokeBorder(SamLinearColor.buttonRing, lineWidth: 1))
        .fixedSize()
        .allowsHitTesting(false)
    }
}

/// The target: a thin dashed `ink` line and its label left of it at the top, or right of it at the bottom when the left
/// side has no room.
private struct CurveTarget: View {
    let plot: CurvePlot
    let target: Double
    let band: Double
    let unit: String
    private static let labelWidth: CGFloat = 84
    private static let labelGap: CGFloat = 8

    private var flipped: Bool { plot.x(target - band) - Self.labelGap - Self.labelWidth < plot.rect.minX + 4 }

    /// Where the label sits, so the readout and the tooltip can avoid it.
    var labelRect: CGRect {
        flipped
            ? CGRect(x: plot.x(target + band) + Self.labelGap, y: plot.rect.maxY - 18, width: Self.labelWidth, height: 16)
            : CGRect(x: plot.x(target - band) - Self.labelGap - Self.labelWidth, y: plot.rect.minY + 2, width: Self.labelWidth, height: 16)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Path { $0.move(to: plot.point(target, 0)); $0.addLine(to: plot.point(target, 1)) }
                .stroke(SamLinearColor.ink.opacity(SamLinearMetrics.curveTargetOpacity),
                        style: StrokeStyle(lineWidth: SamLinearMetrics.curveTarget, dash: SamLinearMetrics.curveTargetDash))
            Text("Target \(Int(target)) \(unit)").linearText(SamLinearMetrics.caption, weight: .medium, color: SamLinearColor.secondary)
                .fixedSize().frame(width: 0, alignment: flipped ? .leading : .trailing)
                .position(x: flipped ? plot.x(target + band) + Self.labelGap : plot.x(target - band) - Self.labelGap,
                          y: flipped ? plot.rect.maxY - 10 : plot.rect.minY + 10)
        }
        .allowsHitTesting(false)
    }
}

/// The big reading in a chart corner: what is measured, its value, and the level now.
private struct CurveReadout: View {
    let reading: SeparateAppPage.Reading
    let value: Double
    let unit: String
    let rect: CGRect
    let trailing: Bool

    var body: some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 1) {
            Text(reading.title).linearText(SamLinearMetrics.caption, weight: .medium, color: SamLinearColor.tertiary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text("\(Int(value))")
                    .font(.system(size: SamLinearMetrics.chartReadoutValue, weight: .semibold))
                    .tracking(SamLinearMetrics.chartReadoutTracking).monospacedDigit()
                    .foregroundStyle(SamLinearColor.ink)
                Text(unit).linearText(SamLinearMetrics.chartReadoutUnit, weight: .medium, color: SamLinearColor.secondary)
            }
            Text(reading.detail).linearText(SamLinearMetrics.caption, color: SamLinearColor.tertiary)
        }
        .fixedSize()
        .frame(width: rect.width, height: rect.height, alignment: trailing ? .topTrailing : .topLeading)
        .position(x: rect.midX, y: rect.midY)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

/// The editor for a `SeparateAppPage.Chart`. Drag a point to move it, double-click it to type exact values, double-click or
/// right-click the chart to add one. With a target the whole line moves instead: press or drag anywhere. The readout holds
/// the numbers at rest; a card shows the line's values under the pointer while hovering or dragging.
struct CurveEditor: View {
    typealias Point = RisingLine.Point
    let chart: SeparateAppPage.Chart
    var reading: SeparateAppPage.Reading?
    var setTarget: (Double) -> Void = { _ in }
    let save: ([Point]) -> Void

    @State private var draft: [Point]?
    @State private var targetDraft: Double?
    /// The points on screen, for the key monitor, which keeps the view it was made in.
    @State private var latest: [Point] = []
    @State private var dragging: Int?
    @State private var hovered: Int?
    @State private var editing: Int?
    @State private var selected: Int?
    @State private var pointer: CGPoint?
    @State private var keyMonitor: Any?
    @State private var captionWidth = CurveLockedEnd.estimatedCaptionWidth
    @State private var cardSize = CGSize(width: 70, height: 34)
    static let chipMargin: CGFloat = 8

    /// The plot runs to the card's left and right edges; its labels sit inside, `appletRowPadding` from each edge.
    static let inset = EdgeInsets(top: 22, leading: 0, bottom: 22, trailing: 0)
    static let height: CGFloat = 240
    private static let hitTarget: CGFloat = 24
    private static let knob = SamLinearMetrics.curveKnob
    private static let space = "curve"

    private var domain: ClosedRange<Double> { chart.minimum...chart.maximum }
    private var points: [Point] { chart.points }
    private var shown: [Point] { draft ?? points }
    private var target: Double? { targetDraft ?? chart.target?.value }
    private var movesPoints: Bool { chart.target == nil && !chart.isFixed }

    private func line(_ points: [Point]) -> RisingLine {
        RisingLine(points: points, end: chart.end, minimum: chart.minimum, ceiling: chart.ceiling)
    }

    /// The line on screen: a dragged target's, else the dragged or saved points'.
    private var drawn: RisingLine { target.map { chart.line(target: $0) } ?? line(shown) }

    /// What a chip must not cover: the user's points, the locked end with its caption, and the axis labels.
    private func obstacles(plot: CGRect, knobs: [CGPoint], captionWidth: CGFloat) -> [CGRect] {
        let lock = position(chart.end, plot)
        let knobRects = knobs.map { CGRect(x: $0.x - Self.knob / 2, y: $0.y - Self.knob / 2, width: Self.knob, height: Self.knob) }
        let lockSize = CurveLockedEnd.size
        let percentLabels = [0.0, 0.5, 1.0].map { level in
            CGRect(x: plot.minX + SamLinearMetrics.appletRowPadding, y: plot.maxY - plot.height * level - 15, width: 30, height: 14)
        }
        return knobRects + percentLabels + [
            CGRect(x: lock.x - lockSize / 2, y: lock.y - lockSize / 2, width: lockSize, height: lockSize),
            CGRect(x: lock.x - lockSize - captionWidth, y: plot.minY - 18, width: captionWidth, height: 14),
            CGRect(x: plot.minX, y: plot.maxY + 5, width: plot.width, height: 14),
        ]
    }

    /// Top left under the 100% line. When the line would cross that box or the box would touch the target label, it moves
    /// to the bottom right.
    private func readoutLayout(plot: CurvePlot, line: RisingLine, label: CGRect, width: CGFloat) -> (rect: CGRect, trailing: Bool) {
        let size = SamLinearMetrics.chartReadoutBox
        let left = CGRect(x: SamLinearMetrics.appletRowPadding, y: plot.rect.minY + 10, width: size.width, height: size.height)
        let crosses = stride(from: left.minX, through: left.maxX + 12, by: 2).contains { x in
            plot.y(line.level(at: plot.value(x))) < left.maxY + 8
        }
        if !crosses && !left.insetBy(dx: -8, dy: -4).intersects(label) { return (left, false) }
        return (CGRect(x: width - SamLinearMetrics.appletRowPadding - size.width, y: plot.rect.maxY - 12 - size.height,
                       width: size.width, height: size.height), true)
    }

    private func targetMark(_ plot: CGRect) -> CurveTarget? {
        guard let target else { return nil }
        return CurveTarget(plot: CurvePlot(rect: plot, domain: domain), target: target, band: chart.target?.band ?? 0, unit: chart.unit)
    }

    var body: some View {
        GeometryReader { geo in
            let plot = CGRect(x: Self.inset.leading, y: Self.inset.top,
                              width: geo.size.width - Self.inset.leading - Self.inset.trailing,
                              height: geo.size.height - Self.inset.top - Self.inset.bottom)
            let area = CurvePlot(rect: plot, domain: domain)
            let mark = targetMark(plot)
            let layout = readoutLayout(plot: area, line: drawn, label: mark?.labelRect ?? .null, width: geo.size.width)
            let value = reading?.x
            ZStack(alignment: .topLeading) {
                CurveGrid(plot: area, ticks: chart.ticks, unit: chart.unit, readout: value == nil ? nil : layout.rect)
                mark
                hoverLayer(plot: plot)
                CurveLine(plot: area, line: drawn)
                if let target {
                    targetKnob(at: position(.init(x: target, level: 0.5), plot))
                } else if !chart.isFixed {
                    ForEach(shown.indices, id: \.self) { index in knob(index, plot: plot) }
                }
                // With a target the line reaches its end earlier, so the end's caption would mislead there.
                CurveLockedEnd(point: position(chart.end, plot), plot: plot, caption: chart.endCaption, detail: chart.endHelp,
                               showsCaption: chart.target == nil) { captionWidth = $0 }
                if let reading, let value {
                    CurveReadout(reading: reading, value: value, unit: chart.unit, rect: layout.rect, trailing: layout.trailing)
                    CurveNow(point: nowPoint(value, plot), color: CurveHeat.color(value, steps: chart.heat))
                }
                if let tip = tip(plot) {
                    card(tip, plot: plot, readout: value.map { _ in layout.rect }, label: mark?.labelRect, bounds: CGRect(origin: .zero, size: geo.size))
                }
            }
            .coordinateSpace(name: Self.space)
            .popover(isPresented: editingBinding, attachmentAnchor: .rect(.rect(anchor(plot))), arrowEdge: .top) {
                if let editing, points.indices.contains(editing) {
                    CurvePointEditor(chart: chart, index: editing, save: save) { self.editing = nil }.samOpaquePopover()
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
            if movesPoints, points.indices.contains(point - 1) { editing = point - 1 }
        }
        .onChange(of: chart.points, initial: true) { latest = $1 }
        .onAppear { if movesPoints { keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: deleteKey) } }
        .onDisappear {
            keyMonitor.map(NSEvent.removeMonitor)
            keyMonitor = nil
            selected = nil
        }
        // A switch between points and a target starts over, so the key monitor fits what is on screen.
        .id(movesPoints)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(chart.target.map { "\($0.title) \(Int($0.value)) \(chart.unit), give or take \(Int($0.band)) \(chart.unit)" } ?? chart.title)
    }

    private var editingBinding: Binding<Bool> {
        Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })
    }

    /// Tracks the pointer for the card. With a target the whole chart moves it: press or drag anywhere, release to save.
    /// On a line, double-click or right-click adds a point.
    @ViewBuilder
    private func hoverLayer(plot: CGRect) -> some View {
        let layer = Color.clear.contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .named(Self.space)) {
                if case .active(let location) = $0 { pointer = location } else { pointer = nil }
            }
        if chart.isFixed {
            layer
        } else if chart.target != nil {
            layer.gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                .onChanged { targetDraft = pickedTarget(at: $0.location, plot: plot) }
                .onEnded { _ in
                    if let targetDraft { setTarget(targetDraft) }
                    targetDraft = nil
                })
        } else {
            layer.onTapGesture(count: 2) { addPoint(at: $0, plot: plot) }
                .contextMenu {
                    Button("Add point here") { if let pointer { addPoint(at: pointer, plot: plot) } }
                        .disabled(pointer.map { !canAdd(at: $0, plot: plot) } ?? true)
                }
        }
    }

    /// The point the card describes: the dragged point or target, the hovered point, else the line under the pointer.
    private func tip(_ plot: CGRect) -> (point: Point, onKnob: Bool)? {
        if let dragging, shown.indices.contains(dragging) { return (shown[dragging], true) }
        if let targetDraft { return (.init(x: targetDraft, level: 0.5), true) }
        if movesPoints, let hovered, shown.indices.contains(hovered) { return (shown[hovered], true) }
        guard let pointer, editing == nil, plot.insetBy(dx: 0, dy: -Self.inset.top).contains(pointer) else { return nil }
        let x = min(max(CurvePlot(rect: plot, domain: domain).value(pointer.x).rounded(), domain.lowerBound), domain.upperBound)
        return (.init(x: x, level: drawn.level(at: x)), false)
    }

    private func levelText(_ level: Double) -> String {
        guard let levels = chart.levels, levels.count == 2 else { return "\(Int((level * 100).rounded()))%" }
        return "\(Int((levels[0] + (levels[1] - levels[0]) * level).rounded()).formatted()) \(chart.levelUnit)"
    }

    /// The card beside its point, kept inside the chart and off the labels, the other points, and the readout. A pointer on
    /// the line also gets a small dot there.
    private func card(_ tip: (point: Point, onKnob: Bool), plot: CGRect, readout: CGRect?, label: CGRect?, bounds: CGRect) -> some View {
        let at = position(tip.point, plot)
        let knobs = movesPoints ? shown.map { position($0, plot) }.filter { $0 != at } : []
        let blocked = obstacles(plot: plot, knobs: knobs, captionWidth: chart.target == nil ? captionWidth : 0) + [label, readout].compactMap { $0 }
        return ZStack(alignment: .topLeading) {
            if !tip.onKnob {
                Circle().fill(CurveHeat.color(tip.point.x, steps: chart.heat))
                    .overlay(Circle().strokeBorder(SamLinearColor.window, lineWidth: SamLinearMetrics.curveKnobRing))
                    .frame(width: Self.knob, height: Self.knob)
                    .position(at)
            }
            CurveCard(value: "\(Int(tip.point.x)) \(chart.unit)", level: levelText(tip.point.level))
                .onGeometryChange(for: CGSize.self, of: { $0.size }) { cardSize = $0 }
                .position(CurveChipPlacement.center(size: cardSize, dot: at, dotRadius: Self.knob / 2, avoiding: blocked,
                                                    in: bounds.insetBy(dx: Self.chipMargin, dy: 0)))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func anchor(_ plot: CGRect) -> CGRect {
        guard let editing, points.indices.contains(editing) else { return .zero }
        let p = position(points[editing], plot)
        return CGRect(x: p.x - Self.knob / 2, y: p.y - Self.knob / 2, width: Self.knob, height: Self.knob)
    }

    private func position(_ point: Point, _ plot: CGRect) -> CGPoint { CurvePlot(rect: plot, domain: domain).point(point.x, point.level) }

    private func value(at location: CGPoint, _ plot: CGRect) -> Point {
        .init(x: CurvePlot(rect: plot, domain: domain).value(location.x).rounded(),
              level: (Double((plot.maxY - location.y) / plot.height) * 100).rounded() / 100)
    }

    private func nowPoint(_ now: Double, _ plot: CGRect) -> CGPoint {
        position(.init(x: min(max(now, domain.lowerBound), domain.upperBound), level: drawn.level(at: now)), plot)
    }

    private func knob(_ index: Int, plot: CGRect) -> some View {
        let point = shown[index]
        let active = dragging == index || hovered == index || editing == index || selected == index
        return Circle().fill(SamLinearColor.window)
            .overlay(Circle().strokeBorder(CurveHeat.color(point.x, steps: chart.heat), lineWidth: SamLinearMetrics.curveKnobRing))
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
                Button("Remove point", role: .destructive) { remove(index) }.disabled(points.count <= 1)
            }
            .position(position(point, plot))
            .accessibilityElement()
            .accessibilityLabel("Point \(index + 1): \(Int(point.x)) \(chart.unit), \(Int((point.level * 100).rounded()))%")
            .accessibilityAction(named: "Edit") { editing = index }
    }

    /// The target's handle at 50%: the same white knob as a point, drawn only; the chart takes the drag.
    private func targetKnob(at point: CGPoint) -> some View {
        Circle().fill(SamLinearColor.window)
            .overlay(Circle().strokeBorder(CurveHeat.color(target ?? 0, steps: chart.heat), lineWidth: SamLinearMetrics.curveKnobRing))
            .frame(width: targetDraft == nil ? Self.knob : Self.knob + 2, height: targetDraft == nil ? Self.knob : Self.knob + 2)
            .position(point)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// The whole value under the pointer, kept inside the target's range.
    private func pickedTarget(at location: CGPoint, plot: CGRect) -> Double {
        min(max(value(at: location, plot).x, chart.target?.minimum ?? chart.minimum), chart.target?.maximum ?? chart.maximum)
    }

    /// A dragged point stays between its neighbors: at least 1 apart, below the locked end, and never higher than the next
    /// point or lower than the one before, so the line keeps rising.
    private func move(_ index: Int, to location: CGPoint, plot: CGRect) {
        var next = points
        guard next.indices.contains(index) else { return }
        let picked = value(at: location, plot)
        let low = index > 0 ? next[index - 1] : nil
        let high = index < next.count - 1 ? next[index + 1] : chart.end
        next[index] = .init(x: min(max(picked.x, (low?.x ?? domain.lowerBound - 1) + 1), high.x - 1),
                            level: min(max(picked.level, low?.level ?? 0), high.level))
        dragging = index
        draft = next
    }

    private func remove(_ index: Int) {
        var next = latest
        guard next.count > 1, next.indices.contains(index) else { return }
        next.remove(at: index)
        save(next)
        selected = nil
        hovered = nil
    }

    /// Delete or Backspace removes the hovered or selected point, unless a text field or the point editor has the keys.
    private func deleteKey(_ event: NSEvent) -> NSEvent? {
        guard [51, 117].contains(event.keyCode),
              event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.function, .numericPad]).isEmpty,
              editing == nil, !(event.window?.firstResponder is NSText),
              let index = hovered ?? selected, latest.count > 1 else { return event }
        remove(index)
        return nil
    }

    /// New points go only inside the plot, below the locked end, at a free x.
    private func canAdd(at location: CGPoint, plot: CGRect) -> Bool {
        let x = value(at: location, plot).x
        return plot.insetBy(dx: -4, dy: -4).contains(location) && points.count < chart.maxPoints
            && x <= chart.ceiling && !points.contains { $0.x == x }
    }

    private func addPoint(at location: CGPoint, plot: CGRect) {
        guard canAdd(at: location, plot: plot) else { return }
        let x = value(at: location, plot).x
        let next = line(points + [.init(x: x, level: line(points).level(at: x))]).points
        save(next)
        editing = next.firstIndex { $0.x == x }
    }
}

/// Three thin guides at 0, 50 and 100%, and 10 pt `tertiary` labels for the level and for the x ticks. A % label near the
/// readout leaves, since the readout already says the level.
private struct CurveGrid: View {
    let plot: CurvePlot
    let ticks: [Double]
    let unit: String
    let readout: CGRect?
    private static let labelSize: CGFloat = 10
    private static let levels = [0.0, 0.5, 1.0]

    private func percentRect(_ level: Double) -> CGRect {
        CGRect(x: plot.rect.minX + SamLinearMetrics.appletRowPadding, y: plot.y(level) - 15, width: 30, height: 14)
    }

    private func shows(_ rect: CGRect) -> Bool {
        guard let readout else { return true }
        let near = rect.minY < readout.maxY + 16 && rect.maxY > readout.minY - 4
        return !(near && rect.maxX > readout.minX - 8 && rect.minX < readout.maxX + 8)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Path { path in
                for level in Self.levels {
                    path.move(to: plot.point(plot.domain.lowerBound, level)); path.addLine(to: plot.point(plot.domain.upperBound, level))
                }
            }
            .stroke(SamLinearColor.line.opacity(SamLinearMetrics.curveGridOpacity), lineWidth: SamLinearMetrics.curveGrid)
            ForEach(Self.levels, id: \.self) { level in
                let rect = percentRect(level)
                if shows(rect) {
                    label("\(Int(level * 100))%").frame(width: rect.width, height: rect.height, alignment: .leading)
                        .position(x: rect.midX, y: rect.midY)
                }
            }
            ForEach(ticks, id: \.self) { tick in
                label(tick == ticks.last ? "\(Int(tick)) \(unit)" : "\(Int(tick))")
                    .position(x: plot.x(tick), y: plot.rect.maxY + 12)
            }
        }
        .allowsHitTesting(false)
    }

    private func label(_ text: String) -> some View {
        Text(text).linearText(Self.labelSize, color: SamLinearColor.tertiary).monospacedDigit().fixedSize()
    }
}

/// The line in the heat colors, over the same colors fading from 16% to clear by 60% down.
private struct CurveLine: View {
    let plot: CurvePlot
    let line: RisingLine

    var body: some View {
        let points = plot.samples(line)
        ZStack {
            plot.area(points).fill(CurveHeat.gradient)
                .mask(LinearGradient(stops: [.init(color: .white.opacity(SamLinearMetrics.curveFillTop), location: SamLinearMetrics.curveFillStops.top),
                                             .init(color: .white.opacity(0), location: SamLinearMetrics.curveFillStops.end)],
                                     startPoint: .top, endPoint: .bottom))
            Path { $0.addLines(points) }
                .stroke(CurveHeat.gradient, style: StrokeStyle(lineWidth: SamLinearMetrics.curveLine, lineCap: .round, lineJoin: .round))
        }
        .allowsHitTesting(false)
    }
}

/// The fixed end of every line: an ink dot with a lock, unlike the user's white points, and its label to the left above
/// the plot; it never moves.
private struct CurveLockedEnd: View {
    let point: CGPoint
    let plot: CGRect
    let caption: String
    let detail: String
    var showsCaption = true
    var measured: (CGFloat) -> Void = { _ in }
    static let size = SamLinearMetrics.curveLock
    static let captionGap: CGFloat = 16
    static let estimatedCaptionWidth: CGFloat = 130

    var body: some View {
        ZStack(alignment: .topLeading) {
            if showsCaption {
                Text(caption)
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
                .help(detail)
        }
        .accessibilityElement()
        .accessibilityLabel("Locked end point: \(caption)")
    }
}

/// The live reading on the line: a dot filled in its heat color with a `window` ring and a soft glow.
private struct CurveNow: View {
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

/// The double-click popover: exact values for one point, each clamped so the line keeps rising.
private struct CurvePointEditor: View {
    let chart: SeparateAppPage.Chart
    let index: Int
    let save: ([RisingLine.Point]) -> Void
    let close: () -> Void

    private var point: RisingLine.Point { chart.points[index] }
    private var low: RisingLine.Point? { index > 0 ? chart.points[index - 1] : nil }
    private var high: RisingLine.Point? { index < chart.points.count - 1 ? chart.points[index + 1] : nil }

    private var xRange: ClosedRange<Int> {
        let lower = low.map { Int($0.x) + 1 } ?? Int(chart.minimum)
        return lower...max(lower, high.map { Int($0.x) - 1 } ?? Int(chart.ceiling))
    }

    private var levelRange: ClosedRange<Int> {
        let lower = low.map { Int(($0.level * 100).rounded()) } ?? 0
        return lower...max(lower, high.map { Int(($0.level * 100).rounded()) } ?? 100)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SamLinearMetrics.sectionCaptionBelow) {
            SamLinearAppletGroup {
                SamLinearAppletRow(chart.valueName) {
                    SamStepperField(chart.valueName, value: binding(\.x, scale: 1), in: xRange, unit: chart.unit)
                }
                SamLinearAppletRow(chart.levelName) {
                    SamStepperField(chart.levelName, value: binding(\.level, scale: 100), in: levelRange, step: 5, unit: "%")
                }
            }
            HStack {
                if chart.points.count > 1 {
                    Button("Remove point", role: .destructive) {
                        var points = chart.points
                        points.remove(at: index)
                        save(points)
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

    private func binding(_ key: WritableKeyPath<RisingLine.Point, Double>, scale: Double) -> Binding<Int> {
        Binding(get: { Int((point[keyPath: key] * scale).rounded()) }, set: { value in
            var points = chart.points
            points[index][keyPath: key] = Double(value) / scale
            save(points)
        })
    }
}

/// The last readings as a line, with the newest value beside its name.
struct CurveHistory: View {
    /// One value every five seconds, for five minutes.
    struct Samples {
        private(set) var values: [Double] = []
        private var last: ContinuousClock.Instant?
        static let slots = 60

        var lowest: Double { values.min() ?? .infinity }

        mutating func add(_ value: Double, at now: ContinuousClock.Instant = .now) {
            guard value.isFinite, last.map({ $0.duration(to: now) > .seconds(4) }) ?? true else { return }
            last = now
            values = (values + [value]).suffix(Self.slots)
        }
    }

    let title: String
    let value: String
    let samples: Samples
    let range: ClosedRange<Double>

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).linearText()
                Spacer(minLength: 8)
                Text(value).linearText(color: SamLinearColor.appletSecondary).monospacedDigit()
            }
            // A short history keeps to the right, so the line moves in and never stretches.
            SamAreaChart(values: Array(repeating: .nan, count: max(0, Samples.slots - samples.values.count)) + samples.values,
                         range: range, color: SamLinearColor.accent, quietBackground: true)
                .frame(height: 56)
        }
        .padding(.horizontal, SamLinearMetrics.appletRowPadding)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}
