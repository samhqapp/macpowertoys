import SwiftUI
import SamUI

struct ToolIconView: View {
    let tool: any Tool
    var size: CGFloat

    var body: some View {
        Group {
            if let iconFileURL = tool.iconFileURL {
                AsyncImage(url: iconFileURL) { image in
                    image
                        .resizable()
                        .scaledToFit()
                } placeholder: {
                    symbolIcon
                }
            } else if tool.logoAsset.isEmpty {
                symbolIcon
            } else {
                Image(tool.logoAsset)
                    .resizable()
                    .scaledToFit()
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

    static func radius(_ size: CGFloat) -> CGFloat { size * 112 / 512 }
    static func glyph(for tool: any Tool) -> Image { ToolGlyph(rawValue: tool.id)?.image ?? Image(systemName: tool.icon) }
}

extension View {
    func toolIconTile(size: CGFloat) -> some View {
        frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: ToolIconTile.radius(size)))
    }
}
