import CoreGraphics
import Foundation
import os

/// CGEvent.post has no result. Allow only one frame until the session tap sees its tag.
nonisolated final class ScrollPoster: Sendable {
    static let queue = DispatchQueue(label: "MacPowerToys.input-post", qos: .userInteractive)
    private static let prefix: Int64 = 0x4D50_5400_0000_0000
    // `Atomic` needs macOS 15.
    private static let sequence = OSAllocatedUnfairLock(initialState: Int64(0))
    let tag = ScrollPoster.prefix | ScrollPoster.sequence.withLock { $0 &+= 1; return $0 }
    private let pending = OSAllocatedUnfairLock(initialState: UInt64(0))
    private static let stopped = UInt64.max
    private static let timeout: UInt64 = 250_000_000

    static func isSynthetic(_ tag: Int64) -> Bool {
        tag == ScrollEventTap.syntheticEventTag || tag >> 40 == prefix >> 40
    }

    func cancel() { pending.withLock { $0 = Self.stopped } }

    func received(_ value: Int64) {
        guard value == tag else { return }
        pending.withLock { if $0 != Self.stopped { $0 = 0 } }
    }

    enum State { case ready, waiting, refused }

    func state(now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> State {
        pending.withLock { stamp in
            if stamp == 0 { return .ready }
            if stamp == Self.stopped { return .refused }
            guard now >= stamp, now - stamp >= Self.timeout else { return .waiting }
            stamp = Self.stopped
            return .refused
        }
    }

    func reserve(_ stamp: UInt64) -> Bool {
        pending.withLock {
            guard $0 == 0 else { return false }
            $0 = stamp
            return true
        }
    }

    func post(_ frame: InputScrollFrame, flags: CGEventFlags, allowed: @escaping @Sendable () -> Bool = {
        PermissionCenter.canPostEvents
    }) {
        let stamp = DispatchTime.now().uptimeNanoseconds
        guard reserve(stamp) else { return }
        Self.queue.async { [self] in
            guard allowed(), let pointer = CGEvent(source: nil)?.location,
                  let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                      wheel1: 0, wheel2: 0, wheel3: 0) else { return cancel() }
            event.flags = flags
            event.location = pointer
            event.setIntegerValueField(.eventSourceUserData, value: tag)
            ScrollEventTap.write(frame, to: event)
            guard state() == .waiting, pending.withLock({ $0 }) == stamp else { return }
            event.post(tap: .cgSessionEventTap)
        }
    }
}
