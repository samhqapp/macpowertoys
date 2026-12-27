import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import Observation
import SamUI
import os

enum GlobalShortcutKey: String, CaseIterable, Identifiable {
    case a, b, c, d, e, f, g, h, i, j, k, l, m
    case n, o, p, q, r, s, t, u, v, w, x, y, z

    var id: String { rawValue }
    var title: String { rawValue.uppercased() }

    var keyCode: UInt32 {
        switch self {
        case .a: UInt32(kVK_ANSI_A)
        case .b: UInt32(kVK_ANSI_B)
        case .c: UInt32(kVK_ANSI_C)
        case .d: UInt32(kVK_ANSI_D)
        case .e: UInt32(kVK_ANSI_E)
        case .f: UInt32(kVK_ANSI_F)
        case .g: UInt32(kVK_ANSI_G)
        case .h: UInt32(kVK_ANSI_H)
        case .i: UInt32(kVK_ANSI_I)
        case .j: UInt32(kVK_ANSI_J)
        case .k: UInt32(kVK_ANSI_K)
        case .l: UInt32(kVK_ANSI_L)
        case .m: UInt32(kVK_ANSI_M)
        case .n: UInt32(kVK_ANSI_N)
        case .o: UInt32(kVK_ANSI_O)
        case .p: UInt32(kVK_ANSI_P)
        case .q: UInt32(kVK_ANSI_Q)
        case .r: UInt32(kVK_ANSI_R)
        case .s: UInt32(kVK_ANSI_S)
        case .t: UInt32(kVK_ANSI_T)
        case .u: UInt32(kVK_ANSI_U)
        case .v: UInt32(kVK_ANSI_V)
        case .w: UInt32(kVK_ANSI_W)
        case .x: UInt32(kVK_ANSI_X)
        case .y: UInt32(kVK_ANSI_Y)
        case .z: UInt32(kVK_ANSI_Z)
        }
    }
}

nonisolated struct GlobalShortcut: Equatable, Sendable {
    var keyCode: UInt32
    var carbonModifiers: UInt32
    var keyLabel: String

    static let unset = Self(keyCode: 0, carbonModifiers: 0, keyLabel: "")
    var isSet: Bool { carbonModifiers != 0 && !keyLabel.isEmpty }

    func hasSameChord(as other: Self) -> Bool {
        keyCode == other.keyCode && carbonModifiers == other.carbonModifiers
    }

    var display: String {
        guard isSet else { return "Not set" }
        var symbols = ""
        if carbonModifiers & UInt32(controlKey) != 0 { symbols += "⌃" }
        if carbonModifiers & UInt32(optionKey) != 0 { symbols += "⌥" }
        if carbonModifiers & UInt32(shiftKey) != 0 { symbols += "⇧" }
        if carbonModifiers & UInt32(cmdKey) != 0 { symbols += "⌘" }
        return symbols + keyLabel
    }

    /// How a separate app and MacPowerToys hand it to each other: the key code, the modifiers, then the key's name.
    var text: String { "\(keyCode) \(carbonModifiers) \(keyLabel)" }

    init(keyCode: UInt32, carbonModifiers: UInt32, keyLabel: String) {
        (self.keyCode, self.carbonModifiers, self.keyLabel) = (keyCode, carbonModifiers, keyLabel)
    }

    init?(text: String) {
        let parts = text.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let keyCode = UInt32(parts[0]), let modifiers = UInt32(parts[1]) else { return nil }
        self.init(keyCode: keyCode, carbonModifiers: modifiers, keyLabel: String(parts[2]))
    }

    var overridesSystemScreenshotShortcut: Bool {
        let screenshotKeys = [kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5].map(UInt32.init)
        return screenshotKeys.contains(keyCode)
            && carbonModifiers == UInt32(shiftKey | cmdKey)
    }

    func matches(keyCode: UInt32, flags: CGEventFlags) -> Bool {
        var modifiers: UInt32 = 0
        if flags.contains(.maskControl) { modifiers |= UInt32(controlKey) }
        if flags.contains(.maskAlternate) { modifiers |= UInt32(optionKey) }
        if flags.contains(.maskShift) { modifiers |= UInt32(shiftKey) }
        if flags.contains(.maskCommand) { modifiers |= UInt32(cmdKey) }
        return self.keyCode == keyCode && carbonModifiers == modifiers
    }
}

nonisolated struct GlobalShortcutAction: RegisteredID, Identifiable, Sendable {
    let rawValue: UInt32
    private init(_ value: UInt32) { rawValue = value }
    static let colorPicker = Self(3)
    static let textExtractor = Self(4)
    static let portman = Self(5)
    static let mainPanel = Self(6)
    /// Color Picker Pro shortcuts, set on its settings page; unset until the user records one.
    static let colorPickerQuick = Self(7)
    static let colorPickerCopyLast = Self(8)
    static let colorPickerWindow = Self(9)
    static let stageManagerToggle = Self(10)
    static let stageManagerNext = Self(11)
    /// Stage Manager window shortcuts; they register only while its Window shortcuts switch is on.
    static let windowLeftHalf = Self(12)
    static let windowRightHalf = Self(13)
    static let windowTopHalf = Self(14)
    static let windowBottomHalf = Self(15)
    static let windowTopLeft = Self(16)
    static let windowTopRight = Self(17)
    static let windowBottomLeft = Self(18)
    static let windowBottomRight = Self(19)
    static let windowMaximize = Self(20)
    static let windowCenter = Self(21)
    static let windowLeft80 = Self(22)
    static let windowRight80 = Self(23)
    static let windowCenterHalf = Self(24)
    static let windowFirstThird = Self(25)
    static let windowCenterThird = Self(26)
    static let windowLastThird = Self(27)
    static let windowFirstTwoThirds = Self(28)
    static let windowLastTwoThirds = Self(29)
    static let windowNextDisplay = Self(30)

    #if MPT_EXTRAS
    private static let hasPortman = true
    #else
    private static let hasPortman = false
    #endif

    // Carbon IDs are process-local. Preferences use the stable, fully qualified action name.
    private static let registered = AppletHooks.actions.filter { $0.action.shortcutTitle != nil }
    private static let firstRegistered: UInt32 = 1000
    static let allCases: [Self] = (3...30).map { Self(UInt32($0)) }.filter { hasPortman || $0 != .portman }
        + registered.indices.map { Self(firstRegistered + UInt32($0)) }

    private var appletAction: (id: String, action: AppletAction)? {
        guard rawValue >= Self.firstRegistered else { return nil }
        return Self.registered[Int(rawValue - Self.firstRegistered)]
    }

    var id: UInt32 { rawValue }
    var windowAction: StageWindowAction? {
        switch self {
        case .windowLeftHalf: .leftHalf
        case .windowRightHalf: .rightHalf
        case .windowTopHalf: .topHalf
        case .windowBottomHalf: .bottomHalf
        case .windowTopLeft: .topLeft
        case .windowTopRight: .topRight
        case .windowBottomLeft: .bottomLeft
        case .windowBottomRight: .bottomRight
        case .windowMaximize: .maximize
        case .windowCenter: .center
        case .windowLeft80: .left80
        case .windowRight80: .right80
        case .windowCenterHalf: .centerHalf
        case .windowFirstThird: .firstThird
        case .windowCenterThird: .centerThird
        case .windowLastThird: .lastThird
        case .windowFirstTwoThirds: .firstTwoThirds
        case .windowLastTwoThirds: .lastTwoThirds
        case .windowNextDisplay: .nextDisplay
        default: nil
        }
    }
    var defaultsName: String {
        switch self {
        case .colorPicker: "color-picker"
        case .textExtractor: "text-extractor"
        case .portman: "portman"
        case .mainPanel: "main-panel"
        case .colorPickerQuick: "color-picker.quick"
        case .colorPickerCopyLast: "color-picker.copy-last"
        case .colorPickerWindow: "color-picker.window"
        case .stageManagerToggle: "stage-manager.toggle"
        case .stageManagerNext: "stage-manager.next"
        default: toolAction?.rawValue ?? String(rawValue)
        }
    }
    var title: String {
        switch self {
        case .colorPicker: "Pick Color"
        case .textExtractor: "Extract Text"
        case .portman: "Portman"
        case .mainPanel: "Open the menu"
        case .colorPickerQuick: "Color Quick Panel"
        case .colorPickerCopyLast: "Copy Last Color"
        case .colorPickerWindow: "Color Picker Window"
        case .stageManagerToggle: "Toggle Window Control"
        case .stageManagerNext: "Next Windows in the Strip"
        default: appletAction?.action.shortcutTitle ?? windowAction?.title ?? ""
        }
    }
    var defaultShortcut: GlobalShortcut {
        switch self {
        case .colorPicker:
            GlobalShortcut(
                keyCode: UInt32(kVK_ANSI_3),
                carbonModifiers: UInt32(shiftKey | cmdKey),
                keyLabel: "3"
            )
        case .textExtractor:
            GlobalShortcut(
                keyCode: UInt32(kVK_ANSI_2),
                carbonModifiers: UInt32(shiftKey | cmdKey),
                keyLabel: "2"
            )
        case .portman:
            GlobalShortcut(
                keyCode: UInt32(kVK_ANSI_P),
                carbonModifiers: UInt32(optionKey | cmdKey),
                keyLabel: "P"
            )
        case .mainPanel, .colorPickerQuick, .colorPickerCopyLast, .colorPickerWindow, .stageManagerToggle, .stageManagerNext: .unset
        default: appletAction?.action.defaultShortcut ?? windowAction.map(Self.windowDefaultShortcut) ?? .unset
        }
    }

    /// The owner's Rectangle Pro keys. Center, Top Half, Bottom Half and the thirds have no default.
    private static func windowDefaultShortcut(_ action: StageWindowAction) -> GlobalShortcut {
        let hyper = UInt32(controlKey | optionKey | cmdKey)
        let controlOption = UInt32(controlKey | optionKey)
        let controlCommand = UInt32(controlKey | cmdKey)
        let chord: (key: Int, modifiers: UInt32)? = switch action {
        case .leftHalf: (kVK_LeftArrow, hyper)
        case .rightHalf: (kVK_RightArrow, hyper)
        case .maximize: (kVK_UpArrow, hyper)
        case .bottomLeft: (kVK_LeftArrow, controlOption)
        case .topLeft: (kVK_UpArrow, controlOption)
        case .topRight: (kVK_RightArrow, controlOption)
        case .bottomRight: (kVK_DownArrow, controlOption)
        case .nextDisplay: (kVK_DownArrow, controlCommand)
        case .left80: (kVK_LeftArrow, controlCommand)
        case .right80: (kVK_RightArrow, controlCommand)
        case .centerHalf: (kVK_UpArrow, controlCommand)
        case .center, .topHalf, .bottomHalf, .firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds: nil
        }
        guard let chord, let label = arrowLabels[chord.key] else { return .unset }
        return GlobalShortcut(keyCode: UInt32(chord.key), carbonModifiers: chord.modifiers, keyLabel: label)
    }

    private static let arrowLabels = [kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
    var toolAction: ToolActionID? {
        switch self {
        case .colorPicker: .colorPickerPick
        case .textExtractor: .textExtractorCapture
        case .portman: .portmanOpen
        case .mainPanel: nil
        case .colorPickerQuick: .colorPickerQuick
        case .colorPickerCopyLast: .colorPickerCopyLast
        case .colorPickerWindow: .colorPickerHistory
        case .stageManagerToggle: .stageManagerToggle
        case .stageManagerNext: .stageManagerNext
        default:
            if let appletAction { ToolActionID(rawValue: appletAction.id) }
            else { windowAction.flatMap { ToolActionID(rawValue: StageWindowAction.toolActionPrefix + $0.rawValue) } }
        }
    }
    var toolID: String { toolAction?.toolID ?? "main" }
}

@Observable
@MainActor
final class GlobalShortcutManager {
    enum RegistrationStatus: Equatable {
        case unset, disabled, unavailable, registered, needsAccessibility
        case failed(String)
    }
    static let shared = GlobalShortcutManager()
    static weak var current: GlobalShortcutManager?

    private var eventHandler: EventHandlerRef?
    private var eventHandlerStatus: OSStatus = noErr
    private var hotKeys: [UInt32: EventHotKeyRef] = [:]
    // A delayed wheel or media callback must never hold up system-wide key delivery.
    nonisolated static let keyLoop = EventTapThread()
    private var reservedShortcutTap: CFMachPort?
    private var reservedShortcutTapSource: CFRunLoopSource?
    private var registeredReservedActions: Set<GlobalShortcutAction> = []
    /// What the key tap thread may read: the live tap and the reserved chords with their action ids.
    nonisolated struct ReservedShortcutSnapshot {
        var tap: CFMachPort?
        var shortcuts: [(shortcut: GlobalShortcut, actionID: UInt32)] = []
    }
    nonisolated let reservedSnapshot = OSAllocatedUnfairLock(uncheckedState: ReservedShortcutSnapshot())
    private var shortcuts: [GlobalShortcutAction: GlobalShortcut]
    private var enabledActions: Set<GlobalShortcutAction>
    private(set) var registrationStatus: [GlobalShortcutAction: RegistrationStatus] = [:]
    /// Off by default so the Stage Manager window shortcuts never fight another window manager for the same keys.
    static let windowShortcutsKey = "stage-manager.window-shortcuts.enabled"
    var windowShortcutsEnabled = UserDefaults.standard.bool(forKey: GlobalShortcutManager.windowShortcutsKey) {
        didSet {
            guard windowShortcutsEnabled != oldValue else { return }
            UserDefaults.standard.set(windowShortcutsEnabled, forKey: Self.windowShortcutsKey)
            refreshToolAvailability("stage-manager")
        }
    }

    private static let awakeShortcut = GlobalShortcut(
        keyCode: UInt32(kVK_ANSI_A), carbonModifiers: UInt32(controlKey | optionKey | cmdKey), keyLabel: "A"
    )

    var eventHandlerOwnerCount: Int { eventHandler == nil ? 0 : 1 }
    var hotKeyOwnerCount: Int { hotKeys.count }
    var eventTapOwnerCount: Int { reservedShortcutTap == nil ? 0 : 1 }

    private init() {
        shortcuts = Dictionary(uniqueKeysWithValues: GlobalShortcutAction.allCases.map { action in
            (action, Self.storedShortcut(for: action))
        })
        enabledActions = Set(GlobalShortcutAction.allCases.filter { action in
            UserDefaults.standard.object(forKey: "shortcut.\(action.defaultsName).enabled") as? Bool ?? true
        })
        Self.current = self

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        eventHandlerStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            Self.handleEvent,
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandler
        )
        if SettingsManager.shared.isToolEnabled("awake") {
            let legacyModifiers = UInt32(controlKey | optionKey | cmdKey)
            register(id: 2, keyCode: UInt32(kVK_ANSI_A), modifiers: legacyModifiers)
        }
        for action in GlobalShortcutAction.allCases { register(action) }
        refreshReservedShortcutTap()

        NotificationCenter.default.addObserver(
            forName: .toolEnablementChanged,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self, let toolID = note.object as? String else { return }
            Task { @MainActor in self.refreshToolAvailability(toolID) }
        }
        NotificationCenter.default.addObserver(
            forName: .permissionsChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.recheckReservedShortcutTrust() }
        }
    }

    /// Follows every Accessibility change: a loss stops the tap, a grant at any later time starts it.
    private func recheckReservedShortcutTrust() {
        if reservedShortcutTap != nil, !PermissionCenter.shared.isGranted(.accessibility) { stopReservedShortcutTap() }
        refreshReservedShortcutTap()
    }

    static func storedShortcut(for action: GlobalShortcutAction) -> GlobalShortcut {
        let defaults = UserDefaults.standard
        let prefix = "shortcut.\(action.defaultsName)"
        if let keyCode = defaults.object(forKey: "\(prefix).keyCode") as? Int,
           let modifiers = defaults.object(forKey: "\(prefix).modifiers") as? Int,
           let label = defaults.string(forKey: "\(prefix).keyLabel"),
           let validKeyCode = UInt32(exactly: keyCode),
           let validModifiers = UInt32(exactly: modifiers) {
            return GlobalShortcut(keyCode: validKeyCode, carbonModifiers: validModifiers, keyLabel: label)
        }
        if let legacy = defaults.string(forKey: "\(prefix).key")
            .flatMap(GlobalShortcutKey.init(rawValue:)) {
            return GlobalShortcut(
                keyCode: legacy.keyCode,
                carbonModifiers: UInt32(controlKey | optionKey | cmdKey),
                keyLabel: legacy.title
            )
        }
        return action.defaultShortcut
    }

    func shortcut(for action: GlobalShortcutAction) -> GlobalShortcut {
        shortcuts[action] ?? action.defaultShortcut
    }

    func isEnabled(_ action: GlobalShortcutAction) -> Bool {
        enabledActions.contains(action)
    }

    @discardableResult
    func setShortcut(_ shortcut: GlobalShortcut, for action: GlobalShortcutAction) -> Bool {
        if shortcut.hasSameChord(as: self.shortcut(for: action)),
           hotKeys[action.rawValue] != nil || registeredReservedActions.contains(action) {
            registrationStatus[action] = .registered
            return true
        }
        if isEnabled(action) && isToolAvailable(action) {
            guard replaceRegistration(for: action, with: shortcut) else { return false }
        }
        shortcuts[action] = shortcut
        let prefix = "shortcut.\(action.defaultsName)"
        UserDefaults.standard.set(Int(shortcut.keyCode), forKey: "\(prefix).keyCode")
        UserDefaults.standard.set(Int(shortcut.carbonModifiers), forKey: "\(prefix).modifiers")
        UserDefaults.standard.set(shortcut.keyLabel, forKey: "\(prefix).keyLabel")
        refreshReservedShortcutTap()
        if !isEnabled(action) || !isToolAvailable(action) { register(action) }
        return true
    }

    func setEnabled(_ enabled: Bool, for action: GlobalShortcutAction) {
        guard enabled != isEnabled(action) else { return }
        if enabled {
            enabledActions.insert(action)
            register(action)
        } else {
            enabledActions.remove(action)
            unregister(id: action.rawValue)
            registrationStatus[action] = .disabled
        }
        UserDefaults.standard.set(enabled, forKey: "shortcut.\(action.defaultsName).enabled")
        refreshReservedShortcutTap()
    }

    func needsAccessibilityPermission(for action: GlobalShortcutAction) -> Bool {
        registrationStatus[action] == .needsAccessibility || (isEnabled(action)
            && isToolAvailable(action)
            && shortcut(for: action).overridesSystemScreenshotShortcut
            && reservedShortcutTap == nil)
    }

    func shutdown() {
        hotKeys.values.forEach { _ = UnregisterEventHotKey($0) }
        hotKeys.removeAll()
        if let eventHandler { RemoveEventHandler(eventHandler) }
        eventHandler = nil
        stopReservedShortcutTap()
    }

    private func register(_ action: GlobalShortcutAction) {
        let shortcut = shortcut(for: action)
        guard isEnabled(action) else { registrationStatus[action] = .disabled; return }
        guard isToolAvailable(action) else { registrationStatus[action] = .unavailable; return }
        _ = replaceRegistration(for: action, with: shortcut)
    }

    static func conflictMessage(
        for shortcut: GlobalShortcut, action: GlobalShortcutAction,
        shortcuts: [GlobalShortcutAction: GlobalShortcut], enabled: Set<GlobalShortcutAction>, awakeEnabled: Bool
    ) -> String? {
        guard shortcut.isSet else { return nil }
        if awakeEnabled && shortcut.hasSameChord(as: awakeShortcut) { return "Already used for Awake." }
        if let other = GlobalShortcutAction.allCases.first(where: {
            $0 != action && enabled.contains($0) && shortcuts[$0]?.hasSameChord(as: shortcut) == true
        }) { return "Already used for \(other.title)." }
        return nil
    }

    private func replaceRegistration(for action: GlobalShortcutAction, with shortcut: GlobalShortcut) -> Bool {
        if let message = Self.conflictMessage(
            for: shortcut, action: action, shortcuts: shortcuts,
            enabled: Set(enabledActions.filter(isToolAvailable)),
            awakeEnabled: SettingsManager.shared.isToolEnabled("awake")
        ) {
            registrationStatus[action] = .failed(message)
            return false
        }
        guard shortcut.isSet else {
            unregister(id: action.rawValue)
            registrationStatus[action] = .unset
            return true
        }
        if DemoMode.blocks("shortcuts.hotkey") {
            registrationStatus[action] = .registered
            return true
        }
        if !Self.usesCarbonHotKey(for: shortcut) {
            guard ensureReservedShortcutTap() else {
                registrationStatus[action] = AXIsProcessTrusted()
                    ? .failed("Cannot register this shortcut.") : .needsAccessibility
                return false
            }
            unregister(id: action.rawValue)
            registeredReservedActions.insert(action)
            registrationStatus[action] = .registered
            return true
        }
        guard eventHandlerStatus == noErr else {
            registrationStatus[action] = .failed("Cannot register shortcuts (\(eventHandlerStatus)).")
            return false
        }
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(
            shortcut.keyCode, shortcut.carbonModifiers,
            EventHotKeyID(signature: OSType(0x50545759), id: action.rawValue),
            GetApplicationEventTarget(), 0, &reference
        )
        guard status == noErr, let reference else {
            registrationStatus[action] = .failed("Cannot register this shortcut (\(status)).")
            return false
        }
        unregister(id: action.rawValue)
        hotKeys[action.rawValue] = reference
        registrationStatus[action] = .registered
        return true
    }

    static func usesCarbonHotKey(for shortcut: GlobalShortcut) -> Bool {
        shortcut.isSet && !shortcut.overridesSystemScreenshotShortcut
    }

    private func register(id: UInt32, keyCode: UInt32, modifiers: UInt32) {
        if DemoMode.blocks("shortcuts.hotkey") { return }
        var reference: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x50545759), id: id)
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &reference
        )
        if status == noErr, let reference { hotKeys[id] = reference }
    }

    private func unregister(id: UInt32) {
        if let action = GlobalShortcutAction(rawValue: id) { registeredReservedActions.remove(action) }
        guard let reference = hotKeys.removeValue(forKey: id) else { return }
        _ = UnregisterEventHotKey(reference)
    }

    private func refreshReservedShortcutTap() {
        defer { publishReservedShortcuts() }
        let reservedActions = enabledActions.filter {
            isToolAvailable($0) && shortcut(for: $0).overridesSystemScreenshotShortcut
        }
        registeredReservedActions.formIntersection(reservedActions)
        guard !reservedActions.isEmpty else { stopReservedShortcutTap(); return }
        let ready = ensureReservedShortcutTap()
        for action in reservedActions {
            if let message = Self.conflictMessage(
                for: shortcut(for: action), action: action, shortcuts: shortcuts,
                enabled: Set(enabledActions.filter(isToolAvailable)),
                awakeEnabled: SettingsManager.shared.isToolEnabled("awake")
            ) {
                registrationStatus[action] = .failed(message)
                continue
            }
            if ready { registeredReservedActions.insert(action) }
            registrationStatus[action] = ready ? .registered
                : AXIsProcessTrusted() ? .failed("Cannot register this shortcut.") : .needsAccessibility
        }
    }

    private func ensureReservedShortcutTap() -> Bool {
        if reservedShortcutTap != nil { return true }
        if DemoMode.blocks("shortcuts.key-tap") { return false }
        guard AXIsProcessTrusted() else { return false }
        let mask = CGEventMask(1) << CGEventType.keyDown.rawValue
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: Self.handleReservedShortcutEvent,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        let source: CFRunLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        reservedShortcutTap = tap
        reservedShortcutTapSource = source
        reservedSnapshot.withLockUnchecked { $0.tap = tap }
        Self.keyLoop.add(source)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func stopReservedShortcutTap() {
        if let source = reservedShortcutTapSource { Self.keyLoop.remove(source) }
        if let tap = reservedShortcutTap { CFMachPortInvalidate(tap) }
        reservedShortcutTapSource = nil
        reservedShortcutTap = nil
        registeredReservedActions.removeAll()
        publishReservedShortcuts()
    }

    private func publishReservedShortcuts() {
        let entries = registeredReservedActions
            .filter { isToolAvailable($0) && shortcut(for: $0).overridesSystemScreenshotShortcut }
            .map { (shortcut: shortcut(for: $0), actionID: $0.rawValue) }
        let tap = reservedShortcutTap
        reservedSnapshot.withLockUnchecked { $0 = ReservedShortcutSnapshot(tap: tap, shortcuts: entries) }
    }

    private func reservedTapWasDisabled(timeout: Bool, trusted: Bool) {
        EventTapThread.logDisabled(source: "Global Shortcuts", timeout: timeout, trusted: trusted)
        guard !trusted else { return }
        stopReservedShortcutTap()
        refreshReservedShortcutTap()
    }

    private func isToolAvailable(_ action: GlobalShortcutAction) -> Bool {
        if action.windowAction != nil && !windowShortcutsEnabled { return false }
        return action == .mainPanel || SettingsManager.shared.isToolEnabled(action.toolID)
    }

    private func refreshToolAvailability(_ toolID: String) {
        if toolID == "awake" {
            unregister(id: 2)
            if SettingsManager.shared.isToolEnabled(toolID) {
                register(
                    id: 2,
                    keyCode: UInt32(kVK_ANSI_A),
                    modifiers: UInt32(controlKey | optionKey | cmdKey)
                )
            }
        }
        for action in GlobalShortcutAction.allCases where action.toolID == toolID {
            unregister(id: action.rawValue)
            register(action)
        }
        refreshReservedShortcutTap()
    }

    private func run(id: UInt32) {
        if id == GlobalShortcutAction.mainPanel.rawValue {
            guard isEnabled(.mainPanel) else { return }
            guard let button = DiagnosticsPanel.main.statusButton else {
                registrationStatus[.mainPanel] = .failed("Turn on Show the menu bar icon in General to use this shortcut.")
                return
            }
            registrationStatus[.mainPanel] = .registered
            if DiagnosticsMenuPanels.shared.mainWindow?.isVisible != true {
                SamPanelTimings.shared.begin(panel: "main", input: "shortcut")
            }
            button.performClick(nil)
            return
        }
        let action: ToolActionID? = switch id {
        case 2: .awakeToggle
        default: GlobalShortcutAction(rawValue: id)?.toolAction
        }
        if let action { ToolActionRouter.shared.execute(ToolActionRequest(action: action)) }
    }

    nonisolated private static let handleEvent: EventHandlerUPP = { _, event, userData in
        guard let event, let userData else { return OSStatus(eventNotHandledErr) }
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )
        guard status == noErr else { return status }
        let manager = Unmanaged<GlobalShortcutManager>.fromOpaque(userData).takeUnretainedValue()
        let id = hotKeyID.id
        Task { @MainActor in manager.run(id: id) }
        return noErr
    }

    nonisolated private static let handleReservedShortcutEvent: CGEventTapCallBack = {
        _, type, event, userData in
        guard let userData else { return Unmanaged.passUnretained(event) }
        let manager = Unmanaged<GlobalShortcutManager>.fromOpaque(userData).takeUnretainedValue()
        return manager.processReservedShortcutEvent(type: type, event: event, recover: {
            DispatchQueue.global(qos: .userInteractive).async(execute: $0)
        })
    }

    /// Runs on the event tap thread; it reads only `reservedSnapshot` and hops to the main actor to act.
    nonisolated func processReservedShortcutEvent(
        type: CGEventType,
        event: CGEvent,
        eventTap: CFMachPort? = nil,
        enableTap: @escaping (CFMachPort) -> Void = { CGEvent.tapEnable(tap: $0, enable: true) },
        isTrusted: @escaping () -> Bool = { AXIsProcessTrusted() },
        recover: (@escaping @Sendable () -> Void) -> Void = { $0() }
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let timeout = type == .tapDisabledByTimeout
            recover { [self] in
                let trusted = isTrusted()
                guard let tap = eventTap ?? reservedSnapshot.withLockUnchecked({ $0.tap }) else { return }
                if trusted { enableTap(tap) }
                Task { @MainActor in reservedTapWasDisabled(timeout: timeout, trusted: trusted) }
            }
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown,
              event.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()),
              !ScrollPoster.isSynthetic(event.getIntegerValueField(.eventSourceUserData)),
              let keyCode = UInt32(exactly: event.getIntegerValueField(.keyboardEventKeycode)),
              let state = reservedSnapshot.withLockIfAvailableUnchecked({ $0 }),
              let actionID = state.shortcuts.first(where: { $0.shortcut.matches(keyCode: keyCode, flags: event.flags) })?.actionID
        else { return Unmanaged.passUnretained(event) }
        // A held chord still hides the system screenshot but runs the action once.
        guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return nil }
        Task { @MainActor in run(id: actionID) }
        return nil
    }
}
