import SwiftUI
import SamUI

// shortcut: header geometry lives in the app because SamUI 2.4.7 has only SamLinearToolHeader (28 pt editorial icon); move it there when SamUI adds a 32 pt Linear page header row.
enum MainPaneMetrics {
    static let headerIcon: CGFloat = 32
    static let headerPadding: CGFloat = 10
}

extension SamWindowCanvas {
    // shortcut: `isApplet` is the only SamUI 2.4.7 way to center the traffic lights on C = 22 for the 44 pt v15 toolbar; use a v15 canvas flag when SamUI adds one.
    static let mainWindow = Self(width: 902 + DemoMode.mainWindowExtraWidth, height: 792, sidebarWidth: SamLinearMetrics.sidebarWidth, isApplet: true)
}

struct MainPageHistory: Equatable {
    static let limit = 50
    private(set) var back: [String] = []
    private(set) var forward: [String] = []

    mutating func record(from old: String, to new: String) {
        guard old != new else { return }
        back.append(old)
        if back.count > Self.limit { back.removeFirst() }
        forward.removeAll()
    }

    mutating func goBack(from current: String) -> String? {
        guard let page = back.popLast() else { return nil }
        forward.append(current)
        return page
    }

    mutating func goForward(from current: String) -> String? {
        guard let page = forward.popLast() else { return nil }
        back.append(current)
        return page
    }
}

/// The v15 Linear shell: the 215 pt sidebar and one pane on the window surface, with no texture.
struct MainWindowShell<Sidebar: View, Content: View>: View {
    @ViewBuilder let sidebar: Sidebar
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(maxHeight: .infinity).clipped()
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).clipped()
        }
        .background(SamLinearColor.window)
        .ignoresSafeArea()
        .samFixedCanvas(.mainWindow)
        .samNeutralControls()
    }
}

/// A captioned group of v14 setting rows inside the Linear pane body.
struct MainSection<Content: View>: View {
    var title: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: SamLinearMetrics.sectionCaptionBelow) {
            if let title { SamLinearSectionCaption(title) }
            SamCard { content }
        }
    }
}

/// `ToolIconView` for the package parts that take an `Image` and do not mask it: scaled-down logo files have no soft edge
/// of their own, so an unmasked row icon looks cut out with stepped corners.
enum MainToolIcon {
    static func image(for tool: any Tool, size: CGFloat = SamLinearEditorialMetrics.toolIcon) -> Image {
        let art: Image? = if let url = tool.iconFileURL { Image(nsImage: NSImage(byReferencing: url)) }
            else if !tool.logoAsset.isEmpty { Image(tool.logoAsset) } else { nil }
        return Image(size: CGSize(width: size, height: size)) { context in
            let tile = CGRect(x: 0, y: 0, width: size, height: size)
            context.clip(to: Path(roundedRect: tile, cornerRadius: ToolIconTile.radius(size)))
            if let art {
                context.draw(art, in: tile)
            } else {
                context.fill(Path(tile), with: .color(ToolIconTile.ground))
                var glyph = context.resolve(ToolIconTile.glyph(for: tool))
                glyph.shading = .color(ToolIconTile.ink)
                let room = size * (1 - 2 * ToolIconTile.inset), scale = room / max(glyph.size.width, glyph.size.height)
                let fit = CGSize(width: glyph.size.width * scale, height: glyph.size.height * scale)
                context.draw(glyph, in: CGRect(x: (size - fit.width) / 2, y: (size - fit.height) / 2, width: fit.width, height: fit.height))
            }
        }
    }

    static var app: Image { Image(nsImage: NSImage(named: "AppIcon") ?? NSApp.applicationIconImage) }
}
