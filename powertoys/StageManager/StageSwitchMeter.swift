import CoreFoundation
import Foundation
import os

/// The real shadow takes over immediately. Only the picture needs two more frames to settle.
nonisolated enum StageLanding {
    static func handoff(flightEnd: ContinuousClock.Instant, drawnAt: ContinuousClock.Instant = .now,
                        dropShadow: () -> Void) -> ContinuousClock.Instant {
        dropShadow()
        return max(flightEnd, drawnAt + .milliseconds(34))
    }
}

/// Measures one switch from request to landing: an os_signpost interval, the main thread's busy time
/// (from a run loop observer), and how many strip card bodies SwiftUI evaluated.
@MainActor
final class StageSwitchMeter {
    static let signposter = OSSignposter(subsystem: "com.surajmandal.macpowertoys", category: "StageSwitch")
    private static let logger = Logger(subsystem: "com.surajmandal.macpowertoys", category: "StageSwitch")
    /// Every strip card body adds one; a meter reads the count since it started.
    static var cardDraws = 0

    private let start = CFAbsoluteTimeGetCurrent()
    private let interval: OSSignpostIntervalState
    private let drawsAtStart = StageSwitchMeter.cardDraws
    private var observer: CFRunLoopObserver?
    private var busySince: CFAbsoluteTime?
    private var busy: CFTimeInterval = 0

    init() {
        interval = Self.signposter.beginInterval("Stage switch")
        busySince = start
        let activities = CFRunLoopActivity([.afterWaiting, .beforeWaiting]).rawValue
        observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 0) { [weak self] _, activity in
            MainActor.assumeIsolated { self?.note(activity) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    private func note(_ activity: CFRunLoopActivity) {
        let now = CFAbsoluteTimeGetCurrent()
        if activity == .afterWaiting {
            busySince = now
        } else if let since = busySince {
            busy += now - since
            busySince = nil
        }
    }

    func mark(_ phase: String) {
        let ms = Self.ms(CFAbsoluteTimeGetCurrent() - start)
        Self.logger.info("Switch \(phase, privacy: .public) at \(ms) ms")
    }

    /// Ends the interval and returns the one log line for this switch.
    func finish() -> String {
        if let observer {
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
            self.observer = nil
        }
        let now = CFAbsoluteTimeGetCurrent()
        if let since = busySince { busy += now - since }
        Self.signposter.endInterval("Stage switch", interval)
        return "landed: main thread busy \(Self.ms(busy)) ms of \(Self.ms(now - start)) ms switch, "
            + "strip card draws \(Self.cardDraws - drawsAtStart)"
    }

    private static func ms(_ seconds: CFTimeInterval) -> Int { Int((seconds * 1000).rounded()) }
}
