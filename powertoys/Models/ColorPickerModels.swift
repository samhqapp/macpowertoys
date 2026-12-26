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

/// Every saved color, palette and project: what Color Picker Pro syncs with iCloud and writes as a backup. No paths or keys.
struct ColorLibrary: Codable, Equatable, Sendable {
    var history: [ColorSample]
    var projects: [ColorProject]
    /// The level above palettes ("Projects" in the UI). Empty in data saved before projects; `withWorkspaces` fills it.
    var workspaces: [CPWorkspace] = []

    /// Drops colors with NaN or infinite parts and clamps the rest, so a bad iCloud copy or backup never lands.
    var sanitized: ColorLibrary {
        ColorLibrary(history: history.compactMap(\.sanitized), projects: projects, workspaces: workspaces).withWorkspaces
    }

    /// The one-time move into projects: with no project yet, "My palettes" is made, and every palette without a
    /// known project joins the first one. Only fields are added; no palette or color is dropped. Running it again
    /// changes nothing. "My palettes" has a fixed id, so two Macs that both move their data sync into one project.
    var withWorkspaces: ColorLibrary {
        var out = self
        if out.workspaces.isEmpty { out.workspaces = [CPWorkspace(id: CPWorkspace.myPalettesID, name: "My palettes")] }
        let known = Set(out.workspaces.map(\.id)), first = out.workspaces[0].id
        for i in out.projects.indices where !(out.projects[i].workspaceID.map(known.contains) ?? false) {
            out.projects[i].workspaceID = first
        }
        return out
    }
}

extension ColorLibrary {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        history = try c.decode([ColorSample].self, forKey: .history)
        projects = try c.decode([ColorProject].self, forKey: .projects)
        workspaces = try c.decodeIfPresent([CPWorkspace].self, forKey: .workspaces) ?? []
    }
}

/// A project ("Projects" in the UI): one client's palettes. Named CPWorkspace because palettes are `ColorProject`.
struct CPWorkspace: Codable, Identifiable, Equatable, Sendable {
    static let myPalettesID = UUID(uuidString: "6D7950A1-0000-4000-8000-00000000C01F")!
    var id = UUID()
    var name: String
}

struct ColorProject: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    /// Optional so data saved before palette locks still decodes.
    var locked: Bool?
    /// The project (CPWorkspace) this palette belongs to; nil only in data saved before projects.
    var workspaceID: UUID?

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
        switch format {
        case .hex: return String(format: "#%02X%02X%02X", r, g, b)
        case .hexa: return String(format: "#%02X%02X%02X%02X", r, g, b, a)
        case .rgb: return "rgb(\(r), \(g), \(b))"
        case .rgba: return "rgba(\(r), \(g), \(b), \(decimal(alpha)))"
        case .hsl, .hsla:
            let hsl = hslComponents
            let hue = Int(hsl.h.rounded()) % 360
            let components = "\(hue), \(Int((hsl.s * 100).rounded()))%, \(Int((hsl.l * 100).rounded()))%"
            return format == .hsl ? "hsl(\(components))" : "hsla(\(components), \(decimal(alpha)))"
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
        // Near white, subtracting the maximum from 2 first can round away its distance from 1.
        let saturation = lightness > 0.5 ? delta / ((1 - maximum) + (1 - minimum)) : delta / (maximum + minimum)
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
