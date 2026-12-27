import AppKit
import XCTest
@testable import MPTLogic

private typealias RulerUnit = MPTLogic.Unit

final class RulerSpaceMarkProps: XCTestCase {
    private static let label = CGSize(width: 60, height: 20)

    /// Four displays: the main one, one left of it, one below it, and one above and left.
    private static let screens = [
        CGRect(x: 0, y: 0, width: 1512, height: 982), CGRect(x: -1920, y: 0, width: 1920, height: 1080),
        CGRect(x: 0, y: -1080, width: 1920, height: 1080), CGRect(x: -2560, y: 1080, width: 2560, height: 1440),
    ]

    func testLongerDirectionPicksTheAxis() {
        let origin = CGPoint(x: 100, y: 100)
        XCTAssertEqual(RulerSpaceMark(from: origin, to: CGPoint(x: 180, y: 130)).axis, .horizontal)
        XCTAssertEqual(RulerSpaceMark(from: origin, to: CGPoint(x: 20, y: 130)).axis, .horizontal)
        XCTAssertEqual(RulerSpaceMark(from: origin, to: CGPoint(x: 130, y: 180)).axis, .vertical)
        XCTAssertEqual(RulerSpaceMark(from: origin, to: CGPoint(x: 130, y: 20)).axis, .vertical)
        XCTAssertEqual(RulerSpaceMark(from: origin, to: CGPoint(x: 140, y: 140)).axis, .horizontal)
    }

    func testMarkMeasuresOnlyItsAxisOnEveryDisplay() {
        forAll("a mark is as long as the pull along its axis") { g in
            let screen = g.pick(Self.screens)
            // Half points are the pixels of a 2x display.
            func place(_ range: ClosedRange<CGFloat>) -> CGFloat { (CGFloat(g.double(Double(range.lowerBound)...Double(range.upperBound))) * 2).rounded() / 2 }
            let origin = CGPoint(x: place(screen.minX...screen.maxX), y: place(screen.minY...screen.maxY))
            let point = CGPoint(x: place(screen.minX...screen.maxX), y: place(screen.minY...screen.maxY))
            let mark = RulerSpaceMark(from: origin, to: point)
            let sideways = mark.axis == .horizontal
            let pull = sideways ? abs(point.x - origin.x) : abs(point.y - origin.y)
            let back = RulerSpaceMark(from: point, to: origin)
            guard mark.length == mark.length.rounded(), abs(mark.length - pull) <= 0.5 else { return "\(mark.length) for \(pull)" }
            guard back.length == mark.length else { return "\(back.length) backwards, \(mark.length) forwards" }
            return (sideways ? mark.line.width : mark.line.height) == max(mark.length, 1) ? nil : "line \(mark.line)"
        }
    }

    func testHalfPointsRoundTheSameWayLeftOfTheMainDisplay() {
        XCTAssertEqual(RulerSpaceMark.snapped(10.5), 11)
        XCTAssertEqual(RulerSpaceMark.snapped(-10.5), -10)
        let right = RulerSpaceMark(from: CGPoint(x: 100.5, y: 0), to: CGPoint(x: 140, y: 0))
        let left = RulerSpaceMark(from: CGPoint(x: -1819.5, y: 0), to: CGPoint(x: -1780, y: 0))
        XCTAssertEqual(right.length, left.length)
    }

    func testReadingInEveryUnitAtOneAndTwoTimes() {
        // The same 480 points: a 24-inch 1x display, then a 14-inch 2x laptop.
        let oneTimes = NSScreen.dpmm(resolution: CGSize(width: 1920, height: 1080), physicalSize: CGSize(width: 531, height: 299)).width
        let twoTimes = NSScreen.dpmm(resolution: CGSize(width: 1512, height: 982), physicalSize: CGSize(width: 302, height: 196)).width
        let expected: [(CGFloat, RulerUnit, String)] = [
            (oneTimes, .pixels, "480"), (oneTimes, .millimeters, "132.8"), (oneTimes, .inches, "5.226"),
            (twoTimes, .pixels, "480"), (twoTimes, .millimeters, "95.9"), (twoTimes, .inches, "3.775"),
        ]
        for (dpmm, unit, text) in expected {
            XCTAssertEqual(rulerReading(480, unit: unit, dpmm: dpmm), text, "\(unit.abbreviation) at \(dpmm)")
        }
    }

    func testDraggingAnEndMovesOnlyThatEnd() {
        var mark = RulerSpaceMark(from: CGPoint(x: -300, y: -40), to: CGPoint(x: -100, y: -44))
        mark.move(.second, to: -49.6)
        XCTAssertEqual([mark.first, mark.second, mark.cross, mark.length], [-300, -50, -40, 250])
        // Past the other end the space turns around instead of going below zero.
        mark.move(.first, to: 10)
        XCTAssertEqual([mark.first, mark.second, mark.length], [10, -50, 60])
        XCTAssertEqual(mark.line.minX, -50)
    }

    func testLayoutStaysOnItsDisplayAndNearTheMark() {
        forAll("the label is on the display and every part is in the frame") { g in
            let screen = g.pick(Self.screens)
            let area = screen.insetBy(dx: 1, dy: 1)
            func point() -> CGPoint {
                CGPoint(x: g.double(Double(area.minX)...Double(area.maxX)), y: g.double(Double(area.minY)...Double(area.maxY)))
            }
            let mark = RulerSpaceMark(from: point(), to: point())
            let layout = RulerSpaceMarkLayout(mark: mark, labelSize: Self.label, screen: screen)
            guard screen.contains(layout.label) else { return "label \(layout.label) off \(screen)" }
            guard (layout.strokes + layout.hitAreas).allSatisfy(layout.frame.contains) else { return "part outside \(layout.frame)" }
            return nil
        }
    }

    func testLabelMovesToTheOtherSideAtTheScreenEdge() {
        let screen = Self.screens[0]
        let top = RulerSpaceMark(from: CGPoint(x: 200, y: 975), to: CGPoint(x: 400, y: 975))
        XCTAssertLessThan(RulerSpaceMarkLayout(mark: top, labelSize: Self.label, screen: screen).label.maxY, top.cross)
        let right = RulerSpaceMark(from: CGPoint(x: 1500, y: 200), to: CGPoint(x: 1500, y: 400))
        XCTAssertLessThan(RulerSpaceMarkLayout(mark: right, labelSize: Self.label, screen: screen).label.maxX, right.cross)
    }

    func testOnlyTheMarkTakesClicks() {
        let mark = RulerSpaceMark(from: CGPoint(x: -400, y: -200), to: CGPoint(x: -200, y: -200))
        let layout = RulerSpaceMarkLayout(mark: mark, labelSize: Self.label, screen: Self.screens[2].offsetBy(dx: -1920, dy: 0))
        XCTAssertEqual(layout.part(at: CGPoint(x: layout.label.midX, y: layout.label.midY)), .label)
        XCTAssertEqual(layout.part(at: CGPoint(x: -400, y: -200)), .end(.first))
        XCTAssertEqual(layout.part(at: CGPoint(x: -200, y: -200)), .end(.second))
        XCTAssertEqual(layout.part(at: CGPoint(x: -340, y: -200)), .line)
        XCTAssertNil(layout.part(at: CGPoint(x: -340, y: -185)))
        XCTAssertNil(layout.part(at: CGPoint(x: -300, y: -215)))
    }

    func testShortMarkKeepsTheNearestEnd() {
        let mark = RulerSpaceMark(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 108, y: 100))
        let layout = RulerSpaceMarkLayout(mark: mark, labelSize: Self.label, screen: Self.screens[0])
        XCTAssertEqual(layout.part(at: CGPoint(x: 102, y: 100)), .end(.first))
        XCTAssertEqual(layout.part(at: CGPoint(x: 106, y: 100)), .end(.second))
    }
}
