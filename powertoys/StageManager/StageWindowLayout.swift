import CoreGraphics
import Foundation

/// Where the window shortcuts put the front window. Raw values are the deep-link names after `toolActionPrefix`.
nonisolated enum StageWindowAction: String, CaseIterable, Sendable {
    case leftHalf = "left-half"
    case rightHalf = "right-half"
    case topHalf = "top-half"
    case bottomHalf = "bottom-half"
    case topLeft = "top-left"
    case topRight = "top-right"
    case bottomLeft = "bottom-left"
    case bottomRight = "bottom-right"
    case maximize
    case center
    case left80 = "left-80"
    case right80 = "right-80"
    case centerHalf = "center-half"
    case firstThird = "first-third"
    case centerThird = "center-third"
    case lastThird = "last-third"
    case firstTwoThirds = "first-two-thirds"
    case lastTwoThirds = "last-two-thirds"
    case nextDisplay = "next-display"

    static let toolActionPrefix = "stage-manager.window."

    var title: String {
        switch self {
        case .leftHalf: "Left Half"
        case .rightHalf: "Right Half"
        case .topHalf: "Top Half"
        case .bottomHalf: "Bottom Half"
        case .topLeft: "Top Left"
        case .topRight: "Top Right"
        case .bottomLeft: "Bottom Left"
        case .bottomRight: "Bottom Right"
        case .maximize: "Maximize"
        case .center: "Center"
        case .left80: "Left 80"
        case .right80: "Right 80"
        case .centerHalf: "Center Half"
        case .firstThird: "First Third"
        case .centerThird: "Center Third"
        case .lastThird: "Last Third"
        case .firstTwoThirds: "First Two Thirds"
        case .lastTwoThirds: "Last Two Thirds"
        case .nextDisplay: "Next Display"
        }
    }
}

extension ToolActionID {
    var windowAction: StageWindowAction? {
        guard rawValue.hasPrefix(StageWindowAction.toolActionPrefix) else { return nil }
        return StageWindowAction(rawValue: String(rawValue.dropFirst(StageWindowAction.toolActionPrefix.count)))
    }
}

/// Frame math for the window shortcuts and for keeping windows clear of an always-shown strip.
/// Every rect is in global top-left AX coordinates, so a top half has the smaller `minY`.
nonisolated enum StageWindowLayout {
    /// The owner's Rectangle Pro "Left 80" and "Right 80" width.
    static let wideWidth: CGFloat = 1660
    static let centerHalfHeightShare: CGFloat = 3.0 / 5.0
    /// macOS tiles may keep a small margin from the screen edge; this close still counts as a tile.
    static let tileTolerance: CGFloat = 24

    /// The visible frame minus the strip band on the strip's edge.
    static func area(visible: CGRect, edge: StageStripEdge, band: CGFloat) -> CGRect {
        let band = min(max(band, 0), visible.width)
        return CGRect(x: edge == .left ? visible.minX + band : visible.minX, y: visible.minY,
                      width: visible.width - band, height: visible.height)
    }

    /// The target frame of a placement; nil for `nextDisplay`, which maps between two areas instead.
    static func frame(for action: StageWindowAction, window: CGRect, in area: CGRect) -> CGRect? {
        let half = CGSize(width: area.width / 2, height: area.height / 2)
        let wide = min(wideWidth, area.width)
        return switch action {
        case .leftHalf: CGRect(x: area.minX, y: area.minY, width: half.width, height: area.height)
        case .rightHalf: CGRect(x: area.midX, y: area.minY, width: half.width, height: area.height)
        case .topHalf: CGRect(x: area.minX, y: area.minY, width: area.width, height: half.height)
        case .bottomHalf: CGRect(x: area.minX, y: area.midY, width: area.width, height: half.height)
        case .topLeft: CGRect(origin: area.origin, size: half)
        case .topRight: CGRect(origin: CGPoint(x: area.midX, y: area.minY), size: half)
        case .bottomLeft: CGRect(origin: CGPoint(x: area.minX, y: area.midY), size: half)
        case .bottomRight: CGRect(origin: CGPoint(x: area.midX, y: area.midY), size: half)
        case .maximize: area
        case .center: centered(window.size, in: area)
        case .left80: CGRect(x: area.minX, y: area.minY, width: wide, height: area.height)
        case .right80: CGRect(x: area.maxX - wide, y: area.minY, width: wide, height: area.height)
        case .centerHalf: centered(CGSize(width: half.width, height: area.height * centerHalfHeightShare), in: area)
        case .firstThird: thirds(0..<1, in: area)
        case .centerThird: thirds(1..<2, in: area)
        case .lastThird: thirds(2..<3, in: area)
        case .firstTwoThirds: thirds(0..<2, in: area)
        case .lastTwoThirds: thirds(1..<3, in: area)
        case .nextDisplay: nil
        }
    }

    /// Every edge is a whole point, because apps round a window's origin and size separately: two windows on
    /// neighboring thirds then share one edge. The outer edges round into the area, so they stay off the strip.
    private static func thirds(_ span: Range<Int>, in area: CGRect) -> CGRect {
        let left = area.minX.rounded(.up)
        let right = max(left, area.maxX.rounded(.down))
        func edge(_ third: Int) -> CGFloat { (left + (right - left) * CGFloat(third) / 3).rounded() }
        return CGRect(x: edge(span.lowerBound), y: area.minY,
                      width: edge(span.upperBound) - edge(span.lowerBound), height: area.height)
    }

    /// Keeps the window's place and size as shares of the area, so a left half stays a left half on another display.
    static func moved(_ window: CGRect, from source: CGRect, to target: CGRect) -> CGRect {
        guard source.width > 0, source.height > 0 else { return WindowStateManager.clamped(window, to: target) }
        let mapped = CGRect(
            x: target.minX + (window.minX - source.minX) / source.width * target.width,
            y: target.minY + (window.minY - source.minY) / source.height * target.height,
            width: window.width / source.width * target.width,
            height: window.height / source.height * target.height
        )
        return WindowStateManager.clamped(mapped, to: target)
    }

    /// The part of the visible frame the strip keeps for itself.
    static func band(visible: CGRect, area: CGRect, edge: StageStripEdge) -> CGRect {
        edge == .left
            ? CGRect(x: visible.minX, y: visible.minY, width: area.minX - visible.minX, height: visible.height)
            : CGRect(x: area.maxX, y: visible.minY, width: visible.maxX - area.maxX, height: visible.height)
    }

    /// Moves a window that reaches into the band beside it, narrowed only if it would not fit.
    static func clearOfStrip(_ frame: CGRect, visible: CGRect, area: CGRect, edge: StageStripEdge) -> CGRect {
        let band = band(visible: visible, area: area, edge: edge)
        guard band.width > 0, frame.intersects(band) else { return frame }
        var adjusted = frame
        adjusted.size.width = min(frame.width, area.width)
        adjusted.origin.x = edge == .left ? area.minX : area.maxX - adjusted.width
        return adjusted
    }

    /// A macOS tile (a drag to the edge, the Window menu, Fn-Ctrl arrows) or a zoom that lands on the strip:
    /// its strip-side edge sits on the screen edge and it is full or half height. A window the user drags
    /// over the strip anywhere else stays put.
    static func isTiledOverStrip(_ frame: CGRect, visible: CGRect, area: CGRect, edge: StageStripEdge) -> Bool {
        let band = band(visible: visible, area: area, edge: edge)
        guard band.width > 0, frame.intersects(band) else { return false }
        let edgeGap = edge == .left ? abs(frame.minX - visible.minX) : abs(visible.maxX - frame.maxX)
        let tileHeights = [visible.height, visible.height / 2]
        return edgeGap <= tileTolerance && tileHeights.contains { abs(frame.height - $0) <= tileTolerance }
    }

    private static func centered(_ size: CGSize, in area: CGRect) -> CGRect {
        let width = min(size.width, area.width)
        let height = min(size.height, area.height)
        return CGRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
    }
}
