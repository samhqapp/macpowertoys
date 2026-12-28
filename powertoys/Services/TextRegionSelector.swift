import AppKit
import SamUI
import SwiftUI

/// One display and the picture taken of it before the selection opened.
struct FrozenScreen {
    let screen: NSScreen
    let image: CGImage
}

/// Shows the frozen displays and lets the user drag a box on one of them. The text is read from the frozen picture, so
/// a popover that closes when this app takes the keys is still in it.
@MainActor
final class TextRegionSelector {
    private var panels: [NSPanel] = []
    private var completion: ((CGImage?, NSScreen) -> Void)?
    private var cancellation: (() -> Void)?
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var previousApp: NSRunningApplication?

    func begin(_ displays: [FrozenScreen], completion: @escaping (CGImage?, NSScreen) -> Void, cancellation: @escaping () -> Void) {
        self.completion = completion
        self.cancellation = cancellation
        // The frozen picture covers every display, so it never stays up once the user is in another app or a display changed.
        observe(NSApplication.didResignActiveNotification) { $0.cancel() }
        observe(NSApplication.didChangeScreenParametersNotification) { $0.cancel() }
        observe(NSWorkspace.didActivateApplicationNotification, in: NSWorkspace.shared.notificationCenter) {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != getpid() { $0.cancel() }
        }
        // Activation ends after `begin` returns, and until then the front app owns the pointer's look.
        observe(NSApplication.didBecomeActiveNotification) { _ in TextSelectionCursor.cursor.set() }
        panels = displays.map { display in
            let panel = Self.panel(frame: display.screen.frame, image: display.image) { [weak self] selection in
                self?.finish(Self.crop(display.image, to: selection, in: display.screen.frame.size), screen: display.screen)
            } cancellation: { [weak self] in self?.cancel() }
            panel.orderFrontRegardless()
            return panel
        }
        guard !panels.isEmpty else { return }
        let pointer = NSEvent.mouseLocation
        (panels.first { $0.frame.contains(pointer) } ?? panels[0]).makeKey()
        previousApp = NSWorkspace.shared.frontmostApplication.flatMap { $0.processIdentifier == getpid() ? nil : $0 }
        NSApp.activate(ignoringOtherApps: true)
        TextSelectionCursor.cursor.set()
    }

    /// macOS may refuse the activation, so the panel shows and takes the keys without it.
    static func panel(frame: CGRect, image: CGImage, completion: @escaping (CGRect) -> Void, cancellation: @escaping () -> Void) -> NSPanel {
        let panel = TextRegionSelectionPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.sharingType = .none
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let content = NSView(frame: CGRect(origin: .zero, size: frame.size))
        let picture = NSImageView(frame: content.bounds)
        picture.image = NSImage(cgImage: image, size: frame.size)
        picture.imageScaling = .scaleAxesIndependently
        let selection = TextRegionSelectionView(frame: content.bounds, completion: completion, cancellation: cancellation)
        content.subviews = [picture, selection]
        panel.contentView = content
        panel.makeFirstResponder(selection)
        return panel
    }

    /// `selection` is in points from the display's bottom left corner. Nil when less than 3 points of it are on the display.
    nonisolated static func crop(_ image: CGImage, to selection: CGRect, in size: CGSize) -> CGImage? {
        let visible = selection.intersection(CGRect(origin: .zero, size: size)).integral
        guard visible.width >= 3, visible.height >= 3 else { return nil }
        let scale = CGSize(width: CGFloat(image.width) / size.width, height: CGFloat(image.height) / size.height)
        return image.cropping(to: CGRect(x: visible.minX * scale.width, y: (size.height - visible.maxY) * scale.height,
                                         width: visible.width * scale.width, height: visible.height * scale.height))
    }

    private func observe(_ name: Notification.Name, in center: NotificationCenter = .default, _ action: @escaping @MainActor (TextRegionSelector) -> Void) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        }))
    }

    private func finish(_ image: CGImage?, screen: NSScreen) {
        close()
        completion?(image, screen)
        completion = nil
        cancellation = nil
    }

    func cancel() {
        close()
        cancellation?()
        completion = nil
        cancellation = nil
    }

    private func close() {
        observers.forEach { $0.center.removeObserver($0.token) }
        observers.removeAll()
        panels.forEach { $0.close() }
        panels.removeAll()
        returnActivation()
    }

    // The overlay took the keys only for Escape; the next paste or keystroke belongs to the user's app.
    private func returnActivation() {
        defer { previousApp = nil }
        guard NSApp.isActive, let previousApp, !previousApp.isTerminated else { return }
        NSApp.yieldActivation(to: previousApp)
        previousApp.activate()
    }
}

private final class TextRegionSelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

enum TextSelectionCursor {
    static let cursor: NSCursor = {
        let side: CGFloat = 24, middle = side / 2, gap: CGFloat = 3
        let image = NSImage(size: NSSize(width: side, height: side))
        image.lockFocus()
        let path = NSBezierPath()
        for (from, to) in [(1, middle - gap), (middle + gap, side - 1)] {
            path.move(to: NSPoint(x: from, y: middle))
            path.line(to: NSPoint(x: to, y: middle))
            path.move(to: NSPoint(x: middle, y: from))
            path.line(to: NSPoint(x: middle, y: to))
        }
        path.lineCapStyle = .round
        NSColor.black.withAlphaComponent(0.78).setStroke()
        path.lineWidth = 3
        path.stroke()
        NSColor.white.setStroke()
        path.lineWidth = 1.5
        path.stroke()
        image.unlockFocus()
        return NSCursor(image: image, hotSpot: NSPoint(x: middle, y: middle))
    }()
}

final class TextRegionSelectionView: NSView {
    private static let cornerRadius: CGFloat = 6
    private static let borderWidth: CGFloat = 1
    private let completion: (CGRect) -> Void
    private let cancellation: () -> Void
    private var start: CGPoint?
    private var lastPoint: CGPoint?
    private var shiftWasDownAtMouseDown = false
    private var selection = CGRect.zero

    init(frame: CGRect, completion: @escaping (CGRect) -> Void, cancellation: @escaping () -> Void) {
        self.completion = completion
        self.cancellation = cancellation
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: TextSelectionCursor.cursor)
    }

    /// Cursor rects work only in the key window, so the display under the pointer takes the keys.
    override func mouseEntered(with event: NSEvent) {
        window?.makeKey()
        TextSelectionCursor.cursor.set()
    }

    override func draw(_ dirtyRect: NSRect) {
        let dim = NSBezierPath(rect: bounds)
        if !selection.isEmpty {
            let radius = min(Self.cornerRadius, selection.width / 2, selection.height / 2)
            dim.append(NSBezierPath(roundedRect: selection, xRadius: radius, yRadius: radius))
            dim.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.2).setFill()
        dim.fill()
        guard !selection.isEmpty else { return }
        // Just outside the selection, so a whole-point box gets a sharp line on a 1x display too.
        let edge = selection.insetBy(dx: -Self.borderWidth / 2, dy: -Self.borderWidth / 2)
        let radius = min(Self.cornerRadius, edge.width / 2, edge.height / 2)
        let outline = NSBezierPath(roundedRect: edge, xRadius: radius, yRadius: radius)
        NSColor.controlAccentColor.setStroke()
        outline.lineWidth = Self.borderWidth
        outline.stroke()
        drawSize()
    }

    /// The selection's size in points, under its bottom right corner, or above that corner at the screen's edge.
    private func drawSize() {
        let size = NSAttributedString(string: "\(Int(selection.width.rounded())) × \(Int(selection.height.rounded()))", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: SamLinearMetrics.caption, weight: .medium),
            .foregroundColor: NSColor(SamLinearColor.ink),
        ])
        let text = size.size()
        let gap = SamLinearSpace.small
        var pill = CGRect(x: 0, y: 0, width: (text.width + 2 * SamLinearSpace.row).rounded(.up), height: (text.height + gap).rounded(.up))
        pill.origin = CGPoint(x: max(selection.maxX - pill.width, bounds.minX + gap), y: selection.minY - gap - pill.height)
        if pill.minY < bounds.minY + gap { pill.origin.y = selection.minY + gap }
        let shape = NSBezierPath(roundedRect: pill, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius)
        NSColor(SamLinearColor.fillGroup).setFill()
        shape.fill()
        size.draw(at: CGPoint(x: pill.midX - text.width / 2, y: pill.midY - text.height / 2))
    }

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        lastPoint = start
        shiftWasDownAtMouseDown = event.modifierFlags.contains(.shift)
        selection = .zero
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let point = convert(event.locationInWindow, from: nil)
        if !shiftWasDownAtMouseDown, event.modifierFlags.contains(.shift), !selection.isEmpty, let lastPoint {
            let move = CGVector(dx: point.x - lastPoint.x, dy: point.y - lastPoint.y)
            selection = selection.offsetBy(dx: move.dx, dy: move.dy)
            // The fixed corner moves too, so letting go of Shift goes on resizing from the new place.
            self.start = CGPoint(x: start.x + move.dx, y: start.y + move.dy)
        } else {
            selection = CGRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(point.x - start.x), height: abs(point.y - start.y))
        }
        lastPoint = point
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        selection.width >= 3 && selection.height >= 3 ? completion(selection) : cancellation()
    }

    override func keyDown(with event: NSEvent) {
        event.keyCode == 53 ? cancellation() : super.keyDown(with: event)
    }
}
