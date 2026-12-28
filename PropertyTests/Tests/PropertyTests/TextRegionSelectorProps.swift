import AppKit
import Vision
import XCTest
@testable import MPTLogic

/// The selection on made-up displays: no screen is captured, no window is shown and no real input is used.
final class TextRegionSelectorProps: XCTestCase {
    private static let popover = CGRect(x: 420, y: 260, width: 300, height: 90)

    /// A display with text on the page and, over it, an open popover with its own text.
    private func display(size: CGSize, scale: CGFloat) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSColor.white.setFill()
        CGRect(origin: .zero, size: size).fill()
        func write(_ text: String, at point: CGPoint) {
            text.draw(at: point, withAttributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black])
        }
        write("Page behind", at: CGPoint(x: 60, y: 480))
        NSColor(srgbRed: 1, green: 0.9, blue: 0.5, alpha: 1).setFill()
        Self.popover.fill()
        write("Popover words", at: CGPoint(x: Self.popover.minX + 40, y: Self.popover.minY + 28))
        return try XCTUnwrap(context.makeImage())
    }

    private func words(in image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    private func selectionView(in panel: NSPanel) throws -> TextRegionSelectionView {
        try XCTUnwrap(panel.contentView?.subviews.last as?TextRegionSelectionView)
    }

    private func drag(over rect: CGRect, in panel: NSPanel, release: Bool = true) throws {
        let view = try selectionView(in: panel)
        func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try event(.leftMouseDown, rect.origin))
        view.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: rect.maxX, y: rect.maxY)))
        if release { view.mouseUp(with: try event(.leftMouseUp, CGPoint(x: rect.maxX, y: rect.maxY))) }
    }

    func testTheWordsComeFromTheFrozenPopoverOnEveryDisplay() throws {
        // A Retina display, one to its left at a negative origin, and a 1x display above.
        let displays: [(frame: CGRect, scale: CGFloat)] = [
            (CGRect(x: 0, y: 0, width: 900, height: 600), 2),
            (CGRect(x: -1100, y: -140, width: 1100, height: 700), 2),
            (CGRect(x: 200, y: 600, width: 1000, height: 640), 1),
        ]
        for (frame, scale) in displays {
            let image = try display(size: frame.size, scale: scale)
            var selected: CGRect?
            let panel = TextRegionSelector.panel(frame: frame, image: image, completion: { selected = $0 }, cancellation: {})
            defer { panel.close() }
            XCTAssertEqual(panel.frame, frame)
            try drag(over: Self.popover, in: panel)
            XCTAssertEqual(selected, Self.popover)
            let crop = try XCTUnwrap(TextRegionSelector.crop(image, to: try XCTUnwrap(selected), in: frame.size))
            XCTAssertEqual(crop.width, Int(Self.popover.width * scale))
            XCTAssertEqual(crop.height, Int(Self.popover.height * scale))
            XCTAssertEqual(try words(in: crop), "Popover words")
        }
    }

    func testACropStaysOnItsDisplay() throws {
        let size = CGSize(width: 800, height: 600)
        let image = try display(size: size, scale: 1)
        let corner = try XCTUnwrap(TextRegionSelector.crop(image, to: CGRect(x: -1.6, y: 588.2, width: 24.7, height: 18.1), in: size))
        XCTAssertEqual(CGSize(width: corner.width, height: corner.height), CGSize(width: 24, height: 12))
        XCTAssertNil(TextRegionSelector.crop(image, to: CGRect(x: 798, y: 10, width: 60, height: 60), in: size), "2 points are left on the display")
        XCTAssertNil(TextRegionSelector.crop(image, to: CGRect(x: 900, y: 10, width: 60, height: 60), in: size))
    }

    func testTheSelectionShowsAndTakesKeysWhenMacOSRefusesToActivateTheApp() throws {
        let plain = NSPanel(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        XCTAssertTrue(plain.hidesOnDeactivate, "AppKit's default, which hid the whole selection and its crosshair")

        let frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        let panel = TextRegionSelector.panel(frame: frame, image: try display(size: frame.size, scale: 1), completion: { _ in }, cancellation: {})
        defer { panel.close() }
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.canBecomeKey)
        let view = try selectionView(in: panel)
        XCTAssertTrue(panel.firstResponder === view, "Escape reaches the selection")
        XCTAssertTrue(view.trackingAreas.contains { $0.options.isSuperset(of: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]) },
                      "The crosshair follows the pointer to a display whose panel is not key")
    }

    func testEscapeAndAClickWithoutADragCancel() throws {
        let frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        var cancelled = 0
        let panel = TextRegionSelector.panel(frame: frame, image: try display(size: frame.size, scale: 1), completion: { _ in XCTFail() },
                                             cancellation: { cancelled += 1 })
        defer { panel.close() }
        try drag(over: CGRect(x: 20, y: 20, width: 1, height: 1), in: panel)
        XCTAssertEqual(cancelled, 1)
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                                                    context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
        try selectionView(in: panel).keyDown(with: escape)
        XCTAssertEqual(cancelled, 2)
    }

    /// The box is clear inside, has a line of one point, and dims everything else.
    func testTheBorderIsOnePointAndTheBoxIsNotDimmed() throws {
        let frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        let panel = TextRegionSelector.panel(frame: frame, image: try display(size: frame.size, scale: 1), completion: { _ in }, cancellation: {})
        defer { panel.close() }
        let view = try selectionView(in: panel)
        try drag(over: CGRect(x: 100, y: 100, width: 200, height: 120), in: panel, release: false)

        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 300, bitsPerSample: 8, samplesPerPixel: 4,
                                                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        view.draw(view.bounds)
        NSGraphicsContext.restoreGraphicsState()
        // Across the left edge at half height. The box starts at x 100.
        let alphas = (96...103).map { bitmap.colorAt(x: $0, y: 140)?.alphaComponent ?? -1 }
        XCTAssertEqual(alphas.filter { $0 > 0.9 }.count, 1, "one opaque pixel: \(alphas)")
        XCTAssertGreaterThan(alphas[3], 0.9)
        XCTAssertEqual(alphas[0], 0.2, accuracy: 0.02)
        XCTAssertEqual(alphas[4], 0, accuracy: 0.01)

        // The white page of the picture shows through: full white in the box, 20% darker around it.
        let content = try XCTUnwrap(panel.contentView)
        let shown = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: shown)
        let scale = shown.pixelsWide / 400
        func white(_ x: Int, _ y: Int) -> CGFloat { shown.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB)?.greenComponent ?? -1 }
        XCTAssertEqual(white(200, 140), 1, accuracy: 0.02)
        // Blended in the display's own color space, so the value differs a little from 0.8.
        XCTAssertEqual(white(40, 140), 0.8, accuracy: 0.06)
    }

    /// A second crosshair drawn from pointer events trails the real pointer.
    func testOnlyTheSystemDrawsTheCrosshair() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("powertoys/Services/TextRegionSelector.swift"), encoding: .utf8)
        XCTAssertFalse(source.contains("mouseLocationOutsideOfEventStream"))
        XCTAssertFalse(source.contains("override func mouseMoved"))
    }

    func testTheCrosshairIsSmallAndCentered() throws {
        let cursor = TextSelectionCursor.cursor
        XCTAssertEqual(cursor.image.size, NSSize(width: 24, height: 24))
        XCTAssertEqual(cursor.hotSpot, NSPoint(x: 12, y: 12))
        let image = try XCTUnwrap(cursor.image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let bitmap = NSBitmapImageRep(cgImage: image)
        let middle = bitmap.pixelsHigh / 2
        XCTAssertEqual(bitmap.colorAt(x: middle, y: middle)?.alphaComponent, 0, "the point under the pointer stays visible")
        for end in [bitmap.pixelsWide / 6, bitmap.pixelsWide * 5 / 6] {
            XCTAssertGreaterThan(bitmap.colorAt(x: end, y: middle)?.alphaComponent ?? 0, 0.7)
            XCTAssertGreaterThan(bitmap.colorAt(x: middle, y: end)?.alphaComponent ?? 0, 0.7)
        }
    }
}
