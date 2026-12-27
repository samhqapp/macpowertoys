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

/// What a mouse can send besides a left and right click, read from the controls it reports to macOS.
nonisolated struct InputMouseControls: Equatable, Sendable {
    /// Button numbers as macOS counts them, from 2.
    let buttons: [Int]
    let tilts: Bool

    /// `usages` are HID button usages, which count from 1; `pan` is a sideways wheel axis.
    /// A wireless receiver reports a full field of 16 buttons and an axis for any mouse it may pair with, so only its
    /// standard buttons are certain. The others join the list when they are pressed.
    init(usages: Set<Int>, pan: Bool) {
        let isGeneric = usages.count >= 16 && usages.count.isMultiple(of: 8)
        buttons = usages.filter { (3...(isGeneric ? 5 : 32)).contains($0) }.map { $0 - 1 }.sorted()
        tilts = pan && !isGeneric
    }
}

/// A mouse with buttons of its own to set. `controls` is nil while the mouse is away.
nonisolated struct InputMouseProfile: Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    var controls: InputMouseControls?
}

nonisolated struct InputButtonSettings: Codable, Equatable, Sendable {
    /// Button numbers as macOS counts them: 2 is the wheel, 3 and 4 are the side buttons, 5 and up are extra buttons.
    static let standard = [3, 4, 2]
    /// Tilting the wheel sideways is a scroll, not a button, so it has numbers no button can have.
    static let tiltLeft = -1
    static let tiltRight = -2
    /// The key in `labels` and `found` for what applies to every mouse.
    static let everyMouse = ""
    static let filterRange = 20.0...120.0

    var general: [Int: InputButtonAction] = [:]
    /// Rules by app bundle identifier; they win over `mice` and `general`.
    var apps: [String: [Int: InputButtonAction]] = [:]
    /// Maps by `InputDeviceDescriptor.mouseKey`; they win over `general`.
    var mice: [String: [Int: InputButtonAction]] = [:]
    /// The user's own button names, by mouse key or `everyMouse`.
    var labels: [String: [Int: String]] = [:]
    /// Buttons that were pressed to add them, by mouse key or `everyMouse`.
    var found: [String: Set<Int>] = [:]
    /// Names of the mice with settings of their own, for when they are away.
    var names: [String: String] = [:]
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
        labels = try values.decodeIfPresent([String: [Int: String]].self, forKey: .labels) ?? [:]
        found = try values.decodeIfPresent([String: Set<Int>].self, forKey: .found) ?? [:]
        names = try values.decodeIfPresent([String: String].self, forKey: .names) ?? [:]
        threeFingerClick = try values.decodeIfPresent(Bool.self, forKey: .threeFingerClick) ?? false
        threeFingerTap = try values.decodeIfPresent(Bool.self, forKey: .threeFingerTap) ?? false
        modifierClick = try values.decodeIfPresent(InputClickModifier.self, forKey: .modifierClick) ?? .off
        forceClick = try values.decodeIfPresent(Bool.self, forKey: .forceClick) ?? false
        clickFilter = try values.decodeIfPresent(Bool.self, forKey: .clickFilter) ?? false
        clickFilterMilliseconds = try values.decodeIfPresent(Double.self, forKey: .clickFilterMilliseconds) ?? 50
    }

    private var maps: [[Int: InputButtonAction]] { [general] + Array(apps.values) + Array(mice.values) }
    var remapsButtons: Bool { maps.contains { $0.values.contains { $0 != .system } } }
    var remapsTilt: Bool { maps.contains { $0.contains { $0.key < 0 && $0.value != .system } } }
    var usesTrackpadFingers: Bool { threeFingerClick || threeFingerTap }
    var isActive: Bool { remapsButtons || usesTrackpadFingers || modifierClick != .off || forceClick || clickFilter }

    func action(button: Int, app: String?, mouse: String?) -> InputButtonAction {
        app.flatMap { apps[$0]?[button] } ?? mouse.flatMap { mice[$0]?[button] } ?? general[button] ?? .system
    }

    // MARK: The list of buttons

    static func defaultName(of button: Int) -> String {
        switch button {
        case 2: "Wheel button"
        case 3: "Back side button"
        case 4: "Forward side button"
        case tiltLeft: "Wheel tilt left"
        case tiltRight: "Wheel tilt right"
        default: "Button \(button + 1)"
        }
    }

    func name(of button: Int, mouse: String?) -> String {
        mouse.flatMap { labels[$0]?[button] } ?? labels[Self.everyMouse]?[button] ?? Self.defaultName(of: button)
    }

    /// The buttons to show: what the mice report, what was pressed to add it, and what already has an action.
    /// Nil controls are a mouse that is away or reports nothing; it gets the standard buttons.
    func listed(mouse: String?, controls: [InputMouseControls?]) -> [Int] {
        var buttons = found[Self.everyMouse] ?? []
        if let mouse {
            buttons.formUnion(found[mouse] ?? [])
            buttons.formUnion((mice[mouse] ?? [:]).keys)
        } else {
            found.values.forEach { buttons.formUnion($0) }
            buttons.formUnion(general.keys)
        }
        for controls in controls {
            buttons.formUnion(controls?.buttons ?? Self.standard)
            if controls?.tilts == true { buttons.insert(Self.tiltLeft) }
        }
        if buttons.contains(where: { $0 < 0 }) { buttons.formUnion([Self.tiltLeft, Self.tiltRight]) }
        let extra = buttons.subtracting(Self.standard)
        return Self.standard.filter(buttons.contains) + extra.filter { $0 > 0 }.sorted() + extra.filter { $0 < 0 }.sorted(by: >)
    }

    /// The connected mice, then the ones with settings of their own that are away. Equal names get a number.
    func profiles(connected: [InputMouseProfile]) -> [InputMouseProfile] {
        var seen = Set<String>(), count: [String: Int] = [:]
        let saved = Set(mice.keys).union(labels.keys).union(found.keys).subtracting([Self.everyMouse])
        let away = saved.sorted().map { InputMouseProfile(id: $0, name: names[$0] ?? "Other mouse", controls: nil) }
        return (connected + away).filter { seen.insert($0.id).inserted }.map { profile in
            var profile = profile
            count[profile.name, default: 0] += 1
            if let number = count[profile.name], number > 1 { profile.name += " \(number)" }
            return profile
        }
    }

    /// Nil goes back to the action of all mice, or to the default on `general`.
    mutating func set(_ action: InputButtonAction?, button: Int, mouse: String?) {
        guard let mouse else { return general[button] = action }
        mice[mouse, default: [:]][button] = action
        if mice[mouse]?.isEmpty == true { mice[mouse] = nil }
    }

    /// An empty name, or the one the button already has, clears the user's name.
    mutating func rename(_ button: Int, to name: String, mouse: String?) {
        let key = mouse ?? Self.everyMouse, name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        labels[key]?[button] = nil
        if !name.isEmpty, name != self.name(of: button, mouse: mouse) { labels[key, default: [:]][button] = name }
        if labels[key]?.isEmpty == true { labels[key] = nil }
    }

    /// Adds a pressed button to the list. A tilt always brings both directions.
    mutating func add(_ button: Int, mouse: String?) { found[mouse ?? Self.everyMouse, default: []].insert(max(button, Self.tiltLeft)) }

    /// Takes a button that was pressed to add it off the list, with its action and name.
    mutating func remove(_ button: Int, mouse: String?) {
        let key = mouse ?? Self.everyMouse
        for button in button < 0 ? [Self.tiltLeft, Self.tiltRight] : [button] {
            found[key]?.remove(button)
            set(nil, button: button, mouse: mouse)
            rename(button, to: "", mouse: mouse)
        }
        if found[key]?.isEmpty == true { found[key] = nil }
    }

    // MARK: Wheel tilt

    /// Which way the wheel was tilted. Nil for a wheel turn and for fingers, whose scrolls always have a phase.
    static func tilt(horizontal: Double, vertical: Double, hasPhase: Bool, isInverted: Bool) -> Int? {
        guard !hasPhase, abs(horizontal) > abs(vertical) else { return nil }
        return (horizontal > 0) != isInverted ? tiltLeft : tiltRight
    }
}

/// A held tilt sends the same scroll again and again; its action runs once.
/// shortcut: two quick tilts the same way within `pause` count as one; shorten the pause if users report lost tilts.
nonisolated struct InputTiltGate: Sendable {
    static let pause = 0.3
    private var last: (button: Int, time: Double)?

    /// True for the first scroll of a tilt.
    mutating func starts(_ button: Int, at time: Double) -> Bool {
        defer { last = (button, time) }
        guard let last, last.button == button else { return true }
        return time - last.time > Self.pause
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
