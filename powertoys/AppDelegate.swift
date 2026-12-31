//
//  AppDelegate.swift
//  powertoys
//

import Foundation
import AppKit
import CoreServices
import SamUI
import SamPermissions
import Darwin
import UserNotifications

class AppDelegate: NSObject, NSApplicationDelegate {
    static let openMainWindowSymbol = "arrow.up.forward.square"
    static weak var current: AppDelegate?

    private var statusItemTimingMonitor: Any?
    private var currentDockIconAssetName = "AppIcon"
    private var currentDockIconAppearanceName: NSAppearance.Name?
    private var dockIconAppearanceObservation: NSKeyValueObservation?
    private var didFinishLaunching = false
    private var receivedLaunchLink = false
    private var webHandoff: Task<Void, Never>?
    var pendingWebLinks = 0
    private var didStartApplication = false
    private var applicationStartup: (@MainActor () async -> Void)?
    private var ownsInstance = true
    private var quitCommandCoordinator = QuitCommandCoordinator()

    var timerOwnerCount: Int { timer == nil ? 0 : 1 }
    var eventMonitorOwnerCount: Int {
        SamFocusPolicy.shared.eventMonitorOwnerCount
            + (statusItemTimingMonitor == nil ? 0 : 1)
            + (freeRulerKeyMonitor == nil ? 0 : 1)
            + (freeRulerModifierMonitor == nil ? 0 : 1)
    }
    var observerOwnerCount: Int {
        freeRulerObservers.count + (dockIconAppearanceObservation == nil ? 0 : 1)
            + SamFocusPolicy.shared.observerOwnerCount
    }

    static func shouldOpenMainWindowAfterLaunch(userInfo: [AnyHashable: Any]?,
                                              isRunningUnitTests: Bool = AppRuntime.isRunningUnitTests) -> Bool {
        !isRunningUnitTests && userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool == true
    }

    private static let nativeSceneToolIDs: Set<String> = Set([
        "main", "rclone", "logs", "color-picker",
        "input-devices", "open-with",
    ] + AppletHooks.all.map(\.id))

    @MainActor
    func configureApplication(startup: @escaping @MainActor () async -> Void) {
        applicationStartup = startup
        startApplicationIfReady()
    }

    @MainActor
    private func startApplicationIfReady() {
        guard didFinishLaunching, !didStartApplication, let applicationStartup else { return }
        didStartApplication = true
        Task { await applicationStartup() }
    }

    var freeRulerDidInitialize = false
    var freeRulerRoutingDidInstall = false
    var freeRulerObservers: [NSKeyValueObservation] = []
    var freeRulerKeyMonitor: Any?
    var freeRulerModifierMonitor: Any?
    var rulerSpaceMarks = RulerSpaceMarks()
    lazy var rulerManager: RulerManager = {
        let manager = RulerManager()
        manager.onActiveControllerChanged = { [weak self] _ in self?.updateDisplay() }
        manager.onStateChanged = { [weak self] _ in
            self?.updateDisplay()
            self?.scheduleRulerSetSave()
        }
        return manager
    }()
    var rulerSetSaveTask: Task<Void, Never>?
    var timer: Timer?
    var timerInterval: TimeInterval?
    let mouseTickDrawingSuppressedOwners = NSHashTable<AnyObject>.weakObjects()
    let foregroundTimerInterval: TimeInterval = 1 / 60
    let backgroundTimerInterval: TimeInterval = 1 / 30
    let rulerCursorController = RulerCursorController()
    lazy var mouseTickTimerPolicy = MouseTickTimerPolicy(
        foregroundInterval: foregroundTimerInterval,
        backgroundInterval: backgroundTimerInterval
    )
    let hotkeyBezel = HotkeyBezel()

    override init() {
        super.init()
        Self.current = self
    }

    private static let dockIconAssets = [
        "main": "AppIcon",
        "rclone": "CloudSyncLogo",
        "logs": "LogsLogo",
        "ruler-window": "RulerLogo",
        RulerSpaceMarkWindow.identifier: "RulerLogo",
        "color-picker": "ColorPickerLogo",
        "input-devices": "InputDevicesLogoA",
        // Pro art (OpenWithArt and ControlArt); a free build has none of these windows.
        "open-with": "OpenWithLogo",
        "sound-control": "SoundControlLogo",
        "media-control": "MediaControlLogo",
        "mic-control": "MicControlLogo",
        "share-control": "ShareControlLogo"
    ]

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApplication.endSheetsBeforeQuit()
        if AppRuntime.isRunningUnitTests {
            NSApp.setActivationPolicy(.prohibited)
        }
        if !AppRuntime.isUITesting {
            UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
        }
        #if MPT_EXTRAS
        DockPresence.shared.willFinishLaunching()
        #endif
        ownsInstance = AppInstanceCoordinator.shared.ownsInstance
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.handleQuitAppleEvent()
        if !ownsInstance {
            NSApp.terminate(nil)
            return
        }

        #if MPT_EXTRAS
        DockPresence.shared.didFinishLaunching()
        #endif
        ActivationDiagnostics.install()
        if !Companion.isActive {
            DailyCounts.start()
            DailyCounts.askAboutCrashes()
            HostUpdateChecker.shared.startAutomaticChecks()
        }
        dockIconAppearanceObservation = NSApp.observe(
            \.effectiveAppearance,
            options: [.new]
        ) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.refreshDockIcon(for: NSApp.effectiveAppearance)
            }
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidBecomeKey(_:)),
            name: NSWindow.didBecomeKeyNotification,
            object: nil
        )

        SamFocusPolicy.shared.install()
        statusItemTimingMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { event in
            let hit = event.window?.contentView?.hitTest(event.locationInWindow)
            if let button = Self.statusItemButton(containing: hit) {
                let identifier = button.identifier?.rawValue ?? ""
                let panel = identifier.hasPrefix("individual-menu.")
                    ? String(identifier.dropFirst("individual-menu.".count))
                    : DiagnosticsPanel.allCases.first { $0.matchingButton(in: [button]) != nil }?.rawValue
                if let panel {
                    SamPanelTimings.shared.begin(panel: panel, input: "mouseDown", started: event.timestamp)
                }
            }
            return event
        }

        didFinishLaunching = true
        startApplicationIfReady()
        if !receivedLaunchLink && !AppRuntime.isUITesting && !CommandLine.arguments.contains("--open") {
            beginLaunchMainWindow(userInfo: notification.userInfo, isActive: NSApp.isActive)
        }
    }

    static let launchActivationWindow: TimeInterval = 3
    // Raycast launches the app as a default launch and sends its link about 80 ms after activation.
    var launchLinkGrace: Duration = .milliseconds(400)
    var openMainWindowAfterLaunch: @MainActor () -> Void = { ToolActionRouter.shared.open(toolID: ToolActionRouter.homeID) }
    private(set) var opensMainWindowOnLaunchActivation = false
    private var launchWaitsForLinks = false
    private var launchMainWindowOpen: Task<Void, Never>?

    // `open -g` and login items are default launches too; only a launch macOS activates may open Main.
    @MainActor
    func beginLaunchMainWindow(userInfo: [AnyHashable: Any]?, isActive: Bool,
                               isRunningUnitTests: Bool = AppRuntime.isRunningUnitTests) {
        guard Self.shouldOpenMainWindowAfterLaunch(userInfo: userInfo, isRunningUnitTests: isRunningUnitTests) else { return }
        #if MPT_EXTRAS
        // macOS never activates it for a launch, so the next activation is a click on its icon.
        guard !DockPresence.isMenuBarApp else { return }
        #endif
        launchWaitsForLinks = true
        guard !isActive else { openLaunchMainWindowAfterLinkGrace(); return }
        openMainWindowOnNextActivation()
    }

    @MainActor
    private func openLaunchMainWindowAfterLinkGrace() {
        launchWaitsForLinks = false
        let grace = launchLinkGrace
        launchMainWindowOpen = Task { @MainActor [weak self] in
            try? await Task.sleep(for: grace)
            guard !Task.isCancelled, let self else { return }
            self.launchMainWindowOpen = nil
            self.openMainWindowAfterLaunch()
        }
    }

    /// A link shows its own tool, so it cancels the main window a launch or reopen was about to open.
    @MainActor
    func cancelAutomaticMainWindow() {
        opensMainWindowOnLaunchActivation = false
        launchWaitsForLinks = false
        launchMainWindowOpen?.cancel()
        launchMainWindowOpen = nil
    }

    // `open -g -a` on a running app sends a reopen without activation; only a reopen macOS activates (Dock click) opens Main.
    @MainActor
    func handleReopen(hasVisibleWindows: Bool, isActive: Bool) -> Bool {
        guard !hasVisibleWindows else { return true }
        guard isActive else { openMainWindowOnNextActivation(); return false }
        openMainWindowAfterLaunch()
        // A separate app may have sent the click to MacPowerToys. On true, SwiftUI would open this app's window as well.
        return !Companion.isActive
    }

    @MainActor
    private func openMainWindowOnNextActivation() {
        opensMainWindowOnLaunchActivation = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.launchActivationWindow) { [weak self] in
            self?.endLaunchActivationWindow()
        }
    }

    @MainActor
    func endLaunchActivationWindow() {
        opensMainWindowOnLaunchActivation = false
        launchWaitsForLinks = false
    }

    @MainActor
    func openMainWindowIfLaunchActivated() {
        guard opensMainWindowOnLaunchActivation else { return }
        opensMainWindowOnLaunchActivation = false
        guard launchWaitsForLinks else { openMainWindowAfterLaunch(); return }
        openLaunchMainWindowAfterLinkGrace()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let statusItemTimingMonitor { NSEvent.removeMonitor(statusItemTimingMonitor) }
        statusItemTimingMonitor = nil
        SamFocusPolicy.shared.stop()
        RcloneJobManager.current?.terminateNow()
        #if MPT_EXTRAS
        PortmanService.current?.stopAll()
        PortmanServerMonitor.current?.stop()
        #endif
    }

    @MainActor
    func statusItemContextMenu(for tool: IndividualMenuBarTool? = nil) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        // Input Control's icon: a right click leads with its Devices window (#144).
        if tool == .inputDevices {
            menu.addItem(statusItemMenuItem(
                title: "Open Input Control",
                symbol: TrayTab.inputDevices.symbol,
                action: #selector(openInputControlFromStatusItem)
            ))
        }
        menu.addItem(statusItemMenuItem(
            title: "Open \(AppIdentity.displayName)",
            symbol: Self.openMainWindowSymbol,
            action: #selector(openMainWindowFromStatusItem)
        ))
        menu.addItem(statusItemMenuItem(
            title: "About \(AppIdentity.displayName)",
            symbol: "info.circle",
            action: #selector(openAboutFromStatusItem)
        ))
        menu.addItem(statusItemMenuItem(
            title: "Quit",
            symbol: "power",
            action: #selector(quitFromStatusItem)
        ))
        return menu
    }

    @MainActor
    private func statusItemMenuItem(
        title: String,
        symbol: String,
        action: Selector
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: title
        )
        return item
    }

    @MainActor
    @objc func openMainWindowFromStatusItem() {
        ToolActionRouter.shared.open(toolID: ToolActionRouter.homeID)
    }

    @MainActor
    @objc func openInputControlFromStatusItem() {
        ToolActionRouter.shared.openFromPanel(toolID: TrayTab.inputDevices.rawValue)
    }

    @MainActor
    @objc func openAboutFromStatusItem() {
        MacPowerToysAbout.show()
    }

    @MainActor
    @objc func quitFromStatusItem() {
        NSApp.terminate(nil)
    }

    @MainActor
    @objc func handleQuitCommand() {
        let activeWindow = NSApp.keyWindow ?? NSApp.mainWindow
        switch quitCommandCoordinator.action(
            toolID: Self.quitCommandToolID(for: activeWindow),
            now: ProcessInfo.processInfo.systemUptime
        ) {
        case let .closeToolWindows(toolID):
            if toolID == "ruler" {
                closeFreeRulerToolWindows()
                return
            }
            Self.closeToolWindows(
                toolID,
                activeWindow: activeWindow,
                windows: NSApp.windows.filter(\.isVisible)
            )
        case .awaitMainWindowRepeat:
            hotkeyBezel.show("Press ⌘Q again to quit", on: activeWindow?.screen)
        case .terminate:
            NSApp.terminate(nil)
        }
    }

    static func quitCommandToolID(for window: NSWindow?) -> String? {
        var candidate = window
        while let current = candidate {
            if let toolID = quitCommandToolID(for: current.identifier?.rawValue) {
                return toolID
            }
            candidate = current.sheetParent
        }
        return nil
    }

    static func quitCommandToolID(for identifier: String?) -> String? {
        if isFreeRulerWindowIdentifier(identifier) { return "ruler" }
        return nativeSceneToolIDs
            .filter { $0 != "main" }
            .filter { ToolActionRouter.windowIdentifier(identifier, matches: $0) }
            .max { $0.count < $1.count }
    }

    static func window(_ window: NSWindow, belongsTo toolID: String) -> Bool {
        if toolID == "ruler" {
            return isFreeRulerWindowIdentifier(window.identifier?.rawValue)
        }
        return ToolActionRouter.windowIdentifier(window.identifier?.rawValue, matches: toolID)
    }

    static func endAttachedSheet(for window: NSWindow?) {
        guard let sheet = window?.sheetParent == nil ? window?.attachedSheet : window,
              let parent = sheet.sheetParent else { return }
        parent.endSheet(sheet)
    }

    static func closeToolWindows(
        _ toolID: String,
        activeWindow: NSWindow?,
        windows: [NSWindow]
    ) {
        endAttachedSheet(for: activeWindow)
        if let close = AppletHooks.find(toolID)?.closeWindows {
            close()
            return
        }
        // performClose beeps on a borderless panel; its owner closes it instead.
        windows
            .filter { window($0, belongsTo: toolID) && $0.styleMask.contains(.closable) }
            .forEach { $0.performClose(nil) }
    }

    static func closeAllToolWindows(_ toolID: String) {
        if toolID == "ruler" {
            current?.closeFreeRulerToolWindows()
            return
        }
        let windows = NSApp.windows.filter { window($0, belongsTo: toolID) }
        closeToolWindows(toolID, activeWindow: windows.first, windows: windows)
    }

    private static func statusItemButton(containing view: NSView?) -> NSStatusBarButton? {
        var candidate = view
        while let current = candidate {
            if let button = current as? NSStatusBarButton { return button }
            candidate = current.superview
        }
        return nil
    }

    @MainActor
    @objc private func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        updateDockIcon(for: window.identifier?.rawValue)
        updateFreeRulerMenuContext(for: window)
    }

    static func dockIconAsset(for windowIdentifier: String?) -> String {
        // A separate app keeps its own icon in the Dock.
        guard let windowIdentifier, !Companion.isActive else { return "AppIcon" }
        return dockIconAssets.first { windowIdentifier.hasPrefix($0.key) }?.value ?? "AppIcon"
    }

    func dockIconAssetToApply(
        for windowIdentifier: String?,
        appearance: NSAppearance = NSApp.effectiveAppearance
    ) -> String? {
        let nextAssetName = Self.dockIconAsset(for: windowIdentifier)
        return dockIconAssetToApply(named: nextAssetName, appearance: appearance)
    }

    private func dockIconAssetToApply(
        named nextAssetName: String,
        appearance: NSAppearance
    ) -> String? {
        let nextAppearanceName = nextAssetName == "AppIcon"
            ? nil
            : DockIconImage.resolvedAppearanceName(for: appearance)
        guard nextAssetName != currentDockIconAssetName
            || nextAppearanceName != currentDockIconAppearanceName else { return nil }

        currentDockIconAssetName = nextAssetName
        currentDockIconAppearanceName = nextAppearanceName
        return nextAssetName
    }

    private func updateDockIcon(for windowIdentifier: String?) {
        let appearance = NSApp.effectiveAppearance
        guard let assetName = dockIconAssetToApply(
            for: windowIdentifier,
            appearance: appearance
        ) else { return }

        NSApp.applicationIconImage = DockIconImage.image(
            named: assetName,
            appearance: appearance
        )
    }

    private func refreshDockIcon(for appearance: NSAppearance) {
        guard let assetName = dockIconAssetToApply(
            named: currentDockIconAssetName,
            appearance: appearance
        ) else { return }

        NSApp.applicationIconImage = DockIconImage.image(
            named: assetName,
            appearance: appearance
        )
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        #if MPT_EXTRAS
        SeparateAppSettings.shared.viewer?.checkAfterGrace()
        #endif
        return false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        #if MPT_EXTRAS
        SeparateAppSettings.shared.viewer?.checkAfterGrace()
        #endif
        cancelAutomaticMainWindow()
        if !didFinishLaunching { receivedLaunchLink = true }
        let source = Self.sourceBundleID(from: NSAppleEventManager.shared().currentAppleEvent)
        let modifiers = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
        for url in urls {
            let scheme = url.scheme?.lowercased()
            guard scheme == "http" || scheme == "https" || scheme == "mailto" || OpenWithBrowsers.isWebFile(url) else {
                // Treat links from our apps as clicks so the window can come forward.
                // Apps mark links they forward in the background as quiet.
                MacPowerToysApp.handleIncomingURL(url, activateApp: Self.isOwnApp(source) && url.query != SeparateAppPage.quiet)
                continue
            }
            guard !DemoMode.blocks("open-with") else { continue }
            let previous = webHandoff
            pendingWebLinks += 1
            webHandoff = Task { @MainActor in
                await previous?.value
                await ProPackage.openWebURL(url, sourceBundleID: source, modifiers: modifiers)
                pendingWebLinks -= 1
            }
        }
    }

    /// MacPowerToys itself, a helper of it, or a separate app.
    static func isOwnApp(_ bundleID: String?) -> Bool {
        bundleID == "com.surajmandal.macpowertoys" || bundleID?.hasPrefix("com.surajmandal.macpowertoys.") == true
    }

    /// A reopen that asks to come to the front carries `aapd` = 1; one from `open -g` carries nothing (macOS 27.3).
    static func asksForFront(_ event: NSAppleEventDescriptor?) -> Bool {
        event?.eventID == kAEReopenApplication && event?.paramDescriptor(forKeyword: 0x6161_7064)?.int32Value == 1
    }

    private static func sourceBundleID(from event: NSAppleEventDescriptor?) -> String? {
        guard let event,
              (event.eventClass == kInternetEventClass && event.eventID == kAEGetURL) ||
              (event.eventClass == kCoreEventClass && event.eventID == kAEOpenDocuments) else { return nil }
        if let address = event.attributeDescriptor(forKeyword: keyOriginalAddressAttr) {
            if address.descriptorType == typeApplicationBundleID,
               let id = String(data: address.data, encoding: .utf8), !id.isEmpty { return id }
            if let data = address.coerce(toDescriptorType: typeKernelProcessID)?.data,
               data.count == MemoryLayout<pid_t>.size {
                let pid = data.withUnsafeBytes { $0.loadUnaligned(as: pid_t.self) }
                if let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier { return id }
            }
        }
        guard let pid = event.attributeDescriptor(forKeyword: keySenderPIDAttr)?.int32Value, pid > 0 else { return nil }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !AppRuntime.isRunningUnitTests else { return false }
        #if MPT_EXTRAS
        SeparateAppSettings.shared.viewer?.checkAfterGrace()
        // A menu bar app has no Dock icon to click, so a second open is how a person asks for its window.
        if DockPresence.isMenuBarApp, Self.asksForFront(NSAppleEventManager.shared().currentAppleEvent) {
            return handleReopen(hasVisibleWindows: flag, isActive: true)
        }
        #endif
        return handleReopen(hasVisibleWindows: flag, isActive: NSApp.isActive)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        openMainWindowIfLaunchActivated()
        updateFreeRulerForApplicationActivation(true)
        if let message = pendingQuitRefusal {
            pendingQuitRefusal = nil
            showQuitRefusedAlert(message)
        }
    }

    func applicationDidResignActive(_ notification: Notification) {
        updateFreeRulerForApplicationActivation(false)
    }

    private var terminationTask: Task<Void, Never>?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard ownsInstance else { return .terminateNow }
        // The test host shares the bundle ID, so a quit meant for the installed app must not end a test run.
        guard !AppRuntime.isRunningUnitTests else { return .terminateCancel }
        guard terminationTask == nil else { return .terminateLater }
        let systemQuit = Self.isSystemQuit(NSAppleEventManager.shared().currentAppleEvent ?? NSApplication.pendingQuitEvent)
        NSApplication.pendingQuitEvent = nil
        terminationTask = Task { @MainActor in
            do {
                await finishWebLinks()
                try await AppInitializer.shared.shutdown(systemQuit: systemQuit)
                prepareFreeRulerForTermination()
                AwakeService.current?.shutdown()
                GlobalShortcutManager.shared.shutdown()
                WindowStateManager.shared.saveOpenWindows()
                terminationTask = nil
                sender.reply(toApplicationShouldTerminate: true)
            } catch {
                terminationTask = nil
                sender.reply(toApplicationShouldTerminate: false)
                var message = error.localizedDescription
                if let pane = SamPermissions.shared.cancelReopen() {
                    let name = pane == .screenRecording ? "Screen Recording" : "Accessibility"
                    message = "MacPowerToys could not reopen to finish the \(name) fix. \(message) Quit MacPowerToys and open it again."
                }
                // A modal behind a game or another app is never seen; notify without taking focus instead.
                let decision: QuitDecision = (error as? QuitRefusal)?.decision ?? (sender.isActive ? .ask : .cancel)
                guard decision == .ask else {
                    await reportBackgroundQuitRefusal(message)
                    return
                }
                showQuitRefusedAlert(message)
            }
        }
        return .terminateLater
    }

    /// Waiting links open in the fallback browser and an open chooser closes; quit goes on after 2 s at most,
    /// so a stuck browser launch never holds up quit or logout. It stops no tool: a refused quit keeps the app open.
    func finishWebLinks() async {
        guard pendingWebLinks > 0 else { return }
        ProPackage.prepareForQuit()
        let deadline = ContinuousClock.now + .seconds(2)
        while pendingWebLinks > 0 && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private var pendingQuitRefusal: String?

    private func reportBackgroundQuitRefusal(_ message: String) async {
        let center = UNUserNotificationCenter.current()
        guard await PermissionCenter.allowNotifications() else {
            pendingQuitRefusal = message
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "MacPowerToys could not quit"
        content.body = message
        try? await center.add(UNNotificationRequest(identifier: "app.quit-refused", content: content, trigger: nil))
    }

    private func showQuitRefusedAlert(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "MacPowerToys could not quit"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Retry")
        alert.addButton(withTitle: "Keep Open")
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            if response == .alertFirstButtonReturn { NSApp.terminate(nil) }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow,
           window.sheetParent == nil, window.attachedSheet == nil {
            alert.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(alert.runModal())
        }
    }

    private static func isSystemQuit(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let reason = event?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.enumCodeValue else { return false }
        return [OSType(kAELogOut), OSType(kAEReallyLogOut), OSType(kAEShowRestartDialog),
                OSType(kAEShowShutdownDialog), OSType(kAERestart), OSType(kAEShutDown)].contains(reason)
    }
}

struct QuitCommandCoordinator {
    enum Action: Equatable {
        case closeToolWindows(String)
        case awaitMainWindowRepeat
        case terminate
    }

    static let repeatInterval: TimeInterval = 2
    private var mainWindowDeadline: TimeInterval?

    mutating func action(
        toolID: String?,
        now: TimeInterval
    ) -> Action {
        if let toolID {
            mainWindowDeadline = nil
            return .closeToolWindows(toolID)
        }
        if let mainWindowDeadline, now <= mainWindowDeadline {
            self.mainWindowDeadline = nil
            return .terminate
        }
        mainWindowDeadline = now + Self.repeatInterval
        return .awaitMainWindowRepeat
    }
}

@MainActor
final class AppInstanceCoordinator {
    static let shared = AppInstanceCoordinator()

    let ownsInstance: Bool
    private var instanceLock: ProcessInstanceLock?

    private init() {
        if AppRuntime.isRunningTests {
            ownsInstance = true
            return
        }

        let supportedBundleIDs = [AppIdentity.bundleIdentifier, AppIdentity.legacyBundleIdentifier]
        let runningApps = supportedBundleIDs.flatMap(NSRunningApplication.runningApplications(withBundleIdentifier:))
        // Only an earlier copy wins, so two copies that start together never both quit.
        let current = NSRunningApplication.current
        let currentOrder = (current.launchDate ?? .distantPast, current.processIdentifier)
        if runningApps.contains(where: { $0 != current && ($0.launchDate ?? .distantPast, $0.processIdentifier) < currentOrder }) {
            ownsInstance = false
            return
        }

        let lock = ProcessInstanceLock(name: AppIdentity.bundleIdentifier)
        if lock.acquire() {
            instanceLock = lock
            ownsInstance = true
        } else {
            ownsInstance = false
        }
    }
}

final class ProcessInstanceLock {
    private let path: String
    private var descriptor: Int32 = -1

    init(name: String) {
        path = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("\(name).instance.lock")
            .path
    }

    func acquire() -> Bool {
        guard descriptor == -1 else { return true }
        let fd = Darwin.open(path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { return false }
        guard Darwin.lockf(fd, F_TLOCK, 0) == 0 else {
            Darwin.close(fd)
            return false
        }
        descriptor = fd
        return true
    }

    deinit {
        guard descriptor >= 0 else { return }
        _ = Darwin.lockf(descriptor, F_ULOCK, 0)
        Darwin.close(descriptor)
    }
}
