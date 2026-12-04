import Foundation
import XCTest
@testable import MPTLogic

/// The "Fans react to" list (owner, 2026-12-05: "it does not have proximity one and other stuff that regular fan
/// control apps provide"): every named key gets a plain name, a group, and an icon, no two rows share a name, and junk
/// readings never show.
@MainActor
final class FanSensorProps: XCTestCase {
    /// Every float temperature key the M4 Pro (Mac16,7) SMC lists, read 2026-12-05.
    private static let m4ProKeys = """
        TAOL TB0T TB1T TB2T TCHP TCMb TCMz TD00 TD01 TD02 TD03 TD04 TD10 TD11 TD12 TD13 TD14 TD20 TD21 TD22 TD23 TD24
        TDBP TDCR TDEC TDEL TDER TDTP TDVx TDeL TDeR TF2S TH0a TH0b TH0x TMVR TPD0 TPD1 TPD2 TPD3 TPD4 TPD5 TPD6 TPD7
        TPD8 TPD9 TPDX TPDa TPDb TPDc TPDd TPDe TPDf TPH3 TPMP TPSP TRD0 TRD1 TRD2 TRD3 TRD4 TRD5 TRD6 TRD7 TRD8 TRD9
        TRDX TRDa TRDb TRDc TRDd TRDe TRDf TS0P TSG1 TUD0 TUD1 TUD2 TUD3 TUD4 TUD5 TUD6 TUD7 TUD8 TUD9 TUDX TUDa TUDb
        TUDc TUDd TUDe TUDf TVA0 TVD0 TVMD TVMR TVMX TVMr TVMx TVS0 TVS1 TVS2 TVV0 TVXX TVXh TVXm TVXs TVh0 TVh1 TVm0
        TVmS TVmd TVms TVxx TW0P Ta00 Ta01 Ta04 Ta05 Ta08 Ta09 Ta0K Ta0L Ta0O Ta0P Ta0R Ta0S TaLP TaLT TaLW TaRF TaRT
        TaRW TaTP Te04 Te05 Te06 Te0R Te0S Te0T Tex0 Tex1 Tex2 Tex3 TfC0 TfC1 TfC2 TfC3 TfC4 Tg04 Tg05 Tg0K Tg0L Tg0R
        Tg0S Tg0X Tg0Y Tg0d Tg0e Tg0j Tg0k Tg0y Tg0z Tg1E Tg1F Tg1U Tg1V Tg1c Tg1d Tg1k Tg1l Tp00 Tp01 Tp02 Tp04 Tp05
        Tp06 Tp08 Tp09 Tp0A Tp0C Tp0D Tp0E Tp0G Tp0H Tp0I Tp0K Tp0L Tp0M Tp0O Tp0P Tp0Q Tp0S Tp0T Tp0U Tp0W Tp0X Tp0Y
        Tp0a Tp0b Tp0c Tp0d Tp0e Tp0f Tp0g Tp0i Tp0k Tp0l Tp0m Tp0n Tp0o Tp0q Tp0t Tp0u Tp0v Tp0w Tp1i Tp1j Tp1k Tp1m
        Tp1n Tp1o Tp1q Tp1t Tp1u Tp1v Tp1w Tp1x Tp1y Tp1z Tp20 Tp21 Tp22 Tp23 Tp24 Tp25 Tp26 Tp27 Tp28 Tp29 Tp2A Tp2B
        Tp2C Tp2D Tp2E Tp2G Tp2I Tp2J Tp2K Tp2L Tp2M Tp2N Tp2O Tp2Q Tp2R Tp2S Tp2T Tp2U Tp2V Tp2W Tp2X Tpx0 Tpx1 Tpx2
        Tpx3 Tpx4 Tpx5 Tpx8 Tpx9 TpxA TpxB TpxC TpxD Ts00 Ts01 Ts02 Ts04 Ts05 Ts06 Ts08 Ts09 Ts0A Ts0C Ts0D Ts0E Ts0G
        Ts0H Ts0I Ts0K Ts0L Ts0M Ts0O Ts0P Ts0Q Ts0R Ts0T Ts0U Ts0W Ts1P Tsx0 Tsx1 Tz11 Tz12 Tz13 Tz14 Tz15 Tz16 Tz17
        Tz18 Tz1j TC0P TC0D TC0H TG0P TG0D TM0P TA0P TA1P TL0P TI0P TI1P Tm0p Tm1p Tm02
        """.split(whereSeparator: \.isWhitespace).map(String.init)

    private func randomKey(_ g: inout Gen) -> String {
        let letters = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        return "T" + String((0..<3).map { _ in g.pick(letters) })
    }

    func testEveryNamedKeyHasANameGroupAndIconAndNoNameRepeats() {
        forAll("FanSensorCatalog names every live key once", runs: Gen.runs / 4) { g in
            let pool = Self.m4ProKeys + (0..<g.int(0...40)).map { _ in randomKey(&g) }
            let live = Array(Set(pool.filter { _ in g.int(0...4) > 0 })).sorted()
            let entries = FanSensorCatalog.entries(for: live)
            for key in live where FanSensorCatalog.isNamed(key) && entries[key] == nil { return "\(key): named but no entry" }
            for (key, entry) in entries {
                guard live.contains(key) else { return "\(key): entry for a key that is not live" }
                guard !entry.name.isEmpty, !entry.symbol.isEmpty else { return "\(key): empty name or icon" }
                guard FanSensorCatalog.groups.contains(entry.group) else { return "\(key): unknown group \(entry.group)" }
            }
            let names = entries.values.map(\.name) + FanSensor.summaries.map(\.name)
            guard Set(names).count == names.count else {
                let repeated = Dictionary(grouping: names, by: \.self).filter { $0.value.count > 1 }.keys
                return "repeated names \(repeated.sorted())"
            }
            return nil
        }
    }

    func testJunkReadingsNeverCountAsLive() {
        for junk in [0, -4, 40, 1, 2, 9.1, 5.2, 110, 150, -20, .nan, .infinity, -.infinity] {
            XCTAssertFalse(FanSensorCatalog.isLive(junk), "\(junk) °C must be hidden")
        }
        forAll("FanSensorCatalog.isLive keeps 10-110 °C") { g in
            let celsius = g.double(-50...200)
            let expected = (10..<110).contains(celsius) && ![0, -4, 40].contains(celsius)
            return FanSensorCatalog.isLive(celsius) == expected ? nil : "\(celsius): isLive \(!expected)"
        }
        let reading = FanTemperatures.reading(["TB1T": 32.5, "TB2T": 0, "TCHP": 40, "TVMX": 61, "Ts0P": 9.1, "TaLP": 41.2])
        XCTAssertEqual(reading.keys, ["TB1T": 32.5, "TaLP": 41.2, "TVMX": 61], "Only keys with a live reading show")
    }

    func testPickSurvivesSavingAndTheMenuListsEachSensorOnceInGroups() {
        forAll("FanSensor raw value round-trips and the menu stays grouped", runs: Gen.runs / 4) { g in
            let live = Self.m4ProKeys.filter { _ in g.bool() }
            let entries = FanSensorCatalog.entries(for: live)
            let menu = FanSensor.menu(keys: entries)
            guard Set(menu).count == menu.count else { return "menu repeats a row" }
            guard menu.first == .automatic else { return "Automatic is not first" }
            guard menu.count == FanSensor.summaries.count + entries.count else { return "menu misses a sensor" }
            let sections = menu.dropFirst().compactMap { sensor in
                if case .key(let key) = sensor { entries[key]?.group } else { sensor.section }
            }
            guard sections.count == menu.count - 1 else { return "a row has no group" }
            let runs = sections.reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }
            guard Set(runs).count == runs.count else { return "a group is split: \(runs)" }
            for sensor in menu where FanSensor(rawValue: sensor.rawValue) != sensor { return "\(sensor.rawValue) does not round-trip" }
            return nil
        }
        XCTAssertNil(FanSensor(rawValue: "smc:../x"), "A bad saved key falls back to Automatic")
        XCTAssertEqual(FanSensor(rawValue: "smc:Ts0P"), .key("Ts0P"))
    }
}
