import SwiftUI
import SamUI

struct ToolIconView: View {
    let tool: any Tool
    var size: CGFloat

    var body: some View {
        Group {
            if let art = ToolIconTile.art(for: tool, size: size) {
                Image(nsImage: art).resizable().scaledToFit()
            } else {
                symbolIcon
            }
        }
        .toolIconTile(size: size)
    }

    private var symbolIcon: some View {
        ToolIconTile.glyph(for: tool)
            .resizable()
            .rotationEffect(.degrees(tool.iconRotation))
            .scaledToFit()
            .padding(size * ToolIconTile.inset)
            .frame(width: size, height: size)
            .foregroundStyle(ToolIconTile.ink)
            .background(ToolIconTile.ground)
    }
}

/// The tile every tool icon shares. A tool with no artwork gets its glyph on the neutral tile: Midnight in Light and
/// Porcelain in Dark.
enum ToolIconTile {
    static let inset: CGFloat = 0.22
    static let ground = Color("ToolTileGround"), ink = Color("ToolTileInk")
    private static var drawn: [String: NSImage] = [:]

    static func radius(_ size: CGFloat) -> CGFloat { size * 112 / 512 }
    static func glyph(for tool: any Tool) -> Image { ToolGlyph(rawValue: tool.id)?.image ?? Image(systemName: tool.icon) }

    /// The tool's own artwork as a rounded tile of `size` points, or nil when it has none.
    static func art(for tool: any Tool, size: CGFloat) -> NSImage? {
        // The file of a separate app has a new name after each update of that app.
        let source = tool.iconFileURL?.path ?? tool.logoAsset
        guard !source.isEmpty else { return nil }
        let key = "\(source) \(size)"
        if let image = drawn[key] { return image }
        let art = tool.iconFileURL == nil ? NSImage(named: source) : NSImage(contentsOfFile: source)
        guard let image = art?.smoothed(size: size, rounded: true) else { return nil }
        drawn[key] = image
        return image
    }
}

extension NSImage {
    /// The same picture without jagged edges at a small size. SwiftUI takes single pixels out of a large image and skips
    /// the rest, even with high interpolation, so a 512 px icon at 24 pt got stepped corners and stray light pixels.
    func smoothed(size side: CGFloat? = nil, rounded: Bool = false) -> NSImage {
        NSImage(size: side.map { NSSize(width: $0, height: $0) } ?? size, flipped: false) { frame in
            guard let context = NSGraphicsContext.current else { return false }
            context.imageInterpolation = .medium // averages the pixels; `.high` skips some
            if rounded {
                context.cgContext.addPath(RoundedRectangle(cornerRadius: ToolIconTile.radius(frame.width)).path(in: frame).cgPath)
                context.cgContext.clip()
            }
            self.draw(in: frame)
            return true
        }
    }
}

extension View {
    func toolIconTile(size: CGFloat) -> some View {
        frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: ToolIconTile.radius(size)))
    }
}
