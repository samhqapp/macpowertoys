import CoreGraphics
import Foundation

/// The pure half of Input Control's button, click and keyboard features. Nothing here touches events.

nonisolated enum InputButtonAction: Codable, Equatable, Hashable, Sendable {
    case system
    case middleClick
    case back
    case forward
    case missionControl
    case autoscroll
    case off
    /// `GlobalShortcut.text`.
    case shortcut(String)

    static let fixed: [Self] = [.system, .middleClick, .back, .forward, .missionControl, .autoscroll, .off]

    var title: String {
        switch self {
        case .system: "Default"
        case .middleClick: "Middle click"
        case .back: "Back"
        case .forward: "Forward"
        case .missionControl: "Mission Control"
        case .autoscroll: "Autoscroll"
        case .off: "Do nothing"
        case .shortcut: "Shortcut"
        }
    }
}

nonisolated enum InputClickModifier: String, Codable, CaseIterable, Sendable {
    case off, function, control, option, command

    var title: String {
        switch self {
        case .off: "Off"
        case .function: "Fn"
        case .control: "Control"
        case .option: "Option"
        case .command: "Command"
        }
    }
}

nonisolated struct InputButtonSettings: Codable, Equatable, Sendable {
    /// Button numbers as macOS counts them: 2 is the wheel, 3 and 4 are the side buttons.
    static let buttons = [(3, "Back side button"), (4, "Forward side button"), (2, "Wheel button")]
    static let filterRange = 20.0...120.0

    var general: [Int: InputButtonAction] = [:]
    /// Rules by app bundle identifier; they win over `mice` and `general`.
    var apps: [String: [Int: InputButtonAction]] = [:]
    /// Maps by `InputDeviceDescriptor.mouseKey`; they win over `general`.
    var mice: [String: [Int: InputButtonAction]] = [:]
    var threeFingerClick = false
    var threeFingerTap = false
    var modifierClick = InputClickModifier.off
    /// A harder press on a Force Touch trackpad; other pointing devices never report one.
    var forceClick = false
    var clickFilter = false
    var clickFilterMilliseconds = 50.0

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        general = try values.decodeIfPresent([Int: InputButtonAction].self, forKey: .general) ?? [:]
        apps = try values.decodeIfPresent([String: [Int: InputButtonAction]].self, forKey: .apps) ?? [:]
        mice = try values.decodeIfPresent([String: [Int: InputButtonAction]].self, forKey: .mice) ?? [:]
        threeFingerClick = try values.decodeIfPresent(Bool.self, forKey: .threeFingerClick) ?? false
        threeFingerTap = try values.decodeIfPresent(Bool.self, forKey: .threeFingerTap) ?? false
        modifierClick = try values.decodeIfPresent(InputClickModifier.self, forKey: .modifierClick) ?? .off
        forceClick = try values.decodeIfPresent(Bool.self, forKey: .forceClick) ?? false
        clickFilter = try values.decodeIfPresent(Bool.self, forKey: .clickFilter) ?? false
        clickFilterMilliseconds = try values.decodeIfPresent(Double.self, forKey: .clickFilterMilliseconds) ?? 50
    }

    var remapsButtons: Bool {
        ([general] + Array(apps.values) + Array(mice.values)).contains { $0.values.contains { $0 != .system } }
    }
    var usesTrackpadFingers: Bool { threeFingerClick || threeFingerTap }
    var isActive: Bool { remapsButtons || usesTrackpadFingers || modifierClick != .off || forceClick || clickFilter }

    func action(button: Int, app: String?, mouse: String?) -> InputButtonAction {
        app.flatMap { apps[$0]?[button] } ?? mouse.flatMap { mice[$0]?[button] } ?? general[button] ?? .system
    }
}

/// Drops the extra click a worn switch sends right after a release.
/// shortcut: a bounce during a held drag still ends the drag; delaying every release would be needed to catch it.
/// Revisit release timing if users report interrupted drags with the filter on.
nonisolated struct InputClickFilter: Sendable {
    private(set) var blocked = 0
    private var released: [Int: Double] = [:]
    private var swallowed: Set<Int> = []

    /// False when this press is a ghost and must be dropped.
    mutating func press(_ button: Int, at time: Double, within seconds: Double) -> Bool {
        guard let last = released[button], time >= last, time - last < seconds else {
            swallowed.remove(button)
            return true
        }
        swallowed.insert(button)
        blocked += 1
        return false
    }

    /// False when this release belongs to a dropped press.
    mutating func release(_ button: Int, at time: Double) -> Bool {
        released[button] = time
        return swallowed.remove(button) == nil
    }
}

/// Decides what happens to each mouse button event. A press fixes the action until its release.
nonisolated struct InputButtonEngine: Sendable {
    enum Phase: Sendable { case press, drag, release }
    enum Output: Equatable, Sendable {
        case pass
        case drop
        case asMiddle
        case perform(InputButtonAction)
    }

    struct Context: Sendable {
        var app: String?
        var mouse: String?
        var fingers = 0
        var modifierHeld = false
    }

    private(set) var filter = InputClickFilter()
    private var held: [Int: InputButtonAction] = [:]

    /// A force click during a held left press. True once, when that press must be taken back and become a middle press;
    /// its drags and release then follow as middle.
    mutating func forceClick(settings: InputButtonSettings) -> Bool {
        guard settings.forceClick, held[0] == .system else { return false }
        held[0] = .middleClick
        return true
    }

    mutating func handle(_ phase: Phase, button: Int, at time: Double, context: Context,
                         settings: InputButtonSettings) -> Output {
        switch phase {
        case .press:
            if settings.clickFilter,
               !filter.press(button, at: time, within: settings.clickFilterMilliseconds / 1000) {
                return .drop
            }
            let action: InputButtonAction
            if button == 0 {
                let middle = settings.threeFingerClick && context.fingers == 3 || context.modifierHeld
                action = middle ? .middleClick : .system
            } else if button == 1 {
                action = .system
            } else {
                action = settings.action(button: button, app: context.app, mouse: context.mouse)
            }
            held[button] = action
            return switch action {
            case .system: .pass
            case .middleClick: .asMiddle
            case .off: .drop
            default: .perform(action)
            }
        case .drag:
            return switch held[button] ?? .system {
            case .system: .pass
            case .middleClick: .asMiddle
            default: .drop
            }
        case .release:
            if !filter.release(button, at: time) { return .drop }
            return switch held.removeValue(forKey: button) ?? .system {
            case .system: .pass
            case .middleClick: .asMiddle
            default: .drop
            }
        }
    }
}

/// The geometry of turning a press the app already has into a middle press.
nonisolated enum InputForceClick {
    /// A press that travelled further than this is a drag, and stays one however hard it gets.
    static let slop = 6.0
    static let inset = 40.0

    static func isStill(from start: CGPoint, to point: CGPoint) -> Bool {
        hypot(point.x - start.x, point.y - start.y) <= slop
    }

    /// Where to release the left button so the control under the press is not clicked: macOS sends the release to the
    /// window that got the press, wherever it happens. The farthest corner, inset so no hot corner fires.
    static func cancelPoint(from point: CGPoint, in display: CGRect) -> CGPoint {
        CGPoint(x: point.x < display.midX ? display.maxX - inset : display.minX + inset,
                y: point.y < display.midY ? display.maxY - inset : display.minY + inset)
    }
}

/// A short three-finger touch that neither moved (a swipe) nor clicked (a press or a drag).
nonisolated struct InputTapDetector: Sendable {
    static let longest = 0.25
    /// Share of the trackpad's width or height.
    static let slop = 0.03

    private var start: (time: Double, x: Double, y: Double)?
    private var fingers = 0
    private var spoiled = false

    /// A click from a mouse, with no finger on the trackpad, does not spoil the next tap.
    mutating func clicked() { if fingers > 0 { spoiled = true } }

    /// Feed every touch frame; true once, when the last finger of a tap lifts.
    mutating func frame(fingers count: Int, x: Double, y: Double, at time: Double) -> Bool {
        if count == 0 {
            defer { self = Self() }
            guard let start, !spoiled, fingers == 3 else { return false }
            return time - start.time <= Self.longest
        }
        fingers = max(fingers, count)
        guard count == 3 else { return false }
        if let start {
            if abs(x - start.x) > Self.slop || abs(y - start.y) > Self.slop { spoiled = true }
        } else {
            start = (time, x, y)
        }
        return false
    }
}

nonisolated enum InputAutoscroll {
    static let deadZone = 8.0
    static let fastest = 80.0

    /// Wheel pixels per frame for a pointer `offset` points from where autoscroll began (screen y grows down).
    static func delta(offset: Double) -> Double {
        let distance = abs(offset) - deadZone
        guard distance > 0 else { return 0 }
        return (offset > 0 ? -1 : 1) * min(distance * 0.15, fastest)
    }
}

/// Keyboard cleaning mode. It lives only in memory, so it is always off after a restart.
nonisolated struct InputCleaningLock: Sendable {
    static let timeout = 300.0
    static let escapeHold = 3.0
    static let escapeKey = 53

    private(set) var lockedAt: Double?
    private var escapeSince: Double?
    private var pressed: Set<Int> = []

    var isLocked: Bool { lockedAt != nil }

    mutating func lock(at time: Double) { self = Self(); lockedAt = time }
    mutating func unlock() { self = Self() }

    /// True when the key event must be swallowed. A key that was down before the lock still gets its release.
    mutating func swallows(key: Int, isDown: Bool, isRepeat: Bool = false, at time: Double) -> Bool {
        guard isLocked else { return false }
        if isDown {
            if !isRepeat { pressed.insert(key) }
            if key == Self.escapeKey, escapeSince == nil { escapeSince = time }
            return true
        }
        if key == Self.escapeKey { escapeSince = nil }
        return pressed.remove(key) != nil
    }

    /// Unlocks, and returns true, when Escape was held long enough or the lock timed out.
    mutating func expire(at time: Double) -> Bool {
        guard let lockedAt else { return false }
        guard time - lockedAt >= Self.timeout || escapeSince.map({ time - $0 >= Self.escapeHold }) == true else { return false }
        unlock()
        return true
    }
}
