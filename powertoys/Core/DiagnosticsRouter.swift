import AppKit
import SwiftUI
import SamUI

nonisolated enum DiagnosticsRoute: Equatable, Sendable {
    case openPanel(DiagnosticsPanel, tab: String? = nil)
    case appearance(AppAppearance)
    case closePanels
    case closeWindow(String)
    case nativeClose(String)
    case snapshot(String)
    case timings
    case openIndividualPanel(String)
    case openAttention(sample: Bool)

    static func parse(_ url: URL) -> Self? {
        guard DeepLinkHandler.isSupportedScheme(url.scheme), url.host == "diagnostics",
              url.user == nil, url.password == nil, url.port == nil,
              url.fragment == nil else { return nil }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let query = components.queryItems ?? []
        let parts = components.path.split(separator: "/", omittingEmptySubsequences: false)
        if parts == ["", "close-panels"], url.query == nil { return .closePanels }
        if parts == ["", "timings"], url.query == nil { return .timings }
        guard parts.count == 3, parts[0].isEmpty else { return nil }
        switch parts[1] {
        case "close-window", "native-close", "snapshot":
            let id = String(parts[2])
            guard url.query == nil, !id.isEmpty, id.utf8.count <= 80,
                  id.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }) else { return nil }
            switch parts[1] {
            case "native-close": return .nativeClose(id)
            case "snapshot": return .snapshot(id)
            default: return .closeWindow(id)
            }
        case "open-tool-panel":
            guard url.query == nil, IndividualMenuBarTool(rawValue: String(parts[2])) != nil else { return nil }
            return .openIndividualPanel(String(parts[2]))
        case "popover":
            guard parts[2] == "attention", url.query == nil || url.query == "sample" else { return nil }
            return .openAttention(sample: url.query == "sample")
        case "appearance":
            guard url.query == nil else { return nil }
            return AppAppearance(rawValue: String(parts[2])).map(Self.appearance)
        case "open-panel":
            guard let panel = DiagnosticsPanel(rawValue: String(parts[2])),
                  url.query == nil || (query.count == 1 && query[0].name == "tab"
                    && query[0].value.map { $0.utf8.count <= 80 } == true) else { return nil }
            return .openPanel(panel, tab: query.first?.value)
        default: return nil
        }
    }
}

@MainActor
final class DiagnosticsMenuPanels: NSObject {
    static let shared = DiagnosticsMenuPanels()
    weak var mainWindow: NSWindow?
    private let popovers = NSHashTable<SamMenuPresenter>.weakObjects()
    private(set) var captureWindow: NSPanel?
    private var cachedWindows: [DiagnosticsPanel: NSPanel] = [:]
    private var cachedTabs: [DiagnosticsPanel: String] = [:]
    private var releaseTask: Task<Void, Never>?
    private static let captureLifetime: Duration = .seconds(30)
    var makeCaptureContent: ((DiagnosticsPanel, @escaping (CGFloat) -> Void) -> AnyView?)?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(didShow(_:)),
                                               name: SamMenuPresenter.didShowNotification, object: nil)
    }

    isolated deinit { NotificationCenter.default.removeObserver(self) }

    /// A status item click never reaches an open panel's click-away monitors (macOS 27), so the panel that opens
    /// closes the others, like a native menu.
    @objc private func didShow(_ notification: Notification) {
        guard let shown = notification.object as? SamMenuPresenter else { return }
        for popover in popovers.allObjects where popover !== shown && popover.isShown {
            popover.performClose(nil)
        }
        #if MPT_PRO
        // Pro's quick Color Picker panel closes only on clicks in other apps, never on a status item click.
        CPQuickPanel.shared.close()
        #endif
        popovers.add(shown)
    }

    func close(clearCache: Bool = false) {
        for panel in DiagnosticsPanel.allCases { SamPanelTimings.shared.cancel(panel: panel.rawValue) }
        for tool in IndividualMenuBarTool.allCases { SamPanelTimings.shared.cancel(panel: tool.id) }
        if clearCache {
            releaseCapturePanels()
        } else {
            captureWindow?.orderOut(nil)
            captureWindow = nil
        }
        closeMenuPanels()
        if let mainWindow, mainWindow.isVisible { mainWindow.close() }
    }

    // SamMenuPresenter.isShown goes false at the start of its close animation.
    var hasVisibleMenuPanel: Bool {
        #if MPT_PRO
        if NSApp.windows.contains(where: { $0.identifier?.rawValue == "color-picker-quick" && $0.isVisible }) { return true }
        #endif
        return popovers.allObjects.contains { $0.isShown || $0.contentViewController?.viewIfLoaded?.window?.isVisible == true }
    }

    func dismissForTextCapture() async throws {
        guard hasVisibleMenuPanel else { return }
        #if MPT_PRO
        CPQuickPanel.shared.close()
        #endif
        closeMenuPanels()
        try await Task.sleep(for: .seconds(SamMotion.panelClose + 0.05))
        guard !hasVisibleMenuPanel else { throw CancellationError() }
    }

    /// Closes every shown menu panel (main, Portman, separate tool panels).
    func closeMenuPanels() {
        // The native menu controllers own their popovers. Keep only weak references.
        for popover in popovers.allObjects where popover.isShown {
            popover.performClose(nil)
        }
    }

    // Capture panels float at popUpMenu level over full-screen apps, so they never outlive a short capture.
    private func scheduleCaptureRelease() {
        releaseTask?.cancel()
        releaseTask = Task { [weak self] in
            try? await Task.sleep(for: Self.captureLifetime)
            guard !Task.isCancelled else { return }
            self?.releaseCapturePanels()
        }
    }

    private func releaseCapturePanels() {
        releaseTask?.cancel()
        releaseTask = nil
        captureWindow?.orderOut(nil)
        captureWindow = nil
        for window in cachedWindows.values { window.orderOut(nil) }
        cachedWindows.removeAll()
        cachedTabs.removeAll()
    }

    func open(_ panel: DiagnosticsPanel, tab: String?) {
        let switching = (captureWindow?.identifier?.rawValue == "diagnostics-panel.\(panel.rawValue)"
            && captureWindow?.isVisible == true) || Self.isPortmanShown(panel)
        if !switching { close() }
        SamPanelTimings.shared.begin(panel: panel.rawValue, operation: switching ? .tabSwitch : .open,
                                         tab: tab ?? "", input: "diagnostics")
        present(panel, tab: tab)
    }

    private func present(_ panel: DiagnosticsPanel, tab: String?) {
        if captureWindow?.identifier?.rawValue == "diagnostics-panel.\(panel.rawValue)",
           captureWindow?.isVisible == true {
            if let tab {
                ToolPageRouter.shared.post(tool: "menu.\(panel.rawValue)", page: tab, recordTiming: false)
                cachedTabs[panel] = tab
            }
            return
        }
        #if MPT_EXTRAS
        if panel == .portman {
            PortmanMenuController.shared.show(initialPage: tab.flatMap(PortmanPanelView.Page.init(panelID:)),
                                              activateApp: false)
            return
        }
        #endif
        if panel == .main { MainPanelReadingsModel.shared.prepareForOpening() }
        panel.selectTab(tab, defaults: defaults)
        presentCapturePanel(panel, tab: tab)
    }

    private static func isPortmanShown(_ panel: DiagnosticsPanel) -> Bool {
        #if MPT_EXTRAS
        panel == .portman && PortmanMenuController.shared.isShown
        #else
        false
        #endif
    }

    private func presentCapturePanel(_ panel: DiagnosticsPanel, tab: String?) {
        // MenuBarExtra has no public presentation binding. Capture the same content
        // in a nonactivating panel; native menu-bar clicks keep their existing host.
        let screen = panel.statusButton?.window?.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let anchor = panel.statusButton?.window?.frame
        if let window = cachedWindows[panel], cachedTabs[panel] == (tab ?? "") {
            captureWindow = window
            window.contentView?.layoutSubtreeIfNeeded()
            window.orderFrontInBackground()
            scheduleCaptureRelease()
            return
        }
        let window = DiagnosticsCapturePanel(contentRect: CGRect(x: 0, y: 0, width: SamMenuMetrics.width, height: 80),
                                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.title = "MacPowerToys Menu"
        window.identifier = .init("diagnostics-panel.\(panel.rawValue)")
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.level = .popUpMenu
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.animationBehavior = .none
        let top = anchor?.minY ?? visible.maxY
        let resize: (CGSize) -> Void = { [weak window] size in
            guard let window, size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
            let x = min(max(visible.minX, (anchor?.midX ?? visible.maxX) - size.width / 2), visible.maxX - size.width)
            let frame = CGRect(x: x, y: top - size.height, width: size.width, height: size.height)
            if window.frame != frame { window.setFrame(frame, display: false) }
        }
        let resizeHeight: (CGFloat) -> Void = { [weak window] height in
            guard let window else { return }
            resize(CGSize(width: window.frame.width, height: height))
        }
        guard let content = makeCaptureContent?(panel, resizeHeight) else {
            LogManager.shared.warning("Panel content is not ready: \(panel.rawValue)", source: "DeepLinkHandler")
            return
        }
        let hosting = NSHostingController(rootView: content
            .environment(\.samMenuMaximumHeight, visible.height * SamMenuMetrics.heightFraction)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGSize.self, of: { $0.size }, action: resize)
            .samFocusPolicy().appSegments().onSamMenuHeightChange(resizeHeight))
        window.contentView = SamHostingContainer(controller: hosting)
        let size = hosting.sizeThatFits(in: NSSize(width: SamMenuMetrics.width,
                                                   height: visible.height * SamMenuMetrics.heightFraction))
        // The container resizes the host with the window, so sizing the host first would add the growth twice.
        resize(size)
        hosting.view.layoutSubtreeIfNeeded()
        SamFocusPolicy.shared.configure(window)
        captureWindow = window
        cachedWindows[panel] = window
        cachedTabs[panel] = tab ?? ""
        window.orderFrontInBackground()
        scheduleCaptureRelease()
    }
}

private final class DiagnosticsCapturePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
