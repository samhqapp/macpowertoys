import AppKit
import CoreGraphics
import Foundation
import Observation
import QuartzCore
import SamUI

/// Master per-monitor Stage Manager coordinator.
/// Workspace, AX and window server events share one rescan timer with the idle fallback.
@Observable
@MainActor
final class StageManagerService {
    /// Nil until something uses Stage Manager, so quitting does not create it only to shut it down.
    private(set) static var current: StageManagerService?
    /// An open page keeps the service after the tool goes off. A second one would run beside it, so it is used again.
    private static weak var last: StageManagerService?
    static var shared: StageManagerService {
        if let current { return current }
        let service = last ?? StageManagerService()
        current = service
        last = service
        return service
    }

    private(set) var config: StageManagerConfig
    private(set) var isRunning = false
    private(set) var isPaused = false
    private(set) var appleStageManagerActive = false
    /// Every rescan writes this; views hear of it only when more than a use time changed.
    private(set) var displayStates: [StageDisplayID: StageDisplayState] {
        get {
            access(keyPath: \.displayStates)
            return storedDisplayStates
        }
        set {
            if newValue.mapValues(\.withoutUseTimes) == storedDisplayStates.mapValues(\.withoutUseTimes) {
                storedDisplayStates = newValue
            } else {
                withMutation(keyPath: \.displayStates) { storedDisplayStates = newValue }
            }
        }
    }
    @ObservationIgnored private var storedDisplayStates: [StageDisplayID: StageDisplayState] = [:]
    private(set) var dropHighlightedDisplayID: StageDisplayID?
    private(set) var dropHighlightedSetID: UUID?
    private(set) var pausedByFullScreenDisplayIDs: Set<StageDisplayID> = []
    /// The set whose window is still flying into the strip; its card stays hidden until the window lands.
    private(set) var landingSetID: UUID?
    /// The set whose card the pointer is carrying.
    private(set) var draggedSetID: UUID?

    let displayTracker = StageDisplayTracker()
    let thumbnails = StageThumbnailStore()

    @ObservationIgnored private let axBridge = StageAXBridge()
    @ObservationIgnored private let parkingEngine = StageParkingEngine()
    @ObservationIgnored private let flyAnimator = StageFlyAnimator()
    @ObservationIgnored private let dragOverlay = StageDragOverlay()
    @ObservationIgnored private var stripControllers: [StageDisplayID: StageStripController] = [:]

    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var globalMouseMonitor: Any?
    @ObservationIgnored private var localMouseMonitor: Any?
    @ObservationIgnored private var liveRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var reconcileTask: Task<Void, Never>?
    @ObservationIgnored private var tileCheckTasks: [pid_t: Task<Void, Never>] = [:]
    @ObservationIgnored private var latestWindows: [StageWindowInfo] = []
    /// When the window server first listed each window, on any Space.
    @ObservationIgnored private var firstSeen: [CGWindowID: Date] = [:]
    @ObservationIgnored private var groupRecords: [StageGroupRecord]?
    /// Once per launch: it ends by deleting the journal, which belongs to the running engine after that.
    @ObservationIgnored private var recovery: Task<Void, Never>?
    /// A scan during a restore read windows still in their corner and saved the corner as their place.
    @ObservationIgnored private var restoring: Task<Void, Never>?
    /// Runs while Accessibility is off: nothing can be arranged then, so the engine stops and waits.
    @ObservationIgnored private var accessWait: Task<Void, Never>?
    @ObservationIgnored private var lastActivity = ContinuousClock.now
    @ObservationIgnored private var lastFocusedWindowID: CGWindowID?
    @ObservationIgnored private var lastProcessNames: Set<String> = []
    @ObservationIgnored private var isDraggingWindow = false
    /// Only a drag that began on a title bar moves a window; a drag on a window edge resizes it.
    @ObservationIgnored private var titleBarPress: (windowID: CGWindowID, point: CGPoint, frame: CGRect)?
    @ObservationIgnored private var pendingWindowDrop: StageWindowDrop?
    /// Observed: the strip skips its list animation while a switch flies.
    private(set) var isTransitioning = false
    /// The last card clicked while a switch was still flying; it runs as soon as that one is done.
    @ObservationIgnored private var queuedSwitch: (setID: UUID, displayID: StageDisplayID)?
    @ObservationIgnored private var edgeRevealedDisplayIDs: Set<StageDisplayID> = []
    /// A click on the wallpaper activates Finder; that activation is not a request for Finder's set.
    @ObservationIgnored private var lastDesktopClickAt: Date = .distantPast
    @ObservationIgnored private var reconcileWindowStart: Date = .distantPast
    @ObservationIgnored private var reconcileBurstCount = 0
    /// The oldest request no pass has served yet; steady title churn must not push the pass back forever.
    @ObservationIgnored private var reconcilePendingSince: Date?
    @ObservationIgnored private var runningReconcileTask: Task<Void, Never>?
    private static let reconcileMaxWaitMilliseconds = 500
    @ObservationIgnored private var pointerOverCardsDisplayIDs: Set<StageDisplayID> = []
    @ObservationIgnored private var isFollowingOwnPointer = false
    private static let ownPointerPollInterval: Duration = .milliseconds(33)

    private init() {
        config = StageManagerPersistence.load()
        appleStageManagerActive = StageAXBridge.isAppleStageManagerEnabled
        displayTracker.onDisplaysChanged = { [weak self] _, removedIDs in
            self?.handleDisplaysChanged(removedIDs: removedIDs)
        }
    }

    // MARK: - Public Accessors

    var hasAnyEnabledDisplay: Bool {
        displayTracker.displays.contains { config.displayConfig(for: $0.id, name: $0.name).isEnabled }
    }

    func displayConfig(for display: StageConnectedDisplay) -> StageDisplayConfig {
        config.displayConfig(for: display.id, name: display.name)
    }

    func activeSet(for displayID: StageDisplayID) -> StageSet? {
        displayStates[displayID]?.activeSet
    }

    func recentSets(for displayID: StageDisplayID) -> [StageSet] {
        displayStates[displayID]?.recentSets ?? []
    }

    // MARK: - Lifecycle

    static func startTrackingIfNeeded() {
        // Windows that a crash left in a corner come back also without a license.
        guard SettingsManager.shared.isToolEnabled("stage-manager"), StageParkingEngine.needsRecovery
                || (ProPackage.allows("stage-manager") && !StageManagerPersistence.load().enabledDisplayIDs.isEmpty) else { return }
        shared.startIfNeeded()
    }

    static func disable() {
        current?.stop()
        current = nil
    }

    func startIfNeeded() {
        guard !AppRuntime.isRunningTests, !DemoMode.blocks("stage-manager.start") else { return }
        appleStageManagerActive = StageAXBridge.isAppleStageManagerEnabled
        displayTracker.refresh()
        let recovery = recovery ?? Task { await parkingEngine.recoverFromPreviousSessionIfNeeded() }
        self.recovery = recovery
        Task {
            await recovery.value
            await restoring?.value
            guard SettingsManager.shared.isToolEnabled("stage-manager"), ProPackage.allows("stage-manager"), hasAnyEnabledDisplay else {
                stop()
                return
            }
            startEngine()
        }
    }

    /// Every window is back on the desktop, so the next pass is a first pass again. With the old state kept, it took
    /// the restored windows for ones the user had brought up and left all of them on the stage.
    private func forgetStages() {
        parkingEngine.acceptsParking = false
        displayStates.removeAll()
        latestWindows = []
        firstSeen = [:]
        lastFocusedWindowID = nil
        landingSetID = nil
        queuedSwitch = nil
        endCardDrag()
        dragOverlay.hide()
    }

    private func restoreEveryWindow() {
        restoring = Task { [restoring] in
            await restoring?.value
            await parkingEngine.restoreAll()
        }
    }

    /// Accessibility was turned off. Hidden apps come back now; tucked and minimized windows come back as soon as it is
    /// on again, because macOS lets no app move them without it.
    private func stopUntilAccessible() {
        stop()
        accessWait = Task { [weak self] in
            while !StageAXBridge.isAccessibilityGranted {
                try? await Task.sleep(for: .seconds(3))
                if Task.isCancelled { return }
            }
            self?.startIfNeeded()
        }
    }

    func stop() {
        accessWait?.cancel()
        accessWait = nil
        reconcileTask?.cancel()
        reconcileTask = nil
        runningReconcileTask?.cancel()
        reconcilePendingSince = nil
        liveRefreshTask?.cancel()
        liveRefreshTask = nil
        tileCheckTasks.values.forEach { $0.cancel() }
        tileCheckTasks.removeAll()
        tearDownEventMonitors()
        axBridge.stopObserving()
        StageWindowServerEvents.shared.stop()
        displayTracker.stopObserving()
        tearDownAllStrips()
        flyAnimator.tearDownAll()
        thumbnails.clearAll()
        isRunning = false
        isPaused = false
        forgetStages()
        pausedByFullScreenDisplayIDs.removeAll()
        isDraggingWindow = false
        titleBarPress = nil
        pendingWindowDrop = nil
        dropHighlightedSetID = nil
        dropHighlightedDisplayID = nil
        edgeRevealedDisplayIDs.removeAll()
        pointerOverCardsDisplayIDs.removeAll()
        restoreEveryWindow()
    }

    func shutdownForTermination() {
        reconcileTask?.cancel()
        runningReconcileTask?.cancel()
        liveRefreshTask?.cancel()
        tearDownEventMonitors()
        axBridge.stopObserving()
        StageWindowServerEvents.shared.stop()
        displayTracker.stopObserving()
        tearDownAllStrips()
        flyAnimator.tearDownAll()
        thumbnails.clearAll()
        isRunning = false
        parkingEngine.restoreAllSynchronouslyForTermination()
    }

    func refreshStatus() {
        displayTracker.refresh()
        appleStageManagerActive = StageAXBridge.isAppleStageManagerEnabled
        if isRunning {
            scheduleReconcile(debounceMilliseconds: 40)
        }
    }

    func disableAppleStageManager() {
        StageAXBridge.disableAppleStageManager()
        appleStageManagerActive = StageAXBridge.isAppleStageManagerEnabled
    }

    // MARK: - Configuration Mutations

    func updateConfig(_ mutate: (inout StageManagerConfig) -> Void) {
        let previousEnabled = config.enabledDisplayIDs
        mutate(&config)
        config.clamped()
        StageManagerPersistence.save(config)

        let currentEnabled = config.enabledDisplayIDs
        let newlyDisabled = previousEnabled.subtracting(currentEnabled)
        for displayID in newlyDisabled {
            teardownDisplay(displayID)
            Task { await parkingEngine.restoreAll(on: displayID) }
        }

        if SettingsManager.shared.isToolEnabled("stage-manager") && hasAnyEnabledDisplay {
            if !isRunning {
                startIfNeeded()
            } else {
                updateLiveRefreshTimer()
                updateAllStripPanels()
                scheduleReconcile(debounceMilliseconds: 60)
            }
        } else if isRunning {
            stop()
        }
    }

    func toggleDisplay(_ display: StageConnectedDisplay, enabled: Bool) {
        updateConfig { cfg in
            var entry = cfg.displayConfig(for: display.id, name: display.name)
            entry.isEnabled = enabled
            cfg.displays[display.id] = entry
        }
    }

    func toggleCurrentMonitor() {
        displayTracker.refresh()
        let pointer = NSEvent.mouseLocation
        guard let target = displayTracker.display(containingAppKitPoint: pointer) ?? displayTracker.displays.first else {
            return
        }
        let currentlyOn = config.displayConfig(for: target.id, name: target.name).isEnabled
        toggleDisplay(target, enabled: !currentlyOn)
    }

    func togglePaused() {
        isPaused.toggle()
        if isPaused {
            pendingWindowDrop = nil
            reconcileTask?.cancel()
            reconcileTask = nil
            reconcilePendingSince = nil
            tearDownAllStrips()
            forgetStages()
            restoreEveryWindow()
        } else if isRunning {
            Task { [restoring] in
                await restoring?.value
                guard isRunning, !isPaused, restoring == self.restoring else { return }
                parkingEngine.acceptsParking = true
                scheduleReconcile(debounceMilliseconds: 40)
            }
        }
    }

    func pinBundleID(_ bundleID: String) {
        guard !bundleID.isEmpty else { return }
        updateConfig { cfg in
            cfg.excludedBundleIDs.removeAll { $0 == bundleID }
            if !cfg.pinnedBundleIDs.contains(bundleID) {
                cfg.pinnedBundleIDs.append(bundleID)
            }
        }
        unparkWindows(ofBundleID: bundleID)
    }

    func unpinBundleID(_ bundleID: String) {
        updateConfig { cfg in
            cfg.pinnedBundleIDs.removeAll { $0 == bundleID }
        }
    }

    func excludeBundleID(_ bundleID: String) {
        guard !bundleID.isEmpty else { return }
        updateConfig { cfg in
            cfg.pinnedBundleIDs.removeAll { $0 == bundleID }
            if !cfg.excludedBundleIDs.contains(bundleID) {
                cfg.excludedBundleIDs.append(bundleID)
            }
        }
        unparkWindows(ofBundleID: bundleID)
    }

    /// A pinned or excluded app leaves the strip, so its parked windows come back instead of staying tucked away.
    private func unparkWindows(ofBundleID bundleID: String) {
        let ids = parkingEngine.parked.values.filter { $0.bundleID == bundleID }.map(\.windowID)
        guard !ids.isEmpty else { return }
        Task { await parkingEngine.unpark(windowIDs: ids, focusLeadWindow: false) }
    }

    func unexcludeBundleID(_ bundleID: String) {
        updateConfig { cfg in
            cfg.excludedBundleIDs.removeAll { $0 == bundleID }
        }
    }

    // MARK: - Stage Actions

    /// `broughtForwardPID` is the app that came forward on its own (Cmd-Tab, a link, a Dock click); nil from the strip.
    func activateSet(setID: UUID, on displayID: StageDisplayID, broughtForwardPID: pid_t? = nil) {
        guard isRunning, !isPaused else { return }
        guard !isTransitioning else {
            // The card still flying in is not drawn yet, so a click in its slot is a double-click, not a choice.
            if broughtForwardPID == nil, setID != landingSetID { queuedSwitch = (setID, displayID) }
            return
        }
        guard var state = displayStates[displayID],
              let plan = StageManagerRules.switchToSet(setID: setID, state: &state) else { return }
        beginTransition(plan, state: state, from: stripSlot(of: setID, on: displayID), broughtForwardPID: broughtForwardPID)
    }

    func addSetToCurrentStage(setID: UUID, on displayID: StageDisplayID, droppedAt point: CGPoint? = nil) {
        guard isRunning, !isPaused, !isTransitioning else { return }
        guard var state = displayStates[displayID],
              let plan = StageManagerRules.mergeIntoActiveStage(sourceSetID: setID, state: &state) else { return }
        var slot = stripSlot(of: setID, on: displayID)
        slot?.droppedFrame = point.map(StageDragOverlay.slot(at:))
        beginTransition(plan, state: state, from: slot)
    }

    /// The pointer carries the card's picture; the card or the stage windows it would join light up.
    func dragCard(_ setID: UUID, on displayID: StageDisplayID, at stripPoint: CGPoint) {
        guard isRunning, !isPaused, !isTransitioning,
              let (display, point, drop) = cardDrop(of: setID, on: displayID, at: stripPoint) else { return endCardDrag() }
        if draggedSetID != setID { draggedSetID = setID }
        var target: UUID?
        if case .card(let id) = drop { target = id }
        highlightDrop(displayID: displayID, setID: target)
        dragOverlay.show(
            picture: recentSets(for: displayID).first { $0.id == setID }?.windowIDs.first.flatMap(thumbnails.cgImage(for:)),
            at: point, joining: drop == .stage ? stageFrames(on: displayID) : [], style: config.stripStyle,
            edge: displayConfig(for: display).stripEdge, on: display)
    }

    func dropCard(_ setID: UUID, on displayID: StageDisplayID, at stripPoint: CGPoint) {
        let drop = cardDrop(of: setID, on: displayID, at: stripPoint)
        // A drop on the stage takes off from under the pointer, so the carried picture stays until the copy is up.
        endCardDrag(keepsPicture: drop?.target == .stage)
        guard isRunning, !isPaused, !isTransitioning, let drop else { return dragOverlay.hide() }
        switch drop.target {
        case .stage:
            addSetToCurrentStage(setID: setID, on: displayID, droppedAt: drop.point)
            if !isTransitioning { dragOverlay.hide() }
        case .card(let targetID):
            guard var state = displayStates[displayID],
                  StageManagerRules.mergeCards(sourceSetID: setID, targetSetID: targetID, state: &state) else { return }
            displayStates[displayID] = state
            rememberGroups()
            updateAllStripPanels()
            scheduleReconcile(debounceMilliseconds: 150)
        case nil:
            break
        }
    }

    private func cardDrop(of setID: UUID, on displayID: StageDisplayID, at stripPoint: CGPoint)
        -> (display: StageConnectedDisplay, point: CGPoint, target: StageCardDrop?)? {
        guard let display = displayTracker.display(for: displayID), let ctrl = stripControllers[displayID],
              !pausedByFullScreenDisplayIDs.contains(displayID),
              recentSets(for: displayID).contains(where: { $0.id == setID }) else { return nil }
        let strip = ctrl.restingFrame
        let point = CGPoint(x: strip.minX + stripPoint.x, y: strip.maxY - stripPoint.y)
        return (display, point, StageManagerRules.cardDrop(
            of: setID, overCard: ctrl.card(at: point), at: point, strip: strip, visibleFrame: display.visibleFrame,
            edge: displayConfig(for: display).stripEdge))
    }

    private func endCardDrag(keepsPicture: Bool = false) {
        guard draggedSetID != nil else { return }
        draggedSetID = nil
        highlightDrop(displayID: nil, setID: nil)
        if !keepsPicture { dragOverlay.hide() }
    }

    /// The windows on stage, in AppKit coordinates.
    private func stageFrames(on displayID: StageDisplayID) -> [CGRect] {
        guard let state = displayStates[displayID], !state.isDesktopRevealed, let active = state.activeSet else { return [] }
        let primaryMaxY = StageDisplayTracker.primaryScreenMaxY
        return latestWindows
            .filter { active.contains(windowID: $0.windowID) && !parkingEngine.isParked($0.windowID) }
            .map { StageDisplayTracker.axToAppKit($0.frame, primaryMaxY: primaryMaxY) }
    }

    func toggleDesktopReveal(on displayID: StageDisplayID) {
        guard isRunning, !isPaused, !isTransitioning else { return }
        guard var state = displayStates[displayID],
              let plan = StageManagerRules.toggleDesktopReveal(state: &state) else { return }
        beginTransition(plan, state: state, from: nil)
    }

    /// The card a set sits in right now; the set leaving the stage takes this same slot.
    private func stripSlot(of setID: UUID, on displayID: StageDisplayID) -> StageStripSlot? {
        let recent = recentSets(for: displayID)
        guard let index = recent.firstIndex(where: { $0.id == setID }) else { return nil }
        return StageStripSlot(index: index, count: min(recent.count, config.maxVisibleSets),
                              isHovered: isPointerHoveringStrip(on: displayID))
    }

    /// Outside its card rows a strip lets clicks through and never sees the pointer leave, so only the cards count.
    private func isPointerHoveringStrip(on displayID: StageDisplayID) -> Bool {
        pointerOverCardsDisplayIDs.contains(displayID) && stripControllers[displayID]?.isPointerHovering == true
    }

    /// The strip keeps its cards until both copies take off; the new order is published in that same turn.
    private func beginTransition(_ plan: StageTransitionPlan, state: StageDisplayState, from slot: StageStripSlot?,
                                 broughtForwardPID: pid_t? = nil) {
        isTransitioning = true
        Task.immediate { await executeTransition(plan, state: state, incomingSlot: slot, broughtForwardPID: broughtForwardPID) }
    }

    /// On-screen normal windows, front to back.
    private static func onScreenWindowIDs() -> [CGWindowID] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return list.compactMap { info in
            (info[kCGWindowLayer as String] as? Int) == 0 ? info[kCGWindowNumber as String] as? CGWindowID : nil
        }
    }

    func cycleStageOnCurrentMonitor(forward: Bool) {
        guard isRunning, !isPaused else { return }
        let pointer = NSEvent.mouseLocation
        guard let display = displayTracker.display(containingAppKitPoint: pointer) ?? displayTracker.displays.first,
              let state = displayStates[display.id],
              let targetID = StageManagerRules.nextSetID(in: state, forward: forward) else { return }
        activateSet(setID: targetID, on: display.id)
    }

    func refreshThumbnailsOnHover(for set: StageSet) {
        guard PermissionCenter.canCaptureScreen, !isTransitioning else { return }
        var ids = Array(set.windowIDs.prefix(StageStripLook.maxStackedWindows))
        if let active = activeSet(for: set.displayID)?.windowIDs.first, !ids.contains(active) {
            ids.insert(active, at: 0)
        }
        Task { await thumbnails.captureBatch(windowIDs: ids) }
    }

    // MARK: - Internal Engine Startup

    private func startEngine() {
        guard !isRunning else { return }
        isRunning = true
        parkingEngine.acceptsParking = true
        displayTracker.startObserving()
        installWorkspaceObservers()
        installMouseMonitors()
        axBridge.startObserving { [weak self] event in
            self?.handleAXEvent(event)
        }
        StageWindowServerEvents.shared.start { [weak self] destroyed in
            destroyed.forEach(StageAXWindowCache.shared.remove(windowID:))
            self?.handleWindowServerEvent()
        }
        updateLiveRefreshTimer()
        scheduleReconcile(debounceMilliseconds: 80)
        LogManager.shared.info("Window Control started for \(config.enabledDisplayIDs.count) display(s)", source: "Window Control")
    }

    private func installWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        let activated = nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor [weak self] in
                StageWindowServerEvents.shared.wakeWaiters()
                guard let self, let app else { return }
                await self.handleAppActivated(app)
            }
        }
        let launched = nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleReconcile(debounceMilliseconds: 180)
            }
        }
        let terminated = nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor [weak self] in
                guard let self, let app else { return }
                self.axBridge.detachObserver(for: app.processIdentifier)
                self.scheduleReconcile(debounceMilliseconds: 100)
            }
        }
        let spaceChanged = nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleReconcile(debounceMilliseconds: 140)
            }
        }
        let woke = nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.displayTracker.refresh()
                self?.scheduleReconcile(debounceMilliseconds: 350)
            }
        }
        workspaceObservers = [activated, launched, terminated, spaceChanged, woke]
    }

    private func installMouseMonitors() {
        guard globalMouseMonitor == nil else { return }
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp, .leftMouseDown]
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleMouseEvent(event)
            }
        }
        // The global monitor never sees events sent to MacPowerToys' own windows.
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            // A card click already has its target. Skip the synchronous desktop and title-bar queries.
            if event.type == .leftMouseDown, event.window is StageStripWindow { return event }
            Task { @MainActor [weak self] in
                self?.handleMouseEvent(event)
            }
            return event
        }
    }

    /// Pointer moves over our own windows may reach neither monitor.
    private func followPointerWhileActive() {
        guard !isFollowingOwnPointer else { return }
        isFollowingOwnPointer = true
        Task { [weak self] in
            while let self, self.isRunning, NSApp.isActive, !self.isPaused {
                if NSEvent.pressedMouseButtons & 1 == 0 { self.updateEdgeHover(at: NSEvent.mouseLocation) }
                try? await Task.sleep(for: Self.ownPointerPollInterval)
            }
            self?.isFollowingOwnPointer = false
        }
    }

    private func tearDownEventMonitors() {
        let nc = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { nc.removeObserver($0) }
        workspaceObservers.removeAll()
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
    }

    private func updateLiveRefreshTimer() {
        liveRefreshTask?.cancel()
        liveRefreshTask = nil
        guard isRunning, config.liveThumbnails, PermissionCenter.canCaptureScreen else { return }
        liveRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                // A capture landing mid-switch redraws every card while the copies fly.
                guard let self, !Task.isCancelled, self.isRunning, !self.isPaused, !self.isTransitioning else { continue }
                let visibleStripWindowIDs = self.displayTracker.displays.flatMap { display -> [CGWindowID] in
                    guard !self.pausedByFullScreenDisplayIDs.contains(display.id),
                          let ctrl = self.stripControllers[display.id],
                          !ctrl.isHiddenOffEdge else { return [] }
                    return self.recentSets(for: display.id)
                        .prefix(self.config.maxVisibleSets)
                        .compactMap { $0.windowIDs.first }
                }
                if !visibleStripWindowIDs.isEmpty {
                    await self.thumbnails.captureBatch(windowIDs: visibleStripWindowIDs)
                }
            }
        }
    }

    // MARK: - Event Handlers

    private func handleAXEvent(_ event: StageAXEvent) {
        guard isRunning, !isPaused, !isTransitioning, !isDraggingWindow else { return }
        switch event {
        case .focusedWindowChanged, .windowCreated, .windowDestroyed, .windowMinimizedChanged:
            scheduleReconcile(debounceMilliseconds: 90)
        case .windowMoved(let pid), .windowResized(let pid):
            scheduleReconcile(debounceMilliseconds: 160)
            scheduleTileCheck(pid: pid)
        case .titleChanged:
            scheduleReconcile(debounceMilliseconds: 220)
        }
    }

    /// The window server already settled the order or the close, so there is nothing left to wait out.
    private func handleWindowServerEvent() {
        guard isRunning, !isPaused, !isTransitioning, !isDraggingWindow else { return }
        scheduleReconcile(debounceMilliseconds: 0)
    }

    /// Crucial multi-monitor invariant: inspects AXFocusedWindow before touching any managed display.
    /// Clicking Chrome on Monitor 2 (unmanaged) leaves Monitor 1 (managed) completely undisturbed!
    private func handleAppActivated(_ app: NSRunningApplication) async {
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier { followPointerWhileActive() }
        guard isRunning, !isPaused, !isTransitioning else { return }
        let bundleID = app.bundleIdentifier ?? ""
        guard StageManagerRules.canManage(pid: app.processIdentifier, bundleID: bundleID) else { return }
        // Bringing Finder's set on stage here raced the desktop reveal, which then parked Finder again.
        if bundleID == StageManagerRules.finderBundleID && Date().timeIntervalSince(lastDesktopClickAt) < 1 { return }

        // Check if this app has a focused window on an unmanaged display — if so, do NOTHING to managed displays.
        let focused = await StageAXBridge.focusedWindow(for: app.processIdentifier)
        guard !isDraggingWindow, !isTransitioning, pendingWindowDrop == nil else { return }
        if let focused, let displayID = displayTracker.displayID(forAXFrame: focused.frame) {
            let dispName = displayTracker.display(for: displayID)?.name ?? ""
            if !config.displayConfig(for: displayID, name: dispName).isEnabled {
                return
            }
            if let state = displayStates[displayID],
               let matchingSet = state.sets.first(where: { $0.contains(windowID: focused.windowID) }) {
                if state.activeSetID != matchingSet.id || state.isDesktopRevealed {
                    activateSet(setID: matchingSet.id, on: displayID, broughtForwardPID: app.processIdentifier)
                }
                return
            }
        }

        // If user Cmd+Tabbed or Spotlight-activated an app that is currently parked in a managed strip,
        // bring its stage set onto that managed display!
        for display in displayTracker.displays {
            guard config.displayConfig(for: display.id, name: display.name).isEnabled,
                  !pausedByFullScreenDisplayIDs.contains(display.id),
                  let state = displayStates[display.id] else { continue }
            if let parkedSet = state.recentSets.filter({ $0.contains(bundleID: bundleID) })
                .max(by: { $0.lastActiveAt < $1.lastActiveAt }) {
                activateSet(setID: parkedSet.id, on: display.id, broughtForwardPID: app.processIdentifier)
                return
            }
        }

        scheduleReconcile(debounceMilliseconds: 100)
    }

    private func handleMouseEvent(_ event: NSEvent) {
        guard isRunning, !isPaused else { return }

        var eventPoint: CGPoint {
            guard let location = event.cgEvent?.location else { return NSEvent.mouseLocation }
            return CGPoint(x: location.x, y: StageDisplayTracker.primaryScreenMaxY - location.y)
        }
        switch event.type {
        case .mouseMoved:
            // Unthrottled: a skipped last move leaves a click on a card falling through to the window below.
            updateEdgeHover(at: NSEvent.mouseLocation)

        case .leftMouseDragged:
            isDraggingWindow = true
            if titleBarPress != nil { updateDragDropHighlight(at: eventPoint) }

        case .leftMouseUp:
            endMouseDrag(at: eventPoint)

        case .leftMouseDown:
            let point = eventPoint
            let pressedWindow = titleBarWindow(at: point)
            titleBarPress = pressedWindow.map { ($0.id, point, $0.frame) }
            if pressedWindow != nil { waitForDrop() }
            if event.clickCount == 2, let pressedWindow {
                fitZoomedWindowBesideStrip((pressedWindow.id, pressedWindow.pid), pressedAt: point)
            }
            handlePotentialDesktopClick(at: point)

        default:
            break
        }
    }

    private func updateEdgeHover(at point: CGPoint) {
        if refreshPointerState(at: point) { updateAllStripPanels() }
    }

    private func refreshPointerState(at point: CGPoint) -> Bool {
        var changed = false
        for display in displayTracker.displays {
            let cfg = config.displayConfig(for: display.id, name: display.name)
            guard cfg.isEnabled, !pausedByFullScreenDisplayIDs.contains(display.id) else { continue }
            let inEdge = display.edgeTriggerRect(edge: cfg.stripEdge).contains(point)
            let cardRows = StageStripController.cardRowsFrame(
                in: display.stripPanelFrame(edge: cfg.stripEdge),
                visibleCount: min(recentSets(for: display.id).count, config.maxVisibleSets))
            let overCards = cardRows.contains(point)
            let wasRevealed = edgeRevealedDisplayIDs.contains(display.id)
            let nowRevealed = inEdge || (wasRevealed && overCards)
            if nowRevealed != wasRevealed {
                if nowRevealed { edgeRevealedDisplayIDs.insert(display.id) }
                else { edgeRevealedDisplayIDs.remove(display.id) }
                changed = true
            }
            if overCards != pointerOverCardsDisplayIDs.contains(display.id) {
                if overCards { pointerOverCardsDisplayIDs.insert(display.id) }
                else { pointerOverCardsDisplayIDs.remove(display.id) }
                changed = true
            }
        }
        return changed
    }

    /// Nothing reacts until the button comes up; then the drop is handled as one change.
    private func waitForDrop() {
        guard !isDraggingWindow else { return }
        isDraggingWindow = true
        Task { [weak self] in
            while NSEvent.pressedMouseButtons & 1 != 0 {
                guard let self, self.isDraggingWindow else { return }
                let point = NSEvent.mouseLocation
                if let press = self.titleBarPress, point != press.point, !self.isPaused {
                    self.updateDragDropHighlight(at: point)
                }
                try? await Task.sleep(for: Self.ownPointerPollInterval)
            }
            guard let self, self.isDraggingWindow else { return }
            self.endMouseDrag(at: NSEvent.mouseLocation)
        }
    }

    /// Cards take precedence. Else hit-test immediately below the dragged window while the order is still live.
    private func endMouseDrag(at point: CGPoint) {
        let wasDragging = isDraggingWindow
        let press = titleBarPress
        isDraggingWindow = false
        titleBarPress = nil
        highlightDrop(displayID: nil, setID: nil)
        // SwiftUI ends no gesture whose card went away; a carried card taking off belongs to its flight.
        if !isTransitioning {
            endCardDrag()
            dragOverlay.hide()
        }
        guard wasDragging, !isPaused, !isTransitioning else { return }
        guard let press, point != press.point else {
            scheduleReconcile(debounceMilliseconds: 120)
            return
        }
        let strip = stripDrop(at: point)
        if strip?.setID == nil, let target = stageWindow(at: point, below: press.windowID)?.windowID {
            pendingWindowDrop = StageWindowDrop(windowID: press.windowID, originalFrame: press.frame, targetID: target)
            scheduleReconcile(debounceMilliseconds: 0)
            return
        }
        guard let drop = strip, let index = latestWindows.firstIndex(where: { $0.windowID == press.windowID }),
              var state = displayStates[drop.displayID] else {
            scheduleReconcile(debounceMilliseconds: 120)
            return
        }
        // A window from another display joins this one, so its place to come back to is here too.
        if latestWindows[index].displayID != drop.displayID,
           let source = displayTracker.display(for: latestWindows[index].displayID),
           let target = displayTracker.display(for: drop.displayID) {
            let home = StageWindowLayout.moved(latestWindows[index].frame, from: source.axVisibleFrame, to: target.axVisibleFrame)
            latestWindows[index] = latestWindows[index].moved(to: home, on: drop.displayID)
        }
        let window = latestWindows[index]
        let plan: StageTransitionPlan?
        if let target = drop.setID {
            plan = StageManagerRules.moveWindowToCard(windowID: press.windowID, targetSetID: target,
                                                      windows: latestWindows, state: &state)
        } else {
            plan = StageManagerRules.sendWindowToStrip(windowID: press.windowID, windowInfo: window, state: &state)
        }
        if let plan { beginTransition(plan, state: state, from: nil) }
        else { scheduleReconcile(debounceMilliseconds: 120) }
    }

    /// The window whose title bar is under the press. Only the window the press lands on decides: a press on the
    /// raised strip over a title bar is a strip press, not a window drag that would send the front window away.
    private func titleBarWindow(at appKitPoint: CGPoint) -> (id: CGWindowID, pid: pid_t, frame: CGRect)? {
        let point = CGPoint(x: appKitPoint.x, y: StageDisplayTracker.primaryScreenMaxY - appKitPoint.y)
        guard let info = Self.pressedWindowInfo(at: appKitPoint),
              (info[kCGWindowLayer as String] as? Int) == 0,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds),
              StageManagerRules.isTitleBarPress(point, windowFrame: frame),
              let id = info[kCGWindowNumber as String] as? CGWindowID,
              let pid = info[kCGWindowOwnerPID as String] as? pid_t,
              StageAXBridge.canAccess(pid: pid) else { return nil }
        return (id, pid, frame)
    }

    /// The CGWindowList entry of the window a press at this point lands on, in any app.
    private static func pressedWindowInfo(at appKitPoint: CGPoint) -> [String: Any]? {
        let number = NSWindow.windowNumber(at: appKitPoint, belowWindowWithWindowNumber: 0)
        return StageManagerRules.windowServerID(windowNumber: number).flatMap(windowInfo)
    }

    private static func windowInfo(_ id: CGWindowID) -> [String: Any]? {
        (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first
    }

    /// Like macOS, a title-bar double-click zooms a window beside the strip, not under it. A window the user
    /// drags or resizes over the strip stays where they put it.
    private func fitZoomedWindowBesideStrip(_ window: (id: CGWindowID, pid: pid_t), pressedAt point: CGPoint) {
        guard let display = displayTracker.display(containingAppKitPoint: point) else { return }
        let cfg = config.displayConfig(for: display.id, name: display.name)
        guard cfg.isEnabled, cfg.autoHide != .alwaysHide else { return }
        Task { [weak self] in
            try? await Task.sleep(for: StageStripLook.zoomSettleDelay)
            guard let self, let zoomed = await StageAXBridge.focusedWindow(for: window.pid),
                  zoomed.windowID == window.id else { return }
            let stripFrame = display.axStripFrame(edge: cfg.stripEdge)
            guard StageManagerRules.isZoomedOverStrip(zoomed.frame, visibleFrame: display.axVisibleFrame,
                                                      stripFrame: stripFrame) else { return }
            let fitted = self.reservedFrame(for: zoomed.frame, on: display, cfg: cfg)
            _ = await StageAXBridge.setWindowFrame(pid: window.pid, windowID: window.id, frame: fitted)
        }
    }

    private func stripDrop(at point: CGPoint) -> (displayID: StageDisplayID, setID: UUID?)? {
        for display in displayTracker.displays {
            let cfg = config.displayConfig(for: display.id, name: display.name)
            guard cfg.isEnabled, !pausedByFullScreenDisplayIDs.contains(display.id) else { continue }
            let stripZone = display.stripPanelFrame(edge: cfg.stripEdge)
            if stripZone.contains(point) {
                return (display.id, stripControllers[display.id]?.card(at: point))
            }
        }
        return nil
    }

    private func updateDragDropHighlight(at point: CGPoint) {
        guard let press = titleBarPress else { return }
        let drop = stripDrop(at: point)
        highlightDrop(displayID: drop?.displayID, setID: drop?.setID)
        // The same checks the drop itself passes: a window already in the group, or a dragged tab, joins nothing.
        guard drop?.setID == nil, let (display, target) = stageWindow(at: point, below: press.windowID),
              let set = displayStates[display.id]?.sets.first(where: { $0.contains(windowID: target) }),
              !set.contains(windowID: press.windowID), latestWindows.contains(where: { $0.windowID == press.windowID }),
              let bounds = Self.windowInfo(press.windowID)?[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds),
              frame.origin != press.frame.origin, frame.size == press.frame.size else { return dragOverlay.hide() }
        dragOverlay.show(picture: nil, at: point, joining: stageFrames(on: display.id), behind: press.windowID,
                         style: config.stripStyle, edge: displayConfig(for: display).stripEdge, on: display)
    }

    private func highlightDrop(displayID: StageDisplayID?, setID: UUID?) {
        if dropHighlightedSetID != setID { dropHighlightedSetID = setID }
        if dropHighlightedDisplayID != displayID {
            dropHighlightedDisplayID = displayID
            updateAllStripPanels()
        }
    }

    /// The managed window on stage right under the dragged one.
    private func stageWindow(at point: CGPoint, below windowID: CGWindowID)
        -> (display: StageConnectedDisplay, windowID: CGWindowID)? {
        guard let display = displayTracker.display(containingAppKitPoint: point), display.visibleFrame.contains(point),
              let state = displayStates[display.id], !pausedByFullScreenDisplayIDs.contains(display.id),
              let target = StageManagerRules.windowServerID(windowNumber:
                  NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: Int(windowID))),
              state.sets.contains(where: { $0.contains(windowID: target) }), !parkingEngine.isParked(target)
        else { return nil }
        return (display, target)
    }

    private func handlePotentialDesktopClick(at appKitPoint: CGPoint) {
        // The menu bar and the Dock sit outside the visible frame and are never the wallpaper.
        guard let display = displayTracker.displays.first(where: { $0.visibleFrame.contains(appKitPoint) }) else { return }
        let cfg = config.displayConfig(for: display.id, name: display.name)
        guard cfg.isEnabled, !pausedByFullScreenDisplayIDs.contains(display.id) else { return }
        // A press on the strip's cards hits the strip; one in the column around them reaches the wallpaper.
        guard Self.isDesktopPress(at: appKitPoint) else { return }
        lastDesktopClickAt = Date()
        guard config.clickDesktopToShowDesktop else { return }
        // Delay slightly so Finder's desktop activation settles cleanly, then confirm Finder is frontmost.
        Task {
            try? await Task.sleep(for: .milliseconds(60))
            guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" else { return }
            toggleDesktopReveal(on: display.id)
        }
    }

    /// Whether a press at this point lands on the desktop itself: the window it hits is Finder's desktop or the
    /// wallpaper, not an app window, a menu, a status item panel or the Dock.
    private static func isDesktopPress(at appKitPoint: CGPoint) -> Bool {
        guard let layer = pressedWindowInfo(at: appKitPoint)?[kCGWindowLayer as String] as? Int else { return false }
        return layer <= Int(CGWindowLevelForKey(.desktopIconWindow))
    }

    private func handleDisplaysChanged(removedIDs: Set<StageDisplayID>) {
        for removed in removedIDs {
            teardownDisplay(removed)
            Task { await parkingEngine.restoreAll(on: removed) }
        }
        if isRunning {
            updateAllStripPanels()
            scheduleReconcile(debounceMilliseconds: 350)
        }
    }

    // MARK: - Reconciliation & Transitions

    private func scheduleReconcile(debounceMilliseconds: Int) {
        guard isRunning, !isPaused else { return }
        lastActivity = .now
        let now = Date()
        if now.timeIntervalSince(reconcileWindowStart) > 1.0 {
            reconcileWindowStart = now
            reconcileBurstCount = 1
        } else {
            reconcileBurstCount += 1
        }
        // Circuit-breaker: if a noisy external app floods AX events (>15/sec), coalesce cleanly for 500 ms.
        let requestedMs = reconcileBurstCount > 15 ? max(debounceMilliseconds, 500) : debounceMilliseconds
        let pendingSince = reconcilePendingSince ?? now
        reconcilePendingSince = pendingSince
        let delayMs = Self.reconcileDelayMilliseconds(requested: requestedMs,
                                                      pendingMilliseconds: Int(now.timeIntervalSince(pendingSince) * 1000))
        queueReconcile(after: .milliseconds(delayMs), fallback: false)
    }

    private func queueReconcile(after delay: Duration, fallback: Bool) {
        // Only a waiting pass is replaced; a pass already scanning finishes, so churn cannot throw every scan away.
        reconcileTask?.cancel()
        reconcileTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await self?.runningReconcileTask?.value
            guard let self, !Task.isCancelled else { return }
            self.reconcilePendingSince = nil
            self.runningReconcileTask = self.reconcileTask
            self.reconcileTask = nil
            await self.reconcileNow(fallback: fallback)
            guard !Task.isCancelled, self.isRunning, !self.isPaused, self.hasAnyEnabledDisplay,
                  self.reconcileTask == nil else { return }
            let next = StageManagerRules.rescanDelay(sinceActivity: self.lastActivity.duration(to: .now))
            self.queueReconcile(after: next, fallback: true)
        }
    }

    /// A request waits its own debounce, but never past the max wait since the oldest unserved request.
    static func reconcileDelayMilliseconds(requested: Int, pendingMilliseconds: Int) -> Int {
        min(requested, max(0, reconcileMaxWaitMilliseconds - pendingMilliseconds))
    }

    private func reconcileNow(fallback: Bool) async {
        guard isRunning, !isPaused, parkingEngine.acceptsParking, !isTransitioning, hasAnyEnabledDisplay else { return }
        defer { if !isRunning || isPaused { forgetStages() } }
        if isDraggingWindow {
            if NSEvent.pressedMouseButtons & 1 == 0 { endMouseDrag(at: NSEvent.mouseLocation) }
            return
        }
        // A window that moves while the button is down is mid-drag, even when no drag event reached the monitor.
        // Reconciled there, a window dragged in from another display parked the stage under the pointer and jumped.
        if NSEvent.pressedMouseButtons & 1 != 0 {
            waitForDrop()
            return
        }
        guard StageAXBridge.isAccessibilityGranted else {
            stopUntilAccessible()
            return
        }

        let running = NSWorkspace.shared.runningApplications
        let runningRegular = running.filter { $0.activationPolicy == .regular }
        let appSpecs: [(pid: pid_t, bundleID: String, appName: String)] = runningRegular.compactMap { app in
            guard let bundleID = app.bundleIdentifier else { return nil }
            axBridge.attachObserver(for: app)
            return (app.processIdentifier, bundleID, app.localizedName ?? bundleID)
        }
        let processNames = Set(running.compactMap { $0.executableURL?.lastPathComponent })

        let drop = pendingWindowDrop
        let (snapshots, focusedWindowID, owners) = await StageAXBridge.snapshotWindows(
            apps: appSpecs, frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier
        )
        guard !Task.isCancelled, isRunning, !isPaused, !isTransitioning, !isDraggingWindow,
              pendingWindowDrop == drop else { return }
        if NSEvent.pressedMouseButtons & 1 != 0 {
            waitForDrop()
            return
        }

        pendingWindowDrop = nil
        // Map snapshots onto connected displays (preserving parked records' original displayID).
        var mapped: [StageWindowInfo] = []
        for snap in snapshots {
            let displayID: StageDisplayID
            if let parkedRecord = parkingEngine.parkedRecord(for: snap.windowID) {
                displayID = parkedRecord.displayID
            } else if let resolved = displayTracker.displayID(forAXFrame: snap.frame) {
                displayID = resolved
            } else {
                continue
            }
            mapped.append(StageWindowInfo(
                windowID: snap.windowID,
                pid: snap.pid,
                bundleID: snap.bundleID,
                appName: snap.appName,
                title: snap.title,
                frame: snap.frame,
                displayID: displayID,
                isMinimized: snap.isMinimized,
                isStandard: snap.isStandard,
                isFullScreen: snap.isFullScreen
            ))
        }

        let now = Date()
        // On the first pass every window was open already.
        let unseen = firstSeen.isEmpty ? .distantPast : now
        firstSeen = Dictionary(uniqueKeysWithValues: owners.keys.map { ($0, firstSeen[$0] ?? unseen) })
        let parkedIDs = parkingEngine.parkedWindowIDs
        StageManagerRules.keepParkedWindows(in: &mapped, previous: latestWindows, parked: parkedIDs, owners: owners)
        let windowsChanged = focusedWindowID != lastFocusedWindowID || Set(mapped) != Set(latestWindows)
        if fallback && drop == nil && !windowsChanged && processNames == lastProcessNames { return }
        if windowsChanged { lastActivity = .now }
        lastFocusedWindowID = focusedWindowID
        lastProcessNames = processNames
        let livingIDs = Set(mapped.map(\.windowID))
        // A new window can get its real size and subrole a scan after it gets its ID.
        let newWindowIDs = livingIDs.subtracting(latestWindows.lazy.filter(\.hasManagedShape).map(\.windowID))
        let openedWindowIDs = StageManagerRules.justOpened(newWindowIDs, previous: latestWindows, firstSeen: firstSeen, now: now)
        latestWindows = mapped
        StageWindowServerEvents.shared.watch(livingIDs)
        if groupRecords == nil { groupRecords = await StageGroupStore.load() }
        let runningPIDs = Set(runningRegular.map(\.processIdentifier))
        parkingEngine.pruneClosed(livingWindowIDs: livingIDs, runningPIDs: runningPIDs)
        thumbnails.prune(keeping: livingIDs)

        var newPausedDisplays = Set<StageDisplayID>()
        var captureCandidates: [CGWindowID] = []
        var handoffs: [(plan: StageTransitionPlan, state: StageDisplayState)] = []

        for display in displayTracker.displays {
            let cfg = config.displayConfig(for: display.id, name: display.name)
            guard cfg.isEnabled else {
                teardownDisplay(display.id)
                continue
            }

            let windowsOnDisplay = mapped.filter { $0.displayID == display.id }
            if config.autoPauseForFullScreenAndGames &&
                StageManagerRules.isFullScreenOrGameActive(
                    windowsOnDisplay: windowsOnDisplay,
                    displayFrame: display.axFrame,
                    runningProcessNames: processNames
                ) {
                newPausedDisplays.insert(display.id)
                stripControllers[display.id]?.hideCompletely()
                continue
            }

            let previousState = displayStates[display.id]
            let previousActiveWindowIDs = previousState.map {
                Set($0.isDesktopRevealed ? [] : ($0.activeSet?.windowIDs ?? []))
            }
            var state = previousState ?? StageDisplayState(displayID: display.id)
            StageManagerRules.reconcile(
                windows: mapped,
                focusedWindowID: focusedWindowID,
                displayID: display.id,
                config: config,
                ourParkedWindowIDs: parkingEngine.parkedWindowIDs,
                state: &state,
                drop: drop
            )
            let restored = StageGroupMemory.restore(records: groupRecords ?? [], state: &state, windows: mapped,
                                                    newWindowIDs: newWindowIDs, groupingMode: config.groupingMode)
            let shouldBeParked = StageManagerRules.windowsToAutoPark(
                state: state,
                previousActiveWindowIDs: previousActiveWindowIDs,
                newWindowIDs: openedWindowIDs,
                parkedWindowIDs: parkingEngine.parkedWindowIDs,
                frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                windows: mapped
            )
            // The set that was on stage flies to the strip like a switch; parked in place it vanished in one frame.
            // Its card stays hidden from this same turn until the copy lands.
            let handoff = handoffs.isEmpty && !isTransitioning
                ? StageManagerRules.focusHandoff(previous: previousState, current: state, parking: shouldBeParked) : nil
            if let handoff {
                landingSetID = handoff.outgoingSet?.id
                handoffs.append((handoff, state))
            }
            displayStates[display.id] = state
            await applyRestoredGroups(restored, state: state, windows: &mapped)

            if handoff == nil {
                await parkNow(shouldBeParked, windows: mapped, on: display, cfg: cfg)
            }

            // Queue thumbnail capture for any recent set still missing a snapshot.
            for recent in state.recentSets.prefix(config.maxVisibleSets) {
                if let lead = recent.windowIDs.first, thumbnails.image(for: lead) == nil {
                    captureCandidates.append(lead)
                }
            }
            // Keep both leads ready for the next click, including the first switch after launch.
            if !state.isDesktopRevealed, let active = state.activeSet {
                captureCandidates += active.windowIDs.prefix(StageStripLook.maxStackedWindows)
                    .filter { thumbnails.image(for: $0) == nil }
            }
        }

        if pausedByFullScreenDisplayIDs != newPausedDisplays { pausedByFullScreenDisplayIDs = newPausedDisplays }
        rememberGroups()
        updateAllStripPanels()

        if !captureCandidates.isEmpty {
            await thumbnails.captureBatch(windowIDs: captureCandidates)
        }
        for (plan, state) in handoffs {
            if !isTransitioning {
                beginTransition(plan, state: state, from: nil)
                continue
            }
            // A switch began meanwhile and owns the strip now; this set's windows are parked in place as before.
            if landingSetID == plan.outgoingSet?.id { landingSetID = nil }
            guard let display = displayTracker.display(for: plan.displayID) else { continue }
            await parkNow(plan.parkWindowIDs, windows: latestWindows, on: display,
                          cfg: config.displayConfig(for: display.id, name: display.name))
        }
    }

    private func parkNow(_ windowIDs: [CGWindowID], windows: [StageWindowInfo], on display: StageConnectedDisplay,
                         cfg: StageDisplayConfig) async {
        guard !windowIDs.isEmpty else { return }
        let toParkInfos = windows.filter { windowIDs.contains($0.windowID) }
        await thumbnails.captureBatch(windowIDs: windowIDs)
        let methods = StageManagerRules.parkingMethods(
            for: toParkInfos,
            allWindows: windows,
            sets: displayStates[display.id]?.sets ?? [],
            targetDisplayFrame: display.axFrame,
            allDisplayFrames: displayTracker.displays.map(\.axFrame),
            stripEdge: cfg.stripEdge,
            fallback: config.multiMonitorFallback
        )
        await parkingEngine.park(windows: toParkInfos, methods: methods, displayID: display.id)
    }

    private func executeTransition(_ plan: StageTransitionPlan, state: StageDisplayState, incomingSlot: StageStripSlot?,
                                   broughtForwardPID: pid_t?) async {
        defer {
            isTransitioning = false
            if !isRunning || isPaused { forgetStages() }
            rememberGroups()
            updateAllStripPanels()
            scheduleReconcile(debounceMilliseconds: 150)
            dragOverlay.hide()
            if let next = queuedSwitch {
                queuedSwitch = nil
                activateSet(setID: next.setID, on: next.displayID)
            }
        }
        guard let display = displayTracker.display(for: plan.displayID) else {
            displayStates[plan.displayID] = state
            return
        }
        let cfg = config.displayConfig(for: display.id, name: display.name)
        let byID = Dictionary(uniqueKeysWithValues: latestWindows.map { ($0.windowID, $0) })
        // Re-parking a tucked sibling can replace its saved restore method with an app-wide hide.
        let parkIDs = plan.windowsToPark(excluding: parkingEngine.parkedWindowIDs)
        // A window dropped onto an existing card joins its stack without switching either stage.
        if plan.outgoingSet == nil, plan.incomingSet == nil {
            await parkNow(parkIDs, windows: latestWindows, on: display, cfg: cfg)
            displayStates[plan.displayID] = state
            return
        }

        let meter = StageSwitchMeter()
        let primaryMaxY = StageDisplayTracker.primaryScreenMaxY
        let stripCtrl = stripController(for: display.id)
        let flyTime = SamMotion.reducesMotion ? StageStripLook.reducedFlyDuration : StageStripLook.flyDuration
        let style = config.stripStyle
        let reservesSpace = cfg.reserveStripSpace && cfg.autoHide == .alwaysShow
        let incomingLeadID = plan.showWindowIDs.first
        let outgoingLeadID = plan.outgoingSet?.windowIDs.first
        let incomingFlies = StageManagerRules.incomingFlies(showWindowIDs: plan.showWindowIDs,
                                                            broughtForwardPID: broughtForwardPID,
                                                            parked: parkingEngine.parked)
        var landingCopy: CALayer?
        var landingFrame: CGRect?
        var flightImages: [CGWindowID: CGImage] = [:]
        let cached = incomingFlies ? incomingLeadID.flatMap { thumbnails.cgImage(for: $0) } : nil
        if let id = incomingLeadID, incomingFlies {
            if let record = parkingEngine.parkedRecord(for: id) {
                let frame = CGRect(origin: record.originalFrame.origin, size: byID[id]?.frame.size ?? record.originalFrame.size)
                landingFrame = reservesSpace ? reservedFrame(for: frame, on: display, cfg: cfg) : frame
            } else {
                landingFrame = byID[id]?.frame
            }
        }
        if cached == nil {
            let missing = [landingFrame == nil ? nil : incomingLeadID, outgoingLeadID]
                .compactMap { $0 }.filter { thumbnails.image(for: $0) == nil }
            flightImages = await thumbnails.flightImages(windowIDs: missing)
            meter.mark("cold capture ready")
        }
        // An incoming window already shown (Cmd-Tab) stays in front; the outgoing copy passes behind it.
        let shownIncoming = incomingFlies ? nil
            : StageManagerRules.backmostShown(plan.incomingSet?.windowIDs ?? [], onScreen: Self.onScreenWindowIDs())

        // Publish the new order and hide the landing card in the same turn the copies take off.
        if let outgoingLeadID, let picture = flightImages[outgoingLeadID] {
            thumbnails.adopt(picture, for: outgoingLeadID)
        }
        landingSetID = plan.outgoingSet?.id
        displayStates[plan.displayID] = state
        // A strip hidden under the leaving window (or empty until now) comes in while the copy flies to it.
        updateAllStripPanels()
        let recentList = recentSets(for: display.id)
        let visibleCount = max(1, min(recentList.count, config.maxVisibleSets))
        let flightStart = ContinuousClock.now
        let flightEnd = flightStart + .seconds(flyTime)
        let elapsed = { Int((ContinuousClock.now - flightStart) / .milliseconds(1)) }
        Self.logSwitch("flight start: incoming flies \(incomingFlies), brought forward pid \(broughtForwardPID.map(String.init) ?? "none"), outgoing copy \(shownIncoming.map { "behind window \($0)" } ?? "on top")")

        if let incomingLeadID, let landingFrame,
           let image = cached ?? flightImages[incomingLeadID] ?? thumbnails.cgImage(for: incomingLeadID) {
            let slot = incomingSlot ?? StageStripSlot(index: 0, count: visibleCount, isHovered: false)
            landingCopy = flyAnimator.animate(
                image: image,
                stageFrame: StageDisplayTracker.axToAppKit(landingFrame, primaryMaxY: primaryMaxY),
                stripSlot: slot.droppedFrame
                    ?? stripCtrl.cardAppKitFrame(at: slot.index, visibleCount: slot.count, edge: cfg.stripEdge),
                isHovered: slot.isHovered || slot.droppedFrame != nil, style: style, on: display, edge: cfg.stripEdge,
                isEnteringStrip: false, appIcon: plan.incomingSet.map { StageAppIconCache.icon(for: $0.primaryBundleID) },
                holdsAtEnd: true
            )
        }
        meter.mark(cached == nil ? "cold takeoff" : "cached takeoff")

        // An evicted outgoing picture must be taken before hiding its window. The clicked card is already flying.
        if cached != nil, let outgoingLeadID, thumbnails.image(for: outgoingLeadID) == nil {
            stripCtrl.drawNow()
            await thumbnails.captureBatch(windowIDs: [outgoingLeadID])
        }
        if let outgoing = plan.outgoingSet,
           let leadID = outgoing.windowIDs.first,
           let leadInfo = byID[leadID],
           let snapshot = flightImages[leadID] ?? thumbnails.cgImage(for: leadID) {
            let slotIndex = StageManagerRules.landingSlot(of: outgoing.id, in: recentList)
            flyAnimator.animate(
                image: snapshot,
                stageFrame: StageDisplayTracker.axToAppKit(leadInfo.frame, primaryMaxY: primaryMaxY),
                stripSlot: stripCtrl.cardAppKitFrame(at: slotIndex, visibleCount: visibleCount, edge: cfg.stripEdge),
                isHovered: false, style: style, on: display, edge: cfg.stripEdge, isEnteringStrip: true,
                appIcon: StageAppIconCache.icon(for: outgoing.primaryBundleID),
                behind: shownIncoming,
                onLanded: { [weak self, landingID = outgoing.id] in
                    guard let self, landingSetID == landingID else { return }
                    landingSetID = nil
                    stripCtrl.drawNow()
                    // The strip may follow its auto-hide again now that the card is drawn.
                    updateAllStripPanels()
                    Self.logSwitch("card shown, outgoing copy released with its shadow at \(elapsed()) ms")
                }
            )
        } else {
            landingSetID = nil
        }
        stripCtrl.drawNow()
        dragOverlay.hide()
        CATransaction.flush()

        // Only the parked window's live geometry is required before reveal. A slow screenshot must never hold it up.
        var refresh: Task<Void, Never>?
        let preparation = Task.immediate {
            if let id = incomingLeadID, let landingFrame {
                if let actual = await prepareLanding(id, current: byID[id], on: display, cfg: cfg, reservesSpace: reservesSpace),
                   actual != landingFrame, let landingCopy {
                    flyAnimator.retarget(landingCopy, from: StageDisplayTracker.axToAppKit(landingFrame, primaryMaxY: primaryMaxY),
                                         to: StageDisplayTracker.axToAppKit(actual, primaryMaxY: primaryMaxY),
                                         on: display, until: flightEnd)
                }
                meter.mark("AX ready")
            }
            if reservesSpace {
                for id in plan.showWindowIDs where landingFrame == nil || id != incomingLeadID {
                    guard let window = byID[id] else { continue }
                    let record = parkingEngine.parkedRecord(for: id)
                    let frame = record?.originalFrame ?? window.frame
                    let adjusted = reservedFrame(for: frame, on: display, cfg: cfg)
                    guard adjusted != frame else { continue }
                    if record != nil {
                        _ = await prepareLanding(id, current: window, on: display, cfg: cfg, reservesSpace: true)
                    } else {
                        _ = await StageAXBridge.setWindowFrame(pid: window.pid, windowID: id, frame: adjusted)
                    }
                }
            }
        }
        if cached != nil, let id = incomingLeadID, let landingCopy {
            refresh = Task {
                await preparation.value
                let reveal = flightEnd - StageStripLook.unparkLead
                guard !Task.isCancelled, ContinuousClock.now < reveal else { return }
                let images = await thumbnails.flightImages(windowIDs: [id])
                guard !Task.isCancelled, let image = images[id], ContinuousClock.now < reveal else { return }
                flyAnimator.sharpen(landingCopy, with: image)
                meter.mark("full picture ready")
            }
        }

        // Leaving windows go away under the flight. A slow one of another app must not hold up the window coming in.
        var parking: Task<Void, Never>?
        let windowsToPark = parkIDs.compactMap { byID[$0] }
        if !windowsToPark.isEmpty {
            let methods = StageManagerRules.parkingMethods(
                for: windowsToPark,
                allWindows: latestWindows,
                sets: state.sets,
                targetDisplayFrame: display.axFrame,
                allDisplayFrames: displayTracker.displays.map(\.axFrame),
                stripEdge: cfg.stripEdge,
                fallback: config.multiMonitorFallback
            )
            parking = Task.immediate { await parkingEngine.park(windows: windowsToPark, methods: methods, displayID: display.id) }
            let shownPIDs = Set(plan.showWindowIDs.compactMap { byID[$0]?.pid })
            if windowsToPark.contains(where: { shownPIDs.contains($0.pid) }) { await parking?.value }
        }

        await preparation.value
        if landingCopy != nil {
            try? await Task.sleep(until: flightEnd - StageStripLook.unparkLead, clock: .continuous)
        }
        refresh?.cancel()
        var release: Task<Void, Never>?
        if let leadID = incomingLeadID {
            let leadPID = parkingEngine.parkedRecord(for: leadID)?.pid ?? byID[leadID]?.pid
            // A card's window that we did not park (the user hid its app, or left it open) has nothing to restore.
            let unparkedLead = broughtForwardPID == nil && !parkingEngine.isParked(leadID) ? leadPID : nil
            await parkingEngine.unpark(windowIDs: plan.showWindowIDs) {
                guard let landingCopy else { return }
                // AXRaise can still be waiting after the real window appears.
                release = Task.immediate {
                    let handedOff = await self.handOffShadow(of: landingCopy, to: leadID, pid: leadPID)
                    meter.mark(handedOff ? "shadow handed off" : "shadow timeout")
                    // The picture needs two more frames to settle.
                    try? await Task.sleep(until: max(flightEnd, .now + .milliseconds(34)), clock: .continuous)
                    self.flyAnimator.release(landingCopy, on: display.id)
                    Self.logSwitch("incoming copy released at \(elapsed()) ms")
                }
            }
            if let unparkedLead { await parkingEngine.bringForward(pid: unparkedLead, windowID: leadID) }
        }
        if let release {
            await release.value
        } else {
            flyAnimator.release(landingCopy, on: display.id)
        }
        await parking?.value
        // A Cmd-Tab switch returns before the outgoing copy lands; the meter still covers the whole flight.
        Task {
            try? await Task.sleep(until: flightEnd, clock: .continuous)
            Self.logSwitch(meter.finish())
        }
    }

    private static func logSwitch(_ message: String) {
        #if DEBUG
        LogManager.shared.debug("Switch \(message)", source: "Window Control")
        #endif
    }

    /// Moves windows of a rejoined group back to their saved spots and shows the rest of the group when it is on stage.
    private func applyRestoredGroups(_ restored: StageGroupRestore, state: StageDisplayState,
                                     windows: inout [StageWindowInfo]) async {
        guard !restored.frames.isEmpty || !restored.mergedSetIDs.isEmpty else { return }
        let displayFrames = displayTracker.displays.map(\.axFrame)
        for (windowID, saved) in restored.frames {
            guard let index = windows.firstIndex(where: { $0.windowID == windowID }),
                  let frame = StageGroupMemory.usableFrame(saved, displayFrames: displayFrames),
                  await StageAXBridge.setWindowFrame(pid: windows[index].pid, windowID: windowID, frame: frame) else { continue }
            windows[index] = windows[index].moved(to: frame)
            parkingEngine.retarget(windowID, to: frame)
        }
        latestWindows = windows
        if let active = state.activeSet, restored.mergedSetIDs.contains(active.id), !state.isDesktopRevealed {
            let hidden = active.windowIDs.filter { parkingEngine.isParked($0) }
            if !hidden.isEmpty { await parkingEngine.unpark(windowIDs: hidden, focusLeadWindow: false) }
        }
    }

    private func rememberGroups() {
        guard let records = groupRecords else { return }
        let updated = StageGroupMemory.updated(
            records,
            sets: displayStates.values.flatMap(\.sets),
            windows: latestWindows,
            savedFrame: { [parkingEngine] in parkingEngine.parkedRecord(for: $0.windowID)?.originalFrame ?? $0.frame }
        )
        guard StageGroupMemory.needsWrite(records, updated) else { return }
        groupRecords = updated
        Task { await StageGroupStore.save(updated) }
    }

    /// Lowers the copy's shadow step by step as the real window's own shadow comes up under it.
    /// False when the limit ran out before the window's app was active.
    private func handOffShadow(of copy: CALayer, to windowID: CGWindowID, pid: pid_t?) async -> Bool {
        let deadline = ContinuousClock.now + StageStripLook.landingWaitLimit
        let events = StageWindowServerEvents.shared
        var shadow = StageLandingShadow.flying
        while ContinuousClock.now < deadline {
            let isShown = await Self.isOnScreen(windowID)
            var isActive = isShown
            if isShown, let pid {
                isActive = await StageAXBridge.isActive(pid: pid, windowID: windowID, timeout: deadline - .now)
                    ?? (NSWorkspace.shared.frontmostApplication?.processIdentifier == pid)
            }
            let next = shadow.next(isShown: isShown, isActive: isActive)
            if next != shadow {
                flyAnimator.dropShadow(copy, to: next.strength / shadow.strength, over: StageStripLook.shadowHandoff)
                CATransaction.flush()
                shadow = next
            }
            if shadow == .handedOff { return true }
            if !isShown, events.isOn {
                // The window can show between two events, so a short tick checks again.
                _ = await events.waitForOrderIn(windowID, timeout: Self.eventWaitTick)
            } else {
                try? await Task.sleep(for: Self.eventWaitTick)
            }
        }
        // The app is still not active: what is left of the shadow goes with the picture instead of in one frame.
        flyAnimator.dropShadow(copy, over: StageStripLook.landingFade)
        return false
    }

    private static let eventWaitTick = Duration.milliseconds(8)

    /// Off the main thread: this check runs while both copies fly. The window server's own answer when it has
    /// one, else the public window list.
    @concurrent
    private nonisolated static func isOnScreen(_ windowID: CGWindowID) async -> Bool {
        if let orderedIn = StageSkyLight.isOrderedIn(windowID) { return orderedIn }
        let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]]
        return info?.first?[kCGWindowIsOnscreen as String] as? Bool == true
    }

    /// Where the incoming window will really show: its live size at its saved spot, moved clear of an
    /// always-shown strip. A needed resize or move happens now, while the window is still parked, so nothing
    /// changes after it lands (apps may also refuse a size, so the result is read back).
    private func prepareLanding(
        _ windowID: CGWindowID,
        current: StageWindowInfo?,
        on display: StageConnectedDisplay,
        cfg: StageDisplayConfig,
        reservesSpace: Bool
    ) async -> CGRect? {
        guard let record = parkingEngine.parkedRecord(for: windowID) else { return current?.frame }
        let live = await StageAXBridge.windowFrame(pid: record.pid, windowID: windowID)
        let saved = CGRect(origin: record.originalFrame.origin, size: live?.size ?? record.originalFrame.size)
        let target = reservesSpace ? reservedFrame(for: saved, on: display, cfg: cfg) : saved
        if target.size != saved.size {
            _ = await StageAXBridge.setWindowSize(pid: record.pid, windowID: windowID, size: target.size)
        }
        // A tucked window keeps its corner spot until unpark moves it to the saved origin.
        if record.kind != .tuckedCorner, let live, live.origin != target.origin {
            _ = await StageAXBridge.setWindowPosition(pid: record.pid, windowID: windowID, origin: target.origin)
        }
        let size = target.size == saved.size
            ? target.size
            : await StageAXBridge.windowFrame(pid: record.pid, windowID: windowID)?.size ?? target.size
        let landing = CGRect(origin: target.origin, size: size)
        parkingEngine.retarget(windowID, to: landing)
        return landing
    }

    /// Where a window goes when it must stay clear of an always-shown strip: beside the resting cards.
    private func reservedFrame(for frame: CGRect, on display: StageConnectedDisplay, cfg: StageDisplayConfig) -> CGRect {
        let area = display.axWindowArea(edge: cfg.stripEdge, keepsStripBand: true)
        return StageWindowLayout.clearOfStrip(frame, visible: display.axVisibleFrame, area: area, edge: cfg.stripEdge)
    }

    // MARK: - Window Shortcuts

    func performWindowAction(_ action: StageWindowAction) {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        let pid = app.processIdentifier
        Task { [weak self] in
            guard let self, let window = await StageAXBridge.focusedWindow(for: pid) else { return }
            self.displayTracker.refresh()
            guard let target = self.windowActionTarget(action, window: window.frame) else { return }
            var moved = await StageAXBridge.setWindowFrame(pid: pid, windowID: window.windowID, frame: target)
            // Moving onto a larger display, the app may clamp the size to the old screen until it has arrived.
            if moved, let landed = await StageAXBridge.windowFrame(pid: pid, windowID: window.windowID),
               abs(landed.width - target.width) > 1 || abs(landed.height - target.height) > 1 {
                moved = await StageAXBridge.setWindowFrame(pid: pid, windowID: window.windowID, frame: target)
            }
            LogManager.shared.info("Window shortcut \(action.title): \(app.localizedName ?? "app")\(moved ? "" : " refused")",
                                   source: "Window Control")
        }
    }

    private func windowActionTarget(_ action: StageWindowAction, window: CGRect) -> CGRect? {
        guard let sourceID = displayTracker.displayID(forAXFrame: window),
              let source = displayTracker.display(for: sourceID) else { return nil }
        let area = windowArea(on: source)
        guard action == .nextDisplay else { return StageWindowLayout.frame(for: action, window: window, in: area) }
        let ordered = displayTracker.displays.sorted { ($0.axFrame.minX, $0.axFrame.minY) < ($1.axFrame.minX, $1.axFrame.minY) }
        guard ordered.count > 1, let index = ordered.firstIndex(where: { $0.id == source.id }) else { return nil }
        return StageWindowLayout.moved(window, from: area, to: windowArea(on: ordered[(index + 1) % ordered.count]))
    }

    private func windowArea(on display: StageConnectedDisplay) -> CGRect {
        let cfg = config.displayConfig(for: display.id, name: display.name)
        return display.axWindowArea(edge: cfg.stripEdge, keepsStripBand: keepsStripBand(on: display))
    }

    private func keepsStripBand(on display: StageConnectedDisplay) -> Bool {
        let cfg = config.displayConfig(for: display.id, name: display.name)
        return isRunning && !isPaused && cfg.isEnabled && cfg.autoHide == .alwaysShow
            && !pausedByFullScreenDisplayIDs.contains(display.id)
    }

    /// macOS tiles (a drag to the screen edge, Fn-Ctrl arrows) never ask Stage Manager, so a tile that lands on an
    /// always-shown strip is moved beside it once it settles.
    private func scheduleTileCheck(pid: pid_t) {
        guard displayTracker.displays.contains(where: keepsStripBand) else { return }
        tileCheckTasks[pid]?.cancel()
        tileCheckTasks[pid] = Task { [weak self] in
            try? await Task.sleep(for: StageStripLook.zoomSettleDelay)
            guard !Task.isCancelled, let self else { return }
            self.tileCheckTasks[pid] = nil
            guard !self.isTransitioning, !self.isDraggingWindow,
                  let window = await StageAXBridge.focusedWindow(for: pid),
                  let displayID = self.displayTracker.displayID(forAXFrame: window.frame),
                  let display = self.displayTracker.display(for: displayID),
                  self.keepsStripBand(on: display) else { return }
            let edge = self.config.displayConfig(for: display.id, name: display.name).stripEdge
            let area = self.windowArea(on: display)
            guard StageWindowLayout.isTiledOverStrip(window.frame, visible: display.axVisibleFrame, area: area,
                                                     edge: edge) else { return }
            let fitted = StageWindowLayout.clearOfStrip(window.frame, visible: display.axVisibleFrame, area: area, edge: edge)
            _ = await StageAXBridge.setWindowFrame(pid: pid, windowID: window.windowID, frame: fitted)
        }
    }

    // MARK: - Strip Panel Management

    private func stripController(for displayID: StageDisplayID) -> StageStripController {
        if let existing = stripControllers[displayID] { return existing }
        let ctrl = StageStripController(displayID: displayID)
        ctrl.onHoverChanged = { [weak self] _ in
            self?.updateAllStripPanels()
        }
        stripControllers[displayID] = ctrl
        return ctrl
    }

    private func updateAllStripPanels() {
        guard isRunning, !isPaused else {
            tearDownAllStrips()
            return
        }

        if NSApp.isActive { followPointerWhileActive() }
        // The stack may have shrunk or grown under a stationary pointer.
        if !isDraggingWindow { _ = refreshPointerState(at: NSEvent.mouseLocation) }
        for display in displayTracker.displays {
            let cfg = config.displayConfig(for: display.id, name: display.name)
            guard cfg.isEnabled, !pausedByFullScreenDisplayIDs.contains(display.id) else {
                stripControllers[display.id]?.hideCompletely()
                continue
            }

            let state = displayStates[display.id]
            let recent = state?.recentSets ?? []
            if recent.isEmpty && dropHighlightedDisplayID != display.id {
                stripControllers[display.id]?.hideCompletely()
                continue
            }

            let ctrl = stripController(for: display.id)
            let activeIDs = Set(state?.isDesktopRevealed == true ? [] : (state?.activeSet?.windowIDs ?? []))
            let activeFrames = latestWindows
                .filter { $0.displayID == display.id && activeIDs.contains($0.windowID) }
                .map(\.frame)
            let stripAX = display.axStripFrame(edge: cfg.stripEdge)
            // A copy flying into this strip hands off to its card the moment it lands, so the strip is already
            // shown under it. Hidden there, the card vanished with the copy and the strip faded back in after.
            let holdsLandingCard = landingSetID.map { id in recent.contains { $0.id == id } } ?? false
            let shouldHide = !holdsLandingCard && StageManagerRules.shouldHideStrip(
                activeWindowFrames: activeFrames,
                stripFrame: stripAX,
                autoHide: cfg.autoHide,
                isPointerAtEdge: edgeRevealedDisplayIDs.contains(display.id),
                isHoveringStrip: isPointerHoveringStrip(on: display.id),
                isDraggingWindowOverEdge: dropHighlightedDisplayID == display.id
            )

            ctrl.update(
                display: display,
                displayConfig: cfg,
                service: self,
                shouldHide: shouldHide,
                isRaised: edgeRevealedDisplayIDs.contains(display.id) || dropHighlightedDisplayID == display.id,
                takesClicks: pointerOverCardsDisplayIDs.contains(display.id)
            )
        }
    }

    private func teardownDisplay(_ displayID: StageDisplayID) {
        stripControllers.removeValue(forKey: displayID)?.tearDown()
        flyAnimator.tearDown(displayID: displayID)
        displayStates.removeValue(forKey: displayID)
        edgeRevealedDisplayIDs.remove(displayID)
        pointerOverCardsDisplayIDs.remove(displayID)
        pausedByFullScreenDisplayIDs.remove(displayID)
    }

    private func tearDownAllStrips() {
        for ctrl in stripControllers.values {
            ctrl.tearDown()
        }
        stripControllers.removeAll()
    }
}
