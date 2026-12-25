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
    }

    @MainActor
    func attachObserver(for app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard observers[pid] == nil, app.isFinishedLaunching,
              StageManagerRules.canManage(pid: pid, bundleID: app.bundleIdentifier ?? "") else { return }

        var observerRef: AXObserver?
        let status = AXObserverCreate(pid, stageAXObserverCallback, &observerRef)
        guard status == .success, let observer = observerRef else { return }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, Self.axMessagingTimeoutSeconds)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for notification in Self.observedNotifications {
            // A launch notification can arrive before the app answers AX. Retry on the next scan.
            let result = AXObserverAddNotification(observer, appElement, notification, refcon)
            if result == .cannotComplete || result == .invalidUIElement || result == .apiDisabled { return }
        }
        var raw: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &raw) == .success,
           let windows = raw as? [AXUIElement] {
            for window in windows {
                Self.observeWindowNotifications(on: window, observer: observer, refcon: refcon)
            }
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        observers[pid] = observer
    }

    @MainActor
    func detachObserver(for pid: pid_t) {
        StageAXWindowCache.shared.remove(pid: pid)
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    @MainActor
    func stopObserving() {
        for pid in Array(observers.keys) {
            detachObserver(for: pid)
        }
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
        apps: [(pid: pid_t, bundleID: String, appName: String)],
        frontmostPID: pid_t?
    ) async -> (windows: [StageAXWindowSnapshot], focusedWindowID: CGWindowID?, owners: [CGWindowID: pid_t]) {
        guard AXIsProcessTrusted() else { return ([], nil, [:]) }

        // Read on-screen CGWindowInfo first for fast layer filtering and fallback ID lookup.
        let cgList = (CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        var cgLayerByID: [CGWindowID: Int] = [:]
        var owners: [CGWindowID: pid_t] = [:]
        var cgEntriesByPID: [pid_t: [(id: CGWindowID, bounds: CGRect, layer: Int)]] = [:]
        for entry in cgList {
            guard let idNum = entry[kCGWindowNumber as String] as? NSNumber,
                  let pidNum = entry[kCGWindowOwnerPID as String] as? NSNumber,
                  let layer = entry[kCGWindowLayer as String] as? Int else { continue }
            let winID = CGWindowID(idNum.uint32Value)
            let pid = pid_t(pidNum.int32Value)
            cgLayerByID[winID] = layer
            if layer == 0 { owners[winID] = pid }
            if let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
               let bounds = CGRect(dictionaryRepresentation: boundsDict) {
                cgEntriesByPID[pid, default: []].append((winID, bounds, layer))
            }
        }

        var focusedWindowID: CGWindowID?
        var results: [StageAXWindowSnapshot] = []
        var seenIDs = Set<CGWindowID>()

        for app in apps {
            guard StageManagerRules.canManage(pid: app.pid, bundleID: app.bundleID) else { continue }
            let appElement = AXUIElementCreateApplication(app.pid)
            AXUIElementSetMessagingTimeout(appElement, axMessagingTimeoutSeconds)
            if app.pid == frontmostPID,
               let focused: AXUIElement = axValue(appElement, attribute: kAXFocusedWindowAttribute) {
                focusedWindowID = PrivateAXBridge.windowID(for: focused)
            }

            guard let axWindows: [AXUIElement] = axValue(appElement, attribute: kAXWindowsAttribute) else {
                continue
            }

            let cgCandidates = cgEntriesByPID[app.pid] ?? []
            for axWin in axWindows {
                AXUIElementSetMessagingTimeout(axWin, axMessagingTimeoutSeconds)
                guard let fields = windowFields(axWin), fields.role == kAXWindowRole,
                      let pos = fields.position, let size = fields.size else { continue }
                let frame = CGRect(origin: pos, size: size)

                let axWindowID = PrivateAXBridge.windowID(for: axWin)
                let resolvedID: CGWindowID? = axWindowID ?? matchCGWindowID(frame: frame, candidates: cgCandidates)
                guard let windowID = resolvedID, seenIDs.insert(windowID).inserted else { continue }
                if let axWindowID { StageAXWindowCache.shared.store(axWin, windowID: axWindowID, pid: app.pid) }

                if let layer = cgLayerByID[windowID], layer != 0 { continue }

                results.append(StageAXWindowSnapshot(
                    windowID: windowID,
                    pid: app.pid,
                    bundleID: app.bundleID,
                    appName: app.appName,
                    title: fields.title,
                    frame: frame,
                    isMinimized: fields.isMinimized,
                    isStandard: StageManagerRules.joinsStage(subrole: fields.subrole, layer: cgLayerByID[windowID]),
                    isFullScreen: fields.isFullScreen
                ))
            }
        }

        return (results, focusedWindowID, owners)
    }

    /// Shortcuts and recovery can supply a PID without going through discovery.
    nonisolated static func canAccess(pid: pid_t) -> Bool {
        guard let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return false }
        return StageManagerRules.canManage(pid: pid, bundleID: bundleID)
    }

    /// Reads the currently focused window ID and frame for one application (fast path on activation).
    @concurrent
    nonisolated static func focusedWindow(for pid: pid_t) async -> (windowID: CGWindowID, frame: CGRect)? {
        guard canAccess(pid: pid), AXIsProcessTrusted() else { return nil }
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
        func read(_ axWin: AXUIElement?) -> CGRect? {
            guard let axWin, let pos = axPoint(axWin, attribute: kAXPositionAttribute),
                  let size = axSize(axWin, attribute: kAXSizeAttribute) else { return nil }
            return CGRect(origin: pos, size: size)
        }
        if let frame = read(findAXWindow(pid: pid, windowID: windowID)) { return frame }
        StageAXWindowCache.shared.remove(windowID: windowID)
        return read(findAXWindow(pid: pid, windowID: windowID))
    }

    /// Whether the app itself says it is active with this window in charge; nil when it does not answer. macOS names an
    /// app frontmost before the app has handled its activation, and until then its windows keep the small inactive
    /// shadow. `AXMain` alone is no help: a background app's main window answers true.
    @concurrent
    nonisolated static func isActive(pid: pid_t, windowID: CGWindowID, timeout: Duration) async -> Bool? {
        guard canAccess(pid: pid) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, max(0.01, Float(timeout / .seconds(1))))
        guard let isFrontmost: Bool = axValue(app, attribute: kAXFrontmostAttribute) else { return nil }
        guard isFrontmost, let window = findAXWindow(pid: pid, windowID: windowID) else { return isFrontmost }
        return axValue(window, attribute: kAXMainAttribute) ?? true
    }

    // MARK: - Window Control (Off-Main)

    @concurrent
    nonisolated static func setWindowSize(pid: pid_t, windowID: CGWindowID, size: CGSize) async -> Bool {
        withEnhancedUserInterfaceOff(pid: pid) {
            withAXWindow(pid: pid, windowID: windowID) { setSize($0, size) } == .success
        }
    }

    @concurrent
    nonisolated static func setWindowPosition(pid: pid_t, windowID: CGWindowID, origin: CGPoint) async -> Bool {
        withEnhancedUserInterfaceOff(pid: pid) {
            withAXWindow(pid: pid, windowID: windowID) { setPosition($0, origin) } == .success
        }
    }

    @concurrent
    nonisolated static func setWindowFrame(pid: pid_t, windowID: CGWindowID, frame: CGRect) async -> Bool {
        withEnhancedUserInterfaceOff(pid: pid) {
            withAXWindow(pid: pid, windowID: windowID) { axWin in
                applyFrame(setSize: { setSize(axWin, frame.size) }, setPosition: { setPosition(axWin, frame.origin) })
            } == .success
        }
    }

    /// Size, position, size: a size that does not fit at the old spot is clamped by the display, so it is set
    /// again once the window has moved. Succeeds when any step did, as the two-step set did.
    nonisolated static func applyFrame(setSize: () -> AXError, setPosition: () -> AXError) -> AXError {
        let results = [setSize(), setPosition(), setSize()]
        return results.contains(.success) ? .success : results[1]
    }

    @concurrent
    nonisolated static func setWindowMinimized(pid: pid_t, windowID: CGWindowID, minimized: Bool) async -> Bool {
        withAXWindow(pid: pid, windowID: windowID) {
            AXUIElementSetAttributeValue($0, kAXMinimizedAttribute as CFString, minimized ? kCFBooleanTrue : kCFBooleanFalse)
        } == .success
    }

    /// Raises a window without making it main, so a back window of a set never takes focus from the lead.
    @concurrent
    nonisolated static func raiseWindow(pid: pid_t, windowID: CGWindowID) async {
        _ = withAXWindow(pid: pid, windowID: windowID) { axWin in
            _ = AXUIElementSetAttributeValue(axWin, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            return AXUIElementPerformAction(axWin, kAXRaiseAction as CFString)
        }
    }

    /// Fronts the app with only this window and makes it key (SkyLight), then raises it. False when SkyLight is
    /// missing or refused: the window is then made main here and the caller activates its app.
    @concurrent
    nonisolated static func focusWindow(pid: pid_t, windowID: CGWindowID) async -> Bool {
        guard canAccess(pid: pid) else { return false }
        let focused = StageSkyLight.focusWindow(pid: pid, windowID: windowID)
        _ = withAXWindow(pid: pid, windowID: windowID) { axWin in
            if !focused { _ = AXUIElementSetAttributeValue(axWin, kAXMainAttribute as CFString, kCFBooleanTrue) }
            return AXUIElementPerformAction(axWin, kAXRaiseAction as CFString)
        }
        return focused
    }

    /// Apps with enhanced UI on (Chrome and Electron turn it on for assistive apps) animate every AX frame set
    /// and answer slowly. It is off for the set and back on after, even when the set fails.
    nonisolated static func withEnhancedUserInterfaceOff<T>(
        isOn: () -> Bool,
        set: (Bool) -> Void,
        _ body: () throws -> T
    ) rethrows -> T {
        let wasOn = isOn()
        if wasOn { set(false) }
        defer { if wasOn { set(true) } }
        return try body()
    }

    private nonisolated static let enhancedUserInterfaceAttribute = "AXEnhancedUserInterface"

    private nonisolated static func withEnhancedUserInterfaceOff(pid: pid_t, _ body: () -> Bool) -> Bool {
        guard canAccess(pid: pid) else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, axMessagingTimeoutSeconds)
        return withEnhancedUserInterfaceOff(
            isOn: {
                let isOn: Bool = axValue(app, attribute: enhancedUserInterfaceAttribute) ?? false
                if isOn {
                    Task { @MainActor in
                        LogManager.shared.debug("AX enhanced UI toggled for pid \(pid)", source: "Window Control")
                    }
                }
                return isOn
            },
            set: {
                _ = AXUIElementSetAttributeValue(app, enhancedUserInterfaceAttribute as CFString,
                                                 $0 ? kCFBooleanTrue : kCFBooleanFalse)
            },
            body
        )
    }

    // MARK: - Helpers

    /// Runs `body` on the cached element; a stale one (the window closed) is dropped and looked up once more.
    private nonisolated static func withAXWindow(
        pid: pid_t,
        windowID: CGWindowID,
        _ body: (AXUIElement) -> AXError
    ) -> AXError {
        guard let axWin = findAXWindow(pid: pid, windowID: windowID) else { return .invalidUIElement }
        let result = body(axWin)
        guard result == .invalidUIElement else { return result }
        StageAXWindowCache.shared.remove(windowID: windowID)
        guard let fresh = findAXWindow(pid: pid, windowID: windowID) else { return result }
        return body(fresh)
    }

    private nonisolated static func setSize(_ axWin: AXUIElement, _ size: CGSize) -> AXError {
        var value = size
        guard let axValue = AXValueCreate(.cgSize, &value) else { return .illegalArgument }
        return AXUIElementSetAttributeValue(axWin, kAXSizeAttribute as CFString, axValue)
    }

    private nonisolated static func setPosition(_ axWin: AXUIElement, _ origin: CGPoint) -> AXError {
        var value = origin
        guard let axValue = AXValueCreate(.cgPoint, &value) else { return .illegalArgument }
        return AXUIElementSetAttributeValue(axWin, kAXPositionAttribute as CFString, axValue)
    }

    private nonisolated static let snapshotAttributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXMinimizedAttribute, "AXFullScreen", kAXTitleAttribute,
        kAXPositionAttribute, kAXSizeAttribute,
    ]

    /// Every attribute the snapshot needs in one AX message; an app that cannot answer the batch is read one by one.
    private nonisolated static func windowFields(_ axWin: AXUIElement) -> StageAXWindowFields? {
        var raw: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(axWin, snapshotAttributes as CFArray, [], &raw)
        if status == .success, let values = raw as? [AnyObject], values.count == snapshotAttributes.count {
            let byName = Dictionary(uniqueKeysWithValues: zip(snapshotAttributes, values))
            return StageAXWindowFields(
                role: byName[kAXRoleAttribute] as? String ?? "",
                subrole: byName[kAXSubroleAttribute] as? String ?? "",
                title: byName[kAXTitleAttribute] as? String ?? "",
                isMinimized: byName[kAXMinimizedAttribute] as? Bool ?? false,
                isFullScreen: byName["AXFullScreen"] as? Bool ?? false,
                position: pointValue(byName[kAXPositionAttribute]),
                size: sizeValue(byName[kAXSizeAttribute])
            )
        }
        // An app that timed out would only time out again on each single read.
        guard status != .cannotComplete else { return nil }
        return StageAXWindowFields(
            role: axValue(axWin, attribute: kAXRoleAttribute) ?? "",
            subrole: axValue(axWin, attribute: kAXSubroleAttribute) ?? "",
            title: axValue(axWin, attribute: kAXTitleAttribute) ?? "",
            isMinimized: axValue(axWin, attribute: kAXMinimizedAttribute) ?? false,
            isFullScreen: axValue(axWin, attribute: "AXFullScreen") ?? false,
            position: axPoint(axWin, attribute: kAXPositionAttribute),
            size: axSize(axWin, attribute: kAXSizeAttribute)
        )
    }

    nonisolated static func findAXWindow(pid: pid_t, windowID: CGWindowID,
                                         timeout: Float = axMessagingTimeoutSeconds) -> AXUIElement? {
        guard canAccess(pid: pid), AXIsProcessTrusted() else { return nil }
        if let cached = StageAXWindowCache.shared.element(windowID: windowID, pid: pid) { return cached }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, timeout)
        guard let windows: [AXUIElement] = axValue(appElement, attribute: kAXWindowsAttribute) else {
            return nil
        }
        for win in windows {
            AXUIElementSetMessagingTimeout(win, timeout)
            if PrivateAXBridge.windowID(for: win) == windowID {
                StageAXWindowCache.shared.store(win, windowID: windowID, pid: pid)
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
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success else { return nil }
        return pointValue(raw)
    }

    private nonisolated static func axSize(_ element: AXUIElement, attribute: String) -> CGSize? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success else { return nil }
        return sizeValue(raw)
    }

    /// A batch read puts an error AXValue where an attribute failed; its type is not a point, so it reads nil.
    private nonisolated static func pointValue(_ raw: CFTypeRef?) -> CGPoint? {
        guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(raw as! AXValue, .cgPoint, &point) ? point : nil
    }

    private nonisolated static func sizeValue(_ raw: CFTypeRef?) -> CGSize? {
        guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(raw as! AXValue, .cgSize, &size) ? size : nil
    }
}

nonisolated struct StageAXWindowFields {
    let role: String
    let subrole: String
    let title: String
    let isMinimized: Bool
    let isFullScreen: Bool
    let position: CGPoint?
    let size: CGSize?
}

/// AX window elements by window id, so a frame set skips listing every window of the app. An entry goes when
/// AX reports the element destroyed, the window server reports the window destroyed, or its app quits.
nonisolated final class StageAXWindowCache: @unchecked Sendable {
    static let shared = StageAXWindowCache()

    private let lock = NSLock()
    private var entries: [CGWindowID: (pid: pid_t, element: AXUIElement)] = [:]

    func element(windowID: CGWindowID, pid: pid_t) -> AXUIElement? {
        lock.withLock { entries[windowID].flatMap { $0.pid == pid ? $0.element : nil } }
    }

    func store(_ element: AXUIElement, windowID: CGWindowID, pid: pid_t) {
        lock.withLock { entries[windowID] = (pid, element) }
    }

    func remove(windowID: CGWindowID) {
        lock.withLock { _ = entries.removeValue(forKey: windowID) }
    }

    func remove(matching element: AXUIElement) {
        lock.withLock { entries = entries.filter { !CFEqual($0.value.element, element) } }
    }

    func remove(pid: pid_t) {
        lock.withLock { entries = entries.filter { $0.value.pid != pid } }
    }
}

private nonisolated func stageAXObserverCallback(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _ refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }
    if (notification as String) == kAXUIElementDestroyedNotification {
        StageAXWindowCache.shared.remove(matching: element)
    }
    var pid: pid_t = 0
    AXUIElementGetPid(element, &pid)
    if notification as String == kAXWindowCreatedNotification, pid != ProcessInfo.processInfo.processIdentifier {
        StageAXBridge.observeWindowNotifications(on: element, observer: observer, refcon: refcon)
    }
    let bridge = Unmanaged<StageAXBridge>.fromOpaque(refcon).takeUnretainedValue()
    bridge.dispatchObserverEvent(pid: pid, notification: notification as String)
}
