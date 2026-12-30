import SamUI
import SwiftUI

/// The buttons at the right end of the menu's toolbar: the windows of separate apps that ask for one, Settings, and Open App.
struct MainPanelTrack: View {
    /// Each names its button in its own page (`SeparateAppPage.menuButton`).
    let windowApps: [SeparateAppTool]
    let openSettings: () -> Void
    let openApp: () -> Void

    /// A button with a blank name says nothing, so it is left out.
    static func buttons(_ apps: [SeparateAppTool]) -> [SeparateAppTool] {
        apps.filter { !($0.page?.menuButton ?? "").allSatisfy(\.isWhitespace) }
    }
    /// The symbol its page has in the sidebar.
    static func symbol(_ app: SeparateAppTool) -> String {
        guard let symbol = app.page?.symbol, !symbol.allSatisfy(\.isWhitespace) else { return "macwindow" }
        return symbol
    }

    var body: some View {
        SamLinearIconTrack {
            ForEach(Self.buttons(windowApps)) { app in
                SamLinearIconButton(systemImage: Self.symbol(app), help: app.page?.menuButton ?? app.name,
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
