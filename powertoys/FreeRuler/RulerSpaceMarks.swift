import AppKit
import Carbon.HIToolbox
import SamUI
import SwiftUI

/// The marks on the screen. Shift opens a clear window over each display that takes the drag; without Shift, only
/// the marks themselves take clicks.
final class RulerSpaceMarks {
    typealias Display = (id: CGDirectDisplayID?, frame: NSRect)
    private let displays: () -> [Display]
    private var previousDisplays: [Display] = []

    private struct Draft {
        let origin: NSPoint
        /// The display under `origin`.
        let display: NSRect?
        var window: RulerSpaceMarkWindow?
    }

    /// A shorter pull is a click, not a drag.
    private static let dragThreshold: CGFloat = 3

    private(set) var windows: [RulerSpaceMarkWindow] = []
    private(set) var captureWindows: [NSWindow] = []
    private var unit = Unit.pixels
    private var floats = true
    private var wantsCapture = false
    private var draft: Draft?
    private let pasteboard: NSPasteboard
    private let present: (NSWindow) -> Void

    init(displays: @escaping () -> [Display] = { NSScreen.screens.map { ($0.displayID, $0.frame) } },
         pasteboard: NSPasteboard = .general,
         present: @escaping (NSWindow) -> Void = { $0.orderFrontRegardless() }) {
        self.pasteboard = pasteboard
        self.displays = displays
        self.present = present
    }

    func update(unit: Unit, floats: Bool) {
        guard self.unit != unit || self.floats != floats else { return }
        self.unit = unit
        self.floats = floats
        for window in windows {
            window.unit = unit
            window.isFloatingPanel = floats
        }
    }

    func setCapturing(_ isOn: Bool) {
        wantsCapture = isOn
        updateCapture()
    }

    func beginDrag(at point: NSPoint, screenFrames: [NSRect]? = nil) {
        if windows.isEmpty { previousDisplays = displays() }
        let frames = screenFrames ?? previousDisplays.map { $0.frame }
        draft = Draft(origin: point, display: RulerSpaceMark.display(holding: point, in: frames))
    }

    func drag(to point: NSPoint) {
        guard let draft else { return }
        let mark = RulerSpaceMark(from: draft.origin, to: point, display: draft.display)
        if let window = draft.window {
            window.mark = mark
        } else if hypot(point.x - draft.origin.x, point.y - draft.origin.y) >= Self.dragThreshold {
            let window = RulerSpaceMarkWindow(mark: mark, unit: unit, owner: self)
            window.isFloatingPanel = floats
            windows.append(window)
            self.draft?.window = window
            present(window)
        }
    }

    func endDrag() {
        if let window = draft?.window, window.mark.length == 0 { remove(window) }
        draft = nil
        updateCapture()
    }

    func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func remove(_ window: RulerSpaceMarkWindow) {
        let wasKey = window.isKeyWindow
        windows.removeAll { $0 === window }
        window.close()
        if wasKey { giveKeyToRuler() }
    }

    func removeAll() {
        let hadKey = windows.contains(where: \.isKeyWindow)
        let closing = windows
        windows = []
        draft = nil
        closing.forEach { $0.close() }
        setCapturing(false)
        if hadKey { giveKeyToRuler() }
    }

    func giveKeyToRuler() {
        guard NSApp.isActive else { return }
        AppDelegate.current?.rulerManager.activeController?.rulerWindow.makeKey()
    }

    func screensDidChange(screenFrames: [NSRect]? = nil) {
        let next = screenFrames?.map { frame -> Display in (nil, frame) } ?? displays()
        guard !next.isEmpty else { return }
        let oldFrames = previousDisplays.map { $0.frame }
        let frames = next.map { $0.frame }
        let hasIDs = next.allSatisfy { $0.id != nil }
        for window in windows {
            // Locate the mark before moving it. Another display may now occupy the same coordinates.
            var mark = window.mark
            if hasIDs, let index = RuleView.largestOverlap(of: mark.line, in: oldFrames),
               let id = previousDisplays[index].id {
                guard let display = next.first(where: { $0.id == id }) else {
                    remove(window)
                    continue
                }
                let old = oldFrames[index]
                mark.translate(dx: display.frame.minX - old.minX, dy: display.frame.minY - old.minY)
            }
            if RuleView.largestOverlap(of: mark.line, in: frames) == nil { remove(window) }
            else if window.mark != mark { window.mark = mark }
            else { window.refresh() }
        }
        previousDisplays = next
        guard draft == nil, !captureWindows.isEmpty else { return }
        closeCaptureWindows()
        updateCapture()
    }

    private func updateCapture() {
        if wantsCapture, captureWindows.isEmpty {
            captureWindows = NSScreen.screens.map { RulerSpaceCaptureWindow(frame: $0.frame, owner: self) }
            captureWindows.forEach(present)
            RulerCursorController.CursorStyle.crosshair.nsCursor.set()
        } else if !wantsCapture, draft == nil, !captureWindows.isEmpty {
            closeCaptureWindows()
            AppDelegate.current?.rulerCursorController.refreshCurrentCursor()
        }
    }

    private func closeCaptureWindows() {
        captureWindows.forEach { $0.close() }
        captureWindows = []
    }
}

/// Clear, over everything on one display while Shift is held.
private final class RulerSpaceCaptureWindow: NSPanel {
    init(frame: NSRect, owner: RulerSpaceMarks) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        prepareAsRulerOverlay()
        level = .popUpMenu
        // An explicit false makes clear pixels take clicks too.
        ignoresMouseEvents = false
        contentView = RulerSpaceCaptureView(owner: owner)
        setFrame(frame, display: false)
    }

    override var canBecomeKey: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class RulerSpaceCaptureView: NSView {
    private weak var owner: RulerSpaceMarks?

    init(owner: RulerSpaceMarks) {
        self.owner = owner
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented. Use init(owner:)")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func cursorUpdate(with event: NSEvent) { RulerCursorController.CursorStyle.crosshair.nsCursor.set() }

    override func mouseDown(with event: NSEvent) {
        guard event.modifierFlags.contains(.shift) else {
            owner?.setCapturing(false)
            return
        }
        owner?.beginDrag(at: NSEvent.mouseLocation)
    }

    override func mouseDragged(with event: NSEvent) { owner?.drag(to: NSEvent.mouseLocation) }

    override func mouseUp(with event: NSEvent) { owner?.endDrag() }
}

/// One mark. It takes the keyboard without activating the app, and being the key window is being selected.
final class RulerSpaceMarkWindow: NSPanel {
    static let identifier = "ruler-space-mark"
    private static let copiedDuration = Duration.milliseconds(1100)
    private static let fadeDuration = 0.15

    var mark: RulerSpaceMark {
        didSet {
            guard mark != oldValue else { return }
            showsCopied = false
            refresh()
        }
    }
    var unit: Unit {
        didSet { if unit != oldValue { refresh() } }
    }
    var isSelected = false {
        didSet { if isSelected != oldValue { redraw(fades: true) } }
    }
    private(set) var showsCopied = false
    /// The number as the ruler shows it, without the unit.
    private(set) var reading = ""
    private(set) var layout: RulerSpaceMarkLayout
    private weak var owner: RulerSpaceMarks?
    private var copiedTask: Task<Void, Never>?

    init(mark: RulerSpaceMark, unit: Unit, owner: RulerSpaceMarks) {
        self.mark = mark
        self.unit = unit
        self.owner = owner
        layout = RulerSpaceMarkLayout(mark: mark, labelSize: .zero, screen: nil)
        super.init(contentRect: layout.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        prepareAsRulerOverlay()
        identifier = NSUserInterfaceItemIdentifier(Self.identifier)
        contentView = RulerSpaceMarkView(frame: .zero)
        refresh()
    }

    var text: String { showsCopied ? "Copied" : "\(reading) \(unit.abbreviation)" }

    override var canBecomeKey: Bool { true }

    override func becomeKey() {
        super.becomeKey()
        isSelected = true
    }

    override func resignKey() {
        super.resignKey()
        isSelected = false
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func close() {
        copiedTask?.cancel()
        super.close()
    }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Delete, kVK_ForwardDelete:
            owner?.remove(self)
        case kVK_Escape:
            owner?.giveKeyToRuler()
        default:
            let isRulerKey = AppDelegate.current?.performRulerHotkey(
                keyCode: Int(event.keyCode), modifierFlags: event.modifierFlags, sender: self)
            if isRulerKey != true { super.keyDown(with: event) }
        }
    }

    func refresh() {
        let screens = NSScreen.screens
        let screen = RuleView.largestOverlap(of: mark.line, in: screens.map(\.frame)).map { screens[$0] }
        reading = rulerReading(mark.length, unit: unit, dpmm: screen?.dpmm.width ?? NSScreen.defaultDpmm)
        layout = RulerSpaceMarkLayout(mark: mark, labelSize: RulerSpaceMarkView.labelSize("\(reading) \(unit.abbreviation)"),
                                      screen: screen?.frame)
        setFrame(layout.frame, display: false)
        redraw(fades: false)
    }

    func copyReading() {
        owner?.copy(reading)
        setShowsCopied(true)
        copiedTask?.cancel()
        copiedTask = Task { [weak self] in
            try? await Task.sleep(for: Self.copiedDuration)
            guard !Task.isCancelled else { return }
            self?.setShowsCopied(false)
        }
    }

    func showMenu() {
        makeKey()
        SamContextMenu.shared.show(at: NSEvent.mouseLocation, header: EmptyView(), entries: [
            .item(SamPopupMenuItem("Copy", systemImage: "doc.on.doc") { [weak self] in self?.copyReading() }),
            .item(SamPopupMenuItem("Delete", systemImage: "trash") { [weak self] in self.map { $0.owner?.remove($0) } }),
            .separator(),
            .item(SamPopupMenuItem("Clear all marks", systemImage: "xmark.circle") { [weak self] in self?.owner?.removeAll() }),
        ])
    }

    private func setShowsCopied(_ shows: Bool) {
        guard showsCopied != shows else { return }
        showsCopied = shows
        redraw(fades: true)
    }

    private func redraw(fades: Bool) {
        if fades {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = Self.fadeDuration
            contentView?.layer?.add(fade, forKey: kCATransition)
        }
        contentView?.needsDisplay = true
    }
}

final class RulerSpaceMarkView: NSView {
    /// The same on every screen: a mark lies on other apps, not on this app's Light or Dark window.
    private enum Ink {
        static let mark = NSColor(srgbRed: 0.76, green: 0.23, blue: 0.19, alpha: 1)
        static let paper = NSColor.white
        static let shadow: NSShadow = {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor(white: 0, alpha: 0.5)
            shadow.shadowBlurRadius = 2
            return shadow
        }()
        /// Too faint to see, but the window server passes clicks through fully clear pixels only.
        static let hitArea = NSColor(white: 0, alpha: 0.004)
    }

    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
    private static let labelHeight: CGFloat = 20
    private static let labelPadding: CGFloat = 8
    private static let labelRadius: CGFloat = 5

    private var grab: (end: RulerSpaceMark.End, offset: CGFloat)?
    private var pressesLabel = false
    private var hovered: RulerSpaceMarkLayout.Part?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented. Use init(frame:)")
    }

    /// Wide enough for "Copied" too, so the label never changes size on a click.
    static func labelSize(_ text: String) -> NSSize {
        let width = max(textSize(text).width, textSize("Copied").width)
        return NSSize(width: width.rounded(.up) + labelPadding * 2, height: labelHeight)
    }

    private static func textSize(_ text: String) -> NSSize { (text as NSString).size(withAttributes: [.font: font]) }

    private var markWindow: RulerSpaceMarkWindow? { window as? RulerSpaceMarkWindow }

    override func draw(_ dirtyRect: NSRect) {
        guard let markWindow else { return }
        let layout = markWindow.layout
        func local(_ rect: NSRect, outset: CGFloat = 0) -> NSRect {
            rect.offsetBy(dx: -layout.frame.minX, dy: -layout.frame.minY).insetBy(dx: -outset, dy: -outset)
        }

        Ink.hitArea.setFill()
        layout.hitAreas.forEach { local($0).fill(using: .copy) }

        // A light outline shows on dark apps, its shadow on white ones.
        func fill(_ color: NSColor, casting shadow: NSShadow? = nil, _ path: NSBezierPath) {
            NSGraphicsContext.saveGraphicsState()
            shadow?.set()
            color.setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        func strokes(outset: CGFloat) -> NSBezierPath {
            let path = NSBezierPath()
            layout.strokes.forEach { path.appendRect(local($0, outset: outset)) }
            return path
        }
        func label(outset: CGFloat) -> NSBezierPath {
            let radius = Self.labelRadius + outset
            return NSBezierPath(roundedRect: local(layout.label, outset: outset), xRadius: radius, yRadius: radius)
        }

        fill(Ink.paper, casting: Ink.shadow, strokes(outset: 1))
        fill(Ink.mark, strokes(outset: 0))
        let (paper, ink) = markWindow.isSelected ? (Ink.paper, Ink.mark) : (Ink.mark, Ink.paper)
        fill(ink, casting: Ink.shadow, label(outset: 1))
        fill(paper, label(outset: 0))

        let box = local(layout.label)
        let baseline = (box.midY - Self.font.capHeight / 2).rounded()
        let origin = NSPoint(x: box.midX - Self.textSize(markWindow.text).width / 2, y: baseline + Self.font.descender)
        (markWindow.text as NSString).draw(at: origin, withAttributes: [.font: Self.font, .foregroundColor: ink])
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let markWindow else { return }
        if event.modifierFlags.contains(.control) { return markWindow.showMenu() }
        let point = NSEvent.mouseLocation
        switch markWindow.layout.part(at: point) {
        case .label:
            pressesLabel = true
        case let .end(end):
            let pointer = RulerSpaceMark.position(of: point, along: markWindow.mark.axis)
            grab = (end, markWindow.mark.position(of: end) - pointer)
        case .line, nil:
            break
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let markWindow, let grab else { return }
        let pointer = RulerSpaceMark.position(of: NSEvent.mouseLocation, along: markWindow.mark.axis)
        markWindow.mark.move(grab.end, to: pointer + grab.offset)
    }

    override func mouseUp(with event: NSEvent) {
        if pressesLabel, markWindow?.layout.part(at: NSEvent.mouseLocation) == .label { markWindow?.copyReading() }
        pressesLabel = false
        grab = nil
    }

    override func rightMouseDown(with event: NSEvent) { markWindow?.showMenu() }

    override func mouseMoved(with event: NSEvent) {
        guard let markWindow else { return }
        let part = markWindow.layout.part(at: NSEvent.mouseLocation)
        // Beside the mark the pointer belongs to the app below.
        guard part != nil || hovered != nil else { return }
        hovered = part
        switch part {
        case .label: NSCursor.pointingHand.set()
        case .end: windowResizeCursor(for: markWindow.mark.axis).set()
        case .line, nil: NSCursor.arrow.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        hovered = nil
        AppDelegate.current?.rulerCursorController.refreshCurrentCursor()
    }

    override func accessibilityLabel() -> String? { markWindow?.mark.axis == .vertical ? "Height" : "Width" }

    override func accessibilityValue() -> Any? { markWindow.map { "\($0.reading) \($0.unit.abbreviation)" } }

    override func accessibilityPerformPress() -> Bool {
        markWindow?.copyReading()
        return markWindow != nil
    }
}

private extension NSPanel {
    func prepareAsRulerOverlay() {
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        // As the rulers: over every Space and full-screen app.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }
}
