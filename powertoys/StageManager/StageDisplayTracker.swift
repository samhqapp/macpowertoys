import AppKit
import CoreGraphics
import Foundation
import Observation

struct StageConnectedDisplay: Identifiable, Equatable {
    let id: StageDisplayID
    let cgDisplayID: CGDirectDisplayID
    let name: String
    /// Full display bounds in AppKit screen coordinates (origin bottom-left of primary).
    let frame: CGRect
    /// Visible bounds excluding Menu Bar and Dock, in AppKit coordinates.
    let visibleFrame: CGRect
    /// Full display bounds in global top-left CoreGraphics / Accessibility coordinates.
    let axFrame: CGRect
    /// Visible bounds in global top-left CoreGraphics / Accessibility coordinates.
    let axVisibleFrame: CGRect
    let isMain: Bool
    let backingScaleFactor: CGFloat

    /// Strip window rect in AppKit screen coordinates, strictly inside visibleFrame (Dock & Menu Bar safe).
    func stripPanelFrame(edge: StageStripEdge, cardSize: StageCardSize, stripStyle: StageStripStyle = .nativeFloating) -> CGRect {
        let width = stripStyle.effectiveStripWidth(base: cardSize)
        let verticalMargin: CGFloat = 14
        let height = max(240, visibleFrame.height - verticalMargin * 2)
        let y = visibleFrame.minY + verticalMargin
        let x: CGFloat = switch edge {
        case .left: visibleFrame.minX + (stripStyle.showsBackingRail ? 4 : 6)
        case .right: visibleFrame.maxX - width - (stripStyle.showsBackingRail ? 4 : 6)
        }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Strip rect in global top-left AX coordinates for overlap checks against AX window frames.
    func axStripFrame(edge: StageStripEdge, cardSize: StageCardSize, stripStyle: StageStripStyle = .nativeFloating) -> CGRect {
        let width = stripStyle.effectiveStripWidth(base: cardSize)
        let verticalMargin: CGFloat = 14
        let height = max(240, axVisibleFrame.height - verticalMargin * 2)
        let y = axVisibleFrame.minY + verticalMargin
        let x: CGFloat = switch edge {
        case .left: axVisibleFrame.minX + (stripStyle.showsBackingRail ? 4 : 6)
        case .right: axVisibleFrame.maxX - width - (stripStyle.showsBackingRail ? 4 : 6)
        }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Thin edge sensor zone in AppKit screen coordinates for revealing an auto-hidden strip.
    func edgeTriggerRect(edge: StageStripEdge) -> CGRect {
        let triggerThickness: CGFloat = 10
        let x: CGFloat = switch edge {
        case .left: visibleFrame.minX
        case .right: visibleFrame.maxX - triggerThickness
        }
        return CGRect(x: x, y: visibleFrame.minY, width: triggerThickness, height: visibleFrame.height)
    }

    /// True if macOS Dock is currently pinned along the same edge as the strip.
    func dockSharesEdge(_ edge: StageStripEdge) -> Bool {
        switch edge {
        case .left: (visibleFrame.minX - frame.minX) > 20
        case .right: (frame.maxX - visibleFrame.maxX) > 20
        }
    }
}

@Observable
@MainActor
final class StageDisplayTracker {
    private(set) var displays: [StageConnectedDisplay] = []
    @ObservationIgnored private var lastChangeAt: Date = .distantPast
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored var onDisplaysChanged: (([StageConnectedDisplay], Set<StageDisplayID>) -> Void)?

    /// Suppresses saving window positions for 2 s after any screen layout change (matching WindowStateManager).
    var isSettling: Bool {
        Date().timeIntervalSince(lastChangeAt) < 2.0
    }

    init() {
        refresh()
    }

    func startObserving() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleDisplayParametersChanged()
            }
        }
        refresh()
    }

    func stopObserving() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
    }

    func refresh() {
        displays = Self.enumerateDisplays()
    }

    func display(for id: StageDisplayID) -> StageConnectedDisplay? {
        displays.first { $0.id == id }
    }

    /// Resolves which connected display owns an AX window frame (by largest overlap area, then center point).
    func displayID(forAXFrame frame: CGRect) -> StageDisplayID? {
        var bestID: StageDisplayID?
        var bestArea: CGFloat = 0
        for display in displays {
            let intersection = display.axFrame.intersection(frame)
            if !intersection.isNull {
                let area = intersection.width * intersection.height
                if area > bestArea {
                    bestArea = area
                    bestID = display.id
                }
            }
        }
        if let bestID { return bestID }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return displays.first { $0.axFrame.contains(center) }?.id
    }

    /// Resolves which display currently holds the mouse pointer (AppKit global mouseLocation).
    func display(containingAppKitPoint point: CGPoint) -> StageConnectedDisplay? {
        displays.first { $0.frame.contains(point) }
    }

    private func handleDisplayParametersChanged() {
        let previousIDs = Set(displays.map(\.id))
        lastChangeAt = Date()
        refresh()
        let currentIDs = Set(displays.map(\.id))
        let removedIDs = previousIDs.subtracting(currentIDs)
        onDisplaysChanged?(displays, removedIDs)
    }

    static func enumerateDisplays() -> [StageConnectedDisplay] {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return [] }
        let primaryMaxY = primary.frame.maxY

        return screens.compactMap { screen -> StageConnectedDisplay? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            let cgID = CGDirectDisplayID(number.uint32Value)
            let uuid = stableUUID(for: cgID)
            let isMain = (cgID == CGMainDisplayID())
            let axFrame = appKitToAX(screen.frame, primaryMaxY: primaryMaxY)
            let axVisible = appKitToAX(screen.visibleFrame, primaryMaxY: primaryMaxY)
            return StageConnectedDisplay(
                id: uuid,
                cgDisplayID: cgID,
                name: screen.localizedName,
                frame: screen.frame,
                visibleFrame: screen.visibleFrame,
                axFrame: axFrame,
                axVisibleFrame: axVisible,
                isMain: isMain,
                backingScaleFactor: screen.backingScaleFactor
            )
        }
    }

    nonisolated static func appKitToAX(_ rect: CGRect, primaryMaxY: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryMaxY - rect.maxY, width: rect.width, height: rect.height)
    }

    nonisolated static func axToAppKit(_ rect: CGRect, primaryMaxY: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryMaxY - rect.maxY, width: rect.width, height: rect.height)
    }

    static var primaryScreenMaxY: CGFloat {
        NSScreen.screens.first?.frame.maxY ?? 0
    }

    private static func stableUUID(for cgDisplayID: CGDirectDisplayID) -> StageDisplayID {
        if let cfUUID = CGDisplayCreateUUIDFromDisplayID(cgDisplayID)?.takeRetainedValue(),
           let string = CFUUIDCreateString(nil, cfUUID) as String? {
            return string
        }
        return "display-\(cgDisplayID)"
    }
}
