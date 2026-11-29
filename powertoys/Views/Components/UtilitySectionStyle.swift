import AppKit
import SamUI
import SwiftUI

enum UtilityLayout {
    static let horizontalInset = SamMetrics.gutter
    static let workspaceActionHeight = SamMetrics.controlHeight
    static let compactTitlebarHeight = SamMetrics.appletTitlebar
    static let hiddenTitlebarBottomSurplus = NSWindow.frameRect(
        forContentRect: .zero,
        styleMask: .titled
    ).height
}

struct QuietDivider: View {
    var body: some View {
        SamColor.lineSoft.frame(height: 1).accessibilityHidden(true)
    }
}

struct UtilityInteractionButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 8

    func makeBody(configuration: Configuration) -> some View {
        SamInteractionStyle(radius: cornerRadius).makeBody(configuration: configuration)
    }
}

extension View {
    func utilitySectionHeader() -> some View {
        samText(.captionUpper)
    }

    func utilitySectionCard() -> some View {
        SamCard { self.padding(SamMetrics.cardPadding) }
    }

    func thinScrollIndicators() -> some View {
        samScrollIndicators()
    }

    func utilityMotionPolicy() -> some View {
        modifier(UtilityMotionPolicyModifier())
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
