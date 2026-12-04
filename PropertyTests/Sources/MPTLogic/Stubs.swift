import Foundation

// The linked app files extend or name these app types; the props never call into them.
final class WindowStateManager {}
enum TrayPopoverLayout {}
nonisolated enum FanDriver {}

nonisolated final class SMCSession {
    init?() { nil }
    func keyNames() -> [String] { [] }
    func read(_ key: String) -> (type: String, bytes: [UInt8])? { nil }
    func number(_ key: String) -> Double? { nil }
}
