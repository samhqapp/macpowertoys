import Foundation

extension Task where Success == Void, Failure == Never {
    /// `Task.immediate` where macOS has it (26 and later): the work runs now, up to its first wait. Before that it
    /// starts on the next main-actor turn.
    @MainActor @discardableResult
    static func startNow(@_implicitSelfCapture _ work: @escaping @MainActor () async -> Void) -> Task {
        if #available(macOS 26, *) {
            return Task.immediate { await work() }
        }
        return Task(priority: .userInitiated) { await work() }
    }
}
