#if MPT_EXTRAS
import AppKit

/// A separate app lives in the menu bar. It is in the Dock and in Command-Tab only while one of its windows is open.
///
/// `scripts/companion.zsh` sets `LSUIElement`, so macOS never shows a Dock icon for a start. Such an app gets no
/// activation when a person starts it, and nothing tells that start from `open -g` or a login item, so a start only
/// puts up the menu bar icon. A link or a second open shows the window.
@MainActor
final class DockPresence {
    static let shared = DockPresence()

    /// Event Viewer has no icon: it is only its window, and quits when that closes.
    static let isMenuBarApp = isMenuBarApp(Companion.toolID)
    static func isMenuBarApp(_ tool: String?) -> Bool { tool != nil && tool != "logs" }

    private var openingUntil = ContinuousClock.now
    private var observers: [NSObjectProtocol] = []

    /// AppKit answers the launch event by activating a menu bar app, also for a background start. While the app is
    /// `.prohibited` that try fails.
    func willFinishLaunching() {
        guard Self.isMenuBarApp else { return }
        NSApp.setActivationPolicy(.prohibited)
    }

    func didFinishLaunching() {
        guard Self.isMenuBarApp else { return }
        let changes = [NSWindow.didBecomeMainNotification, NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification,
                       NSWindow.didMiniaturizeNotification, NSApplication.didUnhideNotification]
        observers = changes.map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { _ in
                // A closing window is still visible while it posts.
                DispatchQueue.main.async { MainActor.assumeIsolated { Self.shared.update() } }
            }
        }
        DispatchQueue.main.async { self.update() }
    }

    /// Call this before a window opens. An app that joins the Dock after its window came to the front keeps the menu
    /// bar of the app before it.
    static func windowWillOpen() {
        guard isMenuBarApp, !AppRuntime.isRunningTests else { return }
        shared.openingUntil = .now + .seconds(1)
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { shared.update() }
    }

    static func policy(hasWindow: Bool, isOpening: Bool) -> NSApplication.ActivationPolicy {
        hasWindow || isOpening ? .regular : .accessory
    }

    /// Popovers, menus and overlays cannot become the main window, so they never count.
    static func isOpenWindow(_ window: NSWindow) -> Bool {
        window.isMiniaturized || (window.canBecomeMain && window.isVisible)
    }

    private func update() {
        // Hiding the app takes its windows off the screen, but they are still open.
        guard !NSApp.isHidden || NSApp.activationPolicy() == .prohibited else { return }
        let policy = Self.policy(hasWindow: NSApp.windows.contains(where: Self.isOpenWindow), isOpening: .now < openingUntil)
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }
}
#endif
