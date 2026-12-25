import Foundation

/// A line that never falls, from the user's points to one fixed end: what a separate app's chart draws
/// (`SeparateAppPage.Chart`), and the math of every curve that must rise smoothly.
nonisolated struct RisingLine: Equatable, Sendable {
    struct Point: Codable, Equatable, Sendable {
        var x: Double
        /// 0 at the lowest level, 1 at the highest.
        var level: Double
    }

    private(set) var points: [Point]
    let end: Point

    /// Sorts by x, clamps every value, drops repeated and unreadable points and those over `ceiling`, and keeps the level rising.
    init(points: [Point], end: Point, minimum: Double, ceiling: Double) {
        var floor = 0.0
        var cleaned: [Point] = []
        for point in points.filter({ $0.x.isFinite && $0.level.isFinite && $0.x <= ceiling }).sorted(by: { $0.x < $1.x }) {
            let x = max(point.x, minimum)
            guard cleaned.last.map({ x > $0.x }) ?? true else { continue }
            floor = max(floor, min(max(point.level, 0), 1))
            cleaned.append(Point(x: x, level: floor))
        }
        self.points = cleaned
        self.end = end
    }

    func level(at x: Double) -> Double { Self.level(at: x, through: points + [end]) }

    /// A monotone cubic (Fritsch-Carlson) through rising points: smooth, never past a point, never falling. Flat before
    /// the first point and after the last.
    static func level(at x: Double, through points: [Point]) -> Double {
        guard let first = points.first, let last = points.last else { return 1 }
        if x <= first.x { return first.level }
        if x >= last.x { return last.level }
        let upper = points.firstIndex { $0.x >= x } ?? points.count - 1
        let k = upper - 1
        let low = points[k], high = points[upper]
        let width = high.x - low.x
        let t = (x - low.x) / width
        let m = tangents(points)
        let t2 = t * t, t3 = t2 * t
        let value = (2 * t3 - 3 * t2 + 1) * low.level + (t3 - 2 * t2 + t) * width * m[k]
            + (-2 * t3 + 3 * t2) * high.level + (t3 - t2) * width * m[upper]
        return min(max(value, low.level), high.level)
    }

    private static func tangents(_ points: [Point]) -> [Double] {
        let secants = zip(points, points.dropFirst()).map { ($1.level - $0.level) / ($1.x - $0.x) }
        var m = [secants[0]] + zip(secants, secants.dropFirst()).map { $0 * $1 <= 0 ? 0 : ($0 + $1) / 2 } + [secants[secants.count - 1]]
        for (k, secant) in secants.enumerated() {
            if secant == 0 { m[k] = 0; m[k + 1] = 0; continue }
            let a = m[k] / secant, b = m[k + 1] / secant
            let length = a * a + b * b
            if length > 9 {
                let scale = 3 / length.squareRoot()
                m[k] = scale * a * secant
                m[k + 1] = scale * b * secant
            }
        }
        return m
    }

    /// Points as a page change sends them, such as "58:0,64:0.1".
    static func text(_ points: [Point]) -> String { points.map { "\($0.x):\($0.level)" }.joined(separator: ",") }

    static func points(_ text: String) -> [Point]? {
        let pairs = text.split(separator: ",").map { $0.split(separator: ":").compactMap { Double($0) } }
        guard !pairs.isEmpty, pairs.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isFinite) }) else { return nil }
        return pairs.map { Point(x: $0[0], level: $0[1]) }
    }
}
