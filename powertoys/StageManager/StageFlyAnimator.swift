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
        let stripRect = toLocal(StageStripLook.windowFrame(inSlot: stripSlot, windowSize: stageFrame.size, edge: edge))
        let slotRect = toLocal(stripSlot)
        let startRect = isEnteringStrip ? stageRect : stripRect
        let endRect = isEnteringStrip ? stripRect : stageRect

        // The card turns and grows about the middle of its slot's outer edge, so the copy uses that same point.
        let anchor = CGPoint(x: edge == .left ? 0 : 1,
                             y: stripRect.height > 0 ? (slotRect.midY - stripRect.minY) / stripRect.height : 0.5)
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
        flight.frame = rootLayer.bounds
        flight.addSublayer(layer)
        rootLayer.addSublayer(flight)

        let stripPose = reduceMotion ? CATransform3DIdentity
            : stripTransform(edge: edge, isHovered: isHovered, style: style, slotSize: stripSlot.size)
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
            ? (opacity: StageStripLook.hoverShadowOpacity, radius: StageStripLook.hoverShadowRadius, drop: StageStripLook.hoverShadowDrop)
            : (opacity: StageStripLook.shadowOpacity, radius: StageStripLook.shadowRadius, drop: StageStripLook.shadowDrop)
        let (startPose, endPose) = isEnteringStrip ? (CATransform3DIdentity, stripPose) : (stripPose, CATransform3DIdentity)
        let (startShadow, endShadow) = isEnteringStrip ? (stageShadow, stripShadow) : (stripShadow, stageShadow)

        overlay.orderFrontRegardless()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, weak flight] in
            Task { @MainActor [weak self] in
                onLanded?()
                guard !holdsAtEnd else { return }
                // One more frame so the strip has drawn the card before the copy goes.
                try? await Task.sleep(for: StageStripLook.landingHandoff)
                self?.release(flight, on: display.id)
            }
        }

        layer.bounds = CGRect(origin: .zero, size: endRect.size)
        layer.position = anchoredPosition(endRect)
        layer.transform = endPose
        layer.shadowOpacity = endShadow.opacity
        layer.shadowRadius = endShadow.radius
        layer.shadowOffset = CGSize(width: 0, height: -endShadow.drop)

        let pairs: [(String, Any, Any)] = [
            ("bounds", NSValue(rect: CGRect(origin: .zero, size: startRect.size)), NSValue(rect: layer.bounds)),
            ("position", NSValue(point: anchoredPosition(startRect)), NSValue(point: layer.position)),
            ("transform", NSValue(caTransform3D: startPose), NSValue(caTransform3D: endPose)),
            ("shadowOpacity", startShadow.opacity, endShadow.opacity),
            ("shadowRadius", startShadow.radius, endShadow.radius),
            ("shadowOffset", NSValue(size: CGSize(width: 0, height: -startShadow.drop)), NSValue(size: layer.shadowOffset)),
        ]
        let group = CAAnimationGroup()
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
        dim.add(Self.flyAnimation("opacity", from: startDim, to: endDim, reduceMotion: reduceMotion), forKey: "dim")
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

    /// macOS keeps the app icon upright and at its own size while the window flies: it fades out as a window
    /// leaves the strip and fades in on the way to its card, ending exactly on the card's own icon.
    private static func iconLayer(
        _ icon: NSImage, slot: CGRect, stage: CGRect, isHovered: Bool, style: StageStripStyle,
        edge: StageStripEdge, isEnteringStrip: Bool
    ) -> CALayer {
        let size = StageStripLook.badgeSize(cardWidth: slot.width)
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
        iconLayer.opacity = isEnteringStrip ? 1 : 0
        iconLayer.add(fade, forKey: "iconFade")
        return iconLayer
    }

    /// Removes a landed copy; the overlay leaves the screen once nothing is flying on it.
    func release(_ layer: CALayer?, on displayID: StageDisplayID) {
        layer?.removeFromSuperlayer()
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
        overlaysByDisplay[display.id] = window
        return window
    }

    /// A window on the stage casts the same soft shadow macOS draws under it.
    private static let stageShadowOpacity: Float = 0.42
    private static let stageShadowRadius: CGFloat = 18
    private static let stageShadowDrop: CGFloat = 8

    private static let flyTiming: CAMediaTimingFunction = {
        let c = StageStripLook.flyCurve
        return CAMediaTimingFunction(controlPoints: c.0, c.1, c.2, c.3)
    }()

    /// Reduce Motion: a short ease-out with no tilt.
    private static func flyAnimation(_ keyPath: String, reduceMotion: Bool) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.duration = reduceMotion ? StageStripLook.reducedFlyDuration : StageStripLook.flyDuration
        animation.timingFunction = reduceMotion ? SamMotion.easeOutTiming : flyTiming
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

    /// The card's own pose: SwiftUI's `rotation3DEffect` puts its camera at `perspective / max(width, height)`.
    private func stripTransform(edge: StageStripEdge, isHovered: Bool, style: StageStripStyle, slotSize: CGSize) -> CATransform3D {
        var transform = CATransform3DIdentity
        transform.m34 = -StageStripLook.perspective / max(slotSize.width, slotSize.height)
        let degrees = style.tilt(hovered: isHovered) * (edge == .left ? 1 : -1)
        transform = CATransform3DRotate(transform, CGFloat(degrees * .pi / 180), 0, 1, 0)
        guard isHovered else { return transform }
        return CATransform3DConcat(transform, CATransform3DMakeScale(style.hoverScale, style.hoverScale, 1))
    }
}
