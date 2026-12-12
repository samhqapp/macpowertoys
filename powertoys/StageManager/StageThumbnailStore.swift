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

    @concurrent
    private nonisolated static func captureBatchCGImages(windowIDs: [CGWindowID]) async -> [CGWindowID: CGImage] {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else {
            return [:]
        }
        let targetSet = Set(windowIDs)
        let matching = content.windows.filter { targetSet.contains($0.windowID) }
        var captured: [CGWindowID: CGImage] = [:]

        for scWindow in matching {
            let filter = SCContentFilter(desktopIndependentWindow: scWindow)
            let config = SCStreamConfiguration()
            let aspect = scWindow.frame.height > 0 ? (scWindow.frame.width / scWindow.frame.height) : 1.5
            let targetWidth = min(thumbnailMaxPixelWidth, max(160, Int(scWindow.frame.width)))
            let targetHeight = min(thumbnailMaxPixelHeight, max(100, Int(Double(targetWidth) / max(0.4, aspect))))
            config.width = targetWidth
            config.height = targetHeight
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
