import AppKit
import SwiftUI

/// One-color 16 pt sidebar glyphs with 1.5 pt strokes, drawn from each tool's own icon.
/// Template SVG assets `SidebarGlyph<Name>`; the sidebar tints them `secondary`, `ink` when selected.
enum SidebarGlyph {
    static let allTools = "SidebarGlyphAllTools"
    /// The Fans SF Symbol, the same in the sidebar, the menu bar and every row.
    static let fan = "fan"
    /// The Apps by Sam row's SF Symbol.
    static let appsBySam = "heart"
    /// The Pro tools row's SF Symbol.
    static let proTools = "star"

    /// A 16 pt glyph, an asset or an SF Symbol, as pixels for 1x and 2x screens, so a separate app can hand it to MacPowerToys.
    static func pixels(_ name: String) -> Data? {
        guard let source = NSImage(named: name) ?? StatusItemIcon.largeSymbol(name) else { return nil }
        let image = NSImage(size: NSSize(width: 16, height: 16))
        for scale in [1, 2] {
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16 * scale, pixelsHigh: 16 * scale, bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
            bitmap.size = image.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            source.draw(in: NSRect(origin: .zero, size: image.size))
            NSGraphicsContext.restoreGraphicsState()
            image.addRepresentation(bitmap)
        }
        return image.tiffRepresentation(using: .lzw, factor: 0)
    }

    /// The template glyph for a built-in tool; the others show their SF Symbol.
    static func glyph(for toolID: String) -> Image? { assetName(for: toolID).map { Image($0) } }

    static func assetName(for toolID: String) -> String? {
        switch toolID {
        case "rclone": "SidebarGlyphRSync"
        #if MPT_EXTRAS
        case "logs": "SidebarGlyphEventViewer"
        case "portman": "SidebarGlyphPortman"
        case "system-control": "SidebarGlyphSystemControl"
        #endif
        case "ruler": "SidebarGlyphRuler"
        case "awake": "SidebarGlyphKwake"
        case "color-picker": "SidebarGlyphColorPicker"
        case "text-extractor": "SidebarGlyphTextExtractor"
        case "input-devices": "SidebarGlyphInputDevices"
        case "stage-manager": "SidebarGlyphStageManager"
        // The Pro checkout ships this asset in NotesArt.xcassets; a free build has no Notes tool.
        case "notes": "SidebarGlyphNotes"
        default: nil
        }
    }

    /// The glyph in `color`, or white on a rounded `tile` (System Settings style). Vector until drawn.
    static func image(_ source: NSImage, color: NSColor, tile: NSColor? = nil, size: CGFloat = 16) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            var glyphRect = rect
            if let tile {
                tile.setFill()
                NSBezierPath(roundedRect: rect, xRadius: size * 0.22, yRadius: size * 0.22).fill()
                glyphRect = rect.insetBy(dx: size * 0.13, dy: size * 0.13)
            }
            let glyph = tinted(source, color: tile == nil ? color : .white, size: glyphRect.size)
            // A tile shrinks the glyph and its strokes; four small offsets restore the line weight.
            let offsets: [CGFloat] = tile == nil ? [0] : [-size * 0.012, size * 0.012]
            for dx in offsets { for dy in offsets { glyph.draw(in: glyphRect.offsetBy(dx: dx, dy: dy)) } }
            return true
        }
    }

    private static func tinted(_ source: NSImage, color: NSColor, size: NSSize) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            source.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }
}
