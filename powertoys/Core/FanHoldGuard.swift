#if MPT_EXTRAS
import Foundation

/// Keeps a manual fan mode on until the user changes it. Each 1 s tick reports whether every fan still reads manual
/// and the last write went through. A bad tick takes control again (Ftst, mode, target) after a growing wait; only
/// when every try fails does the driver give up, return the fans to Auto, and show the Fix notice.
nonisolated struct FanHoldGuard: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        /// Control holds: write the next targets.
        case write
        /// Control is gone and the next try is not due yet.
        case wait
        /// Write Ftst, the mode keys, and the targets again.
        case reassert
        /// Every try failed: Auto plus the Fix notice.
        case giveUp
    }

    /// Ticks to wait after each try: about 23 s of tries in all, longer than the helper's 15 s lease, so a helper
    /// that restarts gets taken over again.
    static let backoff = [1, 2, 4, 8, 8]
    private(set) var attempts = 0
    private(set) var waitTicks = 0

    mutating func tick(healthy: Bool) -> Action {
        if healthy {
            attempts = 0
            waitTicks = 0
            return .write
        }
        if waitTicks > 0 {
            waitTicks -= 1
            return .wait
        }
        guard attempts < Self.backoff.count else { return .giveUp }
        waitTicks = Self.backoff[attempts]
        attempts += 1
        return .reassert
    }

    /// After wake, a saved manual mode is applied again when sleep paused it or macOS runs the fans.
    static func reappliesAfterWake(savedIsManual: Bool, pausedForSleep: Bool, fansOnAuto: Bool) -> Bool {
        savedIsManual && (pausedForSleep || fansOnAuto)
    }
}
#endif
