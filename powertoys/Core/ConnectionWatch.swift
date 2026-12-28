import Foundation
import Network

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
