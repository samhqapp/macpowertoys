import AppKit
import CoreGraphics
import QuartzCore
import SamUI

/// Reusable, on-demand GPU Core Animation overlay that flies a window snapshot in true 3D perspective
/// between its stage frame and its strip card (1:1 macOS Stage Manager fly effect).
/// Ordered out immediately once the transition ends so zero full-screen overlay stays resident.
@MainActor
final class StageFlyAnimator {
    private var overlaysByDisplay: [StageDisplayID: NSWindow] = [:]

    /// The strip end matches the card exactly (same spot, shape, turn, opacity, and shadow), so the swap is invisible.
    /// `holdsAtEnd` keeps the copy on its landing spot until `release` is called, once the real window is drawn under it.
    /// `behind`: a window already shown in front (Cmd-Tab); the copy flies just below it, as macOS keeps the
    /// incoming window in front, instead of over it.
    @discardableResult
    func animate(
        image: CGImage,
        stageFrame: CGRect,
        stripSlot: CGRect,
        isHovered: Bool,
        style: StageStripStyle,
        on display: StageConnectedDisplay,
        edge: StageStripEdge,
        isEnteringStrip: Bool,
        appIcon: NSImage? = nil,
        holdsAtEnd: Bool = false,
        behind window: CGWindowID? = nil,
        onLanded: (@MainActor () -> Void)? = nil
    ) -> CALayer? {
        guard !DemoMode.blocks("stage-manager.animate") else { return nil }
        let reduceMotion = SamMotion.reducesMotion

        let overlay = overlayWindow(for: display)
        overlay.setFrame(display.frame, display: false)
        guard let rootLayer = overlay.contentView?.layer else { return nil }

        let toLocal = { (rect: CGRect) in
            CGRect(x: rect.minX - display.frame.minX, y: rect.minY - display.frame.minY,
                   width: max(24, rect.width), height: max(24, rect.height))
        }
        let stageRect = toLocal(stageFrame)
        let slotRect = toLocal(stripSlot)
        // A hovered card grows about the middle of its slot's outer edge; the copy lands on that grown spot.
        let stripRect = Self.grown(
            toLocal(StageStripLook.windowFrame(inSlot: stripSlot, windowSize: stageFrame.size, edge: edge)),
            by: isHovered ? style.hoverScale : 1,
            about: CGPoint(x: edge == .left ? slotRect.minX : slotRect.maxX, y: slotRect.midY))
        let startRect = isEnteringStrip ? stageRect : stripRect
        let endRect = isEnteringStrip ? stripRect : stageRect

        // The copy turns about the strip's one camera, the same point its card uses, so it lands without a jump.
        let cameraY = display.stripPanelFrame(edge: edge).midY - display.frame.minY
        let anchor = CGPoint(x: edge == .left ? 0 : 1,
                             y: StageStripLook.cameraAnchorY(windowMinY: stripRect.minY, windowHeight: stripRect.height,
                                                             cameraY: cameraY))
        let anchoredPosition = { (rect: CGRect) in
            CGPoint(x: rect.minX + anchor.x * rect.width, y: rect.minY + anchor.y * rect.height)
        }

        // The captured window already has its rounded, transparent corners, so its shadow follows them.
        let layer = CALayer()
        layer.contents = image
        layer.contentsGravity = .resize
        layer.anchorPoint = anchor
        layer.shadowColor = NSColor.black.cgColor
        // One container per flight: the window copy and its upright app icon leave together.
        let flight = CALayer()
        flight.anchorPoint = .zero
        flight.frame = rootLayer.bounds
        flight.addSublayer(layer)
        // The clicked card can take off before an uncached outgoing picture arrives.
        if isEnteringStrip {
            rootLayer.insertSublayer(flight, at: 0)
        } else {
            rootLayer.addSublayer(flight)
        }

        let stripPose = reduceMotion ? CATransform3DIdentity
            : Self.stripTransform(edge: edge, isHovered: isHovered, style: style,
                                  slotWidth: slotRect.width * (isHovered ? style.hoverScale : 1))
        // The card lowers its contrast (SwiftUI `contrast`): mid gray over the window's own shape at
        // 1 - contrast opacity gives the same colors.
        let stripDim = Float(1 - style.contrast(hovered: isHovered))
        let (startDim, endDim): (Float, Float) = isEnteringStrip ? (0, stripDim) : (stripDim, 0)
        let shape = CALayer()
        shape.contents = image
        shape.contentsGravity = .resize
        let dim = CALayer()
        dim.backgroundColor = NSColor(white: 0.5, alpha: 1).cgColor
        dim.mask = shape
        layer.addSublayer(dim)
        let stageShadow = (opacity: Self.stageShadowOpacity, radius: Self.stageShadowRadius, drop: Self.stageShadowDrop)
        let stripShadow = isHovered
            ? (opacity: StageStripLook.hoverShadowOpacity, radius: StageStripLook.hoverShadowRadius * style.hoverScale,
               drop: StageStripLook.hoverShadowDrop * style.hoverScale)
            : (opacity: StageStripLook.shadowOpacity, radius: StageStripLook.shadowRadius, drop: StageStripLook.shadowDrop)
        let (startPose, endPose) = isEnteringStrip ? (CATransform3DIdentity, stripPose) : (stripPose, CATransform3DIdentity)
        let (startShadow, endShadow) = isEnteringStrip ? (stageShadow, stripShadow) : (stripShadow, stageShadow)

        if let window {
            overlay.level = .normal
            overlay.order(.below, relativeTo: Int(window))
        } else {
            overlay.level = .floating
            overlay.orderFrontRegardless()
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, weak flight] in
            Task { @MainActor [weak self] in
                onLanded?()
                guard !holdsAtEnd else { return }
                // Same main-thread turn as `onLanded` showing the card: the card's shadow and the copy's shadow
                // swap in one commit. A wait here stacked both shadows for its whole length.
                self?.release(flight, on: display.id)
            }
        }

        layer.bounds = CGRect(origin: .zero, size: endRect.size)
        layer.position = anchoredPosition(endRect)
        layer.transform = endPose
        layer.shadowOpacity = endShadow.opacity
        layer.shadowRadius = endShadow.radius
        layer.shadowOffset = CGSize(width: 0, height: -endShadow.drop)
        // A shadow path is drawn straight from the shape; without one the shadow is worked out from the
        // picture's alpha on every frame of the flight.
        let cornerPixels = Self.cornerRadius(of: image)
        let shadowPath = { (size: CGSize) -> CGPath? in
            guard let cornerPixels else { return nil }
            let radius = min(cornerPixels * size.width / CGFloat(image.width), size.width / 2, size.height / 2)
            return CGPath(roundedRect: CGRect(origin: .zero, size: size), cornerWidth: radius, cornerHeight: radius,
                          transform: nil)
        }
        layer.shadowPath = shadowPath(endRect.size)

        var pairs: [(String, Any, Any)] = [
            ("bounds", NSValue(rect: CGRect(origin: .zero, size: startRect.size)), NSValue(rect: layer.bounds)),
            ("position", NSValue(point: anchoredPosition(startRect)), NSValue(point: layer.position)),
            ("transform", NSValue(caTransform3D: startPose), NSValue(caTransform3D: endPose)),
            ("shadowOpacity", startShadow.opacity, endShadow.opacity),
            ("shadowRadius", startShadow.radius, endShadow.radius),
            ("shadowOffset", NSValue(size: CGSize(width: 0, height: -startShadow.drop)), NSValue(size: layer.shadowOffset)),
        ]
        if let from = shadowPath(startRect.size), let to = layer.shadowPath {
            pairs.append(("shadowPath", from, to))
        }
        let group = CAAnimationGroup()
        group.preferredFrameRateRange = Self.fullFrameRate
        group.animations = pairs.map { keyPath, from, to in
            let animation = Self.flyAnimation(keyPath, reduceMotion: reduceMotion)
            animation.fromValue = from
            animation.toValue = to
            return animation
        }
        group.duration = reduceMotion ? StageStripLook.reducedFlyDuration : StageStripLook.flyDuration
        layer.add(group, forKey: "stageFly")

        // The dim layer and its window-shaped mask resize with the copy.
        dim.opacity = endDim
        let wash = Self.flyAnimation("opacity", from: startDim, to: endDim, reduceMotion: reduceMotion)
        wash.duration *= StageStripLook.washShare
        dim.add(wash, forKey: "dim")
        for sublayer in [dim, shape] {
            Self.fill(sublayer, from: startRect.size, to: endRect.size, reduceMotion: reduceMotion)
        }

        if let appIcon, !reduceMotion {
            flight.addSublayer(Self.iconLayer(
                appIcon, slot: slotRect, stage: stageRect, isHovered: isHovered, style: style, edge: edge,
                isEnteringStrip: isEnteringStrip))
        }

        CATransaction.commit()
        return flight
    }

    /// Upgrade the cached picture in place without restarting the flight or changing its shadow.
    func sharpen(_ flight: CALayer, with image: CGImage) {
        guard let copy = flight.sublayers?.first else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        copy.contents = image
        copy.sublayers?.first?.mask?.contents = image
        CATransaction.commit()
    }

    /// An app may have resized while parked or refused a requested size. Correct the destination over the
    /// remaining flight without restarting the copy's turn, icon, mask or shadow animations.
    func retarget(_ flight: CALayer, from: CGRect, to: CGRect, on display: StageConnectedDisplay,
                  until end: ContinuousClock.Instant) {
        guard from.width > 0, from.height > 0 else { return }
        let sx = to.width / from.width, sy = to.height / from.height
        let dx = to.minX - display.frame.minX - (from.minX - display.frame.minX) * sx
        let dy = to.minY - display.frame.minY - (from.minY - display.frame.minY) * sy
        let remaining = ContinuousClock.now.duration(to: end) / .seconds(1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        flight.setAffineTransform(CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: dx, ty: dy))
        if remaining > 0 {
            let correction = Self.flyAnimation("transform", reduceMotion: SamMotion.reducesMotion)
            correction.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
            correction.toValue = NSValue(caTransform3D: flight.transform)
            correction.duration = remaining
            flight.add(correction, forKey: "landingFrame")
        }
        CATransaction.commit()
    }

    /// macOS keeps the app icon upright and at its own size while the window flies: it fades out as a window
    /// leaves the strip and fades in on the way to its card, ending exactly on the card's own icon.
    private static func iconLayer(
        _ icon: NSImage, slot: CGRect, stage: CGRect, isHovered: Bool, style: StageStripStyle,
        edge: StageStripEdge, isEnteringStrip: Bool
    ) -> CALayer {
        let size = StageStripLook.badgeSize
        let inset = size / 4
        let corner = { (rect: CGRect) in
            CGPoint(x: edge == .left ? rect.minX + inset : rect.maxX - inset, y: rect.minY + inset)
        }
        // A hovered card grows about the middle of its outer edge, icon included.
        let scale = isHovered ? style.hoverScale : 1
        let outerX = edge == .left ? slot.minX : slot.maxX
        let card = corner(slot)
        let cardPoint = CGPoint(x: outerX + (card.x - outerX) * scale, y: slot.midY + (card.y - slot.midY) * scale)
        let stagePoint = corner(stage)

        let iconLayer = CALayer()
        iconLayer.contents = icon.cgImage(forProposedRect: nil, context: nil, hints: nil)
        iconLayer.contentsGravity = .resizeAspect
        iconLayer.bounds = CGRect(x: 0, y: 0, width: size * scale, height: size * scale)
        iconLayer.shadowColor = NSColor.black.cgColor
        iconLayer.shadowOpacity = 0.3
        iconLayer.shadowRadius = 3
        iconLayer.shadowOffset = CGSize(width: 0, height: -2)
        let (from, to) = isEnteringStrip ? (stagePoint, cardPoint) : (cardPoint, stagePoint)
        iconLayer.position = to
        iconLayer.add(flyAnimation("position", from: NSValue(point: from), to: NSValue(point: to), reduceMotion: false),
                      forKey: "iconFly")

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = isEnteringStrip ? 0 : 1
        fade.toValue = isEnteringStrip ? 1 : 0
        fade.duration = StageStripLook.iconFadeDuration
        fade.beginTime = CACurrentMediaTime() + (isEnteringStrip ? StageStripLook.iconFadeInDelay : 0)
        fade.fillMode = .backwards
        fade.timingFunction = SamMotion.easeOutTiming
        fade.preferredFrameRateRange = fullFrameRate
        iconLayer.opacity = isEnteringStrip ? 1 : 0
        iconLayer.add(fade, forKey: "iconFade")
        return iconLayer
    }

    /// Removes a landed copy; the overlay leaves the screen once nothing is flying on it.
    /// The copy fades out over the real window or card rather than vanishing, so a small difference between them
    /// (an inactive title bar turning active, a fresher picture) blends instead of swapping.
    /// The copy's shadow goes at once: a copy is only released over something that casts the same shadow (the
    /// active real window, or the card), and the two stacked read as a darker shadow that then faded back.
    func release(_ layer: CALayer?, on displayID: StageDisplayID) {
        guard let layer else { return orderOutIfEmpty(displayID) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dropShadow(layer)
        CATransaction.setCompletionBlock { [weak self, weak layer] in
            Task { @MainActor in
                layer?.removeFromSuperlayer()
                self?.orderOutIfEmpty(displayID)
            }
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.presentation()?.opacity ?? layer.opacity
        fade.toValue = 0
        fade.duration = StageStripLook.landingFade
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        fade.preferredFrameRateRange = Self.fullFrameRate
        layer.opacity = 0
        layer.add(fade, forKey: "release")
        CATransaction.commit()
    }

    /// Lowers the copy's shadow to `share` of what it is now, even mid-flight: the real window's own shadow is drawn
    /// under it. Added after the flight, the hold wins over the flight's shadow animation until the copy is gone.
    func dropShadow(_ flight: CALayer?, to share: Float = 0, over ramp: TimeInterval = 0) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // One already going to nothing keeps its own ramp.
        for layer in flight?.sublayers ?? [] where layer.shadowOpacity > 0 {
            let target = layer.shadowOpacity * share
            let hold = CABasicAnimation(keyPath: "shadowOpacity")
            hold.fromValue = ramp > 0 ? layer.presentation()?.shadowOpacity ?? layer.shadowOpacity : target
            hold.toValue = target
            // Zero would mean Core Animation's own 0.25 s.
            hold.duration = max(ramp, 0.001)
            hold.fillMode = .forwards
            hold.isRemovedOnCompletion = false
            hold.preferredFrameRateRange = Self.fullFrameRate
            layer.shadowOpacity = target
            layer.add(hold, forKey: Self.shadowOffKey)
        }
        CATransaction.commit()
    }

    nonisolated static let shadowOffKey = "shadowOff"

    private func orderOutIfEmpty(_ displayID: StageDisplayID) {
        guard let overlay = overlaysByDisplay[displayID],
              overlay.contentView?.layer?.sublayers?.isEmpty ?? true else { return }
        overlay.orderOut(nil)
    }

    func tearDown(displayID: StageDisplayID) {
        if let win = overlaysByDisplay.removeValue(forKey: displayID) {
            win.orderOut(nil)
            win.close()
        }
    }

    func tearDownAll() {
        for id in Array(overlaysByDisplay.keys) {
            tearDown(displayID: id)
        }
    }

    private func overlayWindow(for display: StageConnectedDisplay) -> NSWindow {
        if let existing = overlaysByDisplay[display.id] {
            return existing
        }
        let window = Self.makeOverlay(on: display)
        overlaysByDisplay[display.id] = window
        return window
    }

    /// A clear, click-through window over one whole display that hosts layers.
    static func makeOverlay(on display: StageConnectedDisplay) -> NSWindow {
        let window = NSWindow(
            contentRect: display.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenNone, .stationary, .ignoresCycle]
        let hostView = NSView(frame: CGRect(origin: .zero, size: display.frame.size))
        hostView.wantsLayer = true
        hostView.layer?.backgroundColor = NSColor.clear.cgColor
        window.contentView = hostView
        return window
    }

    /// A window on the stage casts the shadow macOS draws under the active window: fitted to a capture of it
    /// (2026-12-13), about 52% dark at the edge and gone 37 pt below. The old 0.42/18/8 was half as dark,
    /// so the real shadow popped in after landing.
    private static let stageShadowOpacity: Float = 0.67
    private static let stageShadowRadius: CGFloat = 10
    private static let stageShadowDrop: CGFloat = 9
    /// The flight runs at the display's full rate (120 Hz on ProMotion).
    private static let fullFrameRate = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)

    /// The window's corner radius in image pixels, read along the diagonal of its transparent top-left
    /// corner; nil when the corner is not a plain rounded one, so the shadow then follows the picture itself.
    nonisolated static func cornerRadius(of image: CGImage) -> CGFloat? {
        let side = min(96, image.width / 2, image.height / 2)
        guard side > 4,
              let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
        else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: side - image.height, width: image.width, height: image.height))
        guard let pixels = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let isOpaque = { (x: Int, y: Int) in pixels[y * side + x] > 127 }
        // The top edge past the curve and the inside must be solid, or this is not a rounded window.
        guard isOpaque(side - 1, 0), isOpaque(side - 1, side - 1) else { return nil }
        guard let diagonal = (0..<side).first(where: { isOpaque($0, $0) }) else { return nil }
        return CGFloat(diagonal) / (1 - 1 / 2.0.squareRoot())
    }

    private static let flyTiming: CAMediaTimingFunction = {
        let c = StageStripLook.flyCurve
        return CAMediaTimingFunction(controlPoints: c.0, c.1, c.2, c.3)
    }()

    /// Reduce Motion: a short ease-out with no tilt.
    private static func flyAnimation(_ keyPath: String, reduceMotion: Bool) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.duration = reduceMotion ? StageStripLook.reducedFlyDuration : StageStripLook.flyDuration
        animation.timingFunction = reduceMotion ? SamMotion.easeOutTiming : flyTiming
        animation.preferredFrameRateRange = fullFrameRate
        return animation
    }

    private static func flyAnimation(_ keyPath: String, from: Any, to: Any, reduceMotion: Bool) -> CABasicAnimation {
        let animation = flyAnimation(keyPath, reduceMotion: reduceMotion)
        animation.fromValue = from
        animation.toValue = to
        return animation
    }

    /// Keeps a sublayer covering its whole superlayer while the superlayer's size animates.
    private static func fill(_ sublayer: CALayer, from: CGSize, to: CGSize, reduceMotion: Bool) {
        let center = { (size: CGSize) in NSValue(point: CGPoint(x: size.width / 2, y: size.height / 2)) }
        sublayer.bounds = CGRect(origin: .zero, size: to)
        sublayer.position = center(to).pointValue
        sublayer.add(flyAnimation("bounds", from: NSValue(rect: CGRect(origin: .zero, size: from)),
                                  to: NSValue(rect: sublayer.bounds), reduceMotion: reduceMotion), forKey: "fillBounds")
        sublayer.add(flyAnimation("position", from: center(from), to: center(to), reduceMotion: reduceMotion), forKey: "fillPosition")
    }

    /// The card's own pose. Every card uses the same camera, set from the slot width, so cards of the same height
    /// show the same edge angles. A camera per window width made narrow windows tilt steeper.
    nonisolated static func stripTransform(edge: StageStripEdge, isHovered: Bool, style: StageStripStyle, slotWidth: CGFloat) -> CATransform3D {
        var transform = CATransform3DIdentity
        transform.m34 = -StageStripLook.perspective / max(1, slotWidth)
        let degrees = style.tilt(hovered: isHovered) * (edge == .left ? 1 : -1)
        return CATransform3DRotate(transform, CGFloat(degrees * .pi / 180), 0, 1, 0)
    }

    static func grown(_ rect: CGRect, by scale: CGFloat, about point: CGPoint) -> CGRect {
        CGRect(x: point.x + (rect.minX - point.x) * scale, y: point.y + (rect.minY - point.y) * scale,
               width: rect.width * scale, height: rect.height * scale)
    }
}
