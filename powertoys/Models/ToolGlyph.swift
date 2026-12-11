import SwiftUI
import SamUI

nonisolated enum ToolGlyph: String, CaseIterable {
    case cloudSync = "rclone"
    case logs, ruler, awake
    case colorPicker = "color-picker"
    case textExtractor = "text-extractor"
    case inputDevices = "input-devices"
    case portman
    case macTweaks = "mac-tweaks"
    case stageManager = "stage-manager"
    case openWith = "open-with"

    var symbol: String {
        switch self {
        case .cloudSync: "cloud"
        case .logs: "EventViewerGlyph"
        case .ruler: "ruler"
        case .awake: "eye"
        case .colorPicker: "eyedropper"
        case .textExtractor: "text.viewfinder"
        case .inputDevices: "computermouse"
        case .portman: "PortmanStatusGlyph"
        case .macTweaks: "MacTweaksGlyph"
        case .stageManager: "rectangle.leftthird.inset.filled"
        case .openWith: "arrow.triangle.branch"
        }
    }

    @MainActor private static var assetImages: [ToolGlyph: NSImage] = [:]

    @MainActor var assetNSImage: NSImage? {
        guard isAsset else { return nil }
        if let image = Self.assetImages[self] { return image }
        guard let source = NSImage(named: symbol) else { return nil }
        let image = StatusItemIcon.rasterized(source).0
        image.isTemplate = true
        Self.assetImages[self] = image
        return image
    }

    @MainActor var assetImage: Image? {
        guard let image = assetNSImage else { return nil }
        return Image(nsImage: image).renderingMode(.template)
    }

    var isAsset: Bool { [.portman, .logs, .macTweaks].contains(self) }

    @MainActor var image: Image { assetImage ?? Image(systemName: symbol) }

    var rotation: Double { self == .ruler ? -45 : 0 }
}

extension Tool {
    var iconRotation: Double { ToolGlyph(rawValue: id)?.rotation ?? 0 }
}
