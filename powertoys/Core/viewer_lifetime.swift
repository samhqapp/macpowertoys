#if MPT_EXTRAS
import Foundation

/// A settings-only launch may never open a window. Give launch links and rapid reopens time to arrive.
@MainActor
final class ViewerLifetime {
    private let delay: Duration
    private let hasWindow: () -> Bool
    private let quit: () -> Void
    private(set) var pending: Task<Void, Never>?
    private var jobs = 0

    init?(tool: String?, delay: Duration, hasWindow: @escaping () -> Bool, quit: @escaping () -> Void) {
        guard tool == "logs" else { return nil }
        self.delay = delay
        self.hasWindow = hasWindow
        self.quit = quit
    }

    func beginWork() {
        pending?.cancel()
        pending = nil
        jobs += 1
    }

    func endWork() {
        jobs -= 1
        checkAfterGrace()
    }

    func checkAfterGrace() {
        guard jobs == 0 else { return }
        pending?.cancel()
        pending = Task { [weak self, delay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, !hasWindow() else { return }
            quit()
        }
    }
}
#endif
