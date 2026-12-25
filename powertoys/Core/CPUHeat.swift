#if MPT_EXTRAS
import Foundation

/// One read of the chip's die sensors: the average of the live CPU dies (`Tp*` P-cores, `Te*` E-cores), the average
/// of the live GPU dies (`Tg*`), and the hottest single CPU die. Power-gated dies and stuck keys read -4, 0, or 40,
/// and some keys hold constants below 20, so only other readings in 20-110 °C count. A die counts up to 150 °C, so the
/// hottest-core safety still sees a chip past 110 °C.
/// `others` holds the summary sensors the Fan page can follow: the P-core and E-core averages, the SSD, the battery,
/// and the Wi-Fi module (the hottest of each group's keys). `keys` holds every single temperature key that read live,
/// named or not (`FanSensorCatalog`), such as "TB1T": 32.5.
nonisolated struct FanTemperatures: Equatable, Sendable {
    var cpu: Double?
    var gpu: Double?
    var hottest: Double?
    var others: [FanSensor: Double] = [:]
    var keys: [String: Double] = [:]

    static let dropouts: Set<Double> = [-4, 0, 40]

    static let dieCeiling = 150.0

    static func live(_ readings: [Double], below ceiling: Double = 110) -> [Double] {
        readings.filter { !dropouts.contains($0) && (20..<ceiling).contains($0) }
    }

    private static func mean(_ values: [Double]) -> Double? { values.isEmpty ? nil : values.reduce(0, +) / Double(values.count) }

    static func reading(cpu: [Double], gpu: [Double]) -> FanTemperatures {
        let cpu = live(cpu, below: dieCeiling), gpu = live(gpu, below: dieCeiling)
        return FanTemperatures(cpu: mean(cpu), gpu: mean(gpu), hottest: cpu.max())
    }

    /// Keys by SMC prefix: `Tp` P-cores, `Te` E-cores, `Tg` GPU, `TH0` SSD, `TB` battery, `TW0P` Wi-Fi.
    static func reading(_ keys: [String: Double]) -> FanTemperatures {
        let values = { (prefix: String, ceiling: Double) in
            live(keys.filter { $0.key.hasPrefix(prefix) }.map(\.value), below: ceiling)
        }
        let performance = values("Tp", dieCeiling), efficiency = values("Te", dieCeiling)
        var result = reading(cpu: performance + efficiency, gpu: values("Tg", dieCeiling))
        let others: [(FanSensor, Double?)] = [(.performanceCores, mean(performance)), (.efficiencyCores, mean(efficiency)),
                                              (.ssd, values("TH0", 110).max()), (.battery, values("TB", 110).max()),
                                              (.wifi, values("TW0P", 110).max())]
        for case let (sensor, celsius?) in others { result.others[sensor] = celsius }
        result.keys = keys.filter { FanSensorCatalog.isTemperatureKey($0.key) && FanSensorCatalog.isLive($0.value) }
        return result
    }

    /// The reading a sensor gives now, or nil when this Mac has no live key for it.
    func celsius(_ sensor: FanSensor) -> Double? {
        switch sensor {
        case .automatic: [cpu, gpu].compactMap(\.self).max()
        case .cpuAverage: cpu
        case .gpuAverage: gpu
        case .hottestCore: hottest
        case .key(let key): keys[key]
        default: others[sensor]
        }
    }

    /// Every value rounded to a whole degree, for the UI.
    var rounded: FanTemperatures {
        FanTemperatures(cpu: cpu?.rounded(), gpu: gpu?.rounded(), hottest: hottest?.rounded(),
                        others: others.mapValues { $0.rounded() }, keys: keys.mapValues { $0.rounded() })
    }
}

/// What the fans follow (owner, 2026-12-04, "Fans react to"). Automatic is the hotter of the CPU and GPU averages,
/// as before. `key` follows one SMC key, such as the palm rest or one GPU core (`FanSensorCatalog` names it).
/// The hottest-core safety and the locked 80 °C end hold whatever is picked.
nonisolated enum FanSensor: Hashable, Sendable {
    case automatic, cpuAverage, performanceCores, efficiencyCores, hottestCore, gpuAverage, ssd, battery, wifi
    case key(String)

    /// The summary sensors every Mac lists, in menu order.
    static let summaries: [FanSensor] = [.automatic, .cpuAverage, .performanceCores, .efficiencyCores, .hottestCore,
                                         .gpuAverage, .ssd, .battery, .wifi]
    static let storageKey = "fan.sensor"
    private static let keyPrefix = "smc:"

    var rawValue: String {
        switch self {
        case .automatic: "automatic"
        case .cpuAverage: "cpuAverage"
        case .performanceCores: "performanceCores"
        case .efficiencyCores: "efficiencyCores"
        case .hottestCore: "hottestCore"
        case .gpuAverage: "gpuAverage"
        case .ssd: "ssd"
        case .battery: "battery"
        case .wifi: "wifi"
        case .key(let key): Self.keyPrefix + key
        }
    }

    init?(rawValue: String) {
        if rawValue.hasPrefix(Self.keyPrefix) {
            let key = String(rawValue.dropFirst(Self.keyPrefix.count))
            guard key.utf8.count == 4, key.hasPrefix("T") else { return nil }
            self = .key(key)
        } else if let summary = Self.summaries.first(where: { $0.rawValue == rawValue }) {
            self = summary
        } else {
            return nil
        }
    }

    static func saved(_ defaults: UserDefaults = .standard) -> FanSensor {
        defaults.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? .automatic
    }

    func save(_ defaults: UserDefaults = .standard) {
        if self == .automatic { defaults.removeObject(forKey: Self.storageKey) } else { defaults.set(rawValue, forKey: Self.storageKey) }
    }

    /// The SMC key prefixes the 1 s fan tick must read for this pick, on top of the CPU and GPU dies.
    var tickPrefixes: [String] {
        switch self {
        case .ssd: ["TH0"]
        case .battery: ["TB"]
        case .wifi: ["TW0P"]
        case .key(let key): [key]
        default: []
        }
    }

    private var entry: FanSensorCatalog.Entry? {
        if case .key(let key) = self { FanSensorCatalog.entry(key) } else { nil }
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
        case .wifi: "Airport Proximity"
        case .key(let key): entry?.name ?? "Sensor \(key)"
        }
    }

    /// The menu row's small text. A key row shows its SMC key, so search finds "TC0P" as well as "proximity".
    var detail: String? {
        switch self {
        case .automatic: "Hotter of CPU and GPU"
        case .wifi: "TW0P"
        case .key(let key): key
        default: nil
        }
    }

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
        case .key: entry?.symbol ?? "thermometer.medium"
        }
    }

    var section: String? {
        switch self {
        case .automatic: nil
        case .cpuAverage, .performanceCores, .efficiencyCores, .hottestCore: "CPU"
        case .gpuAverage: "GPU"
        case .ssd: "Storage"
        case .battery: "Power"
        case .wifi: "Other"
        case .key: entry?.group ?? "Other"
        }
    }

    /// The menu shows main rows first and the rest under "More sensors".
    var isMain: Bool {
        if case .key(let key) = self { FanSensorCatalog.mainKeys.contains(key) } else { true }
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
        case .key: "the " + Self.sentenceCase(name)
        }
    }

    /// "Palm Rest" becomes "palm rest" and "CPU Proximity" becomes "CPU proximity"; "NAND" keeps its capitals.
    private static func sentenceCase(_ name: String) -> String {
        name.split(separator: " ").map { word in word.dropFirst().contains(where: \.isLowercase) ? word.lowercased() : String(word) }
            .joined(separator: " ")
    }

    /// The menu's rows: Automatic, then each group's summaries and named keys in `FanSensorCatalog.groups` order.
    static func menu(keys: [String: FanSensorCatalog.Entry]) -> [FanSensor] {
        let singles = keys.keys.sorted()
        return [.automatic] + FanSensorCatalog.groups.flatMap { group in
            summaries.filter { $0.section == group } + singles.filter { keys[$0]?.group == group }.map(FanSensor.key)
        }
    }
}

nonisolated enum CPUTemperatureSensor {
    static let diagnosticKey = "MPTDiagnosticCPUCelsius"
    /// The CPU and GPU dies every tick reads for the averages and the hottest-core safety.
    private static let diePrefixes = ["Tp", "Te", "Tg"]
    private static let lock = NSLock()
    nonisolated(unsafe) private static var keys: [String]?

    /// Every temperature key this SMC lists as a float, found once per process.
    private static func temperatureKeys(_ smc: SMCSession) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        if keys == nil { keys = smc.keyNames().filter { $0.hasPrefix("T") && smc.read($0)?.type == "flt " } }
        return keys ?? []
    }

    /// `all` reads every temperature key for the Fan page's menu (about 330 keys here). The 1 s fan tick reads only
    /// the dies and what `sensor` needs (about 135 keys), so a long menu costs nothing while the page is closed.
    static func read(_ smc: SMCSession, sensor: FanSensor = .automatic, also other: FanSensor? = nil,
                     all: Bool = false) -> FanTemperatures {
        let wanted = diePrefixes + sensor.tickPrefixes + (other?.tickPrefixes ?? [])
        let names = all ? temperatureKeys(smc) : temperatureKeys(smc).filter { key in wanted.contains { key.hasPrefix($0) } }
        let readings = Dictionary(uniqueKeysWithValues: names.compactMap { key in smc.number(key).map { (key, $0) } })
        if all { FanSensorCatalog.record(readings) }
        return .reading(readings)
    }

    /// One full read for the UI. The `MPTDiagnosticCPUCelsius` default replaces the CPU average for screenshot checks.
    static func read() -> FanTemperatures? {
        let sample = UserDefaults.standard.double(forKey: diagnosticKey)
        if sample > 0 { return FanTemperatures(cpu: sample, gpu: nil, hottest: sample) }
        return SMCSession().map { read($0, all: true) }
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
#endif
