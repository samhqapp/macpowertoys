import Foundation
import XCTest
@testable import MPTLogic

@MainActor
final class AwakeProps: XCTestCase {
    private func anySeconds(_ g: inout Gen) -> TimeInterval {
        g.pick([.nan, .infinity, -.infinity, -1, 0, 0.4, 59.9, 60, 1_800, 3_600, TimeInterval(Int32.max), 1e300,
                g.double(-10_000...10_000_000), g.grid(0...86_400, step: 60)])
    }

    override func tearDown() {
        AwakeService.shared.setMode(.passive)
        AwakeService.shared.shutdown()
        UserDefaults.standard.removeObject(forKey: "awake.configuration.v1")
    }

    /// b17e184e: the 1 s timer runs only while a deadline or an attached process needs watching.
    func testRequiresTimerExhaustive() {
        for mode in AwakeMode.allCases {
            for pid in [nil, Int32(42)] {
                var configuration = AwakeConfiguration()
                configuration.mode = mode
                configuration.attachedProcessID = pid
                let expected = mode == .timed || mode == .until || (mode == .indefinite && pid != nil)
                XCTAssertEqual(AwakeService.requiresTimer(configuration), expected, "\(mode) pid \(String(describing: pid))")
            }
        }
    }

    /// 5689efcc: a missing or non-positive process id is never "running"; a protected running process (launchd, which
    /// answers EPERM) stays attached.
    func testProcessIsRunning() {
        XCTAssertTrue(AwakeService.processIsRunning(getpid()))
        XCTAssertTrue(AwakeService.processIsRunning(1), "launchd answers EPERM but is running")
        XCTAssertFalse(AwakeService.processIsRunning(99_999_999), "no such pid")
        forAll("non-positive pids are never running", runs: 200) { g in
            let pid = Int32(g.int(Int(Int32.min)...0))
            return AwakeService.processIsRunning(pid) ? "\(pid)" : nil
        }
    }

    /// 5689efcc, fc8b9f3b: whatever presets come in (NaN, infinity, negatives, duplicates, 30 of them), at most eight
    /// unique, sorted, valid ones of at least a minute are kept, and every label renders without trapping.
    func testPresetsStayBounded() {
        forAll("Awake presets stay bounded", runs: 500) { g in
            let input = (0..<g.int(0...30)).map { _ in anySeconds(&g) }
            AwakeService.shared.setPresets(input)
            let presets = AwakeService.shared.configuration.presets
            let ok = presets.count <= 8 && zip(presets, presets.dropFirst()).allSatisfy { $0 < $1 }
                && presets.allSatisfy { $0 >= 60 && AwakeService.isValidDuration($0) }
            _ = presets.map(AwakeService.presetLabel)
            return ok ? nil : "\(input): \(presets)"
        }
    }

    /// fc8b9f3b and the hidden rule "Awake deadlines never go negative": a timed request either is refused (and
    /// changes nothing) or gives a future deadline, an interval of at least 1 s, and a remaining time of 0 or more.
    func testTimedDeadlineNeverNegative() {
        forAll("Awake timed deadline", runs: 300) { g in
            let service = AwakeService.shared
            service.setMode(.passive)
            let seconds = anySeconds(&g)
            let before = Date(), interval = service.configuration.intervalSeconds
            service.setMode(.timed, duration: seconds)
            let c = service.configuration
            if !AwakeService.isValidDuration(seconds) {
                return c.mode == .passive && c.expiresAt == nil && c.intervalSeconds == interval ? nil : "\(seconds) accepted: \(c)"
            }
            guard c.mode == .timed, c.intervalSeconds >= 1, let expiry = c.expiresAt, expiry > before,
                  let remaining = service.remaining, remaining >= 0, remaining <= max(1, seconds) + 1 else {
                return "\(seconds): \(c) remaining \(String(describing: service.remaining))"
            }
            _ = AwakeService.duration(remaining)
            return nil
        }
    }

    /// An "until" time already in the past turns Awake off instead of running with a negative remaining time.
    func testPastUntilTurnsOff() {
        forAll("Awake past until", runs: 200) { g in
            let service = AwakeService.shared
            service.setMode(.until, until: Date().addingTimeInterval(-g.double(0...1e9)))
            return service.configuration.mode == .passive && service.remaining == nil ? nil : "\(service.configuration)"
        }
    }

    /// fc8b9f3b: the countdown label never traps, whatever the seconds value.
    func testDurationLabelNeverTraps() {
        forAll("Awake duration label") { g in
            let seconds = anySeconds(&g)
            let label = AwakeService.duration(seconds)
            return label.isEmpty || label.hasPrefix("-") ? "\(seconds): \(label)" : nil
        }
    }
}

@MainActor
final class TweakSearchProps: XCTestCase {
    private let all = [TweakSearch.micLock] + TweakCatalog.items

    /// Hidden rule: typing a tweak's exact name (any case, accents, or outer spaces) puts that tweak first.
    func testExactNameComesFirst() {
        var g = Gen(seed: Gen.seed)
        for item in all {
            var query = item.title
            if g.bool() { query = query.uppercased() }
            if g.bool() { query = g.pick(["  ", "\t", " "]) + query + g.pick(["", " ", "\n"]) }
            let first = TweakSearch.results(for: query, in: all).first
            XCTAssertEqual(first?.title, item.title, "\(query) (seed \(Gen.seed))")
        }
    }

    /// 2e0d5f40, e03a9f99: search never crashes on junk, never invents or repeats rows, and an empty query lists all.
    func testSearchStaysASubset() {
        let letters = Array("abcdefghijklmnopqrstuvwxyz -éÜ日1🙂")
        let ids = Set(all.map(\.id))
        XCTAssertEqual(ids.count, all.count, "tweak ids repeat")
        XCTAssertEqual(TweakSearch.results(for: "  ", in: all).map(\.id), all.map(\.id))
        forAll("tweak search subset", runs: Gen.runs / 20) { g in
            let query = String((0..<g.int(0...14)).map { _ in g.pick(letters) })
            let found = TweakSearch.results(for: query, in: all).map(\.id)
            return Set(found).count == found.count && Set(found).isSubset(of: ids) ? nil : "\(query): \(found)"
        }
    }

    /// Hidden rule: every catalog row parses, and every category has a place in the Mac Tweaks sidebar.
    func testEveryCategoryHasASidebarGroup() {
        let grouped = Set(TweakCatalog.sidebarGroups.flatMap(\.categories))
        XCTAssertGreaterThan(TweakCatalog.items.count, 50)
        for item in all {
            XCTAssertTrue(grouped.contains(item.category), "\(item.id) category \(item.category) is not in the sidebar")
            XCTAssertFalse(item.title.isEmpty || item.summary.isEmpty || item.id.isEmpty, item.id)
        }
    }
}

final class TextExtractorSettingsProps: XCTestCase {
    /// c44df961 and the settings-migration rule: any saved subset of Text Extractor keys decodes, missing keys take
    /// their defaults, and a full round trip keeps every value.
    func testSettingsDecodeAnySubset() throws {
        var g = Gen(seed: Gen.seed)
        for run in 0..<300 {
            let full = TextExtractorSettings(speed: g.pick(TextRecognitionSpeed.allCases), languageCorrection: g.bool(),
                                             preferredLanguages: (0..<g.int(0...3)).map { _ in g.pick(["en-US", "de", "ja"]) },
                                             detectCodes: g.bool())
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(full)) as? [String: Any])
            XCTAssertEqual(try JSONDecoder().decode(TextExtractorSettings.self, from: JSONEncoder().encode(full)), full)
            for key in object.keys where g.bool() { object.removeValue(forKey: key) }
            let decoded = try JSONDecoder().decode(TextExtractorSettings.self, from: JSONSerialization.data(withJSONObject: object))
            let defaults = TextExtractorSettings()
            XCTAssertEqual(decoded.speed, object["speed"] == nil ? defaults.speed : full.speed, "run \(run)")
            XCTAssertEqual(decoded.languageCorrection, object["languageCorrection"] == nil ? defaults.languageCorrection : full.languageCorrection)
            XCTAssertEqual(decoded.preferredLanguages, object["preferredLanguages"] == nil ? [] : full.preferredLanguages)
            XCTAssertEqual(decoded.detectCodes, object["detectCodes"] == nil ? defaults.detectCodes : full.detectCodes)
        }
    }
}
