import AppKit
import CoreGraphics
import Foundation
import Observation
import ScreenCaptureKit

/// Bounded LRU thumbnail cache backed by ScreenCaptureKit `SCScreenshotManager`.
/// Captures downscaled Retina thumbnails (~360x240 px, ~0.3 MB each) to keep total GPU/RAM under 30 MB.
@Observable
@MainActor
final class StageThumbnailStore {
    nonisolated static let maxEntries = 48
    nonisolated static let thumbnailMaxPixelWidth = 360
    nonisolated static let thumbnailMaxPixelHeight = 240

    @ObservationIgnored private var images: [CGWindowID: NSImage] = [:]
    @ObservationIgnored private var lruOrder: [CGWindowID] = []
    @ObservationIgnored private var inFlight: Set<CGWindowID> = []
    private(set) var revision: Int = 0

    func image(for windowID: CGWindowID) -> NSImage? {
        guard let image = images[windowID] else { return nil }
        touchLRU(windowID)
        return image
    }

    func cgImage(for windowID: CGWindowID) -> CGImage? {
        image(for: windowID)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    /// Captures a crisp snapshot for a single window (for example right before it leaves stage).
    func capture(windowID: CGWindowID, force: Bool = false) async -> CGImage? {
        guard !DemoMode.blocks("stage-manager.capture"), PermissionCenter.canCaptureScreen else {
            return nil
        }
        if !force, let existing = cgImage(for: windowID) {
            return existing
        }
        guard inFlight.insert(windowID).inserted else {
            return cgImage(for: windowID)
        }
        defer { inFlight.remove(windowID) }

        guard let captured = await Self.captureWindowCGImage(windowID: windowID) else {
            return cgImage(for: windowID)
        }
        let nsImage = NSImage(
            cgImage: captured,
            size: NSSize(width: CGFloat(captured.width) / 2, height: CGFloat(captured.height) / 2)
        )
        store(nsImage, for: windowID)
        return captured
    }

    /// Batch captures multiple windows using a single SCShareableContent lookup.
    func captureBatch(windowIDs: [CGWindowID]) async {
        guard !windowIDs.isEmpty,
              !DemoMode.blocks("stage-manager.capture"),
              PermissionCenter.canCaptureScreen else { return }

        let targets = windowIDs.filter { !inFlight.contains($0) }
        guard !targets.isEmpty else { return }
        targets.forEach { inFlight.insert($0) }
        defer { targets.forEach { inFlight.remove($0) } }

        let results = await Self.captureBatchCGImages(windowIDs: targets)
        for (windowID, cgImage) in results {
            let nsImage = NSImage(
                cgImage: cgImage,
                size: NSSize(width: CGFloat(cgImage.width) / 2, height: CGFloat(cgImage.height) / 2)
            )
            store(nsImage, for: windowID)
        }
    }

    func prune(keeping validWindowIDs: Set<CGWindowID>) {
        let stale = images.keys.filter { !validWindowIDs.contains($0) }
        guard !stale.isEmpty else { return }
        for id in stale {
            images.removeValue(forKey: id)
            lruOrder.removeAll { $0 == id }
        }
        revision &+= 1
    }

    func clearAll() {
        images.removeAll()
        lruOrder.removeAll()
        inFlight.removeAll()
        revision &+= 1
    }

    /// The strip card takes the picture its window flew in with, so the card under the landing copy matches it.
    func adopt(_ image: CGImage, for windowID: CGWindowID) {
        let size = Self.pixelSize(for: CGSize(width: image.width, height: image.height),
                                  maxPixelSize: CGSize(width: Self.thumbnailMaxPixelWidth, height: Self.thumbnailMaxPixelHeight),
                                  pixelsPerPoint: 1)
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: size))
        guard let small = context.makeImage() else { return }
        store(NSImage(cgImage: small, size: NSSize(width: size.width / 2, height: size.height / 2)), for: windowID)
    }

    func storeForTesting(_ image: NSImage, for windowID: CGWindowID) {
        store(image, for: windowID)
    }

    private func store(_ image: NSImage, for windowID: CGWindowID) {
        images[windowID] = image
        touchLRU(windowID)
        while lruOrder.count > Self.maxEntries {
            let oldest = lruOrder.removeFirst()
            images.removeValue(forKey: oldest)
        }
        revision &+= 1
    }

    private func touchLRU(_ windowID: CGWindowID) {
        lruOrder.removeAll { $0 == windowID }
        lruOrder.append(windowID)
    }

    // MARK: - ScreenCaptureKit Capture (Off-Main)

    @concurrent
    private nonisolated static func captureWindowCGImage(windowID: CGWindowID) async -> CGImage? {
        let batch = await captureBatchCGImages(windowIDs: [windowID])
        return batch[windowID]
    }

    /// Full-resolution pictures for the switch animation, taken in one pass so both flights start together.
    /// Not cached: the strip keeps its small thumbnails.
    func flightImages(windowIDs: [CGWindowID]) async -> [CGWindowID: CGImage] {
        guard !windowIDs.isEmpty, !DemoMode.blocks("stage-manager.capture"), PermissionCenter.canCaptureScreen else {
            return [:]
        }
        return await Self.captureBatchCGImages(windowIDs: windowIDs, maxPixelSize: Self.flightMaxPixelSize)
    }

    nonisolated static let flightMaxPixelSize = CGSize(width: 5120, height: 2880)

    /// The pixel size of a window picture: the window's own shape, never padded, at most `maxPixelSize`.
    nonisolated static func pixelSize(for frame: CGSize, maxPixelSize: CGSize, pixelsPerPoint: CGFloat) -> CGSize {
        guard frame.width > 0, frame.height > 0 else { return CGSize(width: 1, height: 1) }
        let scale = min(pixelsPerPoint, maxPixelSize.width / frame.width, maxPixelSize.height / frame.height)
        return CGSize(width: max(1, (frame.width * scale).rounded()), height: max(1, (frame.height * scale).rounded()))
    }

    @concurrent
    private nonisolated static func captureBatchCGImages(
        windowIDs: [CGWindowID],
        maxPixelSize: CGSize = CGSize(width: thumbnailMaxPixelWidth, height: thumbnailMaxPixelHeight)
    ) async -> [CGWindowID: CGImage] {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else {
            return [:]
        }
        let targetSet = Set(windowIDs)
        let matching = content.windows.filter { targetSet.contains($0.windowID) }
        var captured: [CGWindowID: CGImage] = [:]

        for scWindow in matching {
            let filter = SCContentFilter(desktopIndependentWindow: scWindow)
            let config = SCStreamConfiguration()
            // A padded picture would fly smaller than the real window, so the shape always matches the window.
            let size = pixelSize(for: scWindow.frame.size, maxPixelSize: maxPixelSize,
                                 pixelsPerPoint: CGFloat(filter.pointPixelScale))
            config.width = Int(size.width)
            config.height = Int(size.height)
            config.showsCursor = false
            config.scalesToFit = true
            // The window shadow adds an empty transparent margin around the thumbnail.
            config.ignoreShadowsSingleWindow = true
            if let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) {
                captured[scWindow.windowID] = image
            }
        }
        return captured
    }
}
