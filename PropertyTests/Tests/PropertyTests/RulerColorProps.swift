import Foundation
import XCTest
@testable import MPTLogic

/// Every number in a copied color string, in order ("rgba(1, 2, 3, 0.5)" -> [1, 2, 3, 0.5]).
private func numbers(_ text: String) -> [Double] {
    text.split { !"0123456789.".contains($0) }.compactMap { Double($0) }
}

@MainActor
final class ColorFormatProps: XCTestCase {
    /// Hidden rule: every copy format parses back to the sampled color within one step of its own precision
    /// (one 8-bit level for rgb, 0.0005 for the 3-decimal SwiftUI and NSColor strings), with dot decimals in any locale.
    func testEveryFormatParsesBack() {
        forAll("color formats parse back") { g in
            // Samples come from NSColor.usingColorSpace(.sRGB), which clamps wide-gamut picks into 0-1.
            let sample = ColorSample(red: g.double(0...1), green: g.double(0...1), blue: g.double(0...1), alpha: g.double(0...1))
            let channels = [sample.red, sample.green, sample.blue]
            let byte = channels.map { ($0 * 255).rounded() }
            for format in [ColorCopyFormat.rgb, .rgba] {
                let text = sample.string(format), parsed = numbers(text)
                guard Array(parsed.prefix(3)) == byte else { return text }
                if format == .rgba, abs(parsed[3] - sample.alpha) > 0.0005 { return text }
            }
            for format in [ColorCopyFormat.swiftUI, .nsColor] {
                let text = sample.string(format), parsed = numbers(text)
                guard parsed.count == 4, zip(parsed, channels + [sample.alpha]).allSatisfy({ abs($0 - $1) <= 0.0005 }) else { return text }
            }
            let css = sample.string(.cssVariable)
            return css == "--color: \(sample.string(.hexa));" ? nil : css
        }
    }
}
