import SamUI
import SwiftUI

enum UtilityLayout {
    static let workspaceActionHeight = SamMetrics.controlHeight
    static let compactTitlebarHeight = SamMetrics.appletTitlebar
}

struct QuietDivider: View {
    var body: some View {
        SamColor.lineSoft.frame(height: 1).accessibilityHidden(true)
    }
}

extension View {
    func utilitySectionHeader() -> some View {
        samText(.captionUpper)
    }

    func thinScrollIndicators() -> some View {
        samScrollIndicators()
    }

    func utilityMotionPolicy() -> some View {
        modifier(UtilityMotionPolicyModifier()).appSegments()
    }

    /// The one look of every segmented control in the app. Each window, panel and popover root sets it.
    func appSegments() -> some View {
        environment(\.samSegmentVariant, .whiteKey)
    }
}

private struct UtilityMotionPolicyModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.samFocusPolicy().transaction { transaction in
            guard reduceMotion else { return }
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }
}
