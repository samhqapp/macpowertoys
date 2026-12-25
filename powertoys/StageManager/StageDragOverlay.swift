import AppKit
import QuartzCore
import SamUI
import SwiftUI

/// What a drag shows outside the strip: the grabbed card under the pointer, and a wash over the stage windows a drop
/// joins. The window exists only during a drag.
@MainActor
final class StageDragOverlay {
    private var window: NSWindow?
    private var displayID: StageDisplayID?
    private let card = CALayer()
    private let wash = CAShapeLayer()

    init() {
        card.contentsGravity = .resize
        card.shadowColor = NSColor.black.cgColor
        card.shadowOpacity = StageStripLook.hoverShadowOpacity
        card.shadowRadius = StageStripLook.hoverShadowRadius
        card.shadowOffset = CGSize(width: 0, height: -StageStripLook.hoverShadowDrop)
        wash.opacity = 0
    }

    /// The slot a grabbed card fills with the pointer in its middle. The drop takes off from this same frame.
    nonisolated static func slot(at point: CGPoint) -> CGRect {
        let size = StageStripLook.cardSize
        return CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height)
    }

    /// `frames` and `point` are in AppKit coordinates. No picture: only the wash shows, `behind` the dragged window.
    func show(picture: CGImage?, at point: CGPoint, joining frames: [CGRect], behind windowID: CGWindowID? = nil,
              style: StageStripStyle, edge: StageStripEdge, on display: StageConnectedDisplay) {
        guard picture != nil || !frames.isEmpty else { return hide() }
        guard !DemoMode.blocks("stage-manager.drag") else { return }
        if window == nil || displayID != display.id { open(on: display, behind: windowID) }
        let origin = display.frame.origin

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        card.isHidden = picture == nil
        if let picture {
            if card.contents as AnyObject? !== picture { card.contents = picture }
            let slot = Self.slot(at: point).offsetBy(dx: -origin.x, dy: -origin.y)
            let outerX = edge == .left ? slot.minX : slot.maxX
            let size = CGSize(width: picture.width, height: picture.height)
            let rect = StageFlyAnimator.grown(StageStripLook.windowFrame(inSlot: slot, windowSize: size, edge: edge),
                                              by: style.hoverScale, about: CGPoint(x: outerX, y: slot.midY))
            // The same camera as the strip and the flight, so neither the grab nor the drop changes its angle.
            card.anchorPoint = CGPoint(x: edge == .left ? 0 : 1, y: StageStripLook.cameraAnchorY(
                windowMinY: rect.minY, windowHeight: rect.height,
                cameraY: display.stripPanelFrame(edge: edge).midY - origin.y))
            card.bounds = CGRect(origin: .zero, size: rect.size)
            card.position = CGPoint(x: outerX, y: rect.minY + card.anchorPoint.y * rect.height)
            card.transform = StageFlyAnimator.stripTransform(edge: edge, isHovered: true, style: style,
                                                             slotWidth: slot.width * style.hoverScale)
            card.shadowPath = CGPath(roundedRect: card.bounds, cornerWidth: StageStripLook.cornerRadius,
                                     cornerHeight: StageStripLook.cornerRadius, transform: nil)
        }
        if !frames.isEmpty {
            // One shape, so windows that overlap are not tinted twice.
            wash.path = frames.map { frame in
                CGPath(roundedRect: frame.offsetBy(dx: -origin.x, dy: -origin.y),
                       cornerWidth: min(StageStripLook.stageCornerRadius, frame.width / 2),
                       cornerHeight: min(StageStripLook.stageCornerRadius, frame.height / 2), transform: nil)
            }.reduce(CGMutablePath() as CGPath) { $0.union($1) }
        }
        CATransaction.commit()

        let opacity = Float(frames.isEmpty ? 0 : StageStripLook.dropWashOpacity)
        if wash.opacity != opacity {
            CATransaction.begin()
            CATransaction.setAnimationDuration(SamMotion.reducesMotion ? 0 : StageStripLook.landingFade)
            wash.opacity = opacity
            CATransaction.commit()
        }
    }

    func hide() {
        guard let window else { return }
        window.orderOut(nil)
        window.close()
        self.window = nil
        card.contents = nil
        wash.opacity = 0
    }

    private func open(on display: StageConnectedDisplay, behind windowID: CGWindowID?) {
        hide()
        let overlay = StageFlyAnimator.makeOverlay(on: display)
        wash.fillColor = NSColor(SamLinearColor.accent).cgColor
        overlay.contentView?.layer?.addSublayer(wash)
        overlay.contentView?.layer?.addSublayer(card)
        if let windowID {
            overlay.level = .normal
            overlay.order(.below, relativeTo: Int(windowID))
        } else {
            // Above the strip, which floats while a drag is over it.
            overlay.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
            overlay.orderFrontRegardless()
        }
        window = overlay
        displayID = display.id
    }
}
