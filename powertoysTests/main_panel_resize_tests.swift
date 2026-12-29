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
        for frame in 0...13 {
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
        let late = resize.progress(at: began.addingTimeInterval(0.5))
        XCTAssertLessThan(late, 0.3)
        XCTAssertEqual(resize.progress(at: began.addingTimeInterval(0.5)), late, "the same frame gives the same size")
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
        resize.shown = CGSize(width: 356, height: 586)
        resize.begin(reduceMotion: false)
        let began = Date(timeIntervalSinceReferenceDate: 0)
        var heights: [CGFloat] = []
        for frame in 0...20 {
            if frame == 5 { resize.follow() }
            let progress = resize.progress(at: began.addingTimeInterval(Double(frame) / 60))
            let height = MainPanelResize.between(resize.start?.height, frame < 5 ? 340 : 565, progress)
            heights.append(height)
            resize.shown = CGSize(width: 440, height: height)
        }
        XCTAssertEqual(heights.last, 565)
        XCTAssertLessThan(abs(heights[5] - heights[4]), 60, "it was over 100 pt in one frame")
        resize.end()
        resize.follow()
        XCTAssertNil(resize.start, "at rest a new height is taken at once")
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
