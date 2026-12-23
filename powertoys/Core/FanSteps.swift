#if MPT_EXTRAS
import Foundation

/// The pure part of `FanDriver`: how far one tick may move a fan, and the speed Curve holds. It lives apart from the
/// SMC code so `make props` replays real traces through it.
extension FanDriver {
    /// RPM a second. Slow steps sound like a fan that settles, not one that spins up; full speed still climbs fast.
    static let coolRise = 100.0
    static let coolFall = 50.0
    static let maxRise = 1_500.0

    /// One tick of Curve: the speed (0-1) `FanInput` asks for, reached in limited steps. A full-speed request (the
    /// locked end or the safety) climbs at Max's rate, so a hot start reaches full speed in about 3 s.
    static func coolTarget(speed: Double, previous: Double?, minimum: Double, maximum: Double) -> Double {
        step(toward: (minimum + (maximum - minimum) * speed).rounded(), from: previous ?? minimum,
             rise: speed >= 1 ? maxRise : coolRise, fall: coolFall, minimum: minimum, maximum: maximum)
    }

    /// One tick of Keep for one fan: the controller's speed, with full speed at the locked end or while the
    /// hottest-core safety holds, in Curve's steps.
    static func keepTarget(speed: Double, celsius: Double, forced: Bool = false, previous: Double?, minimum: Double,
                           maximum: Double) -> Double {
        coolTarget(speed: forced || celsius >= FanCurve.lockedEnd.celsius ? 1 : speed, previous: previous,
                   minimum: minimum, maximum: maximum)
    }

    static func step(toward desired: Double, from previous: Double, rise: Double, fall: Double,
                     minimum: Double, maximum: Double) -> Double {
        let change = min(max(desired - previous, -fall), rise)
        return min(max(previous + change, minimum), maximum).rounded()
    }
}

/// The speed (0-1) Curve holds, one per controller (both fans get the same fraction). It rises at once to what the
/// curve asks, but falls only to what the curve asks `FanCurve.hysteresis` °C warmer, and only `FanCurve.holdSeconds`
/// after the last rise, so the fans do not pump around one temperature. The hottest-core safety sets it to 1 at once and counts
/// as a rise for as long as it holds.
nonisolated struct FanLevel: Equatable, Sendable {
    private(set) var level = 0.0
    private(set) var sinceRise = Double.infinity

    mutating func next(_ input: FanInput, curve: FanCurve, elapsed: Double = 1) -> Double {
        let up = input.speed(curve), down = input.speed(curve, warmer: FanCurve.hysteresis)
        if input.forcesFull || up > level {
            level = up
            sinceRise = 0
        } else if down < level, sinceRise >= FanCurve.holdSeconds {
            level = down
        }
        sinceRise += elapsed
        return level
    }
}
#endif
