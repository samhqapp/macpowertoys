#if MPT_EXTRAS
import Foundation

/// The one Cool curve: fan speed for a `FanInput` temperature, the 30 s CPU (or GPU) die average. `speed` is a
/// fraction of each fan's own range, 0 at Mn and 1 at Mx. Speed never falls as the temperature rises, so an edit can
/// never slow the fans when the chip is hotter. The user's points stay below `lockedEnd`, the fixed full-speed point
/// at an 80 °C average, where the hottest core reads about 100 °C and Apple Silicon is close to throttling; the curve
/// always runs through it and stays at full speed above it.
nonisolated struct FanCurve: Codable, Equatable, Sendable {
    struct Point: Codable, Equatable, Sendable {
        var celsius: Double
        var speed: Double
    }

    static let storageKey = "fan.coolCurve"
    static let temperatureRange = 30.0...90.0
    static let lockedEnd = Point(celsius: 80, speed: 1)
    /// The highest temperature a user point may take.
    static let userCeiling = lockedEnd.celsius - 1
    /// The Custom start, the same as Balanced.
    static let standard = FanCurve(points: [Point(celsius: 58, speed: 0), Point(celsius: 64, speed: 0.1),
                                            Point(celsius: 70, speed: 0.3), Point(celsius: 76, speed: 0.6)])
    /// The fans slow down only once the input is this much under the temperature that asked for their speed, and
    /// only `holdSeconds` after their last rise (`FanLevel`), so they do not pump up and down around one point.
    static let hysteresis = 3.0
    static let holdSeconds = 20.0

    /// The 2026-11-21 trace fit from the hottest core (the old input) to the CPU die average, both over 20 s:
    /// average = 1.4 + 0.788 × hottest. Saved temperatures from before the change move through it once.
    static let scaleKey = "fan.inputScale"
    static func averageScale(fromHottest celsius: Double) -> Double { (1.4 + 0.788 * celsius).rounded() }

    /// Moves a Custom curve and a Hold target saved on the hottest-core scale to the average scale, once. Returns a
    /// log line when something moved.
    static func migrateToAverageScale(_ defaults: UserDefaults = .standard) -> String? {
        guard defaults.integer(forKey: scaleKey) < 2 else { return nil }
        defaults.set(2, forKey: scaleKey)
        var moved: [String] = []
        // Raw points: decoding a `FanCurve` would drop old points above the new ceiling before they move.
        if let data = defaults.data(forKey: storageKey),
           let old = (try? JSONDecoder().decode([String: [Point]].self, from: data))?["points"] {
            let new = FanCurve(points: old.map { Point(celsius: averageScale(fromHottest: $0.celsius), speed: $0.speed) })
            if let encoded = try? JSONEncoder().encode(new) { defaults.set(encoded, forKey: storageKey) }
            moved.append("Custom curve \(old.map { Int($0.celsius) }) °C to \(new.points.map { Int($0.celsius) }) °C")
        }
        if let target = defaults.object(forKey: FanHold.storageKey) as? Double {
            FanHold.save(averageScale(fromHottest: target), defaults)
            moved.append("Hold \(Int(target)) °C to \(Int(FanHold.savedTarget(defaults) ?? 0)) °C")
        }
        return moved.isEmpty ? nil : "Fan input is now the CPU average: moved " + moved.joined(separator: ", ")
    }
    static let maxPoints = 8

    /// The user's points, all below `lockedEnd`.
    private(set) var points: [Point]

    /// Sorts by temperature, clamps every value, drops repeated temperatures and points in the locked zone, and
    /// keeps speed rising.
    init(points: [Point]) {
        var floor = 0.0
        var cleaned: [Point] = []
        for point in points.filter({ $0.celsius.isFinite && $0.speed.isFinite && $0.celsius <= Self.userCeiling })
            .sorted(by: { $0.celsius < $1.celsius }) {
            let celsius = max(point.celsius, Self.temperatureRange.lowerBound)
            guard cleaned.last.map({ celsius > $0.celsius }) ?? true else { continue }
            floor = max(floor, min(max(point.speed, 0), 1))
            cleaned.append(Point(celsius: celsius, speed: floor))
        }
        self.points = cleaned.isEmpty ? Self.standard.points : cleaned
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(points: try container.decode([Point].self, forKey: .points))
    }

    var isEdited: Bool { self != Self.standard }

    /// The user's points plus the locked end: what the curve runs through.
    private var plotted: [Point] { points + [Self.lockedEnd] }

    /// The speed the fans run at: a monotone cubic (Fritsch-Carlson) through the points and the locked end, so it
    /// is smooth, never overshoots, and never falls. Flat at the first point's speed below it, full speed from 90 °C.
    func speed(at celsius: Double) -> Double {
        let points = plotted
        guard let first = points.first, let last = points.last else { return 1 }
        if celsius <= first.celsius { return first.speed }
        if celsius >= last.celsius { return last.speed }
        let upper = points.firstIndex { $0.celsius >= celsius } ?? points.count - 1
        let k = upper - 1
        let low = points[k], high = points[upper]
        let width = high.celsius - low.celsius
        let t = (celsius - low.celsius) / width
        let m = Self.tangents(points)
        let t2 = t * t, t3 = t2 * t
        let value = (2 * t3 - 3 * t2 + 1) * low.speed + (t3 - 2 * t2 + t) * width * m[k]
            + (-2 * t3 + 3 * t2) * high.speed + (t3 - t2) * width * m[upper]
        return min(max(value, low.speed), high.speed)
    }

    private static func tangents(_ points: [Point]) -> [Double] {
        let secants = zip(points, points.dropFirst()).map { ($1.speed - $0.speed) / ($1.celsius - $0.celsius) }
        var m = [secants[0]] + zip(secants, secants.dropFirst()).map { $0 * $1 <= 0 ? 0 : ($0 + $1) / 2 } + [secants[secants.count - 1]]
        for (k, secant) in secants.enumerated() {
            if secant == 0 { m[k] = 0; m[k + 1] = 0; continue }
            let a = m[k] / secant, b = m[k + 1] / secant
            let length = a * a + b * b
            if length > 9 {
                let scale = 3 / length.squareRoot()
                m[k] = scale * a * secant
                m[k + 1] = scale * b * secant
            }
        }
        return m
    }

    /// The curve Cool follows: the picked preset's, else the user's own.
    static func load(_ defaults: UserDefaults = .standard) -> FanCurve {
        FanCurvePreset.saved(defaults).curve ?? custom(defaults)
    }

    /// The user's own curve (the Custom card), or the standard one before any edit.
    static func custom(_ defaults: UserDefaults = .standard) -> FanCurve {
        defaults.data(forKey: storageKey).flatMap { try? JSONDecoder().decode(FanCurve.self, from: $0) } ?? standard
    }

    /// Saving a curve picks Custom, so it also turns Keep and any preset off: only one pick is ever on.
    func save(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: FanHold.storageKey)
        defaults.removeObject(forKey: FanCurvePreset.storageKey)
        defaults.removeObject(forKey: FanFixed.storageKey)
        if isEdited, let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.storageKey)
        } else {
            defaults.removeObject(forKey: Self.storageKey)
        }
    }
}

/// The fixed picks on the CPU-average scale, set from a 16 min trace on a 16" M4 Pro (2026-12-05): normal desktop work
/// keeps the average at 48-72 °C, and Apple's own Auto keeps both fans at the minimum up to about 70 °C. So every pick
/// rests at the minimum through normal work and takes its first step at only 10%. Quiet leaves the minimum at 62 °C,
/// Balanced at 58 °C, Cool at 50 °C. Custom is the user's own curve.
nonisolated enum FanCurvePreset: String, CaseIterable, Sendable {
    case quiet, balanced, cool, custom

    static let storageKey = "fan.curvePreset"
    /// Picks the owner removed on 2026-11-23, and the pick that replaces each.
    static let retired = ["silent": FanCurvePreset.quiet, "steady": .cool]

    var name: String { rawValue.capitalized }

    var curve: FanCurve? {
        switch self {
        case .quiet: FanCurve(points: [.init(celsius: 62, speed: 0), .init(celsius: 68, speed: 0.1),
                                       .init(celsius: 74, speed: 0.3), .init(celsius: 77, speed: 0.6)])
        case .balanced: FanCurve.standard
        case .cool: FanCurve(points: [.init(celsius: 50, speed: 0), .init(celsius: 56, speed: 0.1),
                                      .init(celsius: 62, speed: 0.3), .init(celsius: 70, speed: 0.6),
                                      .init(celsius: 78, speed: 0.9)])
        case .custom: nil
        }
    }

    static func saved(_ defaults: UserDefaults = .standard) -> FanCurvePreset {
        FanCurvePreset(rawValue: defaults.string(forKey: storageKey) ?? "") ?? .custom
    }

    /// Moves a saved Silent or Steady pick to its replacement, so nobody lands on a pick that no longer exists.
    static func migrateRetired(_ defaults: UserDefaults = .standard) -> String? {
        guard let old = defaults.string(forKey: storageKey), let new = retired[old] else { return nil }
        defaults.set(new.rawValue, forKey: storageKey)
        return "Fan pick \(old.capitalized) is gone: moved to \(new.name)"
    }

    /// Picks this curve and turns Keep off.
    func pick(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: FanHold.storageKey)
        defaults.removeObject(forKey: FanFixed.storageKey)
        if self == .custom { defaults.removeObject(forKey: Self.storageKey) } else { defaults.set(rawValue, forKey: Self.storageKey) }
    }
}

/// Keep: holds the CPU near one temperature with a PI loop instead of a curve. Each 1 s tick it adds speed for every
/// degree over the target (`gain`), slowly learns the speed that holds the target (`reset`, frozen while the speed is
/// pinned at 0 or 1 so it never winds up), and moves the speed at most `ramp` a tick so the fans do not hunt. Inside
/// the target ± `band` nothing changes, so the fans hold one steady speed.
nonisolated struct FanHold: Equatable, Sendable {
    static let storageKey = "fan.keepCelsius"
    /// On the CPU-average scale the chart shows. Normal desktop use averages about 58 °C, so a target below that keeps
    /// the fans up all day (the old Balanced held 58 °C and ran about 4,000 RPM at idle); the floor stays 40 for users
    /// who want that.
    static let range = 40.0...70.0
    static let defaultTarget = 64.0
    static let band = 3.0
    static let gain = 0.05
    static let reset = 0.002
    /// About 44 RPM a second on a 1350-5777 RPM fan.
    static let ramp = 0.01

    /// The picture of what Hold does, for the charts: an eased S, minimum fan up to 6 °C under the target, half speed
    /// at it, full speed 8 °C over (Hold 64: 58, 64, 72 °C). The PI loop, not this curve, drives the fans.
    static func displayCurve(target: Double) -> FanCurve {
        let rise: [(Double, Double)] = [(-6, 0), (-4, 0.5 / 9), (-2, 2 / 9), (0, 0.5), (2, 0.71875), (4, 0.875), (8, 1)]
        return FanCurve(points: rise.map { .init(celsius: target + $0.0, speed: $0.1) })
    }

    private(set) var target: Double
    private(set) var integral: Double
    private(set) var speed: Double

    /// Starts bumpless from the fans' current speed (a fraction of their range), so taking over never drops them.
    init(target: Double, speed: Double = 0) {
        self.target = Self.clamped(target)
        self.speed = min(max(speed, 0), 1)
        integral = self.speed
    }

    /// A new target keeps the learned speed, so the fans do not restart from the bottom.
    mutating func retarget(_ celsius: Double) { target = Self.clamped(celsius) }

    private static func clamped(_ celsius: Double) -> Double { min(max(celsius, range.lowerBound), range.upperBound) }

    mutating func next(celsius: Double) -> Double {
        let error = celsius - target
        guard abs(error) > Self.band else { return speed }
        let learned = integral + Self.reset * error
        let raw = Self.gain * error + learned
        if (raw < 1 || error < 0) && (raw > 0 || error > 0) { integral = min(max(learned, 0), 1) }
        let desired = min(max(Self.gain * error + integral, 0), 1)
        speed += min(max(desired - speed, -Self.ramp), Self.ramp)
        return speed
    }

    static func savedTarget(_ defaults: UserDefaults = .standard) -> Double? {
        (defaults.object(forKey: storageKey) as? Double).map(clamped)
    }

    /// The target the fans hold now: the user's Hold, else nil (a curve drives them).
    static func activeTarget(_ defaults: UserDefaults = .standard) -> Double? { savedTarget(defaults) }

    /// Picks Keep; the saved curve stays as Custom but is not used while Keep is on.
    static func save(_ celsius: Double, _ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: FanFixed.storageKey)
        defaults.set(clamped(celsius), forKey: storageKey)
    }
}

/// Fixed speed (owner, 2026-12-05, "A slider per fan"): each fan holds one saved RPM, clamped to its own F<n>Mn-F<n>Mx.
/// It runs in Curve mode and wins over every other pick; the hottest-core safety and the locked 80 °C end still force
/// full speed. Saved as "3240,3240", fan 0 first. Picking a preset, Hold, or a curve turns it off.
nonisolated enum FanFixed {
    static let storageKey = "fan.fixedRPM"
    static let sameKey = "fan.fixedSame"

    static func parse(_ text: String?) -> [Double]? {
        let values = text?.split(separator: ",").compactMap { Double($0) }.filter(\.isFinite) ?? []
        return values.isEmpty ? nil : values
    }

    static func saved(_ defaults: UserDefaults = .standard) -> [Double]? { parse(defaults.string(forKey: storageKey)) }

    static func save(_ rpm: [Double], _ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: FanHold.storageKey)
        defaults.removeObject(forKey: FanCurvePreset.storageKey)
        defaults.set(rpm.map { String(Int($0.rounded())) }.joined(separator: ","), forKey: storageKey)
    }

    /// "Same speed for both", on until turned off.
    static func same(_ defaults: UserDefaults = .standard) -> Bool { defaults.object(forKey: sameKey) as? Bool ?? true }

    /// The RPM a fan is asked for: its saved value inside its own range, or its minimum when none is saved for it.
    static func target(_ rpm: [Double], fan index: Int, minimum: Double, maximum: Double) -> Double {
        let wanted = rpm.indices.contains(index) ? rpm[index] : minimum
        return min(max(wanted.isFinite ? wanted : minimum, minimum), maximum).rounded()
    }
}

/// What Cool follows: the CPU die average and the GPU die
/// average, each over a 30 s average, so one busy core never spins the fans up. Each goes through the curve and the
/// higher request wins. A picked `FanSensor` replaces both with its own 30 s average while it reads. The hottest
/// single core only guards the chip: 10 s in a row at 90 °C or more forces full speed until it reads below 85 °C.
nonisolated struct FanInput: Equatable, Sendable {
    static let timeConstant = 30.0
    static let hotCelsius = 90.0
    static let hotSeconds = 10.0
    static let releaseCelsius = 85.0
    static let lastingSeconds = 60.0
    static let cpuName = "CPU avg"
    static let gpuName = "GPU avg"

    private(set) var cpu: Double?
    private(set) var gpu: Double?
    /// The picked sensor and its own 30 s average. With Automatic, or while the picked sensor reads nothing, it is nil
    /// and the CPU and GPU averages drive the fans as before.
    private(set) var sensor = FanSensor.automatic
    private(set) var chosen: Double?
    private(set) var hotFor = 0.0
    private(set) var forcesFull = false
    private(set) var fullFor = 0.0

    /// Adds one read, `elapsed` seconds after the last one. The first read starts each average; a new sensor starts its own.
    mutating func update(_ reading: FanTemperatures, sensor: FanSensor = .automatic, elapsed: Double = 1) {
        let share = 1 - exp(-elapsed / Self.timeConstant)
        cpu = Self.blend(cpu, reading.cpu, share)
        gpu = Self.blend(gpu, reading.gpu, share)
        if sensor != self.sensor { self.sensor = sensor; chosen = nil }
        chosen = sensor == .automatic ? nil : reading.celsius(sensor).map { Self.blend(chosen, $0, share) ?? $0 }
        guard let hottest = reading.hottest else { return }
        hotFor = hottest >= Self.hotCelsius ? hotFor + elapsed : 0
        if hotFor >= Self.hotSeconds { forcesFull = true } else if hottest < Self.releaseCelsius { forcesFull = false }
        fullFor = forcesFull ? fullFor + elapsed : 0
    }

    /// The log line for a full-speed spell that lasts `lastingSeconds`, and for its end; shorter spells stay quiet
    /// so a core hovering near 90 °C does not fill the log.
    static func fullSpeedNote(from previous: FanInput?, to next: FanInput) -> String? {
        let before = previous?.fullFor ?? 0
        if before < lastingSeconds, next.fullFor >= lastingSeconds {
            return "Fan: one core held \(Int(hotCelsius)) °C, full speed for \(Int(lastingSeconds)) s"
        }
        if before >= lastingSeconds, !next.forcesFull {
            return "Fan: hottest core under \(Int(releaseCelsius)) °C after \(Int(before)) s at full speed, back to the curve"
        }
        return nil
    }

    private static func blend(_ average: Double?, _ new: Double?, _ share: Double) -> Double? {
        guard let new else { return average }
        return average.map { $0 + share * (new - $0) } ?? new
    }

    /// The average that asks for more speed, with its name, such as ("CPU avg", 62).
    var driving: (name: String, celsius: Double)? {
        if let chosen { return (sensor.name, chosen) }
        return switch (cpu, gpu) {
        case let (cpu?, gpu?): gpu > cpu ? (Self.gpuName, gpu) : (Self.cpuName, cpu)
        case let (cpu?, nil): (Self.cpuName, cpu)
        case let (nil, gpu?): (Self.gpuName, gpu)
        case (nil, nil): nil
        }
    }

    /// The fan speed (0-1) the curve asks for: the higher of the two requests, or full speed while the safety holds.
    /// `warmer` reads the curve that many °C above the input, for `FanLevel`'s hysteresis.
    func speed(_ curve: FanCurve, warmer: Double = 0) -> Double {
        if forcesFull { return 1 }
        let speed = { (celsius: Double) in curve.speed(at: celsius + warmer) }
        if let chosen { return speed(chosen) }
        return max(cpu.map(speed) ?? 0, gpu.map(speed) ?? 0)
    }
}
#endif
