import SamUI
import SwiftUI

/// The buttons at the right end of the menu's toolbar: the windows of separate apps that ask for one, Settings, and Open App.
struct MainPanelTrack: View {
    /// Each names its button in its own page (`SeparateAppPage.menuButton`).
    let windowApps: [SeparateAppTool]
    let openSettings: () -> Void
    let openApp: () -> Void

    var body: some View {
        SamLinearIconTrack {
            ForEach(windowApps) { app in
                // The symbol its page has in the sidebar.
                SamLinearIconButton(systemImage: app.windowButton?.symbol ?? "macwindow", help: app.windowButton?.help ?? app.name,
                                    size: SamLinearMetrics.iconTab) { SeparateApps.shared.openWindow(of: app) }
                    .accessibilityIdentifier("tray.window.\(app.id)")
            }
            SamLinearIconButton(systemImage: "gearshape", help: "Open Settings",
                                size: SamLinearMetrics.iconTab, action: openSettings)
            SamLinearIconButton(systemImage: "arrow.up.right", help: "Open \(AppIdentity.displayName)",
                                size: SamLinearMetrics.iconTab, action: openApp)
                .accessibilityIdentifier("tray.open-app")
        }
    }
}
