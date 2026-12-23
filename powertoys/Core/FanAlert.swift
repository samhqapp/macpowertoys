#if MPT_EXTRAS
import Foundation

/// The heat alert (owner, 2026-12-05, "Its own Alerts section"): one notification when the picked sensor reaches
/// `celsius`. With `boost` on, the fans also run at Max until the sensor is `cooler` °C under the alert line.
/// `enabled` off sends nothing and starts no boost.
nonisolated struct FanAlert: Equatable, Sendable {
    static let sensorKey = "fan.alert.sensor"
    static let celsiusKey = "fan.alert.celsius"
    static let boostKey = "fan.alert.boost"
    static let enabledKey = "fan.alert.enabled"
    static let range = 50...110
    static let defaultCelsius = 95
    static let cooler = 10.0
    /// The shortest time between two notifications, so a core that hovers at the line never spams.
    static let cooldown: TimeInterval = 600

    /// CPU average (owner, 2026-12-05): one core spikes past the line under light load. The page saves the sensor
    /// only on a hand pick, so a Mac that never picked follows this default.
    var sensor = FanSensor.cpuAverage
    var celsius = defaultCelsius
    var boost = true
    var enabled = true

    static func saved(_ defaults: UserDefaults = .standard) -> FanAlert {
        FanAlert(sensor: defaults.string(forKey: sensorKey).flatMap(FanSensor.init(rawValue:)) ?? FanAlert().sensor,
                 celsius: min(max(defaults.object(forKey: celsiusKey) as? Int ?? defaultCelsius, range.lowerBound), range.upperBound),
                 boost: defaults.object(forKey: boostKey) as? Bool ?? true,
                 enabled: defaults.object(forKey: enabledKey) as? Bool ?? true)
    }

    /// True once the sensor is `cooler` °C under the line: the alert re-arms and a boost ends.
    func isCool(_ reading: Double) -> Bool { reading <= Double(celsius) - Self.cooler }
}

/// When to send: at or over the line, at most once until the sensor cools by `FanAlert.cooler`, and never twice
/// inside `FanAlert.cooldown`.
nonisolated struct FanAlertGate: Equatable, Sendable {
    private(set) var armed = true
    private(set) var lastSent: TimeInterval?

    mutating func shouldSend(_ reading: Double, alert: FanAlert, now: TimeInterval) -> Bool {
        guard alert.enabled, reading.isFinite else { return false }
        if alert.isCool(reading) { armed = true }
        guard armed, reading >= Double(alert.celsius), lastSent.map({ now - $0 >= FanAlert.cooldown }) ?? true else { return false }
        armed = false
        lastSent = now
        return true
    }
}
#endif
