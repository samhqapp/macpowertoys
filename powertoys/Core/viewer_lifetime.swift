import Foundation

/// Event Viewer is only its window and quits without one, so MacPowerToys offers to open it, never to turn it on.
nonisolated enum WindowOnlyApp {
    static func includes(_ toolID: String?) -> Bool { toolID == "logs" }
    /// A login start opens no window, so such an app offers "Open at login" only while it is on, to turn it off.
    static func offersOpenAtLogin(_ toolID: String?, isOn: Bool) -> Bool { isOn || !includes(toolID) }
}

#if MPT_EXTRAS
/// A settings-only launch may never open a window. Give launch links and rapid reopens time to arrive.
@MainActor
final class ViewerLifetime {
    private let delay: TimeInterval
    private let hasWindow: () -> Bool
    private let quit: () -> Void
    private(set) var pending: Timer?
    private var jobs = 0

    init?(tool: String?, delay: TimeInterval, hasWindow: @escaping () -> Bool, quit: @escaping () -> Void) {
        guard WindowOnlyApp.includes(tool) else { return nil }
        self.delay = delay
        self.hasWindow = hasWindow
        self.quit = quit
    }

    func beginWork() {
        pending?.invalidate()
        pending = nil
        jobs += 1
    }

    func endWork() {
        jobs -= 1
        checkAfterGrace()
    }

    func checkAfterGrace() {
        guard jobs == 0 else { return }
        pending?.invalidate()
        // AppKit's termination loop must run outside a Swift task. Check windows in that same run-loop event.
        pending = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pending = nil
                if !self.hasWindow() { self.quit() }
            }
        }
    }
}
#endif
