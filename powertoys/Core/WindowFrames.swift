import CoreGraphics
import Foundation

/// The pure frame math of window restore, apart from the class so `make props` checks it without AppKit windows.
extension WindowStateManager {
    nonisolated static func positionOnlyFrame(saved: NSRect, currentSize: NSSize) -> NSRect {
        NSRect(
            x: saved.minX,
            y: saved.maxY - currentSize.height,
            width: currentSize.width,
            height: currentSize.height
        )
    }

    nonisolated static func frameOnSurvivingScreen(
        _ frame: NSRect, visibleFrames: [NSRect], currentScreen: NSRect?
    ) -> NSRect {
        guard let greatestOverlap = visibleFrames.max(by: {
            let left = frame.intersection($0)
            let right = frame.intersection($1)
            return left.width * left.height < right.width * right.height
        }) else { return frame }
        let target = frame.intersection(greatestOverlap).isEmpty
            ? currentScreen ?? greatestOverlap : greatestOverlap
        return clamped(frame, to: target)
    }

    nonisolated static func clamped(_ frame: NSRect, to visibleFrame: NSRect) -> NSRect {
        var result = frame
        result.size.width = min(result.width, visibleFrame.width)
        result.size.height = min(result.height, visibleFrame.height)
        result.origin.x = min(
            max(result.minX, visibleFrame.minX),
            visibleFrame.maxX - result.width
        )
        result.origin.y = min(
            max(result.minY, visibleFrame.minY),
            visibleFrame.maxY - result.height
        )
        return result
    }
}
