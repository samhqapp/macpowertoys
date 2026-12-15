import CoreGraphics
import Foundation
import Synchronization

/// CGEvent.post has no result. Allow only one frame until the session tap sees its tag.
nonisolated final class ScrollPoster: Sendable {
    static let queue = DispatchQueue(label: "MacPowerToys.input-post", qos: .userInteractive)
    private static let prefix: Int64 = 0x4D50_5400_0000_0000
    private static let sequence = Atomic<Int64>(0)
    let tag = ScrollPoster.prefix | ScrollPoster.sequence.wrappingAdd(1, ordering: .relaxed).newValue
    private let pending = Atomic<UInt64>(0)
    private static let stopped = UInt64.max
    private static let timeout: UInt64 = 250_000_000

    static func isSynthetic(_ tag: Int64) -> Bool {
        tag == ScrollEventTap.syntheticEventTag || tag >> 40 == prefix >> 40
    }

    func cancel() { pending.store(Self.stopped, ordering: .relaxed) }

    func received(_ value: Int64) {
        guard value == tag else { return }
        let stamp = pending.load(ordering: .relaxed)
        if stamp != Self.stopped {
            _ = pending.compareExchange(expected: stamp, desired: 0, ordering: .relaxed)
        }
    }

    enum State { case ready, waiting, refused }

    func state(now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> State {
        let stamp = pending.load(ordering: .relaxed)
        if stamp == 0 { return .ready }
        if stamp == Self.stopped { return .refused }
        guard now >= stamp, now - stamp >= Self.timeout else { return .waiting }
        return pending.compareExchange(expected: stamp, desired: Self.stopped, ordering: .relaxed).exchanged
            ? .refused : .waiting
    }

    func reserve(_ stamp: UInt64) -> Bool {
        pending.compareExchange(expected: 0, desired: stamp, ordering: .relaxed).exchanged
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
            guard state() == .waiting, pending.load(ordering: .relaxed) == stamp else { return }
            event.post(tap: .cgSessionEventTap)
        }
    }
}
