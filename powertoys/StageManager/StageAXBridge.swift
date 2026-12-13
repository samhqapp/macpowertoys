import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

nonisolated enum StageAXEvent: Sendable {
    case focusedWindowChanged(pid: pid_t)
    case windowCreated(pid: pid_t)
    case windowDestroyed(pid: pid_t)
    case windowMoved(pid: pid_t)
    case windowResized(pid: pid_t)
    case windowMinimizedChanged(pid: pid_t)
    case titleChanged(pid: pid_t)
}

nonisolated struct StageAXWindowSnapshot: Sendable {
    let windowID: CGWindowID
    let pid: pid_t
    let bundleID: String
    let appName: String
    let title: String
    let frame: CGRect
    let isMinimized: Bool
    let isStandard: Bool
    let isFullScreen: Bool
}

/// Safe dynamic lookup for `_AXUIElementGetWindow`, falling back gracefully if unavailable.
private nonisolated enum PrivateAXBridge {
    typealias GetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    static let getWindow: GetWindowFn? = {
        guard let handle = dlopen(nil, RTLD_LAZY),
              let sym = dlsym(handle, "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(sym, to: GetWindowFn.self)
    }()

    static func windowID(for element: AXUIElement) -> CGWindowID? {
        guard let fn = getWindow else { return nil }
        var id: CGWindowID = 0
        let err = fn(element, &id)
        return err == .success && id != 0 ? id : nil
    }
}

/// Non-blocking Accessibility engine: short messaging timeouts off main, per-app AXObservers, and
/// safe window control. Zero idle polling.
final class StageAXBridge {
    nonisolated static let axMessagingTimeoutSeconds: Float = 0.25

    private var observers: [pid_t: AXObserver] = [:]
    private var eventHandler: (@MainActor (StageAXEvent) -> Void)?

    private static let observedNotifications: [CFString] = [
        kAXFocusedWindowChangedNotification as CFString,
        kAXWindowCreatedNotification as CFString,
        kAXWindowMovedNotification as CFString,
        kAXWindowResizedNotification as CFString,
        kAXWindowMiniaturizedNotification as CFString,
        kAXWindowDeminiaturizedNotification as CFString
    ]
    /// On the app element these fire for every element (tabs, rows, labels, page content), so each window gets them.
    fileprivate nonisolated static let windowNotifications: [String] = [
        kAXUIElementDestroyedNotification,
        kAXTitleChangedNotification
    ]

    static var isAccessibilityGranted: Bool {
        AXIsProcessTrusted()
    }

    /// Reads whether macOS's built-in Stage Manager is currently turned on.
    static var isAppleStageManagerEnabled: Bool {
        UserDefaults(suiteName: "com.apple.WindowManager")?.bool(forKey: "GloballyEnabled") ?? false
    }

    /// Turns macOS built-in Stage Manager off so it does not collide with MacPowerToys Stage Manager.
    static func disableAppleStageManager() {
        guard !DemoMode.blocks("stage-manager.disable-apple") else { return }
        CFPreferencesSetAppValue("GloballyEnabled" as CFString, kCFBooleanFalse, "com.apple.WindowManager" as CFString)
        CFPreferencesAppSynchronize("com.apple.WindowManager" as CFString)
        DistributedNotificationCenter.default().post(
            name: Notification.Name("com.apple.WindowManager.defaultsChanged"),
            object: nil
        )
    }

    // MARK: - Observers

    @MainActor
    func startObserving(handler: @escaping @MainActor (StageAXEvent) -> Void) {
        self.eventHandler = handler
        guard Self.isAccessibilityGranted else { return }
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            attachObserver(for: app)
        }
        isObservingApps = true
    }

    /// False until Accessibility is granted and the running apps are attached. An app launched in between is
    /// attached on its own, so the observer table alone cannot tell.
    @MainActor
    private(set) var isObservingApps = false

    @MainActor
    func attachObserver(for app: NSRunningApplication) {
        guard Self.isAccessibilityGranted, app.activationPolicy == .regular else { return }
        let pid = app.processIdentifier
        guard pid > 0, observers[pid] == nil else { return }
        if let bundleID = app.bundleIdentifier, StageManagerRules.isBuiltInIgnored(bundleID: bundleID) {
            return
        }

        var observerRef: AXObserver?
        let status = AXObserverCreate(pid, stageAXObserverCallback, &observerRef)
        guard status == .success, let observer = observerRef else { return }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, Self.axMessagingTimeoutSeconds)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for notification in Self.observedNotifications {
            AXObserverAddNotification(observer, appElement, notification, refcon)
        }
        // Our own windows cannot be listed from main (an AX call into ourselves only times out); the app element
        // covers them. Windows opened later are added from their window-created notification.
        if pid == ProcessInfo.processInfo.processIdentifier {
            Self.observeWindowNotifications(on: appElement, observer: observer, refcon: refcon)
        } else {
            var raw: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &raw) == .success,
               let windows = raw as? [AXUIElement] {
                for window in windows {
                    Self.observeWindowNotifications(on: window, observer: observer, refcon: refcon)
                }
            }
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        observers[pid] = observer
    }

    @MainActor
    func detachObserver(for pid: pid_t) {
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    @MainActor
    func stopObserving() {
        for pid in Array(observers.keys) {
            detachObserver(for: pid)
        }
        isObservingApps = false
        eventHandler = nil
    }

    nonisolated fileprivate static func observeWindowNotifications(on element: AXUIElement, observer: AXObserver,
                                                                   refcon: UnsafeMutableRawPointer) {
        AXUIElementSetMessagingTimeout(element, axMessagingTimeoutSeconds)
        for notification in windowNotifications {
            AXObserverAddNotification(observer, element, notification as CFString, refcon)
        }
    }

    nonisolated fileprivate func dispatchObserverEvent(pid: pid_t, notification: String) {
        let event: StageAXEvent? = switch notification {
        case kAXFocusedWindowChangedNotification: .focusedWindowChanged(pid: pid)
        case kAXWindowCreatedNotification: .windowCreated(pid: pid)
        case kAXUIElementDestroyedNotification: .windowDestroyed(pid: pid)
        case kAXWindowMovedNotification: .windowMoved(pid: pid)
        case kAXWindowResizedNotification: .windowResized(pid: pid)
        case kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification:
            .windowMinimizedChanged(pid: pid)
        case kAXTitleChangedNotification: .titleChanged(pid: pid)
        default: nil
        }
        guard let event else { return }
        Task { @MainActor [weak self] in
            self?.eventHandler?(event)
        }
    }

    // MARK: - Window Discovery (Off-Main)

    /// Captures all visible & hidden standard windows across regular running apps off the main thread.
    @concurrent
    nonisolated static func snapshotWindows(
        apps: [(pid: pid_t, bundleID: String, appName: String)]
    ) async -> (windows: [StageAXWindowSnapshot], focusedWindowID: CGWindowID?) {
        guard AXIsProcessTrusted() else { return ([], nil) }

        // Read on-screen CGWindowInfo first for fast layer filtering and fallback ID lookup.
        let cgList = (CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        var cgLayerByID: [CGWindowID: Int] = [:]
        var cgEntriesByPID: [pid_t: [(id: CGWindowID, bounds: CGRect, layer: Int)]] = [:]
        for entry in cgList {
            guard let idNum = entry[kCGWindowNumber as String] as? NSNumber,
                  let pidNum = entry[kCGWindowOwnerPID as String] as? NSNumber,
                  let layer = entry[kCGWindowLayer as String] as? Int else { continue }
            let winID = CGWindowID(idNum.uint32Value)
            let pid = pid_t(pidNum.int32Value)
            cgLayerByID[winID] = layer
            if let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
               let bounds = CGRect(dictionaryRepresentation: boundsDict) {
                cgEntriesByPID[pid, default: []].append((winID, bounds, layer))
            }
        }

        // Identify the system-wide focused window.
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, axMessagingTimeoutSeconds)
        var focusedWindowID: CGWindowID?
        if let focusedApp: AXUIElement = axValue(systemWide, attribute: kAXFocusedApplicationAttribute),
           let focusedWin: AXUIElement = axValue(focusedApp, attribute: kAXFocusedWindowAttribute) {
            focusedWindowID = PrivateAXBridge.windowID(for: focusedWin)
        }

        var results: [StageAXWindowSnapshot] = []
        var seenIDs = Set<CGWindowID>()

        for app in apps {
            guard !StageManagerRules.isBuiltInIgnored(bundleID: app.bundleID) else { continue }
            let appElement = AXUIElementCreateApplication(app.pid)
            AXUIElementSetMessagingTimeout(appElement, axMessagingTimeoutSeconds)

            guard let axWindows: [AXUIElement] = axValue(appElement, attribute: kAXWindowsAttribute) else {
                continue
            }

            let cgCandidates = cgEntriesByPID[app.pid] ?? []
            for axWin in axWindows {
                AXUIElementSetMessagingTimeout(axWin, axMessagingTimeoutSeconds)
                guard let role: String = axValue(axWin, attribute: kAXRoleAttribute),
                      role == kAXWindowRole else { continue }

                let subrole: String = axValue(axWin, attribute: kAXSubroleAttribute) ?? ""
                let isMinimized: Bool = axValue(axWin, attribute: kAXMinimizedAttribute) ?? false
                let isFullScreen: Bool = axValue(axWin, attribute: "AXFullScreen") ?? false
                let title: String = axValue(axWin, attribute: kAXTitleAttribute) ?? ""

                guard let pos = axPoint(axWin, attribute: kAXPositionAttribute),
                      let size = axSize(axWin, attribute: kAXSizeAttribute) else { continue }
                let frame = CGRect(origin: pos, size: size)

                let resolvedID: CGWindowID? = PrivateAXBridge.windowID(for: axWin)
                    ?? matchCGWindowID(frame: frame, candidates: cgCandidates)
                guard let windowID = resolvedID, seenIDs.insert(windowID).inserted else { continue }

                if let layer = cgLayerByID[windowID], layer != 0 { continue }

                results.append(StageAXWindowSnapshot(
                    windowID: windowID,
                    pid: app.pid,
                    bundleID: app.bundleID,
                    appName: app.appName,
                    title: title,
                    frame: frame,
                    isMinimized: isMinimized,
                    isStandard: StageManagerRules.joinsStage(subrole: subrole, layer: cgLayerByID[windowID]),
                    isFullScreen: isFullScreen
                ))
            }
        }

        return (results, focusedWindowID)
    }

    /// Reads the currently focused window ID and frame for one application (fast path on activation).
    @concurrent
    nonisolated static func focusedWindow(for pid: pid_t) async -> (windowID: CGWindowID, frame: CGRect)? {
        guard AXIsProcessTrusted() else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, axMessagingTimeoutSeconds)
        guard let focusedWin: AXUIElement = axValue(appElement, attribute: kAXFocusedWindowAttribute) else {
            return nil
        }
        AXUIElementSetMessagingTimeout(focusedWin, axMessagingTimeoutSeconds)
        guard let windowID = PrivateAXBridge.windowID(for: focusedWin),
              let pos = axPoint(focusedWin, attribute: kAXPositionAttribute),
              let size = axSize(focusedWin, attribute: kAXSizeAttribute) else { return nil }
        return (windowID, CGRect(origin: pos, size: size))
    }

    /// The window's frame right now, even while its app is hidden or the window is minimized.
    @concurrent
    nonisolated static func windowFrame(pid: pid_t, windowID: CGWindowID) async -> CGRect? {
        guard let axWin = findAXWindow(pid: pid, windowID: windowID),
              let pos = axPoint(axWin, attribute: kAXPositionAttribute),
              let size = axSize(axWin, attribute: kAXSizeAttribute) else { return nil }
        return CGRect(origin: pos, size: size)
    }

    // MARK: - Window Control (Off-Main)

    @concurrent
    nonisolated static func setWindowSize(pid: pid_t, windowID: CGWindowID, size: CGSize) async -> Bool {
        guard let axWin = findAXWindow(pid: pid, windowID: windowID) else { return false }
        var value = size
        guard let axSize = AXValueCreate(.cgSize, &value) else { return false }
        return AXUIElementSetAttributeValue(axWin, kAXSizeAttribute as CFString, axSize) == .success
    }

    @concurrent
    nonisolated static func setWindowPosition(pid: pid_t, windowID: CGWindowID, origin: CGPoint) async -> Bool {
        guard let axWin = findAXWindow(pid: pid, windowID: windowID) else { return false }
        var point = origin
        guard let value = AXValueCreate(.cgPoint, &point) else { return false }
        return AXUIElementSetAttributeValue(axWin, kAXPositionAttribute as CFString, value) == .success
    }

    @concurrent
    nonisolated static func setWindowFrame(pid: pid_t, windowID: CGWindowID, frame: CGRect) async -> Bool {
        guard let axWin = findAXWindow(pid: pid, windowID: windowID) else { return false }
        var origin = frame.origin
        var size = frame.size
        guard let posVal = AXValueCreate(.cgPoint, &origin),
              let sizeVal = AXValueCreate(.cgSize, &size) else { return false }
        let r1 = AXUIElementSetAttributeValue(axWin, kAXPositionAttribute as CFString, posVal)
        let r2 = AXUIElementSetAttributeValue(axWin, kAXSizeAttribute as CFString, sizeVal)
        return r1 == .success || r2 == .success
    }

    @concurrent
    nonisolated static func setWindowMinimized(pid: pid_t, windowID: CGWindowID, minimized: Bool) async -> Bool {
        guard let axWin = findAXWindow(pid: pid, windowID: windowID) else { return false }
        return AXUIElementSetAttributeValue(
            axWin,
            kAXMinimizedAttribute as CFString,
            minimized ? kCFBooleanTrue : kCFBooleanFalse
        ) == .success
    }

    @concurrent
    nonisolated static func raiseAndFocusWindow(pid: pid_t, windowID: CGWindowID) async {
        guard let axWin = findAXWindow(pid: pid, windowID: windowID) else { return }
        _ = AXUIElementSetAttributeValue(axWin, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        _ = AXUIElementPerformAction(axWin, kAXRaiseAction as CFString)
        _ = AXUIElementSetAttributeValue(axWin, kAXMainAttribute as CFString, kCFBooleanTrue)
    }

    // MARK: - Helpers

    private nonisolated static func findAXWindow(pid: pid_t, windowID: CGWindowID) -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, axMessagingTimeoutSeconds)
        guard let windows: [AXUIElement] = axValue(appElement, attribute: kAXWindowsAttribute) else {
            return nil
        }
        for win in windows {
            AXUIElementSetMessagingTimeout(win, axMessagingTimeoutSeconds)
            if PrivateAXBridge.windowID(for: win) == windowID {
                return win
            }
        }
        return nil
    }

    private nonisolated static func matchCGWindowID(
        frame: CGRect,
        candidates: [(id: CGWindowID, bounds: CGRect, layer: Int)]
    ) -> CGWindowID? {
        candidates.first { candidate in
            candidate.layer == 0
                && abs(candidate.bounds.origin.x - frame.origin.x) <= 2
                && abs(candidate.bounds.origin.y - frame.origin.y) <= 2
                && abs(candidate.bounds.size.width - frame.size.width) <= 2
                && abs(candidate.bounds.size.height - frame.size.height) <= 2
        }?.id
    }

    private nonisolated static func axValue<T>(_ element: AXUIElement, attribute: String) -> T? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success,
              let value = raw as? T else { return nil }
        return value
    }

    private nonisolated static func axPoint(_ element: AXUIElement, attribute: String) -> CGPoint? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(raw as! AXValue, .cgPoint, &point) ? point : nil
    }

    private nonisolated static func axSize(_ element: AXUIElement, attribute: String) -> CGSize? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(raw as! AXValue, .cgSize, &size) ? size : nil
    }
}

private nonisolated func stageAXObserverCallback(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _ refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }
    var pid: pid_t = 0
    AXUIElementGetPid(element, &pid)
    if notification as String == kAXWindowCreatedNotification, pid != ProcessInfo.processInfo.processIdentifier {
        StageAXBridge.observeWindowNotifications(on: element, observer: observer, refcon: refcon)
    }
    let bridge = Unmanaged<StageAXBridge>.fromOpaque(refcon).takeUnretainedValue()
    bridge.dispatchObserverEvent(pid: pid, notification: notification as String)
}
