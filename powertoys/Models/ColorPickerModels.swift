import AppKit
import Foundation

enum ColorCopyFormat: String, CaseIterable, Codable, Identifiable, Sendable {
    case hex, hexa, rgb, rgba, hsl, hsla, cssVariable, swiftUI, nsColor
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cssVariable: "CSS Variable"
        case .swiftUI: "SwiftUI"
        case .nsColor: "NSColor"
        default: rawValue.uppercased()
        }
    }
}

/// Every saved color and project: what Color Picker Pro syncs with iCloud and writes as a backup. No paths or keys.
struct ColorLibrary: Codable, Equatable, Sendable {
    var history: [ColorSample]
    var projects: [ColorProject]

    /// Drops colors with NaN or infinite parts and clamps the rest, so a bad iCloud copy or backup never lands.
    var sanitized: ColorLibrary { ColorLibrary(history: history.compactMap(\.sanitized), projects: projects) }
}

struct ColorProject: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    /// Optional so data saved before palette locks still decodes.
    var locked: Bool?

    var isLocked: Bool { locked == true }
}

struct ColorSample: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double
    var createdAt = Date()
    var isPinned = false
    var projectID: UUID?
    /// The user's own name and note; nil until set, so older saved colors decode unchanged.
    var name: String?
    var note: String?

    var color: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }

    /// Nil when a part is NaN or infinite (an Int conversion of it traps); otherwise every part clamped to 0...1.
    /// Every color from a file, iCloud or a backup passes through here before it is saved.
    var sanitized: ColorSample? {
        let parts = [red, green, blue, alpha]
        guard parts.allSatisfy(\.isFinite) else { return nil }
        if parts.allSatisfy({ (0...1).contains($0) }) { return self }
        var s = ColorSample(id: id, red: min(max(red, 0), 1), green: min(max(green, 0), 1), blue: min(max(blue, 0), 1),
                            alpha: min(max(alpha, 0), 1), createdAt: createdAt, isPinned: isPinned, projectID: projectID)
        s.name = name
        s.note = note
        return s
    }

    func matches(_ other: ColorSample, tolerance: Double = 0.0005) -> Bool {
        abs(red - other.red) < tolerance &&
        abs(green - other.green) < tolerance &&
        abs(blue - other.blue) < tolerance &&
        abs(alpha - other.alpha) < tolerance
    }

    nonisolated func string(_ format: ColorCopyFormat) -> String {
        let r = Int((red * 255).rounded())
        let g = Int((green * 255).rounded())
        let b = Int((blue * 255).rounded())
        let a = Int((alpha * 255).rounded())
        let hsl = hslComponents
        switch format {
        case .hex: return String(format: "#%02X%02X%02X", r, g, b)
        case .hexa: return String(format: "#%02X%02X%02X%02X", r, g, b, a)
        case .rgb: return "rgb(\(r), \(g), \(b))"
        case .rgba: return "rgba(\(r), \(g), \(b), \(decimal(alpha)))"
        case .hsl: return "hsl(\(Int(hsl.h.rounded())), \(Int((hsl.s * 100).rounded()))%, \(Int((hsl.l * 100).rounded()))%)"
        case .hsla: return "hsla(\(Int(hsl.h.rounded())), \(Int((hsl.s * 100).rounded()))%, \(Int((hsl.l * 100).rounded()))%, \(decimal(alpha)))"
        case .cssVariable: return "--color: \(string(.hexa));"
        case .swiftUI: return "Color(red: \(decimal(red)), green: \(decimal(green)), blue: \(decimal(blue)), opacity: \(decimal(alpha)))"
        case .nsColor: return "NSColor(srgbRed: \(decimal(red)), green: \(decimal(green)), blue: \(decimal(blue)), alpha: \(decimal(alpha)))"
        }
    }

    nonisolated private var hslComponents: (h: Double, s: Double, l: Double) {
        let maximum = max(red, green, blue)
        let minimum = min(red, green, blue)
        let lightness = (maximum + minimum) / 2
        guard maximum != minimum else { return (0, 0, lightness) }
        let delta = maximum - minimum
        let saturation = lightness > 0.5 ? delta / (2 - maximum - minimum) : delta / (maximum + minimum)
        let hue: Double
        if maximum == red { hue = (green - blue) / delta + (green < blue ? 6 : 0) }
        else if maximum == green { hue = (blue - red) / delta + 2 }
        else { hue = (red - green) / delta + 4 }
        return (hue * 60, saturation, lightness)
    }

    nonisolated private func decimal(_ value: Double) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).precision(.fractionLength(0...3)))
    }
}
