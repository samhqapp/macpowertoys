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
    private var activeGenerations: [StageDisplayID: UInt64] = [:]

    /// The strip end matches the card exactly (same spot, shape, turn, and shadow), so the swap at landing is invisible.
    func animate(
        image: CGImage,
        stageFrame: CGRect,
        stripSlot: CGRect,
        isHovered: Bool,
        on display: StageConnectedDisplay,
        edge: StageStripEdge,
        isEnteringStrip: Bool
    ) {
        guard !DemoMode.blocks("stage-manager.animate") else { return }
        let reduceMotion = SamMotion.reducesMotion

        let overlay = overlayWindow(for: display)
        overlay.setFrame(display.frame, display: false)
        guard let rootLayer = overlay.contentView?.layer else { return }

        let generation = (activeGenerations[display.id] ?? 0) &+ 1
        activeGenerations[display.id] = generation

        let toLocal = { (rect: CGRect) in
            CGRect(x: rect.minX - display.frame.minX, y: rect.minY - display.frame.minY,
                   width: max(24, rect.width), height: max(24, rect.height))
        }
        let stageRect = toLocal(stageFrame)
        let stripRect = toLocal(StageStripLook.windowFrame(inSlot: stripSlot, windowSize: stageFrame.size, edge: edge))
        let startRect = isEnteringStrip ? stageRect : stripRect
        let endRect = isEnteringStrip ? stripRect : stageRect

        // The card turns about its outer edge, so the snapshot does too for the whole flight.
        let anchorX: CGFloat = edge == .left ? 0 : 1
        let anchoredPosition = { (rect: CGRect) in CGPoint(x: rect.minX + anchorX * rect.width, y: rect.midY) }

        // The captured window already has its rounded, transparent corners, so its shadow follows them.
        let layer = CALayer()
        layer.contents = image
        layer.contentsGravity = .resize
        layer.anchorPoint = CGPoint(x: anchorX, y: 0.5)
        layer.shadowColor = NSColor.black.cgColor
        rootLayer.addSublayer(layer)

        let stripPose = reduceMotion ? CATransform3DIdentity
            : stripTransform(edge: edge, isHovered: isHovered, slotSize: stripSlot.size)
        let stageShadow = (opacity: Self.stageShadowOpacity, radius: Self.stageShadowRadius, drop: Self.stageShadowDrop)
        let stripShadow = isHovered
            ? (opacity: StageStripLook.hoverShadowOpacity, radius: StageStripLook.hoverShadowRadius, drop: StageStripLook.hoverShadowDrop)
            : (opacity: StageStripLook.shadowOpacity, radius: StageStripLook.shadowRadius, drop: StageStripLook.shadowDrop)
        let (startPose, endPose) = isEnteringStrip ? (CATransform3DIdentity, stripPose) : (stripPose, CATransform3DIdentity)
        let (startShadow, endShadow) = isEnteringStrip ? (stageShadow, stripShadow) : (stripShadow, stageShadow)

        overlay.orderFrontRegardless()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, weak layer] in
            layer?.removeFromSuperlayer()
            Task { @MainActor [weak self] in
                guard let self, self.activeGenerations[display.id] == generation else { return }
                if let sublayers = self.overlaysByDisplay[display.id]?.contentView?.layer?.sublayers,
                   sublayers.isEmpty {
                    self.overlaysByDisplay[display.id]?.orderOut(nil)
                }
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

        CATransaction.commit()
    }

    func tearDown(displayID: StageDisplayID) {
        if let win = overlaysByDisplay.removeValue(forKey: displayID) {
            win.orderOut(nil)
            win.close()
        }
        activeGenerations.removeValue(forKey: displayID)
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

    /// The card's own pose: SwiftUI's `rotation3DEffect` puts its camera at `perspective / max(width, height)`.
    private func stripTransform(edge: StageStripEdge, isHovered: Bool, slotSize: CGSize) -> CATransform3D {
        var transform = CATransform3DIdentity
        transform.m34 = -StageStripLook.perspective / max(slotSize.width, slotSize.height)
        let degrees = (isHovered ? StageStripLook.hoverTiltDegrees : StageStripLook.tiltDegrees) * (edge == .left ? 1 : -1)
        transform = CATransform3DRotate(transform, CGFloat(degrees * .pi / 180), 0, 1, 0)
        if isHovered {
            transform = CATransform3DScale(transform, StageStripLook.hoverScale, StageStripLook.hoverScale, 1)
        }
        return transform
    }
}
