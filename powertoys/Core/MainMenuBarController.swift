import AppKit
import SamUI
import SwiftUI

@MainActor
final class MainMenuBarController: NSObject {
    static let shared = MainMenuBarController()
    private var item: NSStatusItem?
    private let panel = SamMenuPresenter()
    private var content: (() -> AnyView)?
    // Kept while the status item exists (about 3 MB): rebuilding it after a long close took 116 ms instead of 15-37 ms
    // and opened with an empty process list.
    private var hosting: NSHostingController<AnyView>?
    private var maximumHeight: CGFloat?

    /// Choosing a Fans icon in MacPowerToys also turns it back on in Fans' own settings.
    func placementChanged(_ mode: MenuBarDisplayMode, defaults: UserDefaults = .standard) {
        let showIcon = mode.includes(.separate)
        if showIcon { defaults.set(true, forKey: "app.showTray") }
        if let content { configure(isInserted: showIcon, content: content) }
    }

    func configure(isInserted: Bool, content: @escaping () -> AnyView) {
        self.content = content
        #if MPT_EXTRAS
        let isInserted = isInserted && SeparateAppSettings.menuBarMode.includes(.separate)
        #endif
        guard isInserted else {
            if MenuPanelMetricSampling.isSamplingInBackground {
                MenuPanelMetricSampling.setBackground(false)
            }
            guard item != nil || hosting != nil || panel.contentViewController != nil else { return }
            panel.close()
            panel.contentViewController = nil
            hosting = nil
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            return
        }
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "MacPowerToys"
        // Only Fans uses this panel as an app of its own. With the same icon, the menu bar seemed to show MacPowerToys twice.
        item.button?.image = Companion.isActive ? StatusItemIcon.largeSymbol(SidebarGlyph.fan) : StatusItemIcon.main
        item.button?.identifier = .init("MenuBarIcon")
        item.button?.setAccessibilityIdentifier("MenuBarIcon")
        item.button?.setAccessibilityLabel(AppIdentity.displayName)
        item.button?.toolTip = AppIdentity.displayName
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.sendAction(on: StatusItemClick.actionMask)
        self.item = item
    }

    func closePanel() {
        panel.close()
    }

    /// The Awake page tile: opens the panel on Home through the status-item click route, never activating the app,
    /// and marks the Awake row for a moment.
    func showAwakeRow() {
        // An open panel switches to Home itself, through its no-animation tab switch.
        if !panel.isShown { UserDefaults.standard.set(TrayTab.home.rawValue, forKey: "tray.selectedTab.v2") }
        MainPanelAwakeMark.shared.pending = true
        if !panel.isShown { toggle() }
    }

    @objc private func toggle() {
        if StatusItemClick.isSecondary(NSApp.currentEvent), let menu = AppDelegate.current?.statusItemContextMenu() {
            panel.close()
            SamPanelTimings.shared.cancel(panel: "main")
            return StatusItemClick.showMenu(menu, for: item)
        }
        if panel.isShown {
            panel.close()
            SamPanelTimings.shared.cancel(panel: "main")
            return
        }
        guard let button = item?.button, let content else { return }
        SamPanelTimings.shared.beginOpenIfNeeded(panel: "main")
        if !Companion.isActive { MainPanelReadingsModel.shared.prepareForOpening() }
        let ceiling = (button.window?.screen?.visibleFrame.height ?? 800) * SamMenuMetrics.heightFraction
        if hosting == nil || maximumHeight != ceiling {
            // Use the current tab's measured width and natural height together.
            let root = AnyView(content().environment(\.samMenuMaximumHeight, ceiling)
                .onGeometryChange(for: CGSize.self, of: { $0.size }) { [weak self] size in
                    // While the closed panel fades, its picture must not move. The next open sets the size again.
                    guard let self, panel.isShown || hosting?.view.window?.isVisible != true else { return }
                    panel.contentSize = size
                })
            if let hosting { hosting.rootView = root }
            else { hosting = NSHostingController(rootView: root) }
            maximumHeight = ceiling
        }
        guard let hosting else { return }
        let size = hosting.sizeThatFits(in: NSSize(width: SamMenuMetrics.width, height: ceiling))
        // The panel sizes the host through its container; sizing the host first offset it by the size change.
        panel.contentViewController = hosting
        panel.contentSize = size
        hosting.view.layoutSubtreeIfNeeded()
        DiagnosticsMenuPanels.shared.mainWindow = hosting.view.window
        panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }
}
