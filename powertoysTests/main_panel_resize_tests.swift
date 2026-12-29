import SamUI
import SwiftUI
import XCTest
@testable import powertoys

@MainActor
final class MainPanelResizeTests: XCTestCase {
    func testTheMoveStartsAtTheOldSizeAndEndsAtTheNewOne() {
        let resize = MainPanelResize()
        resize.shown = CGSize(width: 356, height: 600)
        resize.begin(reduceMotion: false)
        let began = Date(timeIntervalSinceReferenceDate: 0)
        var widths: [CGFloat] = []
        for frame in 0...14 {
            let progress = resize.progress(at: began.addingTimeInterval(Double(frame) / 60))
            widths.append(MainPanelResize.between(resize.start?.width, 440, progress))
        }
        XCTAssertEqual(widths.first, 356)
        XCTAssertEqual(widths.last, 440)
        XCTAssertEqual(widths, widths.sorted(), "the panel only grows")
        XCTAssertLessThan(zip(widths, widths.dropFirst()).map { $1 - $0 }.max() ?? 84, 84 / 5, "no frame may look like a jump")
    }

    func testASlowTabDoesNotSkipTheMove() {
        let resize = MainPanelResize()
        resize.shown = CGSize(width: 356, height: 600)
        resize.begin(reduceMotion: false)
        let began = Date(timeIntervalSinceReferenceDate: 0)
        XCTAssertEqual(resize.progress(at: began), 0)
        // Two slow frames while the tab is built, then frames on time.
        let seen = [0.06, 0.12, 0.137, 0.154].map { resize.progress(at: began.addingTimeInterval($0)) }
        XCTAssertEqual(seen.prefix(3), [0, 0, 0], "nothing is lost before the tab is on screen")
        XCTAssertLessThan(seen[3], 0.2)
        XCTAssertGreaterThan(seen[3], 0)
        XCTAssertEqual(resize.progress(at: began.addingTimeInterval(0.154)), seen[3], "the same frame gives the same size")
    }

    /// Ten frames a second: the move shows few frames and still ends in time. The same holds after a closed menu opens again.
    func testABusyMacDoesNotMakeTheMoveSlow() {
        let resize = MainPanelResize()
        resize.shown = CGSize(width: 356, height: 600)
        resize.begin(reduceMotion: false)
        let began = Date(timeIntervalSinceReferenceDate: 0)
        let seen = (0...5).map { resize.progress(at: began.addingTimeInterval(Double($0) / 10)) }
        XCTAssertEqual(seen.firstIndex(of: 1), 4)
    }

    /// A tab whose list comes during the move: the height goes on from where it is, without a jump, and ends at the full height.
    func testAListThatComesDuringTheMoveDoesNotMakeItJump() {
        let resize = MainPanelResize()
        let began = Date(timeIntervalSinceReferenceDate: 0)
        // During the move, and just after it.
        for late in [6, 20] {
            resize.shown = CGSize(width: 356, height: 586)
            resize.follow(586)
            resize.begin(reduceMotion: false)
            var heights: [CGFloat] = []
            for frame in 0...40 {
                let progress = resize.progress(at: began.addingTimeInterval(Double(late * 100 + frame) / 60))
                let height = MainPanelResize.between(resize.start?.height, resize.target ?? 0, progress)
                heights.append(height)
                resize.shown = CGSize(width: 440, height: height)
                if progress == 1 { resize.end() }
                // As in the menu: the body has its new height in this layout, and the panel hears of it after.
                if frame == 0 { resize.follow(340) }
                if frame == late { resize.follow(565) }
            }
            XCTAssertEqual(heights.last, 565)
            XCTAssertLessThan(zip(heights, heights.dropFirst()).map { abs($1 - $0) }.max() ?? 999, 60, "it was over 200 pt in one frame")
        }
        resize.settle()
        resize.follow(700)
        XCTAssertNil(resize.start, "once the tab has settled, a new height is taken at once")
        XCTAssertNil(resize.target)
    }

    func testAGrowingPanelShowsTheLeftSideAndAShrinkingOneTheMiddle() {
        for (panel, left) in [(CGFloat(356), CGFloat(0)), (440, 10)] {
            var found: CGFloat?
            let body = Color.clear.frame(height: 300)
                .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .named("panel")).minX }) { found = $0 }
            let host = NSHostingView(rootView: MainPanelResizeLayout(width: 420, startHeight: 100, progress: 0.5) { body }
                .frame(width: panel).coordinateSpace(.named("panel")))
            host.frame.size = host.fittingSize
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: .now.addingTimeInterval(0.05))
            XCTAssertEqual(found, left)
        }
    }

    func testASecondTabStartsFromTheSizeOnScreen() {
        let resize = MainPanelResize()
        resize.shown = CGSize(width: 356, height: 600)
        resize.begin(reduceMotion: false)
        _ = resize.progress(at: .now)
        resize.shown = CGSize(width: 400, height: 580)
        resize.begin(reduceMotion: false)
        XCTAssertEqual(resize.start, CGSize(width: 400, height: 580))
        XCTAssertEqual(resize.progress(at: .now), 0)
    }

    func testReduceMotionAndTheFirstLayoutDoNotMove() {
        let resize = MainPanelResize()
        resize.begin(reduceMotion: false)
        XCTAssertNil(resize.start, "nothing is on screen yet")
        resize.shown = CGSize(width: 356, height: 600)
        resize.begin(reduceMotion: true)
        XCTAssertNil(resize.start)
        XCTAssertEqual(resize.progress(at: .now), 1)
        XCTAssertEqual(MainPanelResize.between(nil, 440, 1), 440)
    }

    /// Mid-way the panel has the size between the two tabs, and its body already has its final width.
    func testTheBodyNeverTakesTheWidthOfTheMovingPanel() {
        var widths = Set<CGFloat>()
        let body = Color.clear.frame(height: 300).onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { widths.insert($0) }
        let host = NSHostingView(rootView: MainPanelResizeLayout(width: 420, startHeight: 100, progress: 0.5) { body }.frame(width: 380))
        XCTAssertEqual(host.fittingSize, CGSize(width: 380, height: 200))
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: .now.addingTimeInterval(0.05))
        XCTAssertEqual(widths, [420])
    }
}
