#if MPT_EXTRAS
import Foundation

/// Plain names for single SMC temperature keys, for the "Fans react to" menu. Our own map, written from public facts:
/// the Asahi Linux SMC notes (TB0T battery, TCHP charger, Ts0P and Ts1P palm rest), the Linux macsmc device trees
/// (TH0x NAND, TB0T battery hotspot), the key list in exelban/stats (MIT: Tp, Te, Tg cores, TaL and TaR airflow,
/// TB1T and TB2T battery, Tm memory, TH0 SSD), and the Intel key names those sources share (TC0P CPU proximity).
/// Macs Fan Control calls the TPD keys "Power Management Die". A live key with no public meaning shows in the last
/// group, "Unlabeled", as "Sensor TD00" (owner, 2026-12-05), so the menu never shows a made-up name. TW0P has no
/// entry: the Airport Proximity summary row reads it.
nonisolated enum FanSensorCatalog {
    struct Entry: Equatable, Sendable {
        let name: String
        let group: String
        let symbol: String
    }

    static let unlabeled = "Unlabeled"
    /// The single keys that stay at the top of the menu; every other key sits under "More sensors" (owner, 2026-12-05).
    static let mainKeys: Set<String> = ["TC0P", "TG0P", "TCHP", "TA0P", "TaLP", "TaRF", "Ts0P"]
    /// Menu order of the groups. Every entry uses one of these.
    static let groups = ["CPU", "GPU", "Memory", "Power", "Storage", "Airflow and case", "Other", unlabeled]

    private struct Family {
        let prefix: String
        let name: String
        let group: String
        let symbol: String
    }

    /// The names Macs Fan Control, TG Pro, and Stats show, so the owner sees the same words.
    private static let exact: [String: Entry] = [
        "TC0P": Entry(name: "CPU Proximity", group: "CPU", symbol: "cpu"),
        "TC0D": Entry(name: "CPU Die", group: "CPU", symbol: "cpu"),
        "TC0E": Entry(name: "CPU Die Virtual", group: "CPU", symbol: "cpu"),
        "TC0F": Entry(name: "CPU Die Filtered", group: "CPU", symbol: "cpu"),
        "TC0H": Entry(name: "CPU Heatsink", group: "CPU", symbol: "cpu"),
        "TCAD": Entry(name: "CPU Package", group: "CPU", symbol: "cpu"),
        "TG0P": Entry(name: "GPU Proximity", group: "GPU", symbol: "display"),
        "TG0D": Entry(name: "GPU Die", group: "GPU", symbol: "display"),
        "TG0H": Entry(name: "GPU Heatsink", group: "GPU", symbol: "display"),
        "TM0P": Entry(name: "DIMM Proximity", group: "Memory", symbol: "memorychip"),
        "Tm0P": Entry(name: "Mainboard Proximity", group: "Other", symbol: "rectangle.connected.to.line.below"),
        "TN0P": Entry(name: "Northbridge Proximity", group: "Other", symbol: "rectangle.connected.to.line.below"),
        "TN0D": Entry(name: "Northbridge Die", group: "Other", symbol: "rectangle.connected.to.line.below"),
        "TN0H": Entry(name: "Northbridge Heatsink", group: "Other", symbol: "rectangle.connected.to.line.below"),
        "TB0T": Entry(name: "Battery Hotspot", group: "Power", symbol: "battery.75percent"),
        "TCHP": Entry(name: "Charger Proximity", group: "Power", symbol: "powerplug"),
        "TH0x": Entry(name: "NAND", group: "Storage", symbol: "internaldrive"),
        "Ts0P": Entry(name: "Palm Rest", group: "Airflow and case", symbol: "hand.raised"),
        "Ts1P": Entry(name: "Palm Rest 2", group: "Airflow and case", symbol: "hand.raised"),
        "TaLP": Entry(name: "Airflow Left", group: "Airflow and case", symbol: "wind"),
        "TaRF": Entry(name: "Airflow Right", group: "Airflow and case", symbol: "wind"),
        "TA0P": Entry(name: "Ambient", group: "Airflow and case", symbol: "thermometer.sun"),
        "TA1P": Entry(name: "Ambient 2", group: "Airflow and case", symbol: "thermometer.sun"),
        "TL0P": Entry(name: "LCD Proximity", group: "Other", symbol: "display"),
        "TI0P": Entry(name: "Thunderbolt Proximity", group: "Other", symbol: "bolt.horizontal"),
        "TI1P": Entry(name: "Thunderbolt Proximity 2", group: "Other", symbol: "bolt.horizontal"),
        "TTLD": Entry(name: "Thunderbolt Left", group: "Other", symbol: "bolt.horizontal"),
        "TTRD": Entry(name: "Thunderbolt Right", group: "Other", symbol: "bolt.horizontal"),
    ]

    /// Checked in order, so a longer prefix comes before a shorter one ("Tpx" before "Tp").
    private static let families = [
        Family(prefix: "Tpx", name: "CPU Performance Cluster", group: "CPU", symbol: "bolt"),
        Family(prefix: "Tp", name: "CPU Performance Core", group: "CPU", symbol: "bolt"),
        Family(prefix: "Tex", name: "CPU Efficiency Cluster", group: "CPU", symbol: "leaf"),
        Family(prefix: "Te", name: "CPU Efficiency Core", group: "CPU", symbol: "leaf"),
        Family(prefix: "Tg", name: "GPU Core", group: "GPU", symbol: "square.grid.3x3"),
        Family(prefix: "Tm", name: "Memory Proximity", group: "Memory", symbol: "memorychip"),
        Family(prefix: "TPD", name: "Power Management Die", group: "Power", symbol: "bolt.circle"),
        Family(prefix: "TB", name: "Battery", group: "Power", symbol: "battery.75percent"),
        Family(prefix: "TH", name: "SSD", group: "Storage", symbol: "internaldrive"),
        Family(prefix: "TaL", name: "Airflow Left", group: "Airflow and case", symbol: "wind"),
        Family(prefix: "TaR", name: "Airflow Right", group: "Airflow and case", symbol: "wind"),
        Family(prefix: "Ta", name: "Airflow", group: "Airflow and case", symbol: "wind"),
    ]

    private static func family(_ key: String) -> Family? {
        guard key.count == 4 else { return nil }
        return families.first { key.hasPrefix($0.prefix) }
    }

    /// True when the key has a name here.
    static func isNamed(_ key: String) -> Bool { exact[key] != nil || family(key) != nil }

    /// A four-letter SMC temperature key, such as "TD00". Every live one gets a menu row.
    static func isTemperatureKey(_ key: String) -> Bool { key.utf8.count == 4 && key.hasPrefix("T") }

    /// The row an unnamed key gets: its SMC key as the name, so nothing is guessed.
    static func unlabeledEntry(_ key: String) -> Entry { Entry(name: "Sensor \(key)", group: unlabeled, symbol: "thermometer.medium") }

    /// Power-gated and stuck keys read -4, 0, or 40, and constants and unused slots read under 10 (such as 1, 2, 9.1).
    static func isLive(_ celsius: Double) -> Bool {
        celsius.isFinite && (10..<110).contains(celsius) && !FanTemperatures.dropouts.contains(celsius)
    }

    /// Names for the keys this Mac reads live, in SMC order. A family's keys are numbered by their place among its
    /// live keys ("CPU Performance Core 3"), always, so "Battery 1" never clashes with the "Battery" summary.
    static func entries(for liveKeys: [String]) -> [String: Entry] {
        var result: [String: Entry] = [:]
        var members: [String: [String]] = [:]
        for key in liveKeys where result[key] == nil {
            if let entry = exact[key] {
                result[key] = entry
            } else if let family = family(key) {
                if members[family.prefix]?.contains(key) != true { members[family.prefix, default: []].append(key) }
            } else if isTemperatureKey(key) {
                result[key] = unlabeledEntry(key)
            }
        }
        for family in families {
            guard let keys = members[family.prefix] else { continue }
            for (index, key) in keys.enumerated() {
                result[key] = Entry(name: "\(family.name) \(index + 1)", group: family.group, symbol: family.symbol)
            }
        }
        return result
    }

    private static let seen = SeenTemperatureKeys()

    /// Remembers keys that read live once and names them. The set only grows, so a key that drops out for a tick
    /// keeps its name.
    @discardableResult
    static func record(_ readings: [String: Double]) -> [String: Entry] {
        seen.update(readings.filter { isTemperatureKey($0.key) && isLive($0.value) }.map(\.key))
    }

    static func entry(_ key: String) -> Entry? { seen.current[key] }
    static var known: [String: Entry] { seen.current }
}

/// The live keys seen so far, in SMC order, and their names.
private nonisolated final class SeenTemperatureKeys: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [String] = []
    private var entries: [String: FanSensorCatalog.Entry] = [:]

    var current: [String: FanSensorCatalog.Entry] { lock.withLock { entries } }

    func update(_ live: [String]) -> [String: FanSensorCatalog.Entry] {
        lock.withLock {
            let added = live.filter { entries[$0] == nil && !keys.contains($0) }
            guard !added.isEmpty else { return entries }
            keys = (keys + added).sorted()
            entries = FanSensorCatalog.entries(for: keys)
            return entries
        }
    }
}
#endif
