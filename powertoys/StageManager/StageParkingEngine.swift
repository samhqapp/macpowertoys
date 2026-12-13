import AppKit
import CoreGraphics
import Foundation

nonisolated enum ParkedWindowKind: String, Codable, Sendable {
    case hiddenApp
    case tuckedCorner
    case minimized
}

nonisolated struct ParkedWindowRecord: Codable, Equatable, Sendable {
    let windowID: CGWindowID
    let pid: pid_t
    let bundleID: String
    let displayID: StageDisplayID
    let originalFrame: CGRect
    let kind: ParkedWindowKind
}

/// Manages hiding, corner-tucking, minimizing, and crash-proof restoration of parked windows.
/// Persists a tiny recovery journal under AppDataLocation so a crash or kill never strands windows.
@MainActor
final class StageParkingEngine {
    private(set) var parked: [CGWindowID: ParkedWindowRecord] = [:]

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
        guard !DemoMode.blocks("stage-manager.park") else { return }
        let byID = Dictionary(uniqueKeysWithValues: windows.map { ($0.windowID, $0) })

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
                        originalFrame: parked[win.windowID]?.originalFrame ?? win.frame,
                        kind: .hiddenApp
                    )
                }
                if let app = NSRunningApplication(processIdentifier: pid), !app.isHidden {
                    app.hide()
                }

            case .tuckCorner(let windowID, let targetOrigin):
                guard let win = byID[windowID] else { continue }
                let savedFrame = parked[windowID]?.originalFrame ?? win.frame
                parked[windowID] = ParkedWindowRecord(
                    windowID: windowID,
                    pid: win.pid,
                    bundleID: win.bundleID,
                    displayID: displayID,
                    originalFrame: savedFrame,
                    kind: .tuckedCorner
                )
                _ = await StageAXBridge.setWindowPosition(pid: win.pid, windowID: windowID, origin: targetOrigin)

            case .minimizeWindow(let windowID):
                guard let win = byID[windowID] else { continue }
                let savedFrame = parked[windowID]?.originalFrame ?? win.frame
                parked[windowID] = ParkedWindowRecord(
                    windowID: windowID,
                    pid: win.pid,
                    bundleID: win.bundleID,
                    displayID: displayID,
                    originalFrame: savedFrame,
                    kind: .minimized
                )
                _ = await StageAXBridge.setWindowMinimized(pid: win.pid, windowID: windowID, minimized: true)
            }
        }
        persistJournal()
    }

    /// Where a parked window comes back to, once it is known before the window shows (for example beside the strip).
    func retarget(_ windowID: CGWindowID, to frame: CGRect) {
        guard let record = parked[windowID], record.originalFrame != frame else { return }
        parked[windowID] = ParkedWindowRecord(windowID: record.windowID, pid: record.pid, bundleID: record.bundleID,
                                              displayID: record.displayID, originalFrame: frame, kind: record.kind)
        persistJournal()
    }

    /// Restores specific windows back onto stage and brings the lead window to front.
    func unpark(windowIDs: [CGWindowID], focusLeadWindow: Bool = true) async {
        guard !DemoMode.blocks("stage-manager.unpark") else { return }
        var unhiddenPIDs = Set<pid_t>()

        for (index, windowID) in windowIDs.enumerated() {
            guard let record = parked.removeValue(forKey: windowID) else { continue }
            switch record.kind {
            case .hiddenApp:
                if unhiddenPIDs.insert(record.pid).inserted,
                   let app = NSRunningApplication(processIdentifier: record.pid) {
                    app.unhide()
                }
                await StageAXBridge.raiseAndFocusWindow(pid: record.pid, windowID: windowID)

            case .tuckedCorner:
                _ = await StageAXBridge.setWindowPosition(
                    pid: record.pid,
                    windowID: windowID,
                    origin: Self.restoreOrigin(of: record)
                )
                await StageAXBridge.raiseAndFocusWindow(pid: record.pid, windowID: windowID)

            case .minimized:
                _ = await StageAXBridge.setWindowMinimized(pid: record.pid, windowID: windowID, minimized: false)
                await StageAXBridge.raiseAndFocusWindow(pid: record.pid, windowID: windowID)
            }

            if focusLeadWindow && index == 0,
               let app = NSRunningApplication(processIdentifier: record.pid) {
                app.activate(options: [])
            }
        }
        persistJournal()
    }

    /// Immediately restores every parked window on one display (used on monitor disable or unplug).
    func restoreAll(on displayID: StageDisplayID) async {
        let ids = parkedWindowIDs(on: displayID)
        guard !ids.isEmpty else { return }
        await unpark(windowIDs: ids, focusLeadWindow: false)
    }

    /// Immediately restores every parked window across all displays (used on tool disable or app quit).
    func restoreAll() async {
        let ids = Array(parked.keys)
        guard !ids.isEmpty else { return }
        await unpark(windowIDs: ids, focusLeadWindow: false)
    }

    /// Synchronous best-effort unpark on abrupt quit so no window stays tucked or hidden.
    func restoreAllSynchronouslyForTermination() {
        guard !DemoMode.blocks("stage-manager.terminate-restore") else { return }
        let records = Array(parked.values)
        parked.removeAll()
        var unhidden = Set<pid_t>()
        // Our own windows quit with us, and an AX call into our own process from the main thread only times out.
        for record in records where record.pid != ProcessInfo.processInfo.processIdentifier {
            switch record.kind {
            case .hiddenApp:
                if unhidden.insert(record.pid).inserted {
                    NSRunningApplication(processIdentifier: record.pid)?.unhide()
                }
            case .tuckedCorner:
                let appElement = AXUIElementCreateApplication(record.pid)
                AXUIElementSetMessagingTimeout(appElement, 0.15)
                var raw: CFTypeRef?
                if AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &raw) == .success,
                   let windows = raw as? [AXUIElement] {
                    var origin = Self.restoreOrigin(of: record)
                    if let posVal = AXValueCreate(.cgPoint, &origin) {
                        for win in windows {
                            AXUIElementSetMessagingTimeout(win, 0.15)
                            AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, posVal)
                        }
                    }
                }
            case .minimized:
                let appElement = AXUIElementCreateApplication(record.pid)
                AXUIElementSetMessagingTimeout(appElement, 0.15)
                var raw: CFTypeRef?
                if AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &raw) == .success,
                   let windows = raw as? [AXUIElement] {
                    for win in windows {
                        AXUIElementSetMessagingTimeout(win, 0.15)
                        AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                    }
                }
            }
        }
        clearJournal()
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
        let runningPIDs = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        for record in stale where runningPIDs.contains(record.pid) {
            switch record.kind {
            case .hiddenApp:
                NSRunningApplication(processIdentifier: record.pid)?.unhide()
            case .tuckedCorner:
                _ = await StageAXBridge.setWindowPosition(
                    pid: record.pid,
                    windowID: record.windowID,
                    origin: Self.restoreOrigin(of: record)
                )
            case .minimized:
                _ = await StageAXBridge.setWindowMinimized(
                    pid: record.pid,
                    windowID: record.windowID,
                    minimized: false
                )
            }
        }
        clearJournal()
    }

    // MARK: - Recovery Journal (under AppDataLocation)

    private static func journalURL() -> URL {
        AppDataLocation.directory.appendingPathComponent("stage-manager-recovery.json")
    }

    /// One serial queue keeps writes in order; a switch parks inside its flight, and a write on main cost frames.
    private nonisolated static let journalQueue = DispatchQueue(label: "stage-manager.journal", qos: .utility)

    private func persistJournal() {
        guard !DemoMode.blocks("stage-manager.journal") else { return }
        let url = Self.journalURL()
        let records = Array(parked.values)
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

    /// Waits for queued writes, so a quit never leaves a journal behind.
    private func clearJournal() {
        guard !DemoMode.blocks("stage-manager.journal") else { return }
        let url = Self.journalURL()
        Self.journalQueue.sync { try? FileManager.default.removeItem(at: url) }
    }
}
