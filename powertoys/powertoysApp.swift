//
//  powertoysApp.swift
//  powertoys
//

import SwiftUI
import SwiftData
import AppIntents
import SamUI

@main
struct MacPowerToysApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @Environment(\.openWindow) private var openWindow
    @AppStorage("app.showTray") private var showTray = true
    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.dark

    init() {
        #if MPT_EXTRAS
        SystemLogReader.runChildReadIfRequested()
        #endif
        #if MPT_DEMO
        DemoSafety.install()
        #endif
        if AppRuntime.isRunningUnitTests {
            NSApplication.shared.setActivationPolicy(.prohibited)
        }
        // A second copy quits at launch; it must not start work first.
        guard AppInstanceCoordinator.shared.ownsInstance else { return }
        if !AppRuntime.isRunningTests {
            let started = ContinuousClock.now
            if Companion.isActive {
                let folder = AppDataLocation.directory
                Companion.copyHostSettings(hostFolder: folder.deletingLastPathComponent().appendingPathComponent("MacPowerToys"), folder: folder)
            } else { AppIdentity.migrateLegacyPreferences() }
            NSLog("Startup preferences migrated in %@", String(describing: started.duration(to: .now)))
        }
        #if MPT_EXTRAS
        if !DemoMode.isActive { PortmanShortcuts.updateAppShortcutParameters() }
        #endif
    }

    @MainActor
    private func configureApplication() {
        guard AppInstanceCoordinator.shared.ownsInstance else { return }
        if !AppRuntime.isRunningTests || AppRuntime.isUITesting {
            // A companion has its tool's own icon; only Fans uses the panel.
            MainMenuBarController.shared.configure(isInserted: showTray && Companion.shows("fan")) {
                AnyView(TrayPopoverView().modifier(AppStorageRecovery()).utilityMotionPolicy())
            }
        }
        if DiagnosticsMenuPanels.shared.makeCaptureContent == nil {
            DiagnosticsMenuPanels.shared.makeCaptureContent = { panel, _ in
                switch panel {
                case .main:
                    AnyView(TrayPopoverView(diagnostic: true).utilityMotionPolicy())
                #if MPT_EXTRAS
                case .portman: nil
                #endif
                }
            }
        }
        appearance.apply()
        appDelegate.configureApplication {
            if AppRuntime.isUITesting {
                await AppInitializer.shared.openStorage()
                DeepLinkHandler.shared.setOpenWindowAction(openWindow)
                DeepLinkHandler.shared.handleCLIArguments()
                return
            }
            guard !AppRuntime.isRunningTests else {
                await AppInitializer.shared.openStorage()
                DeepLinkHandler.shared.setOpenWindowAction(openWindow)
                return
            }
            await AppInitializer.shared.initialize {
                appearance.apply()
                DeepLinkHandler.shared.setOpenWindowAction(openWindow)
                DeepLinkHandler.shared.handleCLIArguments()
            }
        }
    }

    @MainActor
    static func makeBackgroundWindow(id: String) -> NSWindow? {
        guard let canvas = SamWindowCanvas.appTool(id) else { return nil }
        let window = BackgroundToolWindow(contentRect: .init(origin: .zero, size: canvas.size),
                              styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.identifier = .init(id)
        window.title = id == "main" || id == Companion.toolID ? AppIdentity.displayName : ToolRegistry.tool(for: id)?.name ?? id
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.animationBehavior = .none
        window.setFrame(.init(origin: window.frame.origin, size: canvas.size), display: false)
        window.center()
        // Mounting keeps the current top-left, so the saved frame must be in place first.
        WindowStateManager.shared.restoreState(for: window)
        window.prepareContent()
        return window
    }

    /// A scene wraps this in `SamWindowContent`; a `BackgroundToolWindow` parks it on close instead.
    @ViewBuilder
    static func windowContent(id: String) -> some View {
        switch id {
        case "main":
            MainWindowView()
                .modifier(AppStorageRecovery())
                .utilityMotionPolicy()
                .environment(\.toolWindowID, "main")
                .samFixedCanvas(.mainWindow)
                .onToolWindowURL("main")
        case "rclone":
            AppStorageContent {
                ProPackage.gate("rclone", canvas: .rclone.linear, AnyView(RcloneWindowView().utilityMotionPolicy()))
            }
            .onToolWindowURL("rclone")
        #if MPT_EXTRAS
        case "logs":
            LogsWindowView()
                .utilityMotionPolicy()
                .samFixedCanvas(.logs.linear)
                .onToolWindowURL("logs")
        case FanPageView.pageID:
            SamLinearApplet(FanPageView.title, canvas: .fanWindow) { EmptyView() } content: {
                ProPackage.gate(FanPageView.pageID, AnyView(FanPageView()))
            }
            .modifier(AppStorageRecovery())
            .utilityMotionPolicy()
            .onToolWindowURL(FanPageView.pageID)
        #endif
        case "color-picker":
            if let pro = ProPackage.colorPickerWindow(), let canvas = ProPackage.colorPickerCanvas {
                pro
                    .background(WindowAccessor(identifier: "color-picker"))
                    .samFixedCanvas(canvas)
                    .onToolWindowURL("color-picker")
            } else {
                ColorHistoryView()
                    .utilityMotionPolicy()
                    .background(WindowAccessor(identifier: "color-picker"))
                    .samFixedCanvas(.colorPicker)
                    .onToolWindowURL("color-picker")
            }
        case "text-extractor":
            TextExtractorView()
                .utilityMotionPolicy()
                .background(WindowAccessor(identifier: "text-extractor"))
                .samFixedCanvas(.textExtractor)
                .onToolWindowURL("text-extractor")
        case "input-devices":
            if AppletHooks.find("input-devices") == nil, SettingsManager.shared.isToolEnabled("input-devices") {
                InputDevicesWindowView()
                    .utilityMotionPolicy()
                    .samFixedCanvas(.inputDevicesWindow)
                    .onToolWindowURL("input-devices")
            }
        #if MPT_EXTRAS
        case "mac-tweaks":
            MacTweaksWindowView()
                .utilityMotionPolicy()
                .samFixedCanvas(.macTweaks.linear)
                .onToolWindowURL("mac-tweaks")
        #endif
        default: EmptyView()
        }
    }

    var body: some Scene {
        let _ = configureApplication()

        Window("MacPowerToys", id: "main") {
            SamWindowContent { Self.windowContent(id: "main") }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(SamWindowCanvas.mainWindow.size)
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        .handlesExternalEvents(matching: [])
        .commands {
            AppCommands()
            FreeRulerCommands()
        }

        Window("RSync UI", id: "rclone") {
            SamWindowContent { Self.windowContent(id: "rclone") }
        }
        .defaultSize(SamWindowCanvas.rclone.size)
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .handlesExternalEvents(matching: [])
        .restorationBehavior(.disabled)

        #if MPT_EXTRAS
        Window("Event Viewer", id: "logs") {
            SamWindowContent { Self.windowContent(id: "logs") }
        }
        .defaultSize(SamWindowCanvas.logs.size)
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .handlesExternalEvents(matching: [])
        .restorationBehavior(.disabled)
        #endif

        Window("Color Picker", id: "color-picker") {
            SamWindowContent { Self.windowContent(id: "color-picker") }
        }
        .defaultSize(
            width: ProPackage.colorPickerCanvas?.size.width ?? SamWindowCanvas.colorPicker.size.width,
            height: ProPackage.colorPickerCanvas?.size.height
                ?? ColorPickerLayout.historyBaseHeight + UtilityLayout.compactTitlebarHeight
        )
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .handlesExternalEvents(matching: [])
        .restorationBehavior(.disabled)

        Window("Text Extractor", id: "text-extractor") {
            SamWindowContent { Self.windowContent(id: "text-extractor") }
        }
        .defaultSize(
            width: SamWindowCanvas.textExtractor.size.width,
            height: TextExtractorLayout.historyBaseHeight + UtilityLayout.compactTitlebarHeight
        )
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .handlesExternalEvents(matching: [])
        .restorationBehavior(.disabled)

        Window("Input Control", id: "input-devices") {
            SamWindowContent { Self.windowContent(id: "input-devices") }
        }
        .defaultSize(SamWindowCanvas.macTweaks.size)
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .handlesExternalEvents(matching: [])
        .restorationBehavior(.disabled)

        #if MPT_EXTRAS
        Window("Mac Tweaks", id: "mac-tweaks") {
            SamWindowContent { Self.windowContent(id: "mac-tweaks") }
        }
        .defaultSize(SamWindowCanvas.macTweaks.size)
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .handlesExternalEvents(matching: [])
        .restorationBehavior(.disabled)
        #endif
    }
}

/// Closing detaches the content and keeps it: rebuilding it on every open held the main thread for 100-400 ms. SwiftUI
/// runs `onDisappear` and cancels tasks on detach, and draws nothing until the content is back in the window.
final class BackgroundToolWindow: NSWindow {
    private var allowsForegroundOrdering = false
    private var parked: NSViewController?

    func prepareContent() {
        guard contentViewController == nil, let id = identifier?.rawValue else { return }
        Self.mountContent(id: id, in: self)
    }

    private static func mountContent(id: String, in window: BackgroundToolWindow) {
        guard let canvas = SamWindowCanvas.appTool(id) else { return }
        let topLeft = NSPoint(x: window.frame.minX, y: window.frame.maxY)
        // Read before the host mounts: setting `contentViewController` resizes the window to the host's own size.
        let userSize = window.frame.size
        window.styleMask = window.styleMask.union(.fullSizeContentView).subtracting(.resizable)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        let host = window.parked ?? makeHost(id: id, canvas: canvas)
        window.parked = nil
        MenuPanelRelease.shared.cancel("window." + id)
        window.contentViewController = host
        host.view.layoutSubtreeIfNeeded()
        var size = canvas.size
        if canvas.resizable {
            // Keep the restored user size, never below the canvas minimum.
            size = NSSize(width: max(userSize.width, size.width), height: max(userSize.height, size.height))
        } else if let range = canvas.heightRange {
            let height = host.view.fittingSize.height - host.view.safeAreaInsets.top
            size.height = min(max(height, range.lowerBound), range.upperBound)
        }
        window.setFrame(NSRect(x: topLeft.x, y: topLeft.y - size.height,
                               width: size.width, height: size.height), display: false)
        host.view.layoutSubtreeIfNeeded()
    }

    private static func makeHost(id: String, canvas: SamWindowCanvas) -> NSViewController {
        let host = NSHostingController(rootView: MacPowerToysApp.windowContent(id: id)
            .environment(\.toolWindowID, id).samFocusPolicy())
        host.sizingOptions = canvas.heightRange == nil ? [] : [.intrinsicContentSize]
        return host
    }

    override func close() {
        super.close()
        // Detached content gets no more updates, so it must first hear that it is hidden (`samIsVisible`): that ends a
        // camera preview. The wait also covers an open context menu, which keeps a closed window on screen: the main
        // queue runs only after the menu's tracking loop returns.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.parkContent() }
    }

    func parkContent() {
        guard !isVisible, let host = contentViewController else { return }
        host.view.layoutSubtreeIfNeeded()
        let size = contentView?.frame.size ?? .zero
        let frame = frame
        contentViewController = nil
        if let id = identifier?.rawValue, SamWindowCanvas.appTool(id) != nil {
            parked = host
            // The main window opens from everywhere, so it stays ready; a tool window is freed after a while.
            if id != "main" { MenuPanelRelease.shared.schedule("window." + id) { [weak self] in self?.parked = nil } }
        }
        contentView = NSView(frame: .init(origin: .zero, size: size))
        setFrame(frame, display: false)
    }

    override func orderFrontRegardless() {
        prepareContent()
        guard isOnActiveSpace else { return }
        if NSApp.isActive || allowsForegroundOrdering {
            ActivationDiagnostics.noteOrdering("orderFrontRegardless", window: self)
            super.orderFrontRegardless()
        } else {
            orderBack(nil)
        }
    }

    override func orderFront(_ sender: Any?) {
        prepareContent()
        guard isOnActiveSpace || allowsForegroundOrdering else { return }
        if NSApp.isActive || allowsForegroundOrdering {
            ActivationDiagnostics.noteOrdering("orderFront", window: self)
            super.orderFront(sender)
        } else {
            orderBack(sender)
        }
    }

    override func orderBack(_ sender: Any?) {
        prepareContent()
        ActivationDiagnostics.noteOrdering("orderBack", window: self)
        super.orderBack(sender)
    }

    override func makeKey() {
        ActivationDiagnostics.noteOrdering("makeKey", window: self)
        super.makeKey()
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        prepareContent()
        ActivationDiagnostics.noteOrdering("makeKeyAndOrderFront", window: self)
        allowsForegroundOrdering = true
        defer { allowsForegroundOrdering = false }
        super.makeKeyAndOrderFront(sender)
    }
}

private struct AppStorageRecovery: ViewModifier {
    @Environment(\.appearsActive) private var appearsActive
    private var store: AppModelStore { AppInitializer.shared.modelStore }

    func body(content: Content) -> some View {
        content.alert("Cannot open saved data", isPresented: Binding(
            get: { appearsActive && NSApp.isActive && store.showsRecovery },
            set: { if appearsActive && NSApp.isActive { store.showsRecovery = $0 } }
        )) {
            Button("Retry") { Task { await AppInitializer.shared.openStorage() } }
            Button("Reveal Data Folder") { NSWorkspace.shared.open(AppDataLocation.directory) }
            Button("Keep open", role: .cancel) {}
        } message: {
            Text(store.errorMessage ?? "The data store could not be opened.")
        }
    }
}

struct AppStorageContent<Content: View>: View {
    /// The window's fixed size, or nil inside a page.
    var canvas: SamWindowCanvas? = .rclone.linear
    @ViewBuilder let content: () -> Content
    private var store: AppModelStore { AppInitializer.shared.modelStore }

    var body: some View {
        Group {
            if let container = store.container {
                content().modelContainer(container)
            } else if let error = store.errorMessage {
                VStack(spacing: SamLinearSpace.group) {
                    Text("Cannot open saved data").linearText(weight: .semibold)
                    Text(error).linearText(color: SamLinearColor.secondary).textSelection(.enabled)
                    HStack(spacing: SamLinearMetrics.appletActionGap) {
                        Button("Retry") { Task { await AppInitializer.shared.openStorage() } }
                        Button("Reveal Data Folder") { NSWorkspace.shared.open(AppDataLocation.directory) }
                    }
                    .buttonStyle(SamLinearButtonStyle(.soft))
                }
                .padding(SamLinearEditorialMetrics.gutter)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(SamLinearColor.window)
                .samLinearEditorialPage()
            } else {
                ProgressView("Opening saved data")
            }
        }
        .modifier(AppStorageRecovery())
        .frame(maxWidth: canvas == nil ? .infinity : nil, maxHeight: canvas == nil ? .infinity : nil)
        .modifier(OptionalCanvas(canvas: canvas))
    }
}

private struct OptionalCanvas: ViewModifier {
    let canvas: SamWindowCanvas?
    func body(content: Content) -> some View {
        if let canvas { content.samFixedCanvas(canvas) } else { content }
    }
}

extension MacPowerToysApp {
    static func handleIncomingURL(_ url: URL, activateApp: Bool) {
        ActivationDiagnostics.noteURL(url)
        DeepLinkHandler.shared.handle(url: url, activateApp: activateApp)
    }
}

#if MPT_EXTRAS
struct OpenPortmanIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Portman"
    static let description = IntentDescription("Show Portman in the menu bar.")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        await MainActor.run { PortmanMenuController.shared.show() }
        return .result()
    }
}

struct PortmanShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenPortmanIntent(),
            phrases: ["Open Portman in \(.applicationName)", "Show Portman in \(.applicationName)"],
            shortTitle: "Portman",
            systemImageName: "circle.grid.2x2.fill"
        )
    }
}
#endif

extension Notification.Name {
    static let navigateToCategory = Notification.Name("navigateToCategory")
    static let openToolSettings = Notification.Name("openToolSettings")
}
