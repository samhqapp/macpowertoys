import SamUI
import SwiftUI

/// The buttons at the right end of the menu's toolbar: Agent Control's settings, Settings, and Open App.
struct MainPanelTrack: View {
    /// Only with Agent Control on this Mac.
    let agentControl: SeparateAppTool?
    let openSettings: () -> Void
    let openApp: () -> Void

    var body: some View {
        SamLinearIconTrack {
            if let agentControl {
                // The symbol its page has in the sidebar.
                SamLinearIconButton(systemImage: agentControl.page?.symbol ?? "lock.display", help: "Open Agent Control Settings",
                                    size: SamLinearMetrics.iconTab) { SeparateApps.shared.openWindow(of: agentControl) }
                    .accessibilityIdentifier("tray.agent-control")
            }
            SamLinearIconButton(systemImage: "gearshape", help: "Open Settings",
                                size: SamLinearMetrics.iconTab, action: openSettings)
            SamLinearIconButton(systemImage: "arrow.up.right", help: "Open \(AppIdentity.displayName)",
                                size: SamLinearMetrics.iconTab, action: openApp)
                .accessibilityIdentifier("tray.open-app")
        }
    }
}
