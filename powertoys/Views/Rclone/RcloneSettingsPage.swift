import SamUI
import SwiftUI

struct RcloneSettingsPage: View {
    var body: some View {
        SamLinearEditorialBody { RcloneSettingsView() }
            .accessibilityIdentifier("rclone.settings")
    }
}
