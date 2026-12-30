import CoreGraphics

/// The order of the parts of the menu panel's Home, saved as their IDs.
nonisolated enum HomeOrder {
    static let key = "tray.homeOrder"

    static func ids(_ text: String) -> [String] {
        var seen: Set<String> = []
        return text.split(separator: ",").map(String.init).filter { seen.insert($0).inserted }
    }

    /// The saved order with every part of `standard` it lacks, each after the part it follows by default.
    static func merged(_ saved: [String], standard: [String]) -> [String] {
        var result = saved
        for (index, id) in standard.enumerated() where !result.contains(id) {
            let before = standard[..<index].last { result.contains($0) }
            result.insert(id, at: before.flatMap { result.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
        }
        return result
    }

    /// A press that goes up or down moves its part. One that slips sideways is still a click.
    static func isDrag(_ translation: CGSize) -> Bool { abs(translation.height) > abs(translation.width) }

    /// Puts the parts on screen in their new order. A part that is not on screen, such as a tool that is off, keeps its place.
    static func saving(_ shown: [String], into all: [String]) -> [String] {
        var next = shown.makeIterator()
        return all.map { shown.contains($0) ? next.next() ?? $0 : $0 }
    }
}

/// Where the parts of Home sit. Rows that follow each other share one card, and everything else is a card of its own.
nonisolated struct HomeStackLayout: Equatable {
    struct Part: Equatable {
        let id: String
        let isRow: Bool
    }

    /// Between two cards, and above the first and below the last row of a card.
    let gap: CGFloat, rowPadding: CGFloat

    func startsCard(_ index: Int, in parts: [Part]) -> Bool { index == 0 || !parts[index].isRow || !parts[index - 1].isRow }
    func endsCard(_ index: Int, in parts: [Part]) -> Bool { index == parts.count - 1 || startsCard(index + 1, in: parts) }

    func space(above index: Int, in parts: [Part]) -> CGFloat {
        guard startsCard(index, in: parts) else { return 0 }
        return (index == 0 ? 0 : gap) + (parts[index].isRow ? rowPadding : 0)
    }

    func space(below index: Int, in parts: [Part]) -> CGFloat { parts[index].isRow && endsCard(index, in: parts) ? rowPadding : 0 }

    typealias Frames = (tops: [String: CGFloat], height: CGFloat)

    /// The top of each part, and the height of the whole stack.
    func frames(_ parts: [Part], heights: [String: CGFloat]) -> Frames {
        var tops: [String: CGFloat] = [:], y: CGFloat = 0
        for (index, part) in parts.enumerated() {
            y += space(above: index, in: parts)
            tops[part.id] = y
            y += (heights[part.id] ?? 0) + space(below: index, in: parts)
        }
        return (tops, y)
    }

    /// The order while `id` is dragged by `distance`. It passes a part when its leading edge crosses the middle of that part.
    func order(_ parts: [Part], heights: [String: CGFloat], dragging id: String, by distance: CGFloat) -> [Part] {
        guard let source = parts.firstIndex(where: { $0.id == id }) else { return parts }
        let tops = frames(parts, heights: heights).tops
        let top = (tops[id] ?? 0) + distance, bottom = top + (heights[id] ?? 0)
        let middle = { (part: Part) in (tops[part.id] ?? 0) + (heights[part.id] ?? 0) / 2 }
        let target = source - parts[..<source].filter { top < middle($0) }.count
            + parts[(source + 1)...].filter { bottom > middle($0) }.count
        var next = parts
        next.insert(next.remove(at: source), at: target)
        return next
    }
}
