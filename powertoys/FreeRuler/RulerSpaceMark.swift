import CoreGraphics

/// The space between two edges: a straight line in global screen points, sideways or up and down.
struct RulerSpaceMark: Equatable {
    enum End { case first, second }

    let axis: Orientation
    /// The line's place on the other axis.
    private(set) var cross: CGFloat
    private(set) var first: CGFloat
    private(set) var second: CGFloat

    /// `display` is the display under `origin`. The line is one point thick, so at that display's top or right edge it
    /// moves in by that point. Without this it would lie on no display, or on the next one.
    init(from origin: CGPoint, to point: CGPoint, display: CGRect? = nil) {
        let axis: Orientation = abs(point.x - origin.x) >= abs(point.y - origin.y) ? .horizontal : .vertical
        self.axis = axis
        let last = display.map { axis == .horizontal ? $0.maxY - 1 : $0.maxX - 1 } ?? .infinity
        cross = min(Self.snapped(axis == .horizontal ? origin.y : origin.x), last)
        first = Self.snapped(Self.position(of: origin, along: axis))
        second = Self.snapped(Self.position(of: point, along: axis))
    }

    /// The display that holds `point`. A pointer pushed against a top or right edge reports the edge itself, which
    /// `contains` leaves out.
    static func display(holding point: CGPoint, in frames: [CGRect]) -> CGRect? {
        frames.first { $0.contains(point) } ?? frames.first {
            $0.minX <= point.x && point.x <= $0.maxX && $0.minY <= point.y && point.y <= $0.maxY
        }
    }

    var length: CGFloat { abs(second - first) }

    var line: CGRect { rect(from: min(first, second), length: max(length, 1), cross: cross, thickness: 1) }

    func position(of end: End) -> CGFloat { end == .first ? first : second }

    /// Keep the axis and the order of the handles, even when the ends have crossed.
    mutating func translate(dx: CGFloat, dy: CGFloat) {
        let along = axis == .horizontal ? dx : dy
        first += along
        second += along
        cross += axis == .horizontal ? dy : dx
    }

    mutating func move(_ end: End, to position: CGFloat) {
        switch end {
        case .first: first = Self.snapped(position)
        case .second: second = Self.snapped(position)
        }
    }

    static func position(of point: CGPoint, along axis: Orientation) -> CGFloat {
        axis == .horizontal ? point.x : point.y
    }

    /// Halves round up, as on the rulers. `rounded()` rounds them down left of or below the main display.
    static func snapped(_ position: CGFloat) -> CGFloat { (position + 0.5).rounded(.down) }

    fileprivate func rect(from start: CGFloat, length: CGFloat, cross: CGFloat, thickness: CGFloat) -> CGRect {
        axis == .horizontal
            ? CGRect(x: start, y: cross, width: length, height: thickness)
            : CGRect(x: cross, y: start, width: thickness, height: length)
    }
}

/// Where each part of a mark sits, in global screen points.
struct RulerSpaceMarkLayout: Equatable {
    enum Part: Equatable { case label, line, end(RulerSpaceMark.End) }

    /// Room for the outline and its shadow.
    static let haloWidth: CGFloat = 3
    private static let capReach: CGFloat = 6
    private static let labelGap: CGFloat = 6
    private static let handleReach: CGFloat = 7
    private static let lineReach: CGFloat = 3

    let strokes: [CGRect]
    let label: CGRect
    let frame: CGRect
    /// Only these areas take clicks; everything beside them goes to the app below.
    var hitAreas: [CGRect] { [label, lineArea] + handles.map(\.area) }

    private struct Handle: Equatable {
        let end: RulerSpaceMark.End
        let position: CGFloat
        let area: CGRect
    }

    private let axis: Orientation
    private let lineArea: CGRect
    private let handles: [Handle]

    init(mark: RulerSpaceMark, labelSize: CGSize, screen: CGRect?) {
        let low = min(mark.first, mark.second), high = max(mark.first, mark.second)
        let capLength = Self.capReach * 2 + 1
        func cap(at position: CGFloat) -> CGRect {
            mark.rect(from: position, length: 1, cross: mark.cross - Self.capReach, thickness: capLength)
        }
        axis = mark.axis
        // The edge lines sit inside the space, so the mark is exactly as long as its number.
        strokes = [mark.line, cap(at: low), cap(at: max(high - 1, low))]
        lineArea = mark.line.insetBy(dx: -Self.lineReach, dy: -Self.lineReach)
        handles = [RulerSpaceMark.End.first, .second].map { end in
            let position = mark.position(of: end)
            return Handle(end: end, position: position, area: mark.rect(
                from: position - Self.handleReach, length: Self.handleReach * 2,
                cross: mark.cross - Self.capReach - Self.haloWidth, thickness: capLength + Self.haloWidth * 2))
        }
        label = Self.labelFrame(mark: mark, size: labelSize, screen: screen)
        frame = handles.map(\.area).reduce(lineArea.union(label.insetBy(dx: -Self.haloWidth, dy: -Self.haloWidth))) { $0.union($1) }
    }

    func part(at point: CGPoint) -> Part? {
        if label.contains(point) { return .label }
        let position = RulerSpaceMark.position(of: point, along: axis)
        let handle = handles.filter { $0.area.contains(point) }
            .min { abs($0.position - position) < abs($1.position - position) }
        if let handle { return .end(handle.end) }
        return lineArea.contains(point) ? .line : nil
    }

    /// Above a sideways line and right of an upright one; on the other side where the screen ends.
    private static func labelFrame(mark: RulerSpaceMark, size: CGSize, screen: CGRect?) -> CGRect {
        let middle = (mark.first + mark.second) / 2
        let after = mark.cross + 1 + capReach + labelGap
        let before = mark.cross - capReach - labelGap
        var frame = CGRect(origin: .zero, size: size)
        switch mark.axis {
        case .horizontal: frame.origin = CGPoint(x: (middle - size.width / 2).rounded(), y: after)
        case .vertical: frame.origin = CGPoint(x: after, y: (middle - size.height / 2).rounded())
        }
        guard let area = screen?.insetBy(dx: haloWidth, dy: haloWidth) else { return frame }
        if mark.axis == .horizontal, frame.maxY > area.maxY { frame.origin.y = before - size.height }
        if mark.axis == .vertical, frame.maxX > area.maxX { frame.origin.x = before - size.width }
        frame.origin.x = max(area.minX, min(frame.minX, area.maxX - size.width))
        frame.origin.y = max(area.minY, min(frame.minY, area.maxY - size.height))
        return frame
    }
}
