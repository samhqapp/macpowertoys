import Foundation
import XCTest
@testable import MPTLogic

/// The order of the menu panel's Home, and where its parts sit while one is dragged.
@MainActor
final class HomeOrderProps: XCTestCase {
    private let standard = ["tiles", "fan", "awake", "separate.companion-two", "processes", "actions"]
    private let layout = HomeStackLayout(gap: 10, rowPadding: 4)

    private func shuffled(_ g: inout Gen, _ ids: [String]) -> [String] {
        var rest = ids, result: [String] = []
        while !rest.isEmpty { result.append(rest.remove(at: g.int(0...(rest.count - 1)))) }
        return result
    }

    private func parts(_ ids: [String]) -> [HomeStackLayout.Part] {
        ids.map { .init(id: $0, isRow: $0 == "fan" || $0 == "awake" || $0.hasPrefix("separate.")) }
    }

    func testNoSavedOrderIsTheStandardOrder() {
        XCTAssertEqual(HomeOrder.merged(HomeOrder.ids(""), standard: standard), standard)
        XCTAssertEqual(HomeOrder.ids("fan,fan,,tiles"), ["fan", "tiles"])
    }

    /// An app that joins the menu later lands after the row it follows by default, and nothing else moves.
    func testANewPartJoinsWithoutMovingTheOthers() {
        XCTAssertEqual(HomeOrder.merged(["processes", "tiles", "awake", "actions"], standard: standard),
                       ["processes", "tiles", "fan", "awake", "separate.companion-two", "actions"])
        forAll("merged keeps the saved order and holds every part once") { g in
            let saved = Array(self.shuffled(&g, self.standard).prefix(g.int(0...self.standard.count)))
            let merged = HomeOrder.merged(saved, standard: self.standard)
            guard merged.filter(saved.contains) == saved else { return "\(saved) became \(merged)" }
            return merged.sorted() == self.standard.sorted() ? nil : "\(saved): \(merged) lost or repeated a part"
        }
    }

    func testOnlyAPressThatGoesUpOrDownMovesAPart() {
        XCTAssertTrue(HomeOrder.isDrag(CGSize(width: 1, height: -4)))
        XCTAssertFalse(HomeOrder.isDrag(CGSize(width: 4, height: 1)), "a click on a segment that slips sideways")
        XCTAssertFalse(HomeOrder.isDrag(CGSize(width: -3, height: 3)))
    }

    func testAPartThatIsNotOnScreenKeepsItsPlace() {
        XCTAssertEqual(HomeOrder.saving(["awake", "tiles", "processes"], into: ["tiles", "fan", "awake", "processes"]),
                       ["awake", "fan", "tiles", "processes"])
        forAll("saving keeps hidden parts in place") { g in
            let all = self.shuffled(&g, self.standard)
            let shown = self.shuffled(&g, all.filter { _ in g.int(0...2) > 0 })
            let saved = HomeOrder.saving(shown, into: all)
            for (old, new) in zip(all, saved) where !shown.contains(old) && old != new { return "\(old) moved in \(saved)" }
            return saved.filter(shown.contains) == shown ? nil : "\(shown) saved as \(saved)"
        }
    }

    /// Rows next to each other share one card, so the stack is as tall as the panel was with one card of rows.
    func testRowsShareOneCard() {
        let heights: [String: CGFloat] = ["tiles": 266, "fan": 32, "awake": 32, "processes": 182, "actions": 32]
        let joined = layout.frames(parts(["tiles", "fan", "awake", "processes", "actions"]), heights: heights)
        XCTAssertEqual(joined.height, 266 + 10 + 72 + 10 + 182 + 10 + 32)
        XCTAssertEqual(joined.tops["fan"], 280)
        XCTAssertEqual(joined.tops["awake"], 312)
        let apart = layout.frames(parts(["fan", "tiles", "awake", "processes", "actions"]), heights: heights)
        XCTAssertEqual(apart.height, joined.height + 18)
    }

    func testADragMovesOnlyTheDraggedPart() {
        let heights: [String: CGFloat] = ["tiles": 266, "fan": 32, "awake": 32, "processes": 182, "actions": 32]
        let rest = parts(["tiles", "fan", "awake", "processes", "actions"])
        XCTAssertEqual(layout.order(rest, heights: heights, dragging: "awake", by: -10).map(\.id), rest.map(\.id))
        XCTAssertEqual(layout.order(rest, heights: heights, dragging: "awake", by: -20).map(\.id),
                       ["tiles", "awake", "fan", "processes", "actions"])
        XCTAssertEqual(layout.order(rest, heights: heights, dragging: "tiles", by: 250).map(\.id),
                       ["fan", "awake", "processes", "tiles", "actions"])
        forAll("a drag keeps the order of the others") { g in
            let start = self.parts(self.shuffled(&g, self.standard))
            let sizes = Dictionary(uniqueKeysWithValues: start.map { ($0.id, CGFloat(g.int(20...300))) })
            let id = g.pick(start).id
            let next = self.layout.order(start, heights: sizes, dragging: id, by: CGFloat(g.double(-900...900)))
            guard next.filter({ $0.id != id }) == start.filter({ $0.id != id }), next.count == start.count else {
                return "\(start.map(\.id)) became \(next.map(\.id)) with \(id)"
            }
            return self.layout.order(start, heights: sizes, dragging: id, by: 0) == start ? nil : "a drag of 0 moved \(id)"
        }
    }
}
