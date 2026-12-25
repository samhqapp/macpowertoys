import AppKit
import SamUI
import SwiftUI
import XCTest
@testable import powertoys

@MainActor
final class ScrollIndicatorTests: XCTestCase {
    func testConfiguresOverlayAutohidingMiniScrollers() async throws {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.scrollerStyle = .legacy
        scrollView.autohidesScrollers = false

        scrollView.configureSamScrollIndicators()

        XCTAssertEqual(scrollView.scrollerStyle, .overlay)
        XCTAssertTrue(scrollView.autohidesScrollers)
        let verticalScroller = try XCTUnwrap(scrollView.verticalScroller)
        let horizontalScroller = try XCTUnwrap(scrollView.horizontalScroller)
        XCTAssertTrue(verticalScroller is SamOverlayScroller)
        XCTAssertTrue(horizontalScroller is SamOverlayScroller)
        XCTAssertEqual(verticalScroller.controlSize, .mini)
        XCTAssertEqual(horizontalScroller.controlSize, .mini)
        XCTAssertEqual(SamOverlayScroller.knobThickness(increasedContrast: false), 4)
        XCTAssertEqual(SamOverlayScroller.knobThickness(increasedContrast: true), 6)
        XCTAssertEqual(verticalScroller.alphaValue, 0)

        NotificationCenter.default.post(
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        XCTAssertEqual(verticalScroller.alphaValue, 1)
        // The scroller hides after about 2.3 s. A predicate expectation looks only once per second.
        let deadline = ContinuousClock.now + .seconds(10)
        while verticalScroller.alphaValue > 0.01, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(verticalScroller.alphaValue, 0, accuracy: 0.01)
    }

    func testSwiftUIModifierConfiguresItsScrollView() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let hostingView = NSHostingView(
            rootView: ScrollView {
                VStack {
                    ForEach(0..<40) { index in
                        Text("Row \(index)")
                    }
                }
            }
            .thinScrollIndicators()
            .frame(width: 240, height: 120)
        )
        window.contentView = hostingView
        hostingView.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

        let scrollView = try XCTUnwrap(firstScrollView(in: hostingView))
        XCTAssertEqual(scrollView.scrollerStyle, .overlay)
        XCTAssertTrue(scrollView.autohidesScrollers)
        let scroller = try XCTUnwrap(scrollView.verticalScroller)
        XCTAssertTrue(scroller is SamOverlayScroller, hierarchyDescription(hostingView))
        XCTAssertEqual(scroller.controlSize, .mini, hierarchyDescription(hostingView))
    }

    func testSwiftUIModifierConfiguresTheMatchingSiblingScrollView() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let hostingView = NSHostingView(
            rootView: HStack(spacing: 0) {
                ScrollView { Text("Sidebar") }
                    .frame(width: 180)
                ScrollView {
                    VStack {
                        ForEach(0..<40) { index in Text("Row \(index)") }
                    }
                }
                .thinScrollIndicators()
                .frame(width: 300)
            }
            .frame(width: 480, height: 120)
        )
        window.contentView = hostingView
        hostingView.layoutSubtreeIfNeeded()

        let scrollViews = allScrollViews(in: hostingView)
            .sorted {
                $0.convert($0.bounds, to: hostingView).minX
                    < $1.convert($1.bounds, to: hostingView).minX
            }
        XCTAssertEqual(scrollViews.count, 2, hierarchyDescription(hostingView))
        XCTAssertFalse(try XCTUnwrap(scrollViews.first?.verticalScroller) is SamOverlayScroller)
        XCTAssertTrue(try XCTUnwrap(scrollViews.last?.verticalScroller) is SamOverlayScroller)
    }

    private func firstScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView { return scrollView }
        return view.subviews.lazy.compactMap(firstScrollView(in:)).first
    }

    private func allScrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(allScrollViews(in:))
    }

    private func hierarchyDescription(_ view: NSView, depth: Int = 0) -> String {
        ([String(repeating: "  ", count: depth) + String(describing: type(of: view))]
            + view.subviews.map { hierarchyDescription($0, depth: depth + 1) })
            .joined(separator: "\n")
    }
}
