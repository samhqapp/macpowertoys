import CoreGraphics
import Foundation

nonisolated struct StageWindowInfo: Identifiable, Equatable, Hashable, Sendable {
    let windowID: CGWindowID
    let pid: pid_t
    let bundleID: String
    let appName: String
    let title: String
    let frame: CGRect
    let displayID: StageDisplayID
    let isMinimized: Bool
    let isStandard: Bool
    let isFullScreen: Bool

    var id: CGWindowID { windowID }

    var hasManagedShape: Bool {
        isStandard && frame.width >= StageManagerRules.minimumManagedWindowWidth
            && frame.height >= StageManagerRules.minimumManagedWindowHeight
    }
}

nonisolated struct StageSet: Identifiable, Equatable, Sendable {
    let id: UUID
    let displayID: StageDisplayID
    var windowIDs: [CGWindowID]
    var bundleIDs: [String]
    var primaryBundleID: String
    var primaryAppName: String
    var primaryTitle: String
    var lastActiveAt: Date

    var windowCount: Int { windowIDs.count }

    func contains(windowID: CGWindowID) -> Bool {
        windowIDs.contains(windowID)
    }

    func contains(bundleID: String) -> Bool {
        bundleIDs.contains(bundleID)
    }
}

nonisolated struct StageDisplayState: Equatable, Sendable {
    let displayID: StageDisplayID
    var activeSetID: UUID?
    var sets: [StageSet] = []
    var isDesktopRevealed: Bool = false

    var activeSet: StageSet? {
        guard let activeSetID else { return nil }
        return sets.first { $0.id == activeSetID }
    }

    /// The state without use times: every scan stamps the set in use, and no view shows that time.
    var withoutUseTimes: StageDisplayState {
        var copy = self
        for index in copy.sets.indices { copy.sets[index].lastActiveAt = .distantPast }
        return copy
    }

    /// Strip order is the order of `sets`: a switch swaps the two sets in place, so no other card moves.
    var recentSets: [StageSet] {
        sets.filter { $0.id != activeSetID || isDesktopRevealed }
    }

    /// The set leaving the stage takes the array spot of the set coming on, so it lands in the clicked card's slot.
    mutating func swapIntoActiveSlot(_ setID: UUID) {
        guard let activeSetID, activeSetID != setID, !isDesktopRevealed,
              let from = sets.firstIndex(where: { $0.id == activeSetID }),
              let to = sets.firstIndex(where: { $0.id == setID }) else { return }
        sets.swapAt(from, to)
    }

    mutating func moveToFront(_ setID: UUID) {
        guard let index = sets.firstIndex(where: { $0.id == setID }), index > 0 else { return }
        sets.insert(sets.remove(at: index), at: 0)
    }
}

nonisolated enum StageParkingMethod: Equatable, Sendable {
    case hideApp(pid_t)
    case tuckCorner(CGWindowID, CGPoint)
    case minimizeWindow(CGWindowID)
}

nonisolated struct StageTransitionPlan: Equatable, Sendable {
    let displayID: StageDisplayID
    let showWindowIDs: [CGWindowID]
    let parkWindowIDs: [CGWindowID]
    let outgoingSet: StageSet?
    let incomingSet: StageSet?

    func windowsToPark(excluding parked: Set<CGWindowID>) -> [CGWindowID] {
        parkWindowIDs.filter { !parked.contains($0) }
    }
}

nonisolated struct StageWindowDrop: Equatable, Sendable {
    let windowID: CGWindowID
    let originalFrame: CGRect
    let targetID: CGWindowID
}

nonisolated enum StageCardDrop: Equatable, Sendable {
    case stage
    case card(UUID)
}

nonisolated enum StageManagerRules {
    static func rescanDelay(sinceActivity elapsed: Duration) -> Duration {
        elapsed < .seconds(2) ? .milliseconds(150) : .seconds(4)
    }

    static let minimumManagedWindowWidth: CGFloat = 120
    static let minimumManagedWindowHeight: CGFloat = 80

    private static let builtInIgnoredBundlePrefixes: [String] = [
        AppIdentity.bundleIdentifier,
        "com.apple.dock",
        "com.apple.Spotlight",
        "com.apple.notificationcenterui",
        "com.apple.WindowManager",
        "com.apple.controlcenter",
        "com.apple.SystemUIServer",
        "com.apple.loginwindow",
        "com.apple.ScreenContinuityShell",
        "com.apple.PIPViewService",
        "com.raycast.macos",
        "com.runningwithcrayons.Alfred"
    ]

    private static let builtInGameProcessNames: Set<String> = [
        "LeagueofLegends"
    ]

    static func isBuiltInIgnored(bundleID: String) -> Bool {
        guard !bundleID.isEmpty else { return true }
        return builtInIgnoredBundlePrefixes.contains { prefix in
            bundleID == prefix || bundleID.hasPrefix(prefix + ".")
        }
    }

    /// In-process AX dispatches to AppKit on the calling thread. The bundle prefix also excludes the Pro helper.
    static func canManage(pid: pid_t, bundleID: String) -> Bool {
        pid > 0 && pid != ProcessInfo.processInfo.processIdentifier && !isBuiltInIgnored(bundleID: bundleID)
    }

    /// Like macOS, app windows at the normal level join a set, including fixed-size ones that AppKit reports
    /// as AXDialog (Task Manager Pro). Utility panels (AXFloatingWindow), borderless
    /// system panels (AXSystemDialog) and windows above the normal level (float on top, overlays) stay
    /// visible over every set. `layer` is nil when CGWindowList does not list the window.
    static func joinsStage(subrole: String, layer: Int?) -> Bool {
        let setSubroles = ["AXStandardWindow", "AXDialog"]
        return setSubroles.contains(subrole) && (layer ?? 0) == 0
    }

    /// An NSWindow that is not on screen yet has a number that is no window server id (0, -1, or out of range).
    static func windowServerID(windowNumber: Int) -> CGWindowID? {
        windowNumber > 0 ? CGWindowID(exactly: windowNumber) : nil
    }

    static let finderBundleID = "com.apple.finder"

    /// A slow AX reply must not erase a tucked window's card or its saved restore position.
    static func keepParkedWindows(in windows: inout [StageWindowInfo], previous: [StageWindowInfo],
                                  parked: Set<CGWindowID>, owners: [CGWindowID: pid_t]) {
        guard !parked.isEmpty else { return }
        let missing = parked.subtracting(windows.map(\.windowID))
        windows += previous.filter { missing.contains($0.windowID) && owners[$0.windowID] == $0.pid }
    }

    /// The windows that just opened. A window back from another Space is missing from the last scan too, but the window
    /// server has listed it all along; parked as new, it vanished when the user came back to its Space.
    static func justOpened(_ newWindowIDs: Set<CGWindowID>, previous: [StageWindowInfo],
                           firstSeen: [CGWindowID: Date], now: Date) -> Set<CGWindowID> {
        let listed = Set(previous.map(\.windowID))
        return newWindowIDs.filter { id in
            listed.contains(id) || firstSeen[id].map { now.timeIntervalSince($0) < openingGrace } ?? true
        }
    }

    /// An app can take a moment to report a window that the window server already lists.
    private static let openingGrace: TimeInterval = 2

    /// Windows a background pass may park. The first pass on a display sorts every window, the set that just
    /// lost focus leaves the stage, and a window that opened behind the user's back joins the strip. Any other
    /// window the user can see, such as one of the app they just activated or just opened, stays until the
    /// user picks another set. `previousActiveWindowIDs` is nil on the first pass.
    static func windowsToAutoPark(
        state: StageDisplayState,
        previousActiveWindowIDs: Set<CGWindowID>?,
        newWindowIDs: Set<CGWindowID>,
        parkedWindowIDs: Set<CGWindowID>,
        frontmostPID: pid_t?,
        windows: [StageWindowInfo]
    ) -> [CGWindowID] {
        let active = Set(state.isDesktopRevealed ? [] : (state.activeSet?.windowIDs ?? []))
        let pidByID = Dictionary(windows.map { ($0.windowID, $0.pid) }, uniquingKeysWith: { first, _ in first })
        return state.sets.flatMap(\.windowIDs).filter { id in
            guard !active.contains(id), !parkedWindowIDs.contains(id) else { return false }
            guard let previousActiveWindowIDs else { return true }
            if previousActiveWindowIDs.contains(id) { return true }
            return newWindowIDs.contains(id) && pidByID[id] != frontmostPID
        }
    }

    /// Focus moved the stage to another set on its own (a window dragged in from another display, a new window):
    /// the set that was on stage leaves for the strip as in a switch, its copy passing behind the window now in front.
    /// Nil when that set is not among the windows to park (it joined the new set, or it is already gone).
    static func focusHandoff(previous: StageDisplayState?, current: StageDisplayState,
                             parking: [CGWindowID]) -> StageTransitionPlan? {
        guard let previous, !previous.isDesktopRevealed, !current.isDesktopRevealed,
              let lead = previous.activeSet?.windowIDs.first, parking.contains(lead),
              let incoming = current.activeSet, !incoming.contains(windowID: lead),
              let outgoing = current.recentSets.first(where: { $0.contains(windowID: lead) }) else { return nil }
        return StageTransitionPlan(displayID: current.displayID, showWindowIDs: [], parkWindowIDs: parking,
                                   outgoingSet: outgoing, incomingSet: incoming)
    }

    static func shouldManage(
        window: StageWindowInfo,
        config: StageManagerConfig,
        ourParkedWindowIDs: Set<CGWindowID>
    ) -> Bool {
        guard window.hasManagedShape, !window.isFullScreen else { return false }
        guard canManage(pid: window.pid, bundleID: window.bundleID) else { return false }
        if config.excludedBundleIDs.contains(window.bundleID) { return false }
        if config.pinnedBundleIDs.contains(window.bundleID) { return false }
        // Respect windows the user explicitly minimized (Cmd+M), while keeping windows WE minimized parked.
        if window.isMinimized && !ourParkedWindowIDs.contains(window.windowID) { return false }
        return true
    }

    /// Reconciles live windows on one managed display into coherent stage sets while preserving
    /// user-created multi-app sets and ordering.
    static func reconcile(
        windows: [StageWindowInfo],
        focusedWindowID: CGWindowID?,
        displayID: StageDisplayID,
        config: StageManagerConfig,
        ourParkedWindowIDs: Set<CGWindowID>,
        state: inout StageDisplayState,
        drop: StageWindowDrop? = nil,
        now: Date = Date()
    ) {
        let eligible = windows.filter {
            $0.displayID == displayID && shouldManage(window: $0, config: config, ourParkedWindowIDs: ourParkedWindowIDs)
        }
        let byID = Dictionary(uniqueKeysWithValues: eligible.map { ($0.windowID, $0) })
        let validIDs = Set(byID.keys)

        // Resolve a drop against the first scan after release, before focus can park the window underneath.
        // A toolbar drag (e.g. a tab) may leave the actual window in place.
        if let drop, drop.windowID != drop.targetID,
           let source = byID[drop.windowID], source.frame.origin != drop.originalFrame.origin,
           source.frame.size == drop.originalFrame.size, byID[drop.targetID] != nil,
           !ourParkedWindowIDs.contains(drop.windowID), !ourParkedWindowIDs.contains(drop.targetID),
           let target = state.sets.firstIndex(where: { $0.contains(windowID: drop.targetID) }),
           !state.sets[target].contains(windowID: drop.windowID) {
            for index in state.sets.indices {
                state.sets[index].windowIDs.removeAll { $0 == drop.windowID }
            }
            state.sets[target].windowIDs.append(drop.windowID)
            state.activeSetID = state.sets[target].id
            state.isDesktopRevealed = false
        }

        // 1. Prune closed or migrated windows from existing sets, updating titles/metadata.
        var assignedWindowIDs = Set<CGWindowID>()
        var updatedSets: [StageSet] = []
        for var set in state.sets {
            let kept = set.windowIDs.filter { validIDs.contains($0) && assignedWindowIDs.insert($0).inserted }
            guard !kept.isEmpty else { continue }
            set.windowIDs = kept
            refreshMetadata(&set, windows: byID)
            updatedSets.append(set)
        }

        // 2. Attach newly discovered windows to matching sets (for oneAppAtATime) or create new sets.
        let unassigned = eligible.filter { !assignedWindowIDs.contains($0.windowID) }
        for window in unassigned {
            if config.groupingMode == .oneAppAtATime,
               let index = updatedSets.firstIndex(where: { $0.primaryBundleID == window.bundleID || $0.contains(bundleID: window.bundleID) }) {
                updatedSets[index].windowIDs.append(window.windowID)
                updatedSets[index].bundleIDs = orderedUnique(updatedSets[index].bundleIDs + [window.bundleID])
                if !window.title.isEmpty {
                    updatedSets[index].primaryTitle = window.title
                }
            } else {
                let newSet = StageSet(
                    id: UUID(),
                    displayID: displayID,
                    windowIDs: [window.windowID],
                    bundleIDs: [window.bundleID],
                    primaryBundleID: window.bundleID,
                    primaryAppName: window.appName,
                    primaryTitle: window.title.isEmpty ? window.appName : window.title,
                    lastActiveAt: now
                )
                updatedSets.insert(newSet, at: 0)
            }
            assignedWindowIDs.insert(window.windowID)
        }

        state.sets = updatedSets

        // 3. Ensure activeSetID remains valid (and follows focused window on this display when unparked).
        // Selecting a parked set here would remove its card without bringing its windows back.
        func canBeActive(_ set: StageSet) -> Bool {
            state.isDesktopRevealed || !set.windowIDs.allSatisfy(ourParkedWindowIDs.contains)
        }
        if let focusedWindowID, !ourParkedWindowIDs.contains(focusedWindowID),
           let focusedSetIndex = state.sets.firstIndex(where: { $0.contains(windowID: focusedWindowID) }) {
            state.sets[focusedSetIndex].lastActiveAt = now
            let focusedID = state.sets[focusedSetIndex].id
            state.swapIntoActiveSlot(focusedID)
            state.activeSetID = focusedID
            state.isDesktopRevealed = false
        } else if state.activeSet.map(canBeActive) != true {
            state.activeSetID = state.sets.filter(canBeActive).max(by: { $0.lastActiveAt < $1.lastActiveAt })?.id
            if state.activeSetID == nil { state.isDesktopRevealed = false }
        }
    }

    /// Cmd-Tab, a Dock click, or a link (`broughtForwardPID`) makes that app unhide its own windows while
    /// Stage Manager is still hearing of it, so `NSRunningApplication.isHidden` can still read true; a set with
    /// a window we hid with that app gets no fly-in. A strip click always flies in; a set not parked is on screen.
    static func incomingFlies(showWindowIDs: [CGWindowID], broughtForwardPID: pid_t?,
                              parked: [CGWindowID: ParkedWindowRecord]) -> Bool {
        guard let lead = showWindowIDs.first else { return false }
        guard let pid = broughtForwardPID else { return true }
        guard parked[lead] != nil else { return false }
        return !showWindowIDs.contains { parked[$0].map { $0.kind == .hiddenApp && $0.pid == pid } ?? false }
    }

    /// The shown incoming window furthest back (`onScreen` lists front to back); a copy ordered just below it
    /// passes behind the whole incoming set.
    static func backmostShown(_ windowIDs: [CGWindowID], onScreen: [CGWindowID]) -> CGWindowID? {
        let ids = Set(windowIDs)
        return onScreen.last { ids.contains($0) }
    }

    static func switchToSet(
        setID: UUID,
        state: inout StageDisplayState,
        now: Date = Date()
    ) -> StageTransitionPlan? {
        guard let targetIndex = state.sets.firstIndex(where: { $0.id == setID }) else { return nil }
        let outgoing = state.isDesktopRevealed ? nil : state.activeSet
        if outgoing?.id == setID && !state.isDesktopRevealed { return nil }

        state.sets[targetIndex].lastActiveAt = now
        let incoming = state.sets[targetIndex]
        state.swapIntoActiveSlot(setID)
        state.activeSetID = setID
        state.isDesktopRevealed = false

        let showIDs = incoming.windowIDs
        let showSet = Set(showIDs)
        let parkIDs = state.sets
            .filter { $0.id != setID }
            .flatMap(\.windowIDs)
            .filter { !showSet.contains($0) }

        return StageTransitionPlan(
            displayID: state.displayID,
            showWindowIDs: showIDs,
            parkWindowIDs: parkIDs,
            outgoingSet: outgoing,
            incomingSet: incoming
        )
    }

    private static func refreshMetadata(_ set: inout StageSet, windows: [CGWindowID: StageWindowInfo]) {
        let members = set.windowIDs.compactMap { windows[$0] }
        guard let primary = members.first else { return }
        set.bundleIDs = orderedUnique(members.map(\.bundleID))
        set.primaryBundleID = primary.bundleID
        set.primaryAppName = primary.appName
        set.primaryTitle = primary.title.isEmpty ? primary.appName : primary.title
    }

    /// The card stays in its slot. If the last window leaves the stage, keep the group in the strip until picked.
    /// The window may come from the stage, from another set, or from another display and so from no set here.
    static func moveWindowToCard(
        windowID: CGWindowID, targetSetID: UUID, windows: [StageWindowInfo], state: inout StageDisplayState
    ) -> StageTransitionPlan? {
        guard state.isDesktopRevealed || state.activeSetID != targetSetID,
              let to = state.sets.firstIndex(where: { $0.id == targetSetID && !$0.contains(windowID: windowID) }),
              let window = windows.first(where: { $0.windowID == windowID && $0.displayID == state.displayID })
        else { return nil }

        state.sets[to].windowIDs.append(windowID)
        state.sets[to].bundleIDs = orderedUnique(state.sets[to].bundleIDs + [window.bundleID])
        if let from = state.sets.firstIndex(where: { $0.id != targetSetID && $0.contains(windowID: windowID) }) {
            state.sets[from].windowIDs.removeAll { $0 == windowID }
            if !state.sets[from].windowIDs.isEmpty {
                refreshMetadata(&state.sets[from], windows: Dictionary(uniqueKeysWithValues: windows.map { ($0.windowID, $0) }))
            } else if state.sets.remove(at: from).id == state.activeSetID {
                state.activeSetID = targetSetID
                state.isDesktopRevealed = true
            }
        }
        return StageTransitionPlan(displayID: state.displayID, showWindowIDs: [], parkWindowIDs: [windowID],
                                   outgoingSet: nil, incomingSet: nil)
    }

    /// What a dragged card joins where it is let go: the card under the pointer, or the stage once it is past the strip.
    static func cardDrop(of setID: UUID, overCard: UUID?, at point: CGPoint, strip: CGRect, visibleFrame: CGRect,
                         edge: StageStripEdge) -> StageCardDrop? {
        if let overCard { return overCard == setID ? nil : .card(overCard) }
        guard visibleFrame.contains(point), edge == .left ? point.x >= strip.maxX : point.x < strip.minX else { return nil }
        return .stage
    }

    /// Joins one strip card into another, which keeps its slot and its lead window. Both stay parked.
    static func mergeCards(sourceSetID: UUID, targetSetID: UUID, state: inout StageDisplayState) -> Bool {
        guard sourceSetID != targetSetID, let source = state.recentSets.first(where: { $0.id == sourceSetID }),
              state.recentSets.contains(where: { $0.id == targetSetID }),
              let to = state.sets.firstIndex(where: { $0.id == targetSetID }) else { return false }
        state.sets[to].windowIDs = orderedUnique(state.sets[to].windowIDs + source.windowIDs)
        state.sets[to].bundleIDs = orderedUnique(state.sets[to].bundleIDs + source.bundleIDs)
        state.sets[to].lastActiveAt = max(state.sets[to].lastActiveAt, source.lastActiveAt)
        state.sets.removeAll { $0.id == sourceSetID }
        // With the desktop shown, the set to bring back can be the one that just joined the other card.
        if state.activeSetID == sourceSetID { state.activeSetID = targetSetID }
        return true
    }

    /// Merges a strip set into the currently active stage set (Shift+click or drag-to-stage).
    static func mergeIntoActiveStage(
        sourceSetID: UUID,
        state: inout StageDisplayState,
        now: Date = Date()
    ) -> StageTransitionPlan? {
        guard let sourceIndex = state.sets.firstIndex(where: { $0.id == sourceSetID }) else { return nil }
        guard !state.isDesktopRevealed,
              let activeID = state.activeSetID,
              activeID != sourceSetID,
              let activeIndex = state.sets.firstIndex(where: { $0.id == activeID }) else {
            return switchToSet(setID: sourceSetID, state: &state, now: now)
        }

        let source = state.sets[sourceIndex]
        let combinedWindows = orderedUnique(state.sets[activeIndex].windowIDs + source.windowIDs)
        let combinedBundles = orderedUnique(state.sets[activeIndex].bundleIDs + source.bundleIDs)
        state.sets[activeIndex].windowIDs = combinedWindows
        state.sets[activeIndex].bundleIDs = combinedBundles
        state.sets[activeIndex].lastActiveAt = now
        state.sets.remove(at: sourceIndex)

        return StageTransitionPlan(
            displayID: state.displayID,
            showWindowIDs: source.windowIDs,
            parkWindowIDs: [],
            outgoingSet: nil,
            incomingSet: source
        )
    }

    /// Removes one window from a multi-window active stage and places it into its own strip set.
    static func sendWindowToStrip(
        windowID: CGWindowID,
        windowInfo: StageWindowInfo,
        state: inout StageDisplayState,
        now: Date = Date()
    ) -> StageTransitionPlan? {
        guard let activeID = state.activeSetID,
              let activeIndex = state.sets.firstIndex(where: { $0.id == activeID }),
              state.sets[activeIndex].contains(windowID: windowID) else { return nil }

        if state.sets[activeIndex].windowIDs.count == 1 {
            // Only window in the active set -> reveal desktop or switch to most recent strip set.
            if let nextSet = state.recentSets.first {
                return switchToSet(setID: nextSet.id, state: &state, now: now)
            }
            return toggleDesktopReveal(state: &state)
        }

        state.sets[activeIndex].windowIDs.removeAll { $0 == windowID }
        let splitSet = StageSet(
            id: UUID(),
            displayID: state.displayID,
            windowIDs: [windowID],
            bundleIDs: [windowInfo.bundleID],
            primaryBundleID: windowInfo.bundleID,
            primaryAppName: windowInfo.appName,
            primaryTitle: windowInfo.title.isEmpty ? windowInfo.appName : windowInfo.title,
            lastActiveAt: now.addingTimeInterval(-1)
        )
        state.sets.insert(splitSet, at: 0)

        return StageTransitionPlan(
            displayID: state.displayID,
            showWindowIDs: [],
            parkWindowIDs: [windowID],
            outgoingSet: splitSet,
            incomingSet: state.activeSet
        )
    }

    static func toggleDesktopReveal(state: inout StageDisplayState) -> StageTransitionPlan? {
        if state.isDesktopRevealed {
            guard let active = state.activeSet else {
                state.isDesktopRevealed = false
                return nil
            }
            state.isDesktopRevealed = false
            return StageTransitionPlan(
                displayID: state.displayID,
                showWindowIDs: active.windowIDs,
                parkWindowIDs: [],
                outgoingSet: nil,
                incomingSet: active
            )
        } else {
            guard let active = state.activeSet else { return nil }
            state.moveToFront(active.id)
            state.isDesktopRevealed = true
            return StageTransitionPlan(
                displayID: state.displayID,
                showWindowIDs: [],
                parkWindowIDs: active.windowIDs,
                outgoingSet: active,
                incomingSet: nil
            )
        }
    }

    /// The strip card the outgoing copy flies into, read after the switch.
    static func landingSlot(of setID: UUID, in recent: [StageSet]) -> Int {
        recent.firstIndex { $0.id == setID } ?? 0
    }

    static func nextSetID(in state: StageDisplayState, forward: Bool) -> UUID? {
        // By last use, not strip spot: forward flips to the previous set, backward walks through every set.
        let recent = state.recentSets.sorted { $0.lastActiveAt > $1.lastActiveAt }
        return forward ? recent.first?.id : recent.last?.id
    }

    /// Smart Hybrid parking decision:
    /// - If ALL standard visible windows of `pid` belong to `windowsToPark` (none live on unmanaged displays
    ///   or stay active on another display) and share one set, hide the app cleanly with zero Dock icons and zero
    ///   Dock animation. Showing an app shows all its windows, so an app spread over several cards is never hidden.
    /// - Otherwise park ONLY the specific windows on this display using the user's per-window fallback
    ///   (corner tuck or minimize) so windows on other monitors are never disturbed!
    static func parkingMethods(
        for windowsToPark: [StageWindowInfo],
        allWindows: [StageWindowInfo],
        sets: [StageSet] = [],
        targetDisplayFrame: CGRect,
        allDisplayFrames: [CGRect],
        stripEdge: StageStripEdge,
        fallback: StageMultiMonitorFallback
    ) -> [StageParkingMethod] {
        let parkIDs = Set(windowsToPark.map(\.windowID))
        let groupedByPID = Dictionary(grouping: windowsToPark, by: \.pid)
        var methods: [StageParkingMethod] = []

        for (pid, pidParkWindows) in groupedByPID.sorted(by: { $0.key < $1.key }) {
            guard let app = pidParkWindows.first, canManage(pid: pid, bundleID: app.bundleID) else { continue }
            let otherVisibleWindowsOfApp = allWindows.filter { window in
                window.pid == pid && window.isStandard && !window.isMinimized && !parkIDs.contains(window.windowID)
            }
            let cards = sets.filter { set in allWindows.contains { $0.pid == pid && set.contains(windowID: $0.windowID) } }
            // A desktop click activates Finder and would unhide all its windows.
            if otherVisibleWindowsOfApp.isEmpty && cards.count < 2 && app.bundleID != finderBundleID {
                methods.append(.hideApp(pid))
            } else {
                for window in pidParkWindows {
                    switch fallback {
                    case .cornerTuck:
                        let origin = safeCornerTuckOrigin(
                            windowSize: window.frame.size,
                            displayFrame: targetDisplayFrame,
                            allDisplayFrames: allDisplayFrames,
                            edge: stripEdge
                        )
                        methods.append(.tuckCorner(window.windowID, origin))
                    case .minimize:
                        methods.append(.minimizeWindow(window.windowID))
                    }
                }
            }
        }
        return methods
    }

    /// Computes a 1-pixel outer corner position in global top-left AX coordinates that does NOT border
    /// any adjacent monitor, preventing a tucked window from bleeding onto a second display.
    static func safeCornerTuckOrigin(
        windowSize: CGSize,
        displayFrame: CGRect,
        allDisplayFrames: [CGRect],
        edge: StageStripEdge
    ) -> CGPoint {
        let others = allDisplayFrames.filter { $0 != displayFrame }
        let probeSize: CGFloat = 12
        let hasRightNeighbor = others.contains {
            $0.intersects(CGRect(x: displayFrame.maxX + 1, y: displayFrame.minY, width: probeSize, height: displayFrame.height))
        }
        let hasLeftNeighbor = others.contains {
            $0.intersects(CGRect(x: displayFrame.minX - probeSize - 1, y: displayFrame.minY, width: probeSize, height: displayFrame.height))
        }
        let hasBottomNeighbor = others.contains {
            $0.intersects(CGRect(x: displayFrame.minX, y: displayFrame.maxY + 1, width: displayFrame.width, height: probeSize))
        }

        // Prefer bottom corner on the side OPPOSITE the strip edge if it has no neighboring display.
        let preferRight = (edge == .left)
        let useRight: Bool
        if preferRight && !hasRightNeighbor {
            useRight = true
        } else if !preferRight && !hasLeftNeighbor {
            useRight = false
        } else if !hasRightNeighbor {
            useRight = true
        } else if !hasLeftNeighbor {
            useRight = false
        } else {
            useRight = preferRight
        }

        let inset: CGFloat = 2
        let x = useRight
            ? (displayFrame.maxX - inset)
            : (displayFrame.minX - windowSize.width + inset)
        let y = hasBottomNeighbor
            ? (displayFrame.minY + 36)
            : (displayFrame.maxY - inset)
        return CGPoint(x: x, y: y)
    }

    static func shouldHideStrip(
        activeWindowFrames: [CGRect],
        stripFrame: CGRect,
        autoHide: StageAutoHideMode,
        isPointerAtEdge: Bool,
        isHoveringStrip: Bool,
        isDraggingWindowOverEdge: Bool
    ) -> Bool {
        if isDraggingWindowOverEdge || isHoveringStrip || isPointerAtEdge {
            return false
        }
        switch autoHide {
        case .alwaysShow:
            return false
        case .alwaysHide:
            return true
        case .smartOverlap:
            return coveredFraction(of: stripFrame, by: activeWindowFrames) >= smartHideCoverage
        }
    }

    /// A press that can move a window: inside its title bar or toolbar, away from the resize edges.
    /// Top-left coordinates, as CGWindowList and AX report them.
    static func isTitleBarPress(_ point: CGPoint, windowFrame frame: CGRect) -> Bool {
        let titleBarDepth: CGFloat = 52
        let resizeGrip: CGFloat = 6
        return frame.insetBy(dx: resizeGrip, dy: 0).contains(point)
            && point.y >= frame.minY + resizeGrip
            && point.y <= frame.minY + titleBarDepth
    }

    /// A title-bar double-click zoomed the window to the screen's full width, so it now sits under the strip.
    static func isZoomedOverStrip(_ frame: CGRect, visibleFrame: CGRect, stripFrame: CGRect) -> Bool {
        let zoomTolerance: CGFloat = 24
        return frame.width >= visibleFrame.width - zoomTolerance && frame.intersects(stripFrame)
    }

    /// Like macOS, a window may overlap the strip; it hides once less than about 18% is still uncovered
    /// (owner: "when 20% or 15% of it is left", 2026-12-13).
    static let smartHideCoverage = 0.82
    private static let coverageGrid = (columns: 12, rows: 40)

    /// Share of the strip that the windows cover together, sampled on a grid so overlapping windows count once.
    static func coveredFraction(of strip: CGRect, by windows: [CGRect]) -> Double {
        let hits = windows.filter { $0.intersects(strip) }
        guard !hits.isEmpty, strip.width > 0, strip.height > 0 else { return 0 }
        let (columns, rows) = coverageGrid
        var covered = 0
        for row in 0..<rows {
            let y = strip.minY + (CGFloat(row) + 0.5) * strip.height / CGFloat(rows)
            for column in 0..<columns {
                let x = strip.minX + (CGFloat(column) + 0.5) * strip.width / CGFloat(columns)
                if hits.contains(where: { $0.contains(CGPoint(x: x, y: y)) }) { covered += 1 }
            }
        }
        return Double(covered) / Double(columns * rows)
    }

    static func isFullScreenOrGameActive(
        windowsOnDisplay: [StageWindowInfo],
        displayFrame: CGRect,
        runningProcessNames: Set<String>
    ) -> Bool {
        if !runningProcessNames.isDisjoint(with: builtInGameProcessNames) {
            return true
        }
        let areaThreshold = displayFrame.width * displayFrame.height * 0.96
        return windowsOnDisplay.contains { window in
            if window.isFullScreen { return true }
            let intersection = window.frame.intersection(displayFrame)
            return !intersection.isNull && (intersection.width * intersection.height) >= areaThreshold
        }
    }

    private static func orderedUnique<T: Hashable>(_ items: [T]) -> [T] {
        var seen = Set<T>()
        return items.filter { seen.insert($0).inserted }
    }
}
