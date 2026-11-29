import SamUI
import SwiftUI

struct EmptyStateView: View {
    let icon: String
    let message: String
    var body: some View { SamEmptyState(message, systemImage: icon) }
}
