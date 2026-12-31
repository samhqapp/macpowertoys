import AppKit
import Foundation
import IndieCrumbCrash
import SwiftUI
import SamUI
import QuartzCore

extension Notification.Name {
    static let toolActionRequested = Notification.Name("toolActionRequested")
}

struct ToolLaunchFailure: Identifiable, Equatable, Sendable {
    let id = UUID()
    let toolID: String
    let message: String
}

@Observable
@MainActor
final class ToolActionRouter {
    static let shared = ToolActionRouter()
    private static let maximumPendingCount = 32

    private var openWindowAction: OpenWindowAction?
    private var pending: [ToolActionRequest] = []
    private var pendingToolOpens: [(id: String, activateApp: Bool)] = []
    @ObservationIgnored private var backgroundWindows: [String: NSWindow] = [:]
    var launchFailure: ToolLaunchFailure?

    private let applets: [AppletHooks]

    init(applets: [AppletHooks] = AppletHooks.all, handOver: HandOver? = nil) {
        self.applets = applets
        #if MPT_EXTRAS
        self.handOver = handOver ?? { SeparateAppSettings.openInMacPowerToys(section: $0, activate: $1, otherwise: $2) }
        #else
        self.handOver = handOver ?? { _, _, _ in false }
        #endif
    }

    func configure(openWindow: OpenWindowAction) {
        openWindowAction = openWindow
        let requests = pending
        pending.removeAll()
        requests.forEach(execute)
        let toolOpens = pendingToolOpens
        pendingToolOpens.removeAll()
        // These were routed already. Routing them again would send a separate app's own window to MacPowerToys.
        toolOpens.forEach { self.openWindow(id: $0.id, activateApp: $0.activateApp) }
    }

    func open(toolID: String, page: String?, activateApp: Bool = true) {
        guard let page else { open(toolID: toolID, activateApp: activateApp); return }
        if page == SeparateAppPage.windowPage {
            #if MPT_EXTRAS
            if Companion.isActive, toolID == FanPageView.pageID { openWindow(id: toolID, activateApp: activateApp); return }
            #endif
            stayingHere { open(toolID: toolID, activateApp: activateApp) }
            return
        }
        let section = toolID == "main" && page.hasPrefix("settings") ? "app" : nil
        if opensInMacPowerToys(section: section, activateApp: activateApp, otherwise: {
            self.openHere(toolID: toolID, page: page, activateApp: activateApp)
        }) { return }
        openHere(toolID: toolID, page: page, activateApp: activateApp)
    }

    @ObservationIgnored private var staysHere = false

    private func stayingHere(_ open: () -> Void) {
        staysHere = true
        defer { staysHere = false }
        open()
    }

    /// With MacPowerToys on this Mac, a separate app shows no window of its own: its arrow, Settings, Dock icon and
    /// links all open its page in the MacPowerToys window. Only `windowPage` opens the tool itself.
    private func opensInMacPowerToys(section: String? = nil, activateApp: Bool, otherwise: @escaping () -> Void) -> Bool {
        !staysHere && handOver(section, activateApp) { self.stayingHere(otherwise) }
    }

    typealias HandOver = @MainActor (_ section: String?, _ activate: Bool, _ otherwise: @escaping @MainActor () -> Void) -> Bool
    private let handOver: HandOver

    private func openHere(toolID: String, page: String, activateApp: Bool) {
        let resolved = Self.resolvedWindowID(toolID)
        guard resolved == "main" || (SettingsManager.shared.isToolEnabled(resolved)
            && ToolRegistry.builtInTools.contains(where: { $0.id == resolved })) else {
            LogManager.shared.info("Ignored page route for tool: \(resolved)", source: "ToolActionRouter")
            return
        }
        if ["awake", "stage-manager", "text-extractor"].contains(resolved) || (page == "settings" && Self.mainPageSettingsToolIDs.contains(resolved)) {
            if page == "settings" { ToolPages.openSettings(for: resolved) }
            openMainPage(toolID: resolved, activateApp: activateApp)
            return
        }
        // The main window shows every sidebar page of an applet, also when the applet has a window for its work.
        if applets.contains(where: { $0.id == resolved }), ToolPages.select(page, for: resolved) {
            openMainPage(toolID: resolved, activateApp: activateApp)
            return
        }
        ToolPageRouter.shared.post(tool: resolved, page: page)
        open(toolID: resolved, activateApp: activateApp)
    }

    /// What the app opens on. A separate app without settings opens its tool, not an empty main window.
    static var homeID: String {
        guard let id = Companion.toolID, let applet = AppletHooks.find(id), applet.openWindow != nil, applet.settings == nil else { return "main" }
        return id
    }

    /// These tools keep their settings on the main window tool page. Awake has no window at all.
    static let mainPageSettingsToolIDs: Set<String> = {
        var ids = ProPackage.settingsIDs.union(["color-picker", "text-extractor", "rclone", "input-devices", "ruler"])
        #if MPT_EXTRAS
        ids.formUnion(["portman", "logs"])
        #endif
        return ids
    }()

    func openMainPage(toolID: String, activateApp: Bool = true) {
        open(toolID: "main", page: "tool/\(toolID)", activateApp: activateApp)
    }

    /// What opening a tool shows. Every open entry point (buttons, panel arrows, links, menus) resolves here.
    enum OpenTarget: Equatable {
        case window(String), ruler, portmanPanel, marketplace(String), ignored
        /// The tool has no window of its own, so its main-window page opens instead.
        case mainPage(String)
    }

    /// The SwiftUI `Window` scene IDs. Keep in sync with `MacPowerToysApp.body`.
    nonisolated static let windowIDs: Set<String> = {
        var ids: Set = ["main", "rclone", "color-picker", "input-devices"]
        #if MPT_EXTRAS
        ids.insert("logs")
        #endif
        return ids
    }()

    static func openTarget(for toolID: String,
                           applets: [AppletHooks] = AppletHooks.all,
                           isEnabled: (String) -> Bool) -> OpenTarget {
        if toolID == AppsBySamView.pageID || (toolID == ProPackage.proPageID && ProPackage.hasProPage) { return .mainPage(toolID) }
        #if MPT_EXTRAS
        if toolID == FanPageView.pageID, FanPageView.isAvailable { return .mainPage(toolID) }
        #endif
        let resolved = resolvedWindowID(toolID)
        guard resolved == "main" || isEnabled(resolved) else { return .ignored }
        if let applet = applets.first(where: { $0.id == resolved }) {
            return applet.openWindow == nil ? .mainPage("tool/\(resolved)") : .window(resolved)
        }
        switch resolved {
        case "ruler": return .ruler
        case "awake": return .mainPage("tool/awake")
        case "stage-manager": return .mainPage("tool/stage-manager")
        case "text-extractor": return .mainPage("tool/text-extractor")
        case _ where ProPackage.tools.contains { $0.id == resolved }: return .mainPage("tool/\(resolved)")
        #if MPT_EXTRAS
        case "portman": return .portmanPanel
        #endif
        case _ where windowIDs.contains(resolved): return .window(resolved)
        default: return .marketplace(resolved)
        }
    }

    /// A menu panel's Open arrow. The panel closes first, like a native menu. Portman's panel is Portman itself,
    /// so its arrow falls back to the Portman page in the main window.
    static func panelOpenTarget(for toolID: String,
                                isEnabled: (String) -> Bool) -> OpenTarget {
        let target = openTarget(for: toolID, isEnabled: isEnabled)
        return target == .portmanPanel ? .mainPage("tool/portman") : target
    }

    func openFromPanel(toolID: String) {
        DiagnosticsMenuPanels.shared.closeMenuPanels()
        open(Self.panelOpenTarget(for: toolID, isEnabled: SettingsManager.shared.isToolEnabled), activateApp: true)
    }

    func openFromPanel(toolID: String, page: String) {
        DiagnosticsMenuPanels.shared.closeMenuPanels()
        open(toolID: toolID, page: page)
    }

    func open(toolID: String, activateApp: Bool = true) {
        CrashContext.crumb("open:" + toolID)
        open(Self.openTarget(for: toolID, applets: applets, isEnabled: SettingsManager.shared.isToolEnabled), activateApp: activateApp)
    }

    /// Whether a target is a window. Portman's and Ruler's surfaces are not, so they always open in their own app.
    static func isWindow(_ target: OpenTarget) -> Bool {
        switch target {
        case .window, .mainPage: true
        case .ruler, .portmanPanel, .marketplace, .ignored: false
        }
    }

    /// A double-click on a tool's row in the main window. A single click only shows the tool's page.
    func openFromRow(toolID: String) {
        guard SettingsManager.shared.isToolEnabled(toolID), !SettingsManager.shared.isToolTransitioning(toolID) else { return }
        if let openPopup = applets.first(where: { $0.id == toolID })?.openPopup { openPopup() } else { open(toolID: toolID) }
    }

    private func open(_ target: OpenTarget, activateApp: Bool) {
        if Self.isWindow(target), opensInMacPowerToys(activateApp: activateApp, otherwise: { self.open(target, activateApp: activateApp) }) { return }
        switch target {
        case .ignored:
            LogManager.shared.info("Ignored disabled tool open", source: "ToolActionRouter")
        case .ruler:
            execute(ToolActionRequest(action: .rulerOpen, activateApp: activateApp))
        case .mainPage(let page):
            let toolID = page.hasPrefix("tool/") ? String(page.dropFirst(5)) : page
            if ProPackage.openWindow(toolID: toolID, activate: activateApp) {
                dismissMainWindowAfterToolOpen()
            } else {
                open(toolID: "main", page: page, activateApp: activateApp)
            }
        case .portmanPanel:
            #if MPT_EXTRAS
            PortmanMenuController.shared.show(activateApp: activateApp)
            dismissMainWindowAfterToolOpen()
            #endif
        case .window(let id):
            if let open = applets.first(where: { $0.id == id })?.openWindow {
                open(activateApp)
                dismissMainWindowAfterToolOpen()
            } else {
                openWindow(id: id, activateApp: activateApp)
            }
        case .marketplace(let id):
            openMarketplaceTool(id: id, activateApp: activateApp)
        }
    }

    private func openWindow(id resolved: String, activateApp: Bool) {
        if !SamPanelTimings.shared.hasPending("window.\(resolved)") {
            SamPanelTimings.shared.begin(panel: "window.\(resolved)", operation: .windowOpen, input: "tool-router")
        }
        guard let openWindowAction else {
            if pendingToolOpens.last?.id != resolved || pendingToolOpens.last?.activateApp != activateApp {
                if pendingToolOpens.count == Self.maximumPendingCount { pendingToolOpens.removeFirst() }
                pendingToolOpens.append((resolved, activateApp))
            }
            return
        }
        #if MPT_EXTRAS
        DockPresence.windowWillOpen()
        #endif
        Self.presentSingleWindow(id: resolved, windows: NSApp.windows, activateApp: activateApp,
            createWindow: { id in
                let window = MacPowerToysApp.makeBackgroundWindow(id: id)
                self.backgroundWindows[id] = window
                return window
            }, activate: { NSApp.activate(ignoringOtherApps: true) }) { openWindowAction(id: $0) }
        if resolved != "main" { dismissMainWindowAfterToolOpen() }
    }

    /// Builds the main window's content while nobody waits for it, so the first open is as fast as the next ones.
    /// Not when it would open on a tool whose page starts work, such as Sound Control's mixer.
    func prepareMainWindow() {
        #if MPT_EXTRAS
        if SeparateAppSettings.hasMacPowerToys { return }
        #endif
        let page = UserDefaults.standard.string(forKey: "main.page") ?? ""
        guard backgroundWindows["main"] == nil, !ProPackage.settingsIDs.contains(where: { page == "tool/" + $0 }),
              !NSApp.windows.contains(where: { Self.windowIdentifier($0.identifier?.rawValue, matches: "main") && $0.isVisible }),
              let window = MacPowerToysApp.makeBackgroundWindow(id: "main") as? BackgroundToolWindow else { return }
        backgroundWindows["main"] = window
        window.parkContent()
    }

    private func openMarketplaceTool(id resolved: String, activateApp: Bool) {
        // A separate app is one page here. The rows on it open what needs a window.
        if SeparateApps.shared.tool(resolved) != nil {
            openMainPage(toolID: resolved, activateApp: activateApp)
            return
        }
        Task {
            await MarketplaceManager.shared.restoreInstalledTools()
            guard SettingsManager.shared.isToolEnabled(resolved) else { return }
            guard MarketplaceManager.shared.receipts.contains(where: { $0.toolID == resolved }) else {
                LogManager.shared.warning("Unknown tool ID: \(resolved)", source: "ToolActionRouter")
                return
            }
            if launchFailure?.toolID == resolved { launchFailure = nil }
            do {
                try await MarketplaceManager.shared.launchInstalledTool(toolID: resolved, activateApp: activateApp)
                dismissMainWindowAfterToolOpen()
            } catch {
                launchFailure = ToolLaunchFailure(toolID: resolved, message: error.localizedDescription)
                LogManager.shared.error(
                    "Failed to launch marketplace tool \(resolved): \(error)",
                    source: "ToolActionRouter"
                )
            }
        }
    }

    func execute(_ request: ToolActionRequest) {
        guard SettingsManager.shared.isToolEnabled(request.action.toolID) else {
            LogManager.shared.info(
                "Ignored action for disabled tool: \(request.action.rawValue)",
                source: "ToolActionRouter"
            )
            return
        }
        guard openWindowAction != nil else {
            if pending.last != request {
                if pending.count == Self.maximumPendingCount { pending.removeFirst() }
                pending.append(request)
            }
            return
        }

        if let registered = AppletHooks.actions.first(where: { $0.id == request.action.rawValue }) {
            registered.action.run(request)
            return
        }
        #if MPT_EXTRAS
        if request.action == .portmanOpen {
            open(toolID: "portman", activateApp: request.activateApp)
            return
        }
        #endif

        // Without a license or trial a Window Control shortcut opens its page, which says why.
        if request.action.toolID == "stage-manager", !ProPackage.allows("stage-manager") {
            open(toolID: "stage-manager", activateApp: request.activateApp)
            return
        }
        if let windowAction = request.action.windowAction {
            StageManagerService.shared.performWindowAction(windowAction)
            return
        }
        if request.action == .stageManagerToggle {
            StageManagerService.shared.toggleCurrentMonitor()
            return
        }
        if request.action == .stageManagerNext {
            StageManagerService.shared.cycleStageOnCurrentMonitor(forward: true)
            return
        }
        if request.action == .stageManagerPrevious {
            StageManagerService.shared.cycleStageOnCurrentMonitor(forward: false)
            return
        }

        // Screen selectors take input. Background URLs can only open their applet.
        if !request.activateApp,
           request.action == .colorPickerPick || request.action == .textExtractorCapture {
            open(toolID: request.action.toolID, activateApp: false)
            return
        }

        // Install shortcut listeners only when an action actually needs them.
        switch request.action {
        case .colorPickerPick, .colorPickerCopyLast, .colorPickerQuick: _ = ColorPickerService.shared
        case .textExtractorCapture: _ = TextExtractorService.shared
        case .rulerOpen: AppDelegate.current?.installFreeRulerRouting()
        case .rulerSettings:
            AppDelegate.current?.performFreeRulerAction(request.action, activateApp: request.activateApp)
            return
        default:
            if request.action.toolID == "awake" { _ = AwakeService.shared }
        }
        if request.action.opensWindow {
            open(toolID: request.action.toolID, activateApp: request.activateApp)
        }

        if request.action == .rulerOpen {
            SamPanelTimings.shared.begin(panel: "window.ruler", operation: .windowOpen, input: "tool-router")
        }
        var userInfo: [String: Any] = request.parameters
        userInfo["activateApp"] = request.activateApp
        NotificationCenter.default.post(
            name: .toolActionRequested,
            object: request.action,
            userInfo: userInfo
        )
        if request.action == .rulerOpen {
            dismissMainWindowAfterToolOpen()
            DispatchQueue.main.async {
                guard let window = NSApp.windows.first(where: {
                    $0.identifier?.rawValue == "ruler-window" && $0.isVisible
                }) else { SamPanelTimings.shared.cancel(panel: "window.ruler"); return }
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                CATransaction.flush()
                SamPanelTimings.shared.finish(panel: "window.ruler", tab: nil,
                                                  size: window.contentView?.frame.size ?? .zero)
            }
        }
    }

    static func presentSingleWindow(id: String, windows: [NSWindow],
                                    activateApp: Bool, createWindow: (String) -> NSWindow?,
                                    activate: () -> Void, openWindow: (String) -> Void) {
        let existing = windows.first(where: {
            Self.windowIdentifier($0.identifier?.rawValue, matches: id)
                && !WindowStateManager.shared.isClosedSceneWindow($0)
        })
        guard let window = existing ?? createWindow(id) else {
            guard activateApp else { return }
            openWindow(id)
            activate()
            return
        }
        let topLeft = NSPoint(x: window.frame.minX, y: window.frame.maxY)
        if let background = window as? BackgroundToolWindow {
            background.prepareContent()
        }
        window.samPrepareForOpening()
        window.contentView?.needsLayout = true
        window.contentView?.layoutSubtreeIfNeeded()
        if !window.isVisible, !(window is BackgroundToolWindow), let canvas = SamWindowCanvas.appTool(id),
           !canvas.resizable, let content = window.contentView {
            var size = canvas.size
            if let range = canvas.heightRange {
                let height = WindowAccessor.contentSize(in: content)?.height ?? canvas.size.height
                size.height = min(max(height, range.lowerBound), range.upperBound)
            }
            let frame = NSRect(x: topLeft.x, y: topLeft.y - size.height,
                               width: size.width, height: size.height)
            if window.frame != frame { window.setFrame(frame, display: false) }
            content.layoutSubtreeIfNeeded()
        }
        if activateApp {
            if window.isMiniaturized { window.deminiaturize(nil) }
            if !(window is BackgroundToolWindow) {
                ActivationDiagnostics.noteOrdering("makeKeyAndOrderFront", window: window)
            }
            window.makeKeyAndOrderFront(nil)
            activate()
        } else {
            // Deminiaturizing also makes a window key; leave it to an explicit open.
            window.orderFrontInBackground()
        }
    }

    private func dismissMainWindowAfterToolOpen() {
        Self.finishToolOpen {
            NSApp.windows.first(where: {
                Self.windowIdentifier($0.identifier?.rawValue, matches: "main")
            })?.close()
        }
    }

    static func finishToolOpen(defaults: UserDefaults = .standard, dismissMainWindow: () -> Void) {
        guard defaults.bool(forKey: "app.closeMainWindowAfterOpeningTool") else { return }
        dismissMainWindow()
    }

    func execute(url: URL, activateApp: Bool = false) -> Bool {
        if let route = OpenToolRoute.parse(url) {
            open(toolID: route.tool, page: route.page, activateApp: activateApp)
            return true
        }
        if DeepLinkHandler.isSupportedScheme(url.scheme), let id = url.host,
           url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
           SettingsManager.shared.isToolEnabled(id),
           let handle = applets.first(where: { $0.id == id })?.handleURL {
            handle(url)
            return true
        }
        guard let request = Self.request(from: url) else { return false }
        execute(request)
        return true
    }
}

extension NSWindow {
    func orderFrontInBackground() {
        guard isOnActiveSpace else { return }
        if NSApp.isActive {
            if !(self is BackgroundToolWindow) {
                ActivationDiagnostics.noteOrdering("orderFrontRegardless", window: self)
            }
            orderFrontRegardless()
        } else {
            // Inactive background opens must not ask WindowServer to order front.
            if !(self is BackgroundToolWindow) {
                ActivationDiagnostics.noteOrdering("orderBack", window: self)
            }
            orderBack(nil)
        }
    }
}

extension SamMenuPresenter {
    func showInBackground(relativeTo rect: NSRect, of view: NSView) {
        guard let window = contentViewController?.view.window, window.isOnActiveSpace else { return }
        if NSApp.isActive {
            ActivationDiagnostics.noteOrdering("orderFrontRegardless", window: window)
            show(relativeTo: rect, of: view, preferredEdge: .minY, takesFocus: false)
        } else {
            // Diagnostic panels use the measured production host without its front-ordering show path.
            guard let owner = view.window, let screen = owner.screen else { return }
            appearance = NSApp.appearance
            let anchor = owner.convertToScreen(view.convert(rect, to: nil))
            let bounds = screen.visibleFrame
            let size = contentSize
            let frame = NSRect(
                x: min(max(bounds.minX, anchor.midX - size.width / 2), bounds.maxX - size.width),
                y: max(bounds.minY, min(anchor.minY, bounds.maxY) - size.height),
                width: size.width, height: size.height)
            window.setFrame(frame, display: false)
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            window.invalidateShadow()
            // Arms click-away and Space-change dismissal without ordering front.
            armDismissal(anchoredTo: view)
            window.orderFrontInBackground()
            NotificationCenter.default.post(name: Self.didShowNotification, object: self)
        }
    }
}
