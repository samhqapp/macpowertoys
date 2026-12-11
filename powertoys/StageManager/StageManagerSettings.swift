import AppKit
import Foundation
import Observation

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
        case .smartOverlap: "Hides automatically when an active window overlaps the strip."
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
        case .oneAppAtATime: "All Windows of App"
        case .oneWindowAtATime: "One Window at a Time"
        }
    }
}

nonisolated enum StageCardSize: String, CaseIterable, Codable, Identifiable, Sendable {
    case compact
    case standard
    case large

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compact: "Compact"
        case .standard: "Standard"
        case .large: "Large"
        }
    }

    var cardWidth: CGFloat {
        switch self {
        case .compact: 124
        case .standard: 152
        case .large: 184
        }
    }

    var cardHeight: CGFloat {
        switch self {
        case .compact: 82
        case .standard: 102
        case .large: 124
        }
    }

    var stripWidth: CGFloat { cardWidth + 40 }
    var cardSpacing: CGFloat { self == .compact ? 12 : 16 }
    var badgeSize: CGFloat { self == .compact ? 28 : (self == .standard ? 34 : 38) }
    var cornerRadius: CGFloat { self == .compact ? 8 : 10 }
}

nonisolated enum StageTiltStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case flat
    case subtle
    case native
    case deep

    var id: String { rawValue }

    var title: String {
        switch self {
        case .flat: "Flat"
        case .subtle: "Subtle"
        case .native: "Native"
        case .deep: "Deep"
        }
    }

    var degrees: Double {
        switch self {
        case .flat: 0
        case .subtle: 12
        case .native: 22
        case .deep: 30
        }
    }
}

nonisolated enum StageStripStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case nativeFloating
    case compactRail
    case flatMinimal
    case compactStrip

    var id: String { rawValue }

    var title: String {
        switch self {
        case .nativeFloating: "Native Floating"
        case .compactRail: "Compact Rail"
        case .flatMinimal: "Flat Minimal"
        case .compactStrip: "Compact Strip"
        }
    }

    var summary: String {
        switch self {
        case .nativeFloating: "Tilted 3D window cards float directly on the wallpaper like macOS."
        case .compactRail: "Compact dark edge rail with slimmer cards and app labels underneath."
        case .flatMinimal: "Small flat 0° cards with no rail and a small corner app icon."
        case .compactStrip: "High-density strip that fits up to 7-8 sets with more room for your active stage."
        }
    }

    var cardScale: CGFloat {
        switch self {
        case .nativeFloating: 1.0
        case .compactRail: 0.84
        case .flatMinimal: 0.88
        case .compactStrip: 0.78
        }
    }

    var spacingScale: CGFloat {
        switch self {
        case .nativeFloating: 1.0
        case .compactRail: 0.72
        case .flatMinimal: 0.78
        case .compactStrip: 0.62
        }
    }

    var forcesFlatTilt: Bool { self == .flatMinimal }
    var showsBackingRail: Bool { self == .compactRail }
    var showsPersistentAppLabel: Bool { self == .compactRail }

    func effectiveCardSize(base: StageCardSize) -> CGSize {
        CGSize(width: (base.cardWidth * cardScale).rounded(), height: (base.cardHeight * cardScale).rounded())
    }

    func effectiveSpacing(base: StageCardSize) -> CGFloat {
        max(8, (base.cardSpacing * spacingScale).rounded())
    }

    func effectiveBadgeSize(base: StageCardSize) -> CGFloat {
        switch self {
        case .nativeFloating: base.badgeSize
        case .compactRail: max(20, (base.badgeSize * 0.70).rounded())
        case .flatMinimal: max(18, (base.badgeSize * 0.62).rounded())
        case .compactStrip: max(22, (base.badgeSize * 0.76).rounded())
        }
    }

    func effectiveStripWidth(base: StageCardSize) -> CGFloat {
        let cardW = effectiveCardSize(base: base).width
        let horizontalChrome: CGFloat = showsBackingRail ? 28 : 34
        return cardW + horizontalChrome
    }
}

nonisolated enum StageStackStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case fanned
    case cascade

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fanned: "Native Fanned"
        case .cascade: "Cascade Deck"
        }
    }

    var summary: String {
        switch self {
        case .fanned: "Windows sit fanned and tilted; hover straightens the set and aligns them."
        case .cascade: "Windows offset like a card deck; hover spreads the stack and shows a title pill."
        }
    }
}

nonisolated enum StageMotionStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case nativeGlide
    case snappy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .nativeGlide: "Native Glide (220 ms)"
        case .snappy: "Snappy (140 ms)"
        }
    }

    var flyDuration: TimeInterval {
        switch self {
        case .nativeGlide: 0.22
        case .snappy: 0.14
        }
    }

    var stripSlideDuration: TimeInterval {
        switch self {
        case .nativeGlide: 0.18
        case .snappy: 0.12
        }
    }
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
    var stripStyle: StageStripStyle = .nativeFloating
    var cardSize: StageCardSize = .standard
    var maxVisibleSets: Int = 5
    var tiltStyle: StageTiltStyle = .native
    var stackStyle: StageStackStyle = .fanned
    var motionStyle: StageMotionStyle = .nativeGlide
    var showAppBadges: Bool = true
    var showTitlesOnHover: Bool = true
    var showWindowCountBadge: Bool = true
    var liveThumbnails: Bool = false
    var clickDesktopToShowDesktop: Bool = true
    var autoPauseForFullScreenAndGames: Bool = true
    var automaticCrossMonitorHandoff: Bool = true
    var multiMonitorFallback: StageMultiMonitorFallback = .cornerTuck
    var pinnedBundleIDs: [String] = []
    var excludedBundleIDs: [String] = []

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
