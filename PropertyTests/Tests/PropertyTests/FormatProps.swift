import AppKit
import Foundation
import XCTest
@testable import MPTLogic

private typealias RulerUnit = MPTLogic.Unit

/// Splits "999.9 KB" into (999.9, "KB"), using the given decimal separator.
private func split(_ text: String, separator: String = ".") -> (Double, String)? {
    let parts = text.split(separator: " ")
    guard parts.count == 2, let number = Double(parts[0].replacingOccurrences(of: separator, with: ".")) else { return nil }
    return (number, String(parts[1]))
}

/// Mixes plain random sizes with values right under each 1000 step, where rounding rolls over.
private func byteCount(_ g: inout Gen) -> Int64 {
    let power = Int64(pow(1_000.0, Double(g.int(1...6))))
    switch g.int(0...2) {
    case 0: return Int64(g.int(0...Int(Int32.max))) * Int64(g.int(1...1_000_000))
    case 1: return power - Int64(g.int(0...Int(min(power / 1_000 * 2, Int64(Int32.max)))))
    default: return Int64(g.int(0...10_000))
    }
}

@MainActor
final class ByteFormatProps: XCTestCase {
    private let units = ["B", "KB", "MB", "GB", "TB", "PB", "EB"]

    /// 31cb8008 "Keep compact disk capacities readable": the shown number stays under 1000 for every unit but the top
    /// one, and the unit matches the size.
    func testCompactDiskBytesNeverRollsOver() {
        forAll("compactDiskBytes stays under 1000") { g in
            let bytes = byteCount(&g)
            let text = TrayPopoverLayout.compactDiskBytes(bytes, fractionLength: g.int(0...2))
            guard let (number, unit) = split(text), let index = units.firstIndex(of: unit) else { return "\(bytes): \(text)" }
            if bytes <= 0 { return text == "0 KB" ? nil : "\(bytes): \(text)" }
            if number >= 1_000, unit != units.last { return "\(bytes): \(text)" }
            let shown = number * pow(1_000, Double(index))
            return abs(shown - Double(bytes)) <= pow(1_000, Double(index)) * 0.5 ? nil : "\(bytes): \(text) is off"
        }
    }

    /// The same rule for Cloud Sync's sizes (f170d0a7), which keeps one decimal.
    func testRcloneBytesNeverRollsOver() {
        forAll("RcloneProjectionFormat.bytes stays under 1000") { g in
            let bytes = byteCount(&g)
            let text = RcloneProjectionFormat.bytes(bytes)
            guard let (number, unit) = split(text), let index = units.firstIndex(of: unit) else { return "\(bytes): \(text)" }
            if number >= 1_000, unit != "PB" { return "\(bytes): \(text)" }
            let shown = number * pow(1_000, Double(index))
            return abs(shown - Double(bytes)) <= pow(1_000, Double(index)) * 0.05 + 0.5 ? nil : "\(bytes): \(text) is off"
        }
        // Minimal counterexample: it showed "1000.0 KB".
        XCTAssertEqual(RcloneProjectionFormat.bytes(999_950), "1.0 MB")
        XCTAssertEqual(RcloneProjectionFormat.bytes(999_949), "999.9 KB")
    }

    /// Cloud Sync's ETA text: whole seconds add back to the input, and no field reaches its next unit.
    func testRcloneDurationAddsUp() {
        forAll("RcloneProjectionFormat.duration adds up") { g in
            let seconds = g.pick([g.double(0.001...59.999), g.double(60...86_399), g.double(86_400...1e9)])
            let text = RcloneProjectionFormat.duration(seconds)
            let fields = text.split(separator: " ").map { (Int($0.dropLast())!, $0.last!) }
            let limits: [Character: Int] = ["d": .max, "h": 24, "m": 60, "s": 60]
            let scale: [Character: Int] = ["d": 86_400, "h": 3_600, "m": 60, "s": 1]
            for (value, unit) in fields where value >= limits[unit]! { return "\(seconds): \(text)" }
            let total = fields.reduce(0) { $0 + $1.0 * scale[$1.1]! }
            let whole = Int(seconds)
            let dropped = fields.last.map { scale[$0.1]! } ?? 1
            return whole - total >= 0 && whole - total < dropped ? nil : "\(seconds): \(text) is \(total) s"
        }
        XCTAssertEqual(RcloneProjectionFormat.duration(0), "Not available")
        XCTAssertEqual(RcloneProjectionFormat.duration(-5), "Not available")
    }
}

@MainActor
final class ColorProps: XCTestCase {
    /// Color Picker copy formats: hex is always # plus six hex digits, and reading it back lands within half a step.
    func testHexRoundTrip() {
        forAll("ColorSample hex round-trip") { g in
            let sample = ColorSample(red: g.double(0...1), green: g.double(0...1), blue: g.double(0...1), alpha: g.double(0...1))
            let hex = sample.string(.hex), hexa = sample.string(.hexa)
            guard hex.count == 7, hexa.hasPrefix(hex), hexa.count == 9, let value = Int(hex.dropFirst(), radix: 16)
            else { return "\(sample): \(hex) \(hexa)" }
            let back = [Double(value >> 16 & 0xFF), Double(value >> 8 & 0xFF), Double(value & 0xFF)].map { $0 / 255 }
            for (a, b) in zip(back, [sample.red, sample.green, sample.blue]) where abs(a - b) > 0.5 / 255 + 1e-12 {
                return "\(sample): \(hex) reads back \(back)"
            }
            return nil
        }
    }

    /// hsl text stays in CSS range: hue 0-360, saturation and lightness 0-100%.
    func testHSLInRange() {
        forAll("ColorSample hsl in range") { g in
            let sample = ColorSample(red: g.double(0...1), green: g.double(0...1), blue: g.double(0...1), alpha: 1)
            let text = sample.string(.hsl)
            let numbers = text.dropFirst(4).dropLast().split(separator: ",").map {
                Int($0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")) ?? -1
            }
            guard numbers.count == 3, (0...360).contains(numbers[0]), (0...100).contains(numbers[1]), (0...100).contains(numbers[2])
            else { return "\(sample): \(text)" }
            return nil
        }
    }
}

@MainActor
final class RulerProps: XCTestCase {
    /// The locale entry: millimeter and inch fields use the field's own decimal separator, never a forced dot.
    func testDimensionStringUsesLocaleSeparator() {
        let locales = ["en_US", "de_DE", "fr_FR", "hi_IN", "ar_SA", "pt_BR"].map(Locale.init(identifier:))
        forAll("rulerDimensionString uses the locale separator") { g in
            let locale = g.pick(locales), pixels = g.double(1...20_000)
            let unit: RulerUnit = g.pick([.millimeters, .inches])
            let text = rulerDimensionString(fromPixelLength: pixels, unit: unit, screen: nil, locale: locale)
            let formatter = NumberFormatter()
            formatter.locale = locale
            formatter.numberStyle = .decimal
            formatter.usesGroupingSeparator = false
            guard let parsed = formatter.number(from: text)?.doubleValue else { return "\(locale.identifier) \(unit.rawValue): \(text)" }
            let expected = rulerDimensionValue(fromPixelLength: pixels, unit: unit, screen: nil)
            return abs(parsed - expected) <= (unit == .inches ? 0.0005 : 0.05) + 1e-9 ? nil : "\(locale.identifier): \(text) not \(expected)"
        }
        // Minimal counterexample: it showed "1,000.1", which the field's own formatter (no grouping) read as nothing.
        XCTAssertEqual(rulerDimensionString(fromPixelLength: 2_835, unit: .millimeters, screen: nil, locale: Locale(identifier: "en_US")), "1000.1")
    }

    /// A length typed in any unit and shown again comes back to the same whole pixel count.
    func testPixelRoundTripExhaustive() {
        for unit in [RulerUnit.pixels, .millimeters, .inches] {
            for pixels in 1...4_000 {
                let value = rulerDimensionValue(fromPixelLength: CGFloat(pixels), unit: unit, screen: nil)
                XCTAssertEqual(rulerPixelLength(fromDimensionValue: value, unit: unit, screen: nil), CGFloat(pixels), "\(unit.rawValue) \(pixels)")
            }
        }
    }

    /// FreeRuler's ticks nest: large ticks are a multiple of medium, medium of small, for every unit.
    func testTickLayoutNests() {
        for unit in [RulerUnit.pixels, .millimeters, .inches] {
            let layout = RulerTickLayout(unit: unit, dpi: 144, dpmm: 144 / 25.4)
            XCTAssertEqual(layout.largeTicks % layout.mediumTicks, 0)
            XCTAssertEqual(layout.mediumTicks % layout.smallTicks, 0)
            if let tiny = layout.tinyTicks { XCTAssertEqual(layout.smallTicks % tiny, 0) }
            XCTAssertGreaterThan(layout.tickScale, 0)
        }
    }
}
