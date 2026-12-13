import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import os

/// Private WindowServer (SkyLight) calls, resolved with dlsym. A missing symbol only turns its fast path off:
/// every caller keeps the public-API path for a missing symbol or a failed call. SkyLight is never linked.
nonisolated struct StageSkyLightSymbols: @unchecked Sendable {
    typealias MainConnectionID = @convention(c) () -> Int32
    typealias NotifyProc = @convention(c) (UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?, Int32) -> Void
    typealias RegisterNotifyProc = @convention(c) (Int32, NotifyProc, UInt32, UnsafeMutableRawPointer?) -> Int32
    typealias RequestNotifications = @convention(c) (Int32, UnsafeMutablePointer<UInt32>?, Int32) -> Int32
    typealias WindowIsOrderedIn = @convention(c) (Int32, UInt32, UnsafeMutablePointer<UInt8>) -> Int32
    typealias SetFrontProcess = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UInt32, UInt32) -> Int32
    typealias PostEventRecord = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> Int32
    typealias ProcessForPID = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> Int32

    static let names = [
        "SLSMainConnectionID", "SLSRegisterConnectionNotifyProc", "SLSRequestNotificationsForWindows",
        "SLSWindowIsOrderedIn", "_SLPSSetFrontProcessWithOptions", "SLPSPostEventRecordTo", "GetProcessForPID",
    ]

    let mainConnectionID: MainConnectionID?
    let registerNotifyProc: RegisterNotifyProc?
    let requestNotifications: RequestNotifications?
    let windowIsOrderedIn: WindowIsOrderedIn?
    let setFrontProcess: SetFrontProcess?
    let postEventRecord: PostEventRecord?
    let processForPID: ProcessForPID?
    let missing: [String]

    init(lookup: (String) -> UnsafeMutableRawPointer?) {
        let found = Dictionary(uniqueKeysWithValues: Self.names.compactMap { name in lookup(name).map { (name, $0) } })
        func load<F>(_ name: String, _: F.Type) -> F? { found[name].map { unsafeBitCast($0, to: F.self) } }
        mainConnectionID = load("SLSMainConnectionID", MainConnectionID.self)
        registerNotifyProc = load("SLSRegisterConnectionNotifyProc", RegisterNotifyProc.self)
        requestNotifications = load("SLSRequestNotificationsForWindows", RequestNotifications.self)
        windowIsOrderedIn = load("SLSWindowIsOrderedIn", WindowIsOrderedIn.self)
        setFrontProcess = load("_SLPSSetFrontProcessWithOptions", SetFrontProcess.self)
        postEventRecord = load("SLPSPostEventRecordTo", PostEventRecord.self)
        processForPID = load("GetProcessForPID", ProcessForPID.self)
        missing = Self.names.filter { found[$0] == nil }
    }

    static let live: StageSkyLightSymbols = {
        let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        let loaded = dlopen(nil, RTLD_LAZY)
        return StageSkyLightSymbols { name in
            skyLight.flatMap { dlsym($0, name) } ?? loaded.flatMap { dlsym($0, name) }
        }
    }()
}

nonisolated enum StageSkyLight {
    /// `kCPSUserGenerated`: the front switch counts as the user's, so macOS does not suppress it.
    static let userGeneratedFront: UInt32 = 0x200
    static let mouseDown: UInt8 = 0x01
    static let mouseUp: UInt8 = 0x02

    /// The record is declared 0xF8 bytes, but WindowServer on macOS 14.7.4+ can read past it, so 0x100 stay zeroed.
    static let eventRecordSize = 0x100
    /// Window-relative and finite, far outside the frame: (-1, -1) can hit the resize edge on macOS 27 and grow
    /// the window, and NaN breaks Chromium app shims. The record targets the window by id, not by this point.
    static let offContentPoint = CGPoint(x: 300_000, y: 300_000)

    /// The click record that makes a window key inside its own app, without touching its content.
    static func keyWindowEventRecord(windowID: CGWindowID, type: UInt8) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: eventRecordSize)
        bytes[0x04] = 0xF8
        bytes[0x08] = type
        bytes[0x3A] = 0x10
        withUnsafeBytes(of: offContentPoint) { point in
            bytes.replaceSubrange(0x10..<0x20, with: point)
            bytes.replaceSubrange(0x20..<0x30, with: point)
        }
        withUnsafeBytes(of: windowID.littleEndian) { bytes.replaceSubrange(0x3C..<0x40, with: $0) }
        return bytes
    }

    /// Brings one window's app to the front with only that window, then makes the window key.
    /// False when a symbol is missing or a call fails; the caller then activates the app the public way.
    static func focusWindow(pid: pid_t, windowID: CGWindowID, symbols: StageSkyLightSymbols = .live) -> Bool {
        guard let processForPID = symbols.processForPID,
              let setFront = symbols.setFrontProcess,
              let post = symbols.postEventRecord else { return false }
        var psn = ProcessSerialNumber()
        guard processForPID(pid, &psn) == 0, setFront(&psn, windowID, userGeneratedFront) == 0 else { return false }
        // A matching up keeps apps such as SDL games from waiting on a focus click that never ends.
        for type in [mouseDown, mouseUp] {
            var record = keyWindowEventRecord(windowID: windowID, type: type)
            let status = record.withUnsafeMutableBufferPointer { post(&psn, $0.baseAddress!) }
            guard status == 0 else { return false }
        }
        return true
    }

    /// Whether the window server has the window ordered in; nil when the call is unavailable.
    static func isOrderedIn(_ windowID: CGWindowID, symbols: StageSkyLightSymbols = .live) -> Bool? {
        guard let connection = symbols.mainConnectionID, let isOrderedIn = symbols.windowIsOrderedIn else { return nil }
        var value: UInt8 = 0
        return isOrderedIn(connection(), windowID, &value) == 0 ? value != 0 : nil
    }
}

/// Window server events for the windows Stage Manager manages: destroyed (804), front window changed (808),
/// ordered in (815) and ordered out (816). Ids from yabai's and AltTab's live mapping.
@MainActor
final class StageWindowServerEvents {
    static let shared = StageWindowServerEvents()

    static let destroyed: UInt32 = 804
    static let frontChanged: UInt32 = 808
    static let orderedIn: UInt32 = 815
    static let orderedOut: UInt32 = 816
    static let eventIDs = [destroyed, frontChanged, orderedIn, orderedOut]

    private let symbols: StageSkyLightSymbols
    private(set) var isOn = false
    private var watched: Set<CGWindowID> = []
    private var handler: ((_ destroyed: Set<CGWindowID>) -> Void)?
    private var waiters: [CGWindowID: [UUID: CheckedContinuation<Bool, Never>]] = [:]

    init(symbols: StageSkyLightSymbols = .live) {
        self.symbols = symbols
    }

    /// Registers once per process: SkyLight has no verified remove call, so `stop` only drops the handler.
    @discardableResult
    func start(handler: @escaping (_ destroyed: Set<CGWindowID>) -> Void) -> Bool {
        self.handler = handler
        guard !isOn else { return true }
        guard let connection = symbols.mainConnectionID, let register = symbols.registerNotifyProc,
              symbols.requestNotifications != nil else { return false }
        let cid = connection()
        // Never SLSConnectionDispatchNotificationsToMainQueueIfNotMainThread: on this AppKit-shared connection
        // it moves AppKit's own handlers off main and crashes. The proc hops to main itself.
        for event in Self.eventIDs where register(cid, stageWindowServerNotifyProc, event, nil) != 0 {
            return false
        }
        isOn = true
        LogManager.shared.debug("SkyLight events on", source: "Window Control")
        return true
    }

    func stop() {
        handler = nil
        watched = []
        for windowID in Array(waiters.keys) { resumeAll(windowID, false) }
    }

    /// Sends the whole managed set: the call replaces the watch list, so a partial list silences the rest.
    func watch(_ windowIDs: Set<CGWindowID>) {
        guard isOn, handler != nil, windowIDs != watched, let connection = symbols.mainConnectionID,
              let request = symbols.requestNotifications else { return }
        watched = windowIDs
        var list = Array(windowIDs)
        _ = list.withUnsafeMutableBufferPointer { request(connection(), $0.baseAddress, Int32($0.count)) }
    }

    /// Waits for the window to be ordered in or brought to the front. False on timeout or when events are off.
    func waitForOrderIn(_ windowID: CGWindowID, timeout: Duration) async -> Bool {
        guard isOn, handler != nil else { return false }
        let token = UUID()
        return await withCheckedContinuation { continuation in
            waiters[windowID, default: [:]][token] = continuation
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.resume(windowID, token, false)
            }
        }
    }

    /// An app came forward: waiters check again now instead of at their timeout.
    func wakeWaiters() {
        for windowID in Array(waiters.keys) { resumeAll(windowID, false) }
    }

    fileprivate func deliver(_ batch: [(event: UInt32, windowID: CGWindowID)]) {
        var relevant = false
        var gone = Set<CGWindowID>()
        // Creates and destroys arrive for every window on the connection, menus and tooltips too.
        for (event, windowID) in batch where watched.contains(windowID) {
            relevant = true
            if event == Self.destroyed { gone.insert(windowID) }
            if event == Self.frontChanged || event == Self.orderedIn { resumeAll(windowID, true) }
        }
        watched.subtract(gone)
        if relevant { handler?(gone) }
    }

    private func resume(_ windowID: CGWindowID, _ token: UUID, _ value: Bool) {
        guard let continuation = waiters[windowID]?.removeValue(forKey: token) else { return }
        if waiters[windowID]?.isEmpty == true { waiters[windowID] = nil }
        continuation.resume(returning: value)
    }

    private func resumeAll(_ windowID: CGWindowID, _ value: Bool) {
        guard let pending = waiters.removeValue(forKey: windowID) else { return }
        pending.values.forEach { $0.resume(returning: value) }
    }
}

/// The window server calls the proc on whatever thread reads the message; the payload lives only for the call.
/// Events go into one buffer and main drains it once, so a burst becomes one pass.
private nonisolated enum StageWindowServerInbox {
    private struct State {
        var pending: [(event: UInt32, windowID: CGWindowID)] = []
        var drainScheduled = false
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static func append(event: UInt32, windowID: CGWindowID) {
        let schedule = state.withLock { state -> Bool in
            state.pending.append((event, windowID))
            defer { state.drainScheduled = true }
            return !state.drainScheduled
        }
        guard schedule else { return }
        DispatchQueue.main.async {
            let batch = state.withLock { state -> [(event: UInt32, windowID: CGWindowID)] in
                defer { state.pending = []; state.drainScheduled = false }
                return state.pending
            }
            MainActor.assumeIsolated { StageWindowServerEvents.shared.deliver(batch) }
        }
    }
}

private nonisolated func stageWindowServerNotifyProc(
    _ event: UInt32,
    _ data: UnsafeMutableRawPointer?,
    _ length: Int,
    _ context: UnsafeMutableRawPointer?,
    _ connection: Int32
) {
    guard let data, length >= MemoryLayout<UInt32>.size else { return }
    var windowID: UInt32 = 0
    memcpy(&windowID, data, MemoryLayout<UInt32>.size)
    StageWindowServerInbox.append(event: event, windowID: windowID)
}
