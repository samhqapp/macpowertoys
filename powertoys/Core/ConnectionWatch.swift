import Foundation
import Network
import Observation

nonisolated enum ConnectionWatch {
    /// True each time macOS reports a usable connection, false when there is none. It stops when the reader stops.
    static func changes() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { continuation.yield($0.status == .satisfied) }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: .global(qos: .utility))
        }
    }
}

/// Knows if a change saved for iCloud still waits on this Mac for a connection, also after a restart.
/// macOS uploads saved changes by itself once it is online and gives no receipt, so the wait ends there.
@Observable
@MainActor
final class UnsentChange {
    private let key: String
    private let defaults: UserDefaults
    private let connection: @Sendable () -> AsyncStream<Bool>
    /// Nil until macOS reports the connection for the first time.
    private var isOnline: Bool?
    private var hasChange: Bool
    @ObservationIgnored private var task: Task<Void, Never>?

    var isWaiting: Bool { isOnline == false && hasChange }

    init(key: String, defaults: UserDefaults = .standard,
         connection: @escaping @Sendable () -> AsyncStream<Bool> = { ConnectionWatch.changes() }) {
        self.key = key
        self.defaults = defaults
        self.connection = connection
        hasChange = defaults.bool(forKey: key)
    }

    /// `onReturn` runs when there is a connection at the start and each time it returns.
    func start(onReturn: @escaping @MainActor () -> Void) {
        guard task == nil else { return }
        task = Task { [weak self, connection] in
            for await online in connection() {
                guard let self, !Task.isCancelled else { return }
                guard online != isOnline else { continue }
                isOnline = online
                guard online else { continue }
                onReturn()
                setChange(false)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        isOnline = nil
        setChange(false)
    }

    func changeSaved() {
        if isOnline != true { setChange(true) }
    }

    private func setChange(_ value: Bool) {
        guard hasChange != value else { return }
        hasChange = value
        defaults.set(value, forKey: key)
    }
}
