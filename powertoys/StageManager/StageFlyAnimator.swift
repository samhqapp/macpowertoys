import AppKit
import CoreGraphics
import QuartzCore
import SamUI

/// Reusable, on-demand GPU Core Animation overlay that flies a window snapshot in true 3D perspective
/// between its stage frame and its strip card rect (1:1 macOS Stage Manager fly effect).
/// Ordered out immediately once the transition ends so zero full-screen overlay stays resident.
@MainActor
final class StageFlyAnimator {
    private var overlaysByDisplay: [StageDisplayID: NSWindow] = [:]
    private var activeGenerations: [StageDisplayID: UInt64] = [:]

    func animate(
        image: CGImage,
        from startAppKitRect: CGRect,
        to endAppKitRect: CGRect,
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

        // Convert global AppKit rects into overlay-local coordinates.
        let localStart = CGRect(
            x: startAppKitRect.minX - display.frame.minX,
            y: startAppKitRect.minY - display.frame.minY,
            width: max(24, startAppKitRect.width),
            height: max(24, startAppKitRect.height)
        )
        let localEnd = CGRect(
            x: endAppKitRect.minX - display.frame.minX,
            y: endAppKitRect.minY - display.frame.minY,
            width: max(24, endAppKitRect.width),
            height: max(24, endAppKitRect.height)
        )

        let cardLayer = CALayer()
        cardLayer.contents = image
        cardLayer.contentsGravity = .resizeAspectFill
        cardLayer.masksToBounds = true
        cardLayer.cornerRadius = StageStripLook.cornerRadius(cardWidth: min(localStart.width, localEnd.width))
        cardLayer.frame = localStart

        let shadowLayer = CALayer()
        shadowLayer.shadowColor = NSColor.black.cgColor
        shadowLayer.shadowOpacity = 0.42
        shadowLayer.shadowRadius = 18
        shadowLayer.shadowOffset = CGSize(width: 0, height: -8)
        shadowLayer.bounds = CGRect(origin: .zero, size: localStart.size)
        shadowLayer.position = CGPoint(x: localStart.midX, y: localStart.midY)
        cardLayer.frame = shadowLayer.bounds
        shadowLayer.addSublayer(cardLayer)
        rootLayer.addSublayer(shadowLayer)

        let tiltSign: CGFloat = (edge == .left) ? 1 : -1
        let stripTransform = reduceMotion ? CATransform3DIdentity
            : perspectiveTransform(degrees: StageStripLook.tiltDegrees * Double(tiltSign))
        let startTransform = isEnteringStrip ? CATransform3DIdentity : stripTransform
        let endTransform = isEnteringStrip ? stripTransform : CATransform3DIdentity

        shadowLayer.transform = startTransform
        overlay.orderFrontRegardless()

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak shadowLayer] in
            shadowLayer?.removeFromSuperlayer()
            Task { @MainActor [weak self] in
                guard let self, self.activeGenerations[display.id] == generation else { return }
                if let sublayers = self.overlaysByDisplay[display.id]?.contentView?.layer?.sublayers,
                   sublayers.isEmpty {
                    self.overlaysByDisplay[display.id]?.orderOut(nil)
                }
            }
        }

        let posAnim = Self.flyAnimation("position", reduceMotion: reduceMotion)
        posAnim.fromValue = NSValue(point: CGPoint(x: localStart.midX, y: localStart.midY))
        posAnim.toValue = NSValue(point: CGPoint(x: localEnd.midX, y: localEnd.midY))

        let boundsAnim = Self.flyAnimation("bounds", reduceMotion: reduceMotion)
        boundsAnim.fromValue = NSValue(rect: CGRect(origin: .zero, size: localStart.size))
        boundsAnim.toValue = NSValue(rect: CGRect(origin: .zero, size: localEnd.size))

        let transformAnim = Self.flyAnimation("transform", reduceMotion: reduceMotion)
        transformAnim.fromValue = NSValue(caTransform3D: startTransform)
        transformAnim.toValue = NSValue(caTransform3D: endTransform)

        let group = CAAnimationGroup()
        group.animations = [posAnim, boundsAnim, transformAnim]
        group.duration = [posAnim, boundsAnim, transformAnim].map(\.duration).max() ?? StageStripLook.flyDuration
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false

        shadowLayer.position = CGPoint(x: localEnd.midX, y: localEnd.midY)
        shadowLayer.bounds = CGRect(origin: .zero, size: localEnd.size)
        shadowLayer.transform = endTransform
        shadowLayer.add(group, forKey: "stageFly")

        let cardBoundsAnim = Self.flyAnimation("bounds", reduceMotion: reduceMotion)
        cardBoundsAnim.fromValue = NSValue(rect: CGRect(origin: .zero, size: localStart.size))
        cardBoundsAnim.toValue = NSValue(rect: CGRect(origin: .zero, size: localEnd.size))
        cardLayer.bounds = CGRect(origin: .zero, size: localEnd.size)
        cardLayer.position = CGPoint(x: localEnd.width / 2, y: localEnd.height / 2)
        cardLayer.add(cardBoundsAnim, forKey: "stageCardBounds")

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

    /// macOS moves windows between the stage and the strip on a critically damped spring (no bounce).
    /// Reduce Motion: a short ease-out with no tilt.
    private static func flyAnimation(_ keyPath: String, reduceMotion: Bool) -> CABasicAnimation {
        guard !reduceMotion else {
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.duration = StageStripLook.reducedFlyDuration
            animation.timingFunction = SamMotion.easeOutTiming
            return animation
        }
        let spring = CASpringAnimation(perceptualDuration: StageStripLook.flyDuration, bounce: 0)
        spring.keyPath = keyPath
        spring.duration = spring.settlingDuration
        return spring
    }

    private func perspectiveTransform(degrees: Double) -> CATransform3D {
        var transform = CATransform3DIdentity
        transform.m34 = -1.0 / 900.0
        let radians = CGFloat(degrees * .pi / 180.0)
        return CATransform3DRotate(transform, radians, 0, 1, 0)
    }
}
