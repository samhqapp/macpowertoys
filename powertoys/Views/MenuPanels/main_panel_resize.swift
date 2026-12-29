import SamUI
import SwiftUI

/// The size change of the menu when its tab changes. The new tab has its final layout in the first frame, and only the edge of
/// the panel moves over it. The window takes the size of the panel in each frame, so it stays under its icon all the way.
@Observable
final class MainPanelResize {
    static let duration: TimeInterval = 0.2
    /// To build a tab can take longer than one frame. The move then waits for it and does not skip ahead.
    static let longestStep: TimeInterval = 1 / 40

    /// The size the move started from: the width of the panel and the height of its body. Nil at rest.
    private(set) var start: CGSize?
    /// The size on screen now.
    @ObservationIgnored var shown: CGSize?
    @ObservationIgnored private var elapsed: TimeInterval = 0
    @ObservationIgnored private var lastFrame: Date?

    /// Called with the new tab. A tab picked during a move starts from the size on screen.
    func begin(reduceMotion: Bool = SamMotion.reducesMotion) {
        elapsed = 0
        lastFrame = nil
        start = reduceMotion ? nil : shown
    }

    func end() { start = nil }

    /// From 0 to 1. The same date gives the same answer.
    func progress(at date: Date) -> CGFloat {
        guard start != nil else { return 1 }
        if let lastFrame { elapsed += min(max(0, date.timeIntervalSince(lastFrame)), Self.longestStep) }
        lastFrame = date
        return SamMotion.glideCurve.value(at: min(1, elapsed / Self.duration))
    }

    /// Whole points on the way, so both edges of the centered panel stand on device pixels.
    nonisolated static func between(_ start: CGFloat?, _ end: CGFloat, _ progress: CGFloat) -> CGFloat {
        guard let start, progress < 1 else { return end }
        return (start + (end - start) * progress).rounded()
    }
}

/// Gives the panel the height of the move, and the body its final size: centered, from the top. The panel cuts what is outside.
struct MainPanelResizeLayout: Layout {
    let width: CGFloat
    let startHeight: CGFloat?
    let progress: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let end = subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)).height ?? 0
        return CGSize(width: proposal.width ?? width, height: MainPanelResize.between(startHeight, end, progress))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top, proposal: ProposedViewSize(width: width, height: nil))
    }
}
