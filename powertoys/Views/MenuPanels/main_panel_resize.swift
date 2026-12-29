import SamUI
import SwiftUI

/// The size change of the menu when its tab changes. The new tab has its final layout in the first frame, and only the edge of
/// the panel moves over it. The window takes the size of the panel in each frame, so it stays under its icon all the way.
@Observable
final class MainPanelResize {
    static let duration: TimeInterval = 0.2
    /// To build a tab can take longer than one frame. The move then waits for it and does not skip ahead. Only the first two
    /// steps are held back like this, so a busy Mac shows fewer frames and not a slower move.
    static let longestStep: TimeInterval = 1 / 40
    static let heldSteps = 2

    /// The size the move started from: the width of the panel and the height of its body. Nil at rest.
    private(set) var start: CGSize?
    /// The size on screen now.
    @ObservationIgnored var shown: CGSize?
    @ObservationIgnored private var elapsed: TimeInterval = 0
    @ObservationIgnored private var lastFrame: Date?
    @ObservationIgnored private var steps = 0

    /// Called with the new tab. A tab picked during a move starts from the size on screen.
    func begin(reduceMotion: Bool = SamMotion.reducesMotion) {
        elapsed = 0
        steps = 0
        lastFrame = nil
        start = reduceMotion ? nil : shown
    }

    /// Called when the body gets another height, such as a list that comes a moment later. A running move goes on from the size on
    /// screen to the new one. At rest the panel takes it at once.
    func follow() {
        guard start != nil else { return }
        elapsed = 0
        start = shown
    }

    func end() { start = nil }

    /// From 0 to 1. The same date gives the same answer.
    func progress(at date: Date) -> CGFloat {
        guard start != nil else { return 1 }
        if let lastFrame, date > lastFrame {
            let step = date.timeIntervalSince(lastFrame)
            elapsed += steps < Self.heldSteps ? min(step, Self.longestStep) : step
            steps += 1
        }
        lastFrame = date
        return SamMotion.glideCurve.value(at: min(1, elapsed / Self.duration))
    }

    /// Whole points on the way, so both edges of the centered panel stand on device pixels.
    nonisolated static func between(_ start: CGFloat?, _ end: CGFloat, _ progress: CGFloat) -> CGFloat {
        guard let start, progress < 1 else { return end }
        return (start + (end - start) * progress).rounded()
    }
}

/// Gives the panel the height of the move, and the body its final size from the top. A growing panel keeps the left side of the
/// body in view, where the names are, and cuts the right. In a shrinking panel the body stands in the middle.
struct MainPanelResizeLayout: Layout {
    let width: CGFloat
    let startHeight: CGFloat?
    let progress: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let end = subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)).height ?? 0
        return CGSize(width: proposal.width ?? width, height: MainPanelResize.between(startHeight, end, progress))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let x = max(bounds.minX, bounds.midX - width / 2)
        subviews.first?.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: nil))
    }
}
