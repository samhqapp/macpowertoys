import AppKit
import Foundation
import Observation
import SamUI

typealias StageDisplayID = String

nonisolated enum StageStripEdge: String, CaseIterable, Codable, Identifiable, Sendable {
    case left
    case right

    var id: String { rawValue }
    var title: String { self == .left ? "Left" : "Right" }
}

nonisolated enum StageAutoHideMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case smartOverlap
    case alwaysShow
    case alwaysHide

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smartOverlap: "Smart"
        case .alwaysShow: "Always Show"
        case .alwaysHide: "Always Hide"
        }
    }

    var summary: String {
        switch self {
        case .smartOverlap: "Windows may overlap the strip; it hides only when they cover nearly all of it."
        case .alwaysShow: "Keeps the strip visible on this display at all times."
        case .alwaysHide: "Keeps the strip tucked away until you touch the screen edge."
        }
    }
}

nonisolated enum StageGroupingMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case oneAppAtATime
    case oneWindowAtATime

    var id: String { rawValue }

    var title: String {
        switch self {
        case .oneAppAtATime: "All at Once"
        case .oneWindowAtATime: "One at a Time"
        }
    }
}

/// The one strip look, macOS Stage Manager's: window sets float tilted on the wallpaper with the app icon
/// hanging off the outer bottom corner. Only the card width changes, by dragging the strip's inner edge.
nonisolated enum StageStripLook {
    static let defaultCardWidth: CGFloat = 152
    static let cardWidthRange: ClosedRange<CGFloat> = 96...220
    /// A card's slot; each window takes its height at its own shape, like macOS (a wide Finder, a tall terminal).
    /// Owner pick "Shortest" (2026-12-13): a low slot keeps tall windows from towering over wide ones.
    static let cardAspect: CGFloat = 82.0 / 152.0
    /// Shape of a window that has no thumbnail yet.
    static let placeholderWindowAspect: CGFloat = 3.0 / 2.0
    /// Room on each side of the turned windows: the app icon hangs past the outer edge, the shadow and
    /// resize handle sit past the inner one.
    static let stripChrome: CGFloat = 34
    /// Astra measured about 8 pt in macOS; 11 pt is the least that keeps the largest hovered app icon
    /// (badge 37 pt hanging a quarter out, grown 1.12) inside the strip.
    static let outerPadding: CGFloat = 11
    static let screenInset: CGFloat = 6
    static let verticalMargin: CGFloat = 14
    static let resizeHandleWidth: CGFloat = 8
    /// The bar that shows mid-edge while the pointer is on the resize edge (owner pick: "Grabber on hover").
    static let grabberSize = CGSize(width: 4, height: 24)

    /// Camera strength, as a share of the card slot's width. In Apple's Ventura Stage Manager photo the far edge of a
    /// strip window is about 11% shorter than the near one (Safari 310 of 350 px, Photos 350 of 400 px); 0.23 at a
    /// 34° turn gives that. At 0.1 the far edge was only 6% shorter and the windows read as flat, squeezed cards.
    static let perspective: CGFloat = 0.23

    /// The strip has one camera, as in macOS: every card turns toward a vanishing point on its outer edge at the
    /// strip's vertical middle (the strip panel spans the visible screen height, so it is the screen's middle too).
    /// Cards above that line converge downward, cards below converge upward, a card on it stays level. Each card
    /// turning about its own middle instead gave every card the same symmetric shape (owner, 2026-12-14).
    /// This is that point's unit y inside a window rect; `windowMinY` and `cameraY` share one y direction.
    static func cameraAnchorY(windowMinY: CGFloat, windowHeight: CGFloat, cameraY: CGFloat) -> CGFloat {
        (cameraY - windowMinY) / max(1, windowHeight)
    }
    /// The strip view's coordinate space, where its cards find the camera.
    static let cameraSpace = "stageStrip"

    /// The gray wash of a flying copy is done by this share of the flight (Astra's read of the macOS video).
    static let washShare: Double = 0.5
    /// Back windows sit a little smaller, darker, and softer than the front one (owner pick "Soft", 2026-12-13).
    static let backWindowColor: Double = 0.72
    static let backWindowScale: CGFloat = 0.94
    static let maxStackedWindows = 3
    static let backWindowBlur: CGFloat = 0.5
    static let backWindowLift: CGFloat = 0.75
    /// macOS fades strip windows toward gray rather than darkening them: a dark window background of 30
    /// shows as about 45 in Apple's strip (measured 2026-12-13). Owner: less faded than 80% (2026-12-13).
    /// Hover shows full color.
    static let defaultWindowContrast: Double = 0.9
    /// That measured 30 to 45 is a contrast of 0.85, so "Match macOS" uses it.
    static let macOSWindowContrast: Double = 0.85
    static let windowContrastRange: ClosedRange<Double> = 0.4...1
    static let windowContrastStep: Double = 0.05
    /// Owner pick "Soft and large", 2026-12-13.
    static let shadowOpacity: Float = 0.38
    static let hoverShadowOpacity: Float = 0.5
    static let shadowRadius: CGFloat = 12
    static let hoverShadowRadius: CGFloat = 16
    static let shadowDrop: CGFloat = 10
    static let hoverShadowDrop: CGFloat = 14

    /// Switch: both windows start at once at full speed and ease out, fitted to a 56 fps recording of macOS
    /// Stage Manager (2026-12-13: about 68% of the travel done at 100 ms, 90% at 200 ms, 97% at 300 ms,
    /// still at 633-659 ms).
    static let flyDuration: TimeInterval = 0.65
    static let flyCurve: (Float, Float, Float, Float) = (0.2, 1, 0.25, 1)
    /// The flying app icon: a leaving icon fades in about 180 ms; an arriving one shows partway through the flight.
    static let iconFadeDuration: TimeInterval = 0.18
    static let iconFadeInDelay: TimeInterval = 0.12
    /// The incoming window is shown this long before its copy lands; by then the copy covers all but a
    /// fraction of a point of it, and the window is drawn the moment the copy stops.
    static let unparkLead: Duration = .milliseconds(90)
    /// After the real window is back on screen, the flying copy stays this long so the swap is never seen.
    static let landingHandoff: Duration = .milliseconds(34)
    static let landingWaitLimit: Duration = .milliseconds(300)
    /// Then it fades out over this long instead of vanishing in one frame.
    static let landingFade: TimeInterval = 0.12
    static let reducedFlyDuration: TimeInterval = 0.15
    static let stripSlideDuration: TimeInterval = 0.3
    static let hoverDuration: TimeInterval = 0.2
    static let reorderDuration: TimeInterval = 0.3
    /// How long macOS takes to finish a title-bar zoom before the window is moved beside the strip.
    static let zoomSettleDelay: Duration = .milliseconds(350)

    static func clampedCardWidth(_ width: CGFloat) -> CGFloat {
        min(max(width, cardWidthRange.lowerBound), cardWidthRange.upperBound)
    }

    // Card sizes stay unrounded: whole-point rounding made a dragged strip resize in visible steps.
    static func cardSize(width: CGFloat) -> CGSize {
        CGSize(width: width, height: width * cardAspect)
    }

    /// Where a window sits in its card slot: the slot's height at its own shape, on the slot's outer bottom corner.
    /// A window wider than the slot overflows toward the screen, and the strip panel cuts off what reaches past it
    /// (a hovered 32:9 window). Fitted to any width limit instead, wide windows came out shorter, and a shorter card
    /// tilts flatter under the shared camera (owner, 2026-12-13: "if it overflows it overflows").
    /// AppKit coordinates, so the bottom is `minY`.
    static func windowFrame(inSlot slot: CGRect, windowSize: CGSize, edge: StageStripEdge) -> CGRect {
        guard windowSize.width > 0, windowSize.height > 0 else { return slot }
        let scale = slot.height / windowSize.height
        let size = CGSize(width: windowSize.width * scale, height: windowSize.height * scale)
        return CGRect(x: edge == .left ? slot.minX : slot.maxX - size.width, y: slot.minY,
                      width: size.width, height: size.height)
    }

    /// How wide a hovered card looks once turned. Its inner edge swings away from the screen, so the strip needs
    /// only this much room, not the card's flat width (perspective makes the real width a little smaller still).
    static func visibleCardWidth(cardWidth: CGFloat, style: StageStripStyle = .macOS) -> CGFloat {
        cardWidth * cos(style.tiltDegrees * .pi / 180) * style.hoverScale
    }

    /// How far a window of this flat width reaches from its outer edge once turned, through the strip's one camera
    /// (`m34 = -perspective / card width`, as in `StageFlyAnimator.stripTransform`).
    static func turnedWidth(flatWidth: CGFloat, cardWidth: CGFloat, hovered: Bool, style: StageStripStyle = .macOS) -> CGFloat {
        let angle = style.tilt(hovered: hovered) * .pi / 180
        let turned = flatWidth * cos(angle) / (1 + flatWidth * sin(angle) * perspective / max(1, cardWidth))
        return turned * (hovered ? style.hoverScale : 1)
    }

    /// How far a hovered card reaches from its outer edge, front window first: back windows are smaller but shifted
    /// inward, so on small cards they reach further. Never less than a hovered slot-wide card, so most cards share one
    /// hover and click width.
    static func hoveredReach(flatWidths: [CGFloat], cardWidth: CGFloat, style: StageStripStyle = .macOS) -> CGFloat {
        let reaches = flatWidths.enumerated().map { depth, flatWidth in
            turnedWidth(flatWidth: flatWidth, cardWidth: cardWidth, hovered: true, style: style) * pow(backWindowScale, CGFloat(depth))
                + style.backShift(hovered: true) * style.hoverScale * CGFloat(depth)
        }
        return max(visibleCardWidth(cardWidth: cardWidth, style: style), reaches.max() ?? 0)
    }

    /// A card's hover and click width: its whole hovered reach, but never into the resize edge. A wider card (a 32:9
    /// window) is cut off by the panel there anyway, and laid out past it, it would push the resize edge off the panel.
    static func cardHitWidth(flatWidths: [CGFloat], cardWidth: CGFloat, style: StageStripStyle = .macOS) -> CGFloat {
        min(hoveredReach(flatWidths: flatWidths, cardWidth: cardWidth, style: style),
            stripWidth(cardWidth: cardWidth) - outerPadding - resizeHandleWidth)
    }

    static func stripWidth(cardWidth: CGFloat) -> CGFloat { visibleCardWidth(cardWidth: cardWidth).rounded(.up) + stripChrome }

    /// Gap between the resting cards and the windows beside them.
    static let windowGap: CGFloat = SamMetrics.spacing[3]

    /// How far the resting cards reach from their outer edge: the turned front window, or a back window that is
    /// smaller but shifted inward.
    static func restingCardReach(cardWidth: CGFloat, style: StageStripStyle = .macOS) -> CGFloat {
        let front = cardWidth * cos(style.tiltDegrees * .pi / 180)
        return (0..<maxStackedWindows).map { depth in
            pow(backWindowScale, CGFloat(depth)) * front + style.backWindowShift * CGFloat(depth)
        }.max() ?? front
    }

    /// The band beside the screen edge that windows keep clear of an always-shown strip. It ends at resting cards of
    /// slot-wide windows, not at the strip panel, which stays wide enough for a hovered one; a hovered card may float
    /// over a window. A resting window wider than about 2.2:1 overflows past the band, behind the windows there.
    static func windowBandWidth(cardWidth: CGFloat) -> CGFloat {
        screenInset + outerPadding + restingCardReach(cardWidth: cardWidth) + windowGap
    }
    static func spacing(cardWidth: CGFloat) -> CGFloat { max(8, cardWidth * 16 / 152) }
    /// Owner: app icons 25% smaller (2026-12-13), so 25.5 pt on the default 152 pt card.
    static func badgeSize(cardWidth: CGFloat) -> CGFloat { max(16, cardWidth * 25.5 / 152) }
    /// Card width change that moves the strip edge by one point, so the edge stays under the pointer.
    static func cardWidthPerStripPoint(style: StageStripStyle = .macOS) -> CGFloat { 1 / visibleCardWidth(cardWidth: 1, style: style) }
    static func cornerRadius(cardWidth: CGFloat) -> CGFloat { min(10, max(8, cardWidth * 10 / 152)) }
}

/// How the strip draws its windows. "Match macOS" uses Apple's look; otherwise the owner's choices apply.
nonisolated struct StageStripStyle: Equatable, Sendable {
    /// macOS turns the windows but keeps their edges almost parallel. Apple's Finder card shows about
    /// 67 x 49 pt, which fits a turn of about 31-37°; Astra's read of the macOS video gives 34° (owner OK, 2026-12-13).
    var tiltDegrees: Double = 34
    /// macOS only grows a hovered set; it does not turn it toward you.
    var hoverTiltDegrees: Double = 34
    /// Owner pick "Grow more", 2026-12-13.
    var hoverScale: CGFloat = 1.12
    /// Back windows peek out toward the screen and up, never past the strip's outer edge.
    var backWindowShift: CGFloat = 8
    var hoverBackWindowShift: CGFloat = 8
    /// Contrast of a set the pointer is not on; a hovered set always shows full color.
    var windowContrast: Double = StageStripLook.defaultWindowContrast

    static let macOS = StageStripStyle(windowContrast: StageStripLook.macOSWindowContrast)

    func tilt(hovered: Bool) -> Double { hovered ? hoverTiltDegrees : tiltDegrees }
    func contrast(hovered: Bool) -> Double { hovered ? 1 : windowContrast }
    func backShift(hovered: Bool) -> CGFloat { hovered ? hoverBackWindowShift : backWindowShift }
}

/// A card in the strip: its place in the stack and whether the pointer is on the strip.
nonisolated struct StageStripSlot: Equatable, Sendable {
    let index: Int
    let count: Int
    let isHovered: Bool
}

nonisolated enum StageMultiMonitorFallback: String, CaseIterable, Codable, Identifiable, Sendable {
    case cornerTuck
    case minimize

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cornerTuck: "Corner Tuck"
        case .minimize: "Minimize Window"
        }
    }
}

nonisolated struct StageDisplayConfig: Codable, Equatable, Sendable {
    var displayID: StageDisplayID
    var lastKnownName: String
    var isEnabled: Bool = false
    var stripEdge: StageStripEdge = .left
    var autoHide: StageAutoHideMode = .smartOverlap
    var reserveStripSpace: Bool = false
}

nonisolated struct StageManagerConfig: Codable, Equatable, Sendable {
    static let minVisibleSets = 4
    static let maxVisibleSetsLimit = 8

    var displays: [StageDisplayID: StageDisplayConfig] = [:]
    var groupingMode: StageGroupingMode = .oneAppAtATime
    var maxVisibleSets: Int = 5
    /// Optional so configs saved before the strip could be resized still decode.
    var stripCardWidth: CGFloat?
    var liveThumbnails: Bool = false
    var clickDesktopToShowDesktop: Bool = true
    var autoPauseForFullScreenAndGames: Bool = true
    var multiMonitorFallback: StageMultiMonitorFallback = .cornerTuck
    var pinnedBundleIDs: [String] = []
    var excludedBundleIDs: [String] = []
    /// Optional so older saved configs still decode. On: Apple's strip look, and only the strip size stays adjustable.
    var matchesMacOS: Bool?
    var stripWindowContrast: Double?

    var cardWidth: CGFloat { StageStripLook.clampedCardWidth(stripCardWidth ?? StageStripLook.defaultCardWidth) }
    var isMacOSLook: Bool { matchesMacOS ?? false }

    var stripStyle: StageStripStyle {
        guard !isMacOSLook else { return .macOS }
        var style = StageStripStyle.macOS
        style.windowContrast = stripWindowContrast ?? StageStripLook.defaultWindowContrast
        return style
    }

    func displayConfig(for displayID: StageDisplayID, name: String) -> StageDisplayConfig {
        if var existing = displays[displayID] {
            if !name.isEmpty, existing.lastKnownName != name {
                existing.lastKnownName = name
            }
            return existing
        }
        return StageDisplayConfig(displayID: displayID, lastKnownName: name)
    }

    var enabledDisplayIDs: Set<StageDisplayID> {
        Set(displays.values.filter(\.isEnabled).map(\.displayID))
    }

    mutating func clamped() {
        maxVisibleSets = min(max(maxVisibleSets, Self.minVisibleSets), Self.maxVisibleSetsLimit)
        if let width = stripCardWidth { stripCardWidth = StageStripLook.clampedCardWidth(width) }
        if let contrast = stripWindowContrast {
            let range = StageStripLook.windowContrastRange
            stripWindowContrast = min(max(contrast, range.lowerBound), range.upperBound)
        }
        pinnedBundleIDs = Array(NSOrderedSet(array: pinnedBundleIDs).compactMap { $0 as? String })
        excludedBundleIDs = Array(NSOrderedSet(array: excludedBundleIDs).compactMap { $0 as? String })
    }
}

@MainActor
enum StageManagerPersistence {
    static let defaultsKey = "tool.stage-manager.config.v1"

    static func load(from defaults: UserDefaults = .standard) -> StageManagerConfig {
        guard let data = defaults.data(forKey: defaultsKey),
              var decoded = try? JSONDecoder().decode(StageManagerConfig.self, from: data) else {
            return StageManagerConfig()
        }
        decoded.clamped()
        return decoded
    }

    static func save(_ config: StageManagerConfig, to defaults: UserDefaults = .standard) {
        var copy = config
        copy.clamped()
        guard let data = try? JSONEncoder().encode(copy) else { return }
        defaults.set(data, forKey: defaultsKey)
    }
}
