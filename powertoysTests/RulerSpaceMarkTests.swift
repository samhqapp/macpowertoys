import AppKit
import Carbon.HIToolbox
import XCTest
@testable import powertoys

/// Nothing here shows a window: `present` only records what would open.
@MainActor
final class RulerSpaceMarkTests: XCTestCase {
    private var pasteboard: NSPasteboard!
    private var presented: [NSWindow] = []

    override func setUp() {
        super.setUp()
        pasteboard = .withUniqueName()
        presented = []
    }

    override func tearDown() {
        pasteboard.releaseGlobally()
        super.tearDown()
    }

    private func makeMarks() -> RulerSpaceMarks {
        RulerSpaceMarks(pasteboard: pasteboard) { [weak self] in self?.presented.append($0) }
    }

    private func pull(_ marks: RulerSpaceMarks, from origin: NSPoint, to point: NSPoint) {
        marks.beginDrag(at: origin)
        marks.drag(to: point)
        marks.endDrag()
    }

    private func key(_ code: Int) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code)))
    }

    func testEachDragAddsAMarkThatStays() {
        let marks = makeMarks()
        pull(marks, from: NSPoint(x: 100, y: 100), to: NSPoint(x: 580, y: 120))
        pull(marks, from: NSPoint(x: 200, y: 100), to: NSPoint(x: 210, y: 340))
        XCTAssertEqual(marks.windows.map(\.reading), ["480", "240"])
        XCTAssertEqual(marks.windows.map(\.mark.axis), [.horizontal, .vertical])
        XCTAssertEqual(presented.count, 2)
        marks.removeAll()
    }

    func testTheLabelFollowsTheDragAndTheAxisCanStillChange() throws {
        let marks = makeMarks()
        marks.beginDrag(at: NSPoint(x: 100, y: 100))
        marks.drag(to: NSPoint(x: 101, y: 101))
        XCTAssertTrue(marks.windows.isEmpty, "a click makes no mark")
        marks.drag(to: NSPoint(x: 150, y: 110))
        let window = try XCTUnwrap(marks.windows.first)
        XCTAssertEqual(window.text, "50 px")
        marks.drag(to: NSPoint(x: 110, y: 190))
        XCTAssertEqual(window.text, "90 px")
        XCTAssertEqual(window.mark.axis, .vertical)
        XCTAssertEqual(marks.windows.count, 1)
        marks.drag(to: NSPoint(x: 100, y: 100))
        marks.endDrag()
        XCTAssertTrue(marks.windows.isEmpty, "a pull back to the start leaves nothing")
    }

    func testAUnitChangeUpdatesEveryLabel() {
        let marks = makeMarks()
        pull(marks, from: NSPoint(x: 100, y: 100), to: NSPoint(x: 580, y: 100))
        pull(marks, from: NSPoint(x: 100, y: 100), to: NSPoint(x: 100, y: 340))
        for unit in [Unit.millimeters, .inches, .pixels] {
            marks.update(unit: unit, floats: true)
            for window in marks.windows {
                let screens = NSScreen.screens
                let screen = RuleView.largestOverlap(of: window.mark.line, in: screens.map(\.frame)).map { screens[$0] }
                let number = rulerReading(window.mark.length, unit: unit, dpmm: screen?.dpmm.width ?? NSScreen.defaultDpmm)
                XCTAssertEqual(window.text, "\(number) \(unit.abbreviation)")
            }
        }
        marks.removeAll()
    }

    func testCopyWritesTheNumberAndKeepsTheLabelInPlace() throws {
        let marks = makeMarks()
        pull(marks, from: NSPoint(x: 100, y: 100), to: NSPoint(x: 107, y: 100))
        let window = try XCTUnwrap(marks.windows.first)
        let before = window.layout
        window.copyReading()
        XCTAssertEqual(pasteboard.string(forType: .string), "7")
        XCTAssertEqual(window.text, "Copied")
        XCTAssertEqual(window.layout, before)
        window.mark.move(.second, to: 120)
        XCTAssertEqual(window.text, "20 px", "a resize shows the new number at once")
        marks.removeAll()
    }

    func testDeleteRemovesOnlyTheSelectedMark() throws {
        let marks = makeMarks()
        for y in [100, 200, 300] { pull(marks, from: NSPoint(x: 100, y: y), to: NSPoint(x: 100 + y, y: y)) }
        let window = marks.windows[1]
        window.becomeKey()
        XCTAssertTrue(window.isSelected)
        window.keyDown(with: try key(kVK_Delete))
        XCTAssertEqual(marks.windows.map(\.reading), ["100", "300"])
        marks.windows[1].keyDown(with: try key(kVK_ForwardDelete))
        XCTAssertEqual(marks.windows.map(\.reading), ["100"])
        marks.windows[0].becomeKey()
        marks.windows[0].resignKey()
        XCTAssertFalse(marks.windows[0].isSelected)
        marks.removeAll()
    }

    func testMarksPassClicksThroughAndNeverMoveOffTheirPlace() throws {
        let marks = makeMarks()
        pull(marks, from: NSPoint(x: -900, y: -300), to: NSPoint(x: -500, y: -300))
        let window = try XCTUnwrap(marks.windows.first)
        XCTAssertEqual(window.reading, "400")
        XCTAssertEqual(window.frame, window.layout.frame, "the window stays at negative coordinates")
        XCTAssertFalse(window.isOpaque)
        XCTAssertEqual(window.level, .floating)
        XCTAssertTrue(window.styleMask.contains(.nonactivatingPanel))
        marks.update(unit: .pixels, floats: false)
        XCTAssertEqual(window.level, .normal)
        marks.removeAll()
    }

    func testMarksFollowTheirDisplayThroughRearrangementAndRemoval() throws {
        let main = NSRect(x: 0, y: 0, width: 1000, height: 800)
        let left = main.offsetBy(dx: -1000, dy: 0)
        let right = main.offsetBy(dx: 1000, dy: 100)
        var displays: [RulerSpaceMarks.Display] = [(1, main), (2, left)]
        let marks = RulerSpaceMarks(displays: { displays }, pasteboard: pasteboard, present: { _ in })
        defer { marks.removeAll() }
        pull(marks, from: NSPoint(x: -100, y: 200), to: NSPoint(x: -400, y: 200))
        pull(marks, from: NSPoint(x: -800, y: 200), to: NSPoint(x: -800, y: 600))
        pull(marks, from: NSPoint(x: 100, y: 200), to: NSPoint(x: 500, y: 200))
        let horizontal = try XCTUnwrap(marks.windows.first)
        horizontal.mark.move(.second, to: -450)

        displays = [(2, right), (3, left), (1, main)]
        marks.screensDidChange()
        XCTAssertEqual(marks.windows.map(\.mark.line), [
            NSRect(x: 1550, y: 300, width: 350, height: 1),
            NSRect(x: 1200, y: 300, width: 1, height: 400),
            NSRect(x: 100, y: 200, width: 400, height: 1)
        ])
        XCTAssertEqual(horizontal.mark.first, 1900, "The first handle stays on the right")
        displays = [(1, main), (2, left)]
        marks.screensDidChange()
        XCTAssertEqual(horizontal.mark.first, -100)
        displays = [(1, main), (3, left)]
        marks.screensDidChange()
        XCTAssertEqual(marks.windows.map(\.mark.first), [100])
    }

    func testAMarkOnARemovedDisplayGoesAway() {
        let marks = makeMarks()
        pull(marks, from: NSPoint(x: -900, y: 300), to: NSPoint(x: -500, y: 300))
        pull(marks, from: NSPoint(x: 100, y: 300), to: NSPoint(x: 500, y: 300))
        marks.screensDidChange(screenFrames: [NSRect(x: 0, y: 0, width: 1512, height: 982)])
        XCTAssertEqual(marks.windows.map(\.mark.first), [100])
        marks.removeAll()
    }

    func testAMarkAlongTheTopOrRightEdgeStaysOnItsDisplay() throws {
        let screen = NSRect(x: 0, y: 0, width: 1512, height: 982)
        // A pointer pushed against the top edge reports the edge itself, and against the right edge a hair less.
        let pulls = [(NSPoint(x: 100, y: 982), NSPoint(x: 300, y: 982)), (NSPoint(x: 1511.996, y: 400), NSPoint(x: 1511.996, y: 100))]
        for (origin, end) in pulls {
            let marks = makeMarks()
            marks.beginDrag(at: origin, screenFrames: [screen])
            marks.drag(to: end)
            marks.endDrag()
            let mark = try XCTUnwrap(marks.windows.first?.mark)
            XCTAssertTrue(screen.contains(mark.line), "\(mark.line)")
            let layout = RulerSpaceMarkLayout(mark: mark, labelSize: CGSize(width: 60, height: 20), screen: screen)
            XCTAssertTrue(screen.contains(layout.label), "the number is on the display too: \(layout.label)")
            marks.screensDidChange(screenFrames: [screen])
            XCTAssertEqual(marks.windows.count, 1, "a display change keeps the mark")
            marks.removeAll()
        }
        XCTAssertEqual(RulerSpaceMark(from: pulls[0].0, to: pulls[0].1, display: screen).length, 200)

        // Away from those edges nothing moves. With a display above, the top edge is that display's first row.
        XCTAssertEqual(RulerSpaceMark(from: CGPoint(x: 10, y: 500.4), to: CGPoint(x: 90, y: 500), display: screen).cross, 500)
        let above = screen.offsetBy(dx: 0, dy: 982)
        XCTAssertEqual(RulerSpaceMark.display(holding: pulls[0].0, in: [screen, above]), above)
        XCTAssertEqual(RulerSpaceMark.display(holding: pulls[0].0, in: [screen]), screen)
        XCTAssertNil(RulerSpaceMark.display(holding: CGPoint(x: -5, y: 10), in: [screen]))
    }

    func testCaptureCoversEveryDisplayOnlyWhileShiftIsHeld() {
        let marks = makeMarks()
        XCTAssertTrue(marks.captureWindows.isEmpty)
        marks.setCapturing(true)
        XCTAssertEqual(marks.captureWindows.map(\.frame), NSScreen.screens.map(\.frame))
        XCTAssertTrue(marks.captureWindows.allSatisfy { !$0.canBecomeKey })
        marks.beginDrag(at: NSPoint(x: 100, y: 100))
        marks.drag(to: NSPoint(x: 200, y: 100))
        marks.setCapturing(false)
        XCTAssertFalse(marks.captureWindows.isEmpty, "letting go of Shift does not cut the drag short")
        marks.endDrag()
        XCTAssertTrue(marks.captureWindows.isEmpty)
        XCTAssertEqual(marks.windows.count, 1)
        marks.removeAll()
    }

    func testOnlyPlainShiftOverARulerOpensTheCapture() throws {
        let delegate = AppDelegate()
        delegate.rulerSpaceMarks = makeMarks()
        pull(delegate.rulerSpaceMarks, from: NSPoint(x: 100, y: 100), to: NSPoint(x: 200, y: 100))
        let mark = try XCTUnwrap(delegate.rulerSpaceMarks.windows.first)
        func opens(_ modifiers: NSEvent.ModifierFlags, _ window: NSWindow?, buttons: Int = 0) -> Bool {
            delegate.updateRulerSpaceCapture(modifiers: modifiers, keyWindow: window, pressedMouseButtons: buttons)
            return !delegate.rulerSpaceMarks.captureWindows.isEmpty
        }
        XCTAssertTrue(opens(.shift, mark))
        XCTAssertTrue(opens([.shift, .capsLock], mark))
        XCTAssertFalse(opens([], mark))
        XCTAssertFalse(opens([.shift, .command], mark))
        XCTAssertFalse(opens(.shift, nil))
        XCTAssertFalse(opens(.shift, mark, buttons: 1))
        delegate.rulerSpaceMarks.removeAll()
    }

    func testClosingTheRulerRemovesEverything() {
        let delegate = AppDelegate()
        delegate.rulerSpaceMarks = makeMarks()
        delegate.rulerManager.createRuler(screenFrame: NSRect(x: 0, y: 0, width: 1000, height: 800))
        XCTAssertNotNil(delegate.freeRulerModifierMonitor)
        pull(delegate.rulerSpaceMarks, from: NSPoint(x: 100, y: 100), to: NSPoint(x: 200, y: 100))
        delegate.rulerSpaceMarks.setCapturing(true)

        delegate.closeFreeRulerToolWindows()

        XCTAssertTrue(delegate.rulerSpaceMarks.windows.isEmpty)
        XCTAssertTrue(delegate.rulerSpaceMarks.captureWindows.isEmpty)
        XCTAssertNil(delegate.freeRulerModifierMonitor)
        XCTAssertNil(delegate.freeRulerKeyMonitor)
        XCTAssertTrue(presented.allSatisfy { !$0.isVisible })
    }

    /// Each state on white, black and mid grey, for the look of the lines and labels.
    func testMarksRenderOnLightAndDark() throws {
        let marks = makeMarks()
        pull(marks, from: NSPoint(x: 100, y: 100), to: NSPoint(x: 340, y: 100))
        pull(marks, from: NSPoint(x: 100, y: 100), to: NSPoint(x: 100, y: 260))
        pull(marks, from: NSPoint(x: 100, y: 100), to: NSPoint(x: 340, y: 100))
        pull(marks, from: NSPoint(x: 100, y: 100), to: NSPoint(x: 340, y: 100))
        marks.windows[2].copyReading()
        marks.windows[3].isSelected = true
        for (name, color) in [("light", NSColor.white), ("dark", .black), ("grey", .gray)] {
            for (index, window) in marks.windows.enumerated() {
                let view = try XCTUnwrap(window.contentView)
                let rep = try XCTUnwrap(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                    bytesPerRow: 0, bitsPerPixel: 0))
                rep.size = view.bounds.size
                view.cacheDisplay(in: view.bounds, to: rep)
                let image = NSImage(size: view.bounds.size, flipped: false) { rect in
                    color.setFill()
                    rect.fill()
                    return rep.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "ruler-mark-\(name)-\(index)"
                attachment.lifetime = .keepAlways
                add(attachment)
                XCTAssertGreaterThan(rep.colorAt(x: 0, y: 0).map { 1 - $0.alphaComponent } ?? 0, 0.99, "clear beside the mark")
            }
        }
        marks.removeAll()
    }
}
