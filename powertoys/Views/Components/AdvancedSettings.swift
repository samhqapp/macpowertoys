import SamUI
import SwiftUI

/// The settings people rarely change, at the bottom of a page and closed until asked for.
struct AdvancedSettings<Content: View>: View {
    @State private var isExpanded: Bool
    private let content: Content

    /// `startsOpen` is for a page whose advanced setting is in use, so it is never hidden while it has an effect.
    init(startsOpen: Bool = false, @ViewBuilder content: () -> Content) {
        _isExpanded = State(initialValue: startsOpen)
        self.content = content()
    }

    var body: some View {
        SamLinearSlimDisclosure("Advanced", systemImage: "gearshape.2", isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: SamLinearMetrics.appletSectionGap) { content }
        }
    }
}

/// The same inside one settings group: a row that shows or hides the group's rarely used rows below it. Give those rows
/// `.transition(.samReveal)`.
struct AdvancedRow: View {
    var title = "Advanced"
    @Binding var isExpanded: Bool

    var body: some View {
        SamLinearAppletRow(title) {
            SamLinearIconButton(
                systemImage: isExpanded ? "chevron.up" : "chevron.down",
                help: isExpanded ? "Hide \(title.lowercased())" : "Show \(title.lowercased())",
                size: SamLinearMetrics.appletRowAction
            ) { withAnimation(SamMotion.reveal) { isExpanded.toggle() } }
        }
    }
}
