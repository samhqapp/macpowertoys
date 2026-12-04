import Foundation

/// One read of the chip's die sensors: the average of the live CPU dies (`Tp*` P-cores, `Te*` E-cores), the average
/// of the live GPU dies (`Tg*`), and the hottest single CPU die. Power-gated dies and stuck keys read -4, 0, or 40,
/// and some keys hold constants below 20, so only other readings in 20-110 °C count.
/// `others` holds the extra sensors the Fan page can follow: the P-core and E-core averages, the SSD, the battery,
/// and the Wi-Fi module (the hottest of each group's keys).
nonisolated struct FanTemperatures: Equatable, Sendable {
    var cpu: Double?
    var gpu: Double?
    var hottest: Double?
    var others: [FanSensor: Double] = [:]

    static let dropouts: Set<Double> = [-4, 0, 40]

    static func live(_ readings: [Double]) -> [Double] {
        readings.filter { !dropouts.contains($0) && (20..<110).contains($0) }
    }

    private static func mean(_ values: [Double]) -> Double? { values.isEmpty ? nil : values.reduce(0, +) / Double(values.count) }

    static func reading(cpu: [Double], gpu: [Double]) -> FanTemperatures {
        let cpu = live(cpu), gpu = live(gpu)
        return FanTemperatures(cpu: mean(cpu), gpu: mean(gpu), hottest: cpu.max())
    }

    /// Keys by SMC prefix: `Tp` P-cores, `Te` E-cores, `Tg` GPU, `TH0` SSD, `TB` battery, `TW0P` Wi-Fi.
    static func reading(_ keys: [String: Double]) -> FanTemperatures {
        let values = { (prefix: String) in live(keys.filter { $0.key.hasPrefix(prefix) }.map(\.value)) }
        let performance = values("Tp"), efficiency = values("Te")
        var result = reading(cpu: performance + efficiency, gpu: values("Tg"))
        let others: [(FanSensor, Double?)] = [(.performanceCores, mean(performance)), (.efficiencyCores, mean(efficiency)),
                                              (.ssd, values("TH0").max()), (.battery, values("TB").max()),
                                              (.wifi, values("TW0P").max())]
        for case let (sensor, celsius?) in others { result.others[sensor] = celsius }
        return result
    }

    /// The reading a sensor gives now, or nil when this Mac has no live key for it.
    func celsius(_ sensor: FanSensor) -> Double? {
        switch sensor {
        case .automatic: [cpu, gpu].compactMap(\.self).max()
        case .cpuAverage: cpu
        case .gpuAverage: gpu
        case .hottestCore: hottest
        default: others[sensor]
        }
    }

    /// Every value rounded to a whole degree, for the UI.
    var rounded: FanTemperatures {
        FanTemperatures(cpu: cpu?.rounded(), gpu: gpu?.rounded(), hottest: hottest?.rounded(),
                        others: others.mapValues { $0.rounded() })
    }
}

/// What the fans follow (owner, 2026-12-04, "Fans react to"). Automatic is the hotter of the CPU and GPU averages,
/// as before. The hottest-core safety and the locked 80 °C end hold whatever is picked.
nonisolated enum FanSensor: String, CaseIterable, Sendable {
    case automatic, cpuAverage, performanceCores, efficiencyCores, hottestCore, gpuAverage, ssd, battery, wifi

    static let storageKey = "fan.sensor"

    static func saved(_ defaults: UserDefaults = .standard) -> FanSensor {
        defaults.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? .automatic
    }

    func save(_ defaults: UserDefaults = .standard) {
        if self == .automatic { defaults.removeObject(forKey: Self.storageKey) } else { defaults.set(rawValue, forKey: Self.storageKey) }
    }

    var name: String {
        switch self {
        case .automatic: "Automatic"
        case .cpuAverage: "CPU average"
        case .performanceCores: "Performance cores"
        case .efficiencyCores: "Efficiency cores"
        case .hottestCore: "Hottest core"
        case .gpuAverage: "GPU average"
        case .ssd: "SSD"
        case .battery: "Battery"
        case .wifi: "Wi-Fi module"
        }
    }

    var detail: String? { self == .automatic ? "Hotter of CPU and GPU" : nil }

    var symbol: String {
        switch self {
        case .automatic: "wand.and.stars"
        case .cpuAverage: "cpu"
        case .performanceCores: "bolt"
        case .efficiencyCores: "leaf"
        case .hottestCore: "flame"
        case .gpuAverage: "display"
        case .ssd: "internaldrive"
        case .battery: "battery.75percent"
        case .wifi: "wifi"
        }
    }

    var section: String? {
        switch self {
        case .automatic: nil
        case .cpuAverage, .performanceCores, .efficiencyCores, .hottestCore: "CPU"
        case .gpuAverage: "GPU"
        case .ssd, .battery, .wifi: "Other"
        }
    }

    /// The thing the caption says the fans keep near a target, such as "the CPU" in "Keeps the CPU near 58 °C".
    var noun: String {
        switch self {
        case .automatic, .cpuAverage: "the CPU"
        case .performanceCores: "the performance cores"
        case .efficiencyCores: "the efficiency cores"
        case .hottestCore: "the hottest core"
        case .gpuAverage: "the GPU"
        case .ssd: "the SSD"
        case .battery: "the battery"
        case .wifi: "the Wi-Fi module"
        }
    }
}

nonisolated enum CPUTemperatureSensor {
    static let diagnosticKey = "MPTDiagnosticCPUCelsius"
    private static let prefixes = ["Tp", "Te", "Tg", "TH0", "TB", "TW0P"]
    private static let lock = NSLock()
    nonisolated(unsafe) private static var keys: [String]?

    static func read(_ smc: SMCSession) -> FanTemperatures {
        lock.lock()
        if keys == nil {
            keys = smc.keyNames().filter { key in prefixes.contains { key.hasPrefix($0) } && smc.read(key)?.type == "flt " }
        }
        let names = keys ?? []
        lock.unlock()
        return .reading(Dictionary(uniqueKeysWithValues: names.compactMap { key in smc.number(key).map { (key, $0) } }))
    }

    /// One raw reading for the UI. The `MPTDiagnosticCPUCelsius` default replaces the CPU average for screenshot checks.
    static func read() -> FanTemperatures? {
        let sample = UserDefaults.standard.double(forKey: diagnosticKey)
        if sample > 0 { return FanTemperatures(cpu: sample, gpu: nil, hottest: sample) }
        return SMCSession().map { read($0) }
    }
}

/// Heat steps for the Fan input, the CPU die average, which reads about 10-17 °C under the hottest core: idle and
/// light use sit under 46 °C, long builds and games hold 57-68 °C, and from 76 °C the hottest core is near the chip's
/// 100-105 °C limit. The steps are the hottest-core steps (56, 70, 85, 95 °C) through the 2026-11-21 trace fit.
nonisolated enum CPUHeat: Equatable, Sendable {
    case normal, warm, hot, veryHot, nearLimit

    init(celsius: Double) {
        self = switch celsius {
        case ..<46: .normal
        case ..<57: .warm
        case ..<68: .hot
        case ..<76: .veryHot
        default: .nearLimit
        }
    }

    var word: String {
        switch self {
        case .normal: "normal"
        case .warm: "warm"
        case .hot: "hot"
        case .veryHot: "very hot"
        case .nearLimit: "near the limit"
        }
    }

    static func help(_ celsius: Int, name: String = FanInput.cpuName) -> String {
        "\(name) \(celsius) °C · \(Self(celsius: Double(celsius)).word)"
    }
}
