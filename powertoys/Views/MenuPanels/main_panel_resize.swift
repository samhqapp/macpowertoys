import SamUI
import SwiftUI

/// The size change of the menu when its tab changes. The new tab has its final layout in the first frame, and only the edge of
/// the panel moves over it. The window takes the size of the panel in each frame, so it stays under its icon all the way.
@Observable
final class MainPanelResize {
    static let duration: TimeInterval = 0.2
    /// To build a tab can take longer than one frame. The clock starts when frames come on time, so no part of the move is lost
    /// before the tab is on screen. On a busy Mac it starts after `longestWait` all the same.
    static let onTime: TimeInterval = 1 / 40
    static let longestWait: TimeInterval = 0.15
    /// How long after a tab switch the panel still moves to a new height, such as for a list that comes late.
    static let settling: Duration = .milliseconds(800)

    /// The size the move started from: the width of the panel and the height of its body. Nil at rest.
    private(set) var start: CGSize?
    /// The height of the body the panel moves to. Nil once the tab has settled: the panel then takes each height at once.
    private(set) var target: CGFloat?
    /// Counts the tab switches.
    private(set) var number = 0
    /// The size on screen now.
    @ObservationIgnored var shown: CGSize?
    /// The full height of the body.
    @ObservationIgnored private var height: CGFloat?
    @ObservationIgnored private var elapsed: TimeInterval = 0
    @ObservationIgnored private var waited: TimeInterval = 0
    @ObservationIgnored private var runs = false
    @ObservationIgnored private var lastFrame: Date?

    /// Called with the new tab. A tab picked during a move starts from the size on screen.
    func begin(reduceMotion: Bool = SamMotion.reducesMotion) {
        guard !reduceMotion, shown != nil else { return settle() }
        number += 1
        target = height
        restart()
    }

    /// Called when the body has another height. The panel keeps the old target until then, so it never shows a jump.
    func follow(_ height: CGFloat) {
        self.height = height
        guard target != nil, target != height else { return }
        target = height
        restart()
    }

    private func restart() {
        if start == nil { lastFrame = nil }
        elapsed = 0
        waited = 0
        runs = false
        start = shown
    }

    /// The move is over. A late height can still start another one.
    func end() { start = nil }

    /// The tab has settled.
    func settle() {
        start = nil
        target = nil
    }

    /// From 0 to 1. The same date gives the same answer.
    func progress(at date: Date) -> CGFloat {
        guard start != nil else { return 1 }
        if let lastFrame, date > lastFrame {
            let step = date.timeIntervalSince(lastFrame)
            if runs { elapsed += step }
            else {
                waited += step
                runs = step <= Self.onTime || waited >= Self.longestWait
            }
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
    /// Nil: the height of the body.
    var target: CGFloat?
    let progress: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let end = target ?? subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)).height ?? 0
        return CGSize(width: proposal.width ?? width, height: MainPanelResize.between(startHeight, end, progress))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let x = max(bounds.minX, bounds.midX - width / 2)
        subviews.first?.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: nil))
    }
}
