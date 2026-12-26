import AppKit
import ImageIO
import SamUI
import SwiftUI

/// Window Control's display picker (owner pick 2026-12-14, "Wallpaper minis"): each display drawn small at its real
/// arrangement and relative size, with its own wallpaper, a thin menu bar, and the strip's stage cards when on.
struct StageDisplayMinis: View {
    let displays: [StageConnectedDisplay]
    let config: StageManagerConfig
    let selectedDisplayID: StageDisplayID?
    let recentApps: (StageDisplayID) -> [String]
    let onSelect: (StageDisplayID) -> Void
    @State private var width: CGFloat = 0

    private static let gap = SamLinearMetrics.miniScreenGap
    private static let band = SamLinearMetrics.miniScreenLabelGap + SamLinearMetrics.miniScreenLabel
    private static let outset = SamLinearMetrics.selectionRing + SamLinearMetrics.selectionRingGap

    var body: some View {
        let placed = placements
        ZStack(alignment: .topLeading) {
            ForEach(placed, id: \.display.id) { item in
                tile(item.display, size: item.rect.size)
                    .offset(x: item.rect.minX - Self.outset, y: item.rect.minY - Self.outset)
            }
        }
        .frame(width: placed.map(\.rect.maxX).max().map { $0 + Self.outset }, alignment: .topLeading)
        .frame(height: (placed.map(\.rect.maxY).max() ?? 0) + Self.band + Self.outset, alignment: .topLeading)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private func tile(_ display: StageConnectedDisplay, size: CGSize) -> some View {
        let displayConfig = config.displayConfig(for: display.id, name: display.name)
        let selected = display.id == selectedDisplayID
        return Button { onSelect(display.id) } label: {
            VStack(alignment: .center, spacing: SamLinearMetrics.miniScreenLabelGap - Self.outset) {
                StageMiniScreen(display: display, displayConfig: displayConfig,
                                apps: displayConfig.isEnabled ? recentApps(display.id) : [])
                    .frame(width: size.width, height: size.height)
                    .samLinearSelectionRing(selected, radius: SamLinearMetrics.miniScreenRadius)
                VStack(spacing: 2) {
                    Text(display.name).linearText(weight: .medium).lineLimit(1)
                    Text(status(displayConfig)).linearText(SamLinearMetrics.caption, color: SamLinearColor.muted).lineLimit(1)
                }
                .frame(width: size.width + 2 * Self.outset)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(display.name), \(status(displayConfig))")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("stage-manager.display.\(display.id).mini")
    }

    private func status(_ displayConfig: StageDisplayConfig) -> String {
        displayConfig.isEnabled ? "Window Control on · strip on \(displayConfig.stripEdge.title.lowercased())" : "Off"
    }

    /// Screens keep their real arrangement and relative size; each screen to the right of another gets the gap, and
    /// each screen below another gets room for the name above it.
    private var placements: [(display: StageConnectedDisplay, rect: CGRect)] {
        guard let first = displays.first?.axFrame else { return [] }
        let bounds = displays.dropFirst().reduce(first) { $0.union($1.axFrame) }
        let left = { (frame: CGRect) in CGFloat(displays.filter { $0.axFrame.maxX <= frame.minX }.count) }
        let above = { (frame: CGRect) in CGFloat(displays.filter { $0.axFrame.maxY <= frame.minY }.count) }
        let columns = displays.map { left($0.axFrame) }.max() ?? 0
        let rows = displays.map { above($0.axFrame) }.max() ?? 0
        let room = max(1, width - columns * Self.gap - 2 * Self.outset)
        let scale = min(room / max(1, bounds.width),
                        SamLinearMetrics.miniScreenHeight * (rows + 1) / max(1, bounds.height))
        return displays.map { display in
            let frame = display.axFrame
            let left = left(frame), above = above(frame)
            let rect = CGRect(x: Self.outset + (frame.minX - bounds.minX) * scale + left * Self.gap,
                              y: Self.outset + (frame.minY - bounds.minY) * scale + above * Self.band,
                              width: frame.width * scale, height: frame.height * scale)
            return (display, rect)
        }
    }
}

/// One display drawn small: its wallpaper, a thin menu bar, and (when Window Control is on) three stage cards on the
/// strip edge with the recent apps' icons.
private struct StageMiniScreen: View {
    let display: StageConnectedDisplay
    let displayConfig: StageDisplayConfig
    let apps: [String]
    @State private var wallpaper: NSImage?

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                if let wallpaper {
                    Image(nsImage: wallpaper).resizable().aspectRatio(contentMode: .fill)
                        .frame(width: size.width, height: size.height).clipped()
                } else {
                    SamLinearColor.fillGroup
                }
                VStack(spacing: 0) {
                    StageMiniMenuBar(screenHeight: size.height)
                    if displayConfig.isEnabled {
                        StageMiniStrip(size: size, edge: displayConfig.stripEdge, apps: apps)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: SamLinearMetrics.miniScreenRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: SamLinearMetrics.miniScreenRadius, style: .continuous)
                .strokeBorder(SamLinearColor.line, lineWidth: 1)
        }
        .task(id: display.cgDisplayID) { wallpaper = await StageWallpaperCache.shared.image(for: display.cgDisplayID) }
    }
}

private struct StageMiniMenuBar: View {
    let screenHeight: CGFloat

    var body: some View {
        let height = max(4, screenHeight * 0.04)
        let mark = max(1.5, height * 0.32)
        HStack(spacing: height * 1.2) {
            ForEach([0.5, 1.4, 1.1, 1.6], id: \.self) { length in
                Capsule().fill(SamLinearColor.miniMenuItem).frame(width: length * height * 1.6, height: mark)
            }
            Spacer(minLength: 0)
            Capsule().fill(SamLinearColor.miniMenuItem).frame(width: height * 3, height: mark)
        }
        .padding(.horizontal, height * 1.2)
        .frame(height: height)
        .background(SamLinearColor.miniMenuBar)
        .accessibilityHidden(true)
    }
}

private struct StageMiniStrip: View {
    let size: CGSize
    let edge: StageStripEdge
    let apps: [String]

    var body: some View {
        let cardWidth = size.width * 0.13
        let cardHeight = cardWidth * 0.66
        HStack(spacing: 0) {
            if edge == .right { Spacer(minLength: 0) }
            VStack(spacing: cardHeight * 0.38) {
                ForEach(0..<3, id: \.self) { index in
                    StageMiniCard(width: cardWidth, height: cardHeight,
                                  bundleID: index < apps.count ? apps[index] : nil)
                        .rotation3DEffect(.degrees(edge == .left ? 24 : -24), axis: (0, 1, 0),
                                          anchor: edge == .left ? .leading : .trailing)
                }
            }
            .padding(.horizontal, size.width * 0.06)
            .padding(.top, size.height * 0.03)
            if edge == .left { Spacer(minLength: 0) }
        }
        .accessibilityHidden(true)
    }
}

private struct StageMiniCard: View {
    let width: CGFloat
    let height: CGFloat
    let bundleID: String?

    var body: some View {
        let bar = max(1.5, height * 0.14)
        VStack(alignment: .leading, spacing: bar * 0.8) {
            SamLinearColor.miniWindowBar.frame(height: bar)
            ForEach([0.7, 0.5], id: \.self) { length in
                SamLinearColor.miniWindowLine.frame(width: width * length, height: max(1, bar * 0.6))
                    .padding(.leading, bar)
            }
            Spacer(minLength: 0)
        }
        .frame(width: width, height: height)
        .background(SamLinearColor.miniWindow)
        .clipShape(RoundedRectangle(cornerRadius: max(1, height * 0.08), style: .continuous))
        .shadow(color: SamLinearColor.miniWindowShadow, radius: max(1, height * 0.08), y: max(0.5, height * 0.04))
        .overlay(alignment: .bottomLeading) {
            if let bundleID {
                Image(nsImage: StageAppIconCache.icon(for: bundleID)).resizable()
                    .frame(width: max(8, width * 0.36), height: max(8, width * 0.36))
                    .offset(x: -width * 0.12, y: width * 0.1)
            }
        }
    }
}

/// Wallpapers read once per display, off the main thread, downsampled to a small picture.
actor StageWallpaperCache {
    static let shared = StageWallpaperCache()
    private var images: [String: NSImage] = [:]
    private static let maxPixels = 640

    /// `quietly` leaves out a picture in a folder that macOS asks the user about first.
    func image(for cgDisplayID: CGDirectDisplayID, quietly: Bool = false) async -> NSImage? {
        guard let url = await Self.wallpaperURL(for: cgDisplayID), !quietly || Self.opensWithoutAsking(url) else { return nil }
        if let cached = images[url.path] { return cached }
        let image = await Task.detached(priority: .utility) { Self.downsample(url) }.value
        if let image { images[url.path] = image }
        return image
    }

    nonisolated static func opensWithoutAsking(_ url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().path
        return ["/System/", "/Library/", NSHomeDirectory() + "/Library/Application Support/com.apple."].contains { path.hasPrefix($0) }
    }

    @MainActor private static func wallpaperURL(for cgDisplayID: CGDirectDisplayID) -> URL? {
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == cgDisplayID
        }
        return screen.flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }
    }

    private nonisolated static func downsample(_ url: URL) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxPixels]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}
