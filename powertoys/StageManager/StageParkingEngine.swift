import AppKit
import CoreGraphics
import Foundation

nonisolated enum ParkedWindowKind: String, Codable, Sendable {
    case hiddenApp
    case tuckedCorner
    case minimized
}

nonisolated enum ParkAXJob: Sendable {
    case tuck(CGWindowID, CGPoint)
    case minimize(CGWindowID)
}

nonisolated struct ParkedWindowRecord: Codable, Equatable, Sendable {
    let windowID: CGWindowID
    let pid: pid_t
    let bundleID: String
    let displayID: StageDisplayID
    let originalFrame: CGRect
    let kind: ParkedWindowKind
}

/// The window calls the engine makes, so a test can stand in for an app that does not answer.
nonisolated struct StageWindowMoves: Sendable {
    var frame: @Sendable (pid_t, CGWindowID) async -> CGRect? = { await StageAXBridge.windowFrame(pid: $0, windowID: $1) }
    var setOrigin: @Sendable (pid_t, CGWindowID, CGPoint) async -> Bool = {
        await StageAXBridge.setWindowPosition(pid: $0, windowID: $1, origin: $2)
    }
    var setMinimized: @Sendable (pid_t, CGWindowID, Bool) async -> Bool = {
        await StageAXBridge.setWindowMinimized(pid: $0, windowID: $1, minimized: $2)
    }
    var raise: @Sendable (pid_t, CGWindowID) async -> Void = { await StageAXBridge.raiseWindow(pid: $0, windowID: $1) }
    /// Asks the window server, which answers for a busy app and without Accessibility.
    var exists: @Sendable (pid_t, CGWindowID) -> Bool = { pid, windowID in
        let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]] ?? []
        return list.contains { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid }
    }
}

/// Manages hiding, corner-tucking, minimizing, and crash-proof restoration of parked windows.
/// Persists a tiny recovery journal under AppDataLocation so a crash or kill never strands windows.
@MainActor
final class StageParkingEngine {
    private(set) var parked: [CGWindowID: ParkedWindowRecord] = [:]
    /// Windows that should be back but whose app did not answer, or that Accessibility no longer lets us move. They stay
    /// in the journal and are tried again until they are back or closed.
    private(set) var missed: [CGWindowID: ParkedWindowRecord] = [:]
    private var retrying: Task<Void, Never>?
    private let moves: StageWindowMoves
    /// Off while paused or stopped: a switch or scan that was still waiting then hid windows after the restore.
    var acceptsParking = false
    /// Moves still on their way to apps. A restore waits for them, or a late one tucks a window with no record left.
    private var movesInFlight: Task<Void, Never>?

    init(moves: StageWindowMoves = StageWindowMoves()) { self.moves = moves }

    var parkedWindowIDs: Set<CGWindowID> { Set(parked.keys) }

    func isParked(_ windowID: CGWindowID) -> Bool {
        parked[windowID] != nil
    }

    func parkedRecord(for windowID: CGWindowID) -> ParkedWindowRecord? {
        parked[windowID]
    }

    func parkedWindowIDs(on displayID: StageDisplayID) -> [CGWindowID] {
        parked.values.filter { $0.displayID == displayID }.map(\.windowID)
    }

    /// Executes Smart Hybrid parking methods for a batch of windows leaving stage.
    func park(
        windows: [StageWindowInfo],
        methods: [StageParkingMethod],
        displayID: StageDisplayID
    ) async {
        guard acceptsParking, !DemoMode.blocks("stage-manager.park") else { return }
        let byID = Dictionary(uniqueKeysWithValues: windows.map { ($0.windowID, $0) })
        // A window still tucked from a failed restore keeps the place it had before, not its corner.
        let lost = missed.isEmpty ? [:] : missed
        let displayFrames = lost.isEmpty ? [] : StageDisplayTracker.enumerateDisplays().map(\.axFrame)
        func home(_ win: StageWindowInfo) -> CGRect {
            if let saved = parked[win.windowID]?.originalFrame { return saved }
            guard let saved = lost[win.windowID]?.originalFrame,
                  StageGroupMemory.usableFrame(win.frame, displayFrames: displayFrames) == nil else { return win.frame }
            return saved
        }
        for window in windows { missed[window.windowID] = nil }
        var axJobs: [pid_t: [ParkAXJob]] = [:]

        for method in methods {
            switch method {
            case .hideApp(let pid):
                let appWindows = windows.filter { $0.pid == pid }
                for win in appWindows {
                    parked[win.windowID] = ParkedWindowRecord(
                        windowID: win.windowID,
                        pid: win.pid,
                        bundleID: win.bundleID,
                        displayID: displayID,
                        originalFrame: home(win),
                        kind: .hiddenApp
                    )
                }
                if let app = NSRunningApplication(processIdentifier: pid), !app.isHidden {
                    app.hide()
                }

            case .tuckCorner(let windowID, let targetOrigin):
                guard let win = byID[windowID] else { continue }
                let savedFrame = home(win)
                parked[windowID] = ParkedWindowRecord(
                    windowID: windowID,
                    pid: win.pid,
                    bundleID: win.bundleID,
                    displayID: displayID,
                    originalFrame: savedFrame,
                    kind: .tuckedCorner
                )
                axJobs[win.pid, default: []].append(.tuck(windowID, targetOrigin))

            case .minimizeWindow(let windowID):
                guard let win = byID[windowID] else { continue }
                let savedFrame = home(win)
                parked[windowID] = ParkedWindowRecord(
                    windowID: windowID,
                    pid: win.pid,
                    bundleID: win.bundleID,
                    displayID: displayID,
                    originalFrame: savedFrame,
                    kind: .minimized
                )
                axJobs[win.pid, default: []].append(.minimize(windowID))
            }
        }
        let batch = Task { [axJobs, moves] in await Self.runPerApp(axJobs, moves: moves) }
        movesInFlight = Task { [movesInFlight] in
            await movesInFlight?.value
            await batch.value
        }
        await batch.value
        persistJournal()
    }

    /// One app's AX calls run in order; different apps run at once, so one slow app no longer holds up the rest.
    private static func runPerApp(_ jobs: [pid_t: [ParkAXJob]], moves: StageWindowMoves) async {
        await withTaskGroup(of: Void.self) { group in
            for (pid, appJobs) in jobs {
                group.addTask {
                    for job in appJobs {
                        switch job {
                        case .tuck(let windowID, let origin):
                            _ = await moves.setOrigin(pid, windowID, origin)
                        case .minimize(let windowID):
                            _ = await moves.setMinimized(pid, windowID, true)
                        }
                    }
                }
            }
        }
    }

    /// Where a parked window comes back to, once it is known before the window shows (for example beside the strip).
    func retarget(_ windowID: CGWindowID, to frame: CGRect) {
        guard let record = parked[windowID], record.originalFrame != frame else { return }
        parked[windowID] = ParkedWindowRecord(windowID: record.windowID, pid: record.pid, bundleID: record.bundleID,
                                              displayID: record.displayID, originalFrame: frame, kind: record.kind)
        persistJournal()
    }

    /// Back windows restore first. Unhiding a sibling also reveals the lead in the same operation.
    nonisolated static func leadRevealID(in windowIDs: [CGWindowID],
                                         parked: [CGWindowID: ParkedWindowRecord]) -> CGWindowID? {
        guard let first = windowIDs.first, let lead = parked[first], lead.kind == .hiddenApp else {
            return windowIDs.first
        }
        return windowIDs.last { parked[$0]?.kind == .hiddenApp && parked[$0]?.pid == lead.pid }
    }

    /// Restores specific windows back onto stage and brings the lead window to front.
    func unpark(windowIDs: [CGWindowID], focusLeadWindow: Bool = true,
                onLeadReveal: (@MainActor () -> Void)? = nil) async {
        guard !DemoMode.blocks("stage-manager.unpark") else { return }
        var unhiddenPIDs = Set<pid_t>()
        let revealID = Self.leadRevealID(in: windowIDs, parked: parked)
        if let revealID, parked[revealID] == nil { onLeadReveal?() }

        // Back windows first, so each raise lands below the next and the lead ends up in front.
        for (index, windowID) in windowIDs.enumerated().reversed() {
            guard let record = parked.removeValue(forKey: windowID) else { continue }
            switch record.kind {
            case .hiddenApp:
                if unhiddenPIDs.insert(record.pid).inserted,
                   let app = NSRunningApplication(processIdentifier: record.pid) {
                    app.unhide()
                }

            case .tuckedCorner:
                if await !moves.setOrigin(record.pid, windowID, Self.restoreOrigin(of: record)) { missed[windowID] = record }

            case .minimized:
                if await !moves.setMinimized(record.pid, windowID, false) { missed[windowID] = record }
            }
            if windowID == revealID { onLeadReveal?() }
            if focusLeadWindow && index == 0 {
                await focus(pid: record.pid, windowID: windowID)
            } else {
                await moves.raise(record.pid, windowID)
            }
        }
        persistJournal()
        retryMissed()
    }

    /// Tries windows that did not come back again, after 1, 3 and 10 seconds and then every 30, until each is back or closed.
    private func retryMissed() {
        guard !missed.isEmpty, retrying == nil else { return }
        retrying = Task {
            var waits: [Duration] = [.seconds(1), .seconds(3), .seconds(10)]
            while !missed.isEmpty {
                try? await Task.sleep(for: waits.isEmpty ? .seconds(30) : waits.removeFirst())
                await returnMissed()
            }
            retrying = nil
        }
    }

    /// One pass. A slow app may have moved its window after the call gave up, and the user may have moved it since, so a
    /// window that is on a display again is left where it is.
    func returnMissed() async {
        for (windowID, record) in missed {
            guard NSRunningApplication(processIdentifier: record.pid)?.bundleIdentifier == record.bundleID,
                  moves.exists(record.pid, windowID) else { missed[windowID] = nil; continue }
            let back: Bool
            switch record.kind {
            case .hiddenApp:
                NSRunningApplication(processIdentifier: record.pid)?.unhide()
                back = true
            case .tuckedCorner:
                guard let frame = await moves.frame(record.pid, windowID) else { continue }
                let displays = StageDisplayTracker.enumerateDisplays().map(\.axFrame)
                if StageGroupMemory.usableFrame(frame, displayFrames: displays) != nil { back = true }
                else { back = await moves.setOrigin(record.pid, windowID, Self.restoreOrigin(of: record)) }
            case .minimized:
                back = await moves.setMinimized(record.pid, windowID, false)
            }
            // The window may have been parked again while its app answered; that record is newer.
            if back, missed[windowID] == record { missed[windowID] = nil }
        }
        persistJournal()
    }

    /// Shows and focuses a window that has no parked record.
    func bringForward(pid: pid_t, windowID: CGWindowID) async {
        guard !DemoMode.blocks("stage-manager.unpark") else { return }
        if let app = NSRunningApplication(processIdentifier: pid), app.isHidden { app.unhide() }
        await focus(pid: pid, windowID: windowID)
    }

    /// Only the lead window comes forward and takes focus; the app's other windows stay where they are.
    private func focus(pid: pid_t, windowID: CGWindowID) async {
        if await StageAXBridge.focusWindow(pid: pid, windowID: windowID) {
            LogManager.shared.debug("SkyLight focus window \(windowID) ok", source: "Window Control")
        } else {
            NSRunningApplication(processIdentifier: pid)?.activate(options: [])
            LogManager.shared.debug("SkyLight focus window \(windowID) fallback", source: "Window Control")
        }
    }

    /// Immediately restores every parked window on one display (used on monitor disable or unplug).
    func restoreAll(on displayID: StageDisplayID) async {
        await movesInFlight?.value
        let ids = parkedWindowIDs(on: displayID)
        guard !ids.isEmpty else { return }
        await unpark(windowIDs: ids, focusLeadWindow: false)
    }

    /// Immediately restores every parked window across all displays (used on tool disable or app quit).
    func restoreAll() async {
        await movesInFlight?.value
        let ids = Array(parked.keys)
        guard !ids.isEmpty else { return }
        await unpark(windowIDs: ids, focusLeadWindow: false)
    }

    /// Synchronous best-effort unpark on abrupt quit so no window stays tucked or hidden.
    func restoreAllSynchronouslyForTermination() {
        guard !DemoMode.blocks("stage-manager.terminate-restore") else { return }
        let records = Array(parked.values) + missed.values
        parked.removeAll()
        var stuck: [ParkedWindowRecord] = []
        var unhidden = Set<pid_t>()
        for record in records where StageManagerRules.canManage(pid: record.pid, bundleID: record.bundleID) {
            switch record.kind {
            case .hiddenApp:
                if unhidden.insert(record.pid).inserted {
                    NSRunningApplication(processIdentifier: record.pid)?.unhide()
                }
            case .tuckedCorner, .minimized:
                let timeout: Float = 0.15
                guard let win = StageAXBridge.findAXWindow(pid: record.pid, windowID: record.windowID,
                                                           timeout: timeout) else { stuck.append(record); continue }
                AXUIElementSetMessagingTimeout(win, timeout)
                var result = AXError.failure
                if record.kind == .tuckedCorner {
                    var origin = Self.restoreOrigin(of: record)
                    if let posVal = AXValueCreate(.cgPoint, &origin) {
                        result = AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, posVal)
                    }
                } else {
                    result = AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                }
                if result != .success { stuck.append(record) }
            }
        }
        // The next launch brings back what did not answer now.
        missed = Dictionary(stuck.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        persistJournal()
        Self.journalQueue.sync {}
    }

    /// Where a tucked window comes back to, checked against the displays connected now.
    private static func restoreOrigin(of record: ParkedWindowRecord) -> CGPoint {
        let displays = StageDisplayTracker.enumerateDisplays()
        return restoreOrigin(for: record.originalFrame, displayFrames: displays.map(\.axFrame),
                             fallbackArea: (displays.first(where: \.isMain) ?? displays.first)?.axVisibleFrame)
    }

    /// The saved spot, or the middle of the fallback area when most of that spot is off every display (its display
    /// was unplugged), so the window does not come back stranded off screen.
    nonisolated static func restoreOrigin(for frame: CGRect, displayFrames: [CGRect], fallbackArea: CGRect?) -> CGPoint {
        guard StageGroupMemory.usableFrame(frame, displayFrames: displayFrames) == nil,
              let area = fallbackArea else { return frame.origin }
        return CGPoint(x: max(area.minX, area.midX - frame.width / 2), y: max(area.minY, area.midY - frame.height / 2))
    }

    /// Removes dead/closed windows from our parked index without touching live ones.
    func pruneClosed(livingWindowIDs: Set<CGWindowID>, runningPIDs: Set<pid_t>) {
        let beforeCount = parked.count
        parked = parked.filter { _, record in
            runningPIDs.contains(record.pid) && (record.kind == .hiddenApp || livingWindowIDs.contains(record.windowID))
        }
        if parked.count != beforeCount {
            persistJournal()
        }
    }

    /// Recovers windows left parked from a prior crash/SIGKILL on next launch.
    func recoverFromPreviousSessionIfNeeded() async {
        guard !DemoMode.blocks("stage-manager.recovery"),
              let data = try? Data(contentsOf: Self.journalURL()),
              let stale = try? JSONDecoder().decode([ParkedWindowRecord].self, from: data),
              !stale.isEmpty else { return }

        LogManager.shared.info("Recovering \(stale.count) Window Control windows from previous session", source: "Window Control")
        for record in stale where StageManagerRules.canManage(pid: record.pid, bundleID: record.bundleID) {
            missed[record.windowID] = record
        }
        await returnMissed()
        retryMissed()
    }

    // MARK: - Recovery Journal (under AppDataLocation)

    static var needsRecovery: Bool { FileManager.default.fileExists(atPath: journalURL().path) }

    private static func journalURL() -> URL {
        AppDataLocation.directory.appendingPathComponent("stage-manager-recovery.json")
    }

    /// One serial queue keeps writes in order; a switch parks inside its flight, and a write on main cost frames.
    private nonisolated static let journalQueue = DispatchQueue(label: "stage-manager.journal", qos: .utility)

    private func persistJournal() {
        guard !DemoMode.blocks("stage-manager.journal") else { return }
        let url = Self.journalURL()
        let records = Array(parked.values) + missed.values
        Self.journalQueue.async {
            do {
                if records.isEmpty {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(records).write(to: url, options: .atomic)
            } catch {
                let message = error.localizedDescription
                Task { @MainActor in
                    LogManager.shared.warning("Failed to save Window Control recovery journal: \(message)", source: "Window Control")
                }
            }
        }
    }
}
