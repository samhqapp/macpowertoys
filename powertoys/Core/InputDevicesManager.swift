import AppKit
import ApplicationServices
import Foundation
import IOKit
import IOKit.hid
import os
import QuartzCore

nonisolated enum InputEventOverride: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic
    case mouse
    case trackpad

    static let magicMouseNote = "Automatic may use the Trackpad profile for Magic Mouse gestures."
    static let automaticHelp = magicMouseNote + " A manual choice applies to all devices."

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .mouse: "Mouse-like"
        case .trackpad: "Trackpad-like"
        }
    }
}

nonisolated struct InputScrollProfile: Codable, Equatable, Sendable {
    var enabled = true
    var reverseVertical = false
    var reverseHorizontal = false
    var horizontalEnabled = true
    var shiftScrollsHorizontally = true
    var speed = 1.0
    var smooth = false

    init(
        enabled: Bool = true,
        reverseVertical: Bool = false,
        reverseHorizontal: Bool = false,
        horizontalEnabled: Bool = true,
        shiftScrollsHorizontally: Bool = true,
        speed: Double = 1.0,
        smooth: Bool = false
    ) {
        self.enabled = enabled
        self.reverseVertical = reverseVertical
        self.reverseHorizontal = reverseHorizontal
        self.horizontalEnabled = horizontalEnabled
        self.shiftScrollsHorizontally = shiftScrollsHorizontally
        self.speed = speed
        self.smooth = smooth
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        reverseVertical = try container.decodeIfPresent(Bool.self, forKey: .reverseVertical) ?? false
        reverseHorizontal = try container.decodeIfPresent(Bool.self, forKey: .reverseHorizontal) ?? false
        horizontalEnabled = try container.decodeIfPresent(Bool.self, forKey: .horizontalEnabled) ?? true
        shiftScrollsHorizontally = try container.decodeIfPresent(Bool.self, forKey: .shiftScrollsHorizontally) ?? true
        speed = try container.decodeIfPresent(Double.self, forKey: .speed) ?? 1.0
        smooth = try container.decodeIfPresent(Bool.self, forKey: .smooth) ?? false
    }
}

nonisolated struct InputDevicesSettings: Codable, Equatable, Sendable {
    var scrollControlEnabled = false
    var eventOverride = InputEventOverride.automatic
    var mouse = InputScrollProfile(smooth: true)
    var trackpad = InputScrollProfile()
    /// Mice with scrolling of their own, by `InputDeviceDescriptor.mouseKey`. Optional, so older saved settings still load.
    var mice: [String: InputScrollProfile]?
    /// Middle click, button rules and the click filter. Optional for the same reason.
    var buttons: InputButtonSettings?

    static func decoded(from data: Data?) -> InputDevicesSettings {
        guard let data, let decoded = try? JSONDecoder().decode(Self.self, from: data) else {
            return InputDevicesSettings()
        }
        return decoded
    }

    var encoded: Data? { try? JSONEncoder().encode(self) }

    /// Something is set that needs an event tap, and so Accessibility.
    var needsInterception: Bool { tracksScrolling || buttons?.isActive == true }

    var tracksScrolling: Bool {
        scrollControlEnabled && ([InputDeviceDescriptor.Kind.mouse, .trackpad].contains {
            InputScrollPolicy.profile(for: $0, settings: self).enabled
        } || mice?.values.contains(where: \.enabled) == true)
    }
}

nonisolated struct InputScrollResult: Equatable, Sendable {
    let vertical: Double
    let horizontal: Double
    let shouldSmooth: Bool
    var shiftConverted = false
}

/// One scroll delta: pixels on both axes plus whole wheel lines on both axes.
nonisolated struct InputScrollStep: Equatable, Sendable {
    var vertical = 0.0
    var horizontal = 0.0
    var lineVertical = 0.0
    var lineHorizontal = 0.0

    static func - (lhs: Self, rhs: Self) -> Self {
        Self(vertical: lhs.vertical - rhs.vertical, horizontal: lhs.horizontal - rhs.horizontal,
             lineVertical: lhs.lineVertical - rhs.lineVertical, lineHorizontal: lhs.lineHorizontal - rhs.lineHorizontal)
    }

    func scaled(_ factor: Double) -> Self {
        Self(vertical: vertical * factor, horizontal: horizontal * factor,
             lineVertical: lineVertical * factor, lineHorizontal: lineHorizontal * factor)
    }
}

/// One posted frame: whole pixels and whole lines, plus the exact line fraction for fixed-point readers.
nonisolated struct InputScrollFrame: Equatable, Sendable {
    var vertical = 0.0
    var horizontal = 0.0
    var lineVertical = 0.0
    var lineHorizontal = 0.0
    var fixedVertical = 0.0
    var fixedHorizontal = 0.0

    var isZero: Bool { vertical == 0 && horizontal == 0 && lineVertical == 0 && lineHorizontal == 0 }
}

/// Eases smoothed wheel notches out over display frames: each frame moves a time-based share of what is left.
/// A new notch adds to what is left, so speed carries over; a notch against the motion drops that axis at once.
/// `InputScrollStep` lines here are fractional (fixed-point) lines; whole pixels and lines carry their fractions.
nonisolated struct InputScrollAnimator: Equatable, Sendable {
    /// About 95% of a notch lands within 210 ms, like a short trackpad flick.
    static let timeConstant = 0.07
    static let firstFrame = 1.0 / 120
    static let maxFrameGap = 1.0 / 30

    private(set) var remaining = InputScrollStep()
    private var lastTime: Double?
    private var pixelVertical = InputScrollLineCarry()
    private var pixelHorizontal = InputScrollLineCarry()
    private var wholeLineVertical = InputScrollLineCarry()
    private var wholeLineHorizontal = InputScrollLineCarry()

    var isActive: Bool { lastTime != nil }

    mutating func add(_ delta: InputScrollStep, at time: Double) {
        if lastTime == nil { lastTime = time - Self.firstFrame }
        let verticalReversed = Self.reverses(remaining.vertical, delta.vertical)
        let horizontalReversed = Self.reverses(remaining.horizontal, delta.horizontal)
        remaining = InputScrollStep(
            vertical: (verticalReversed ? 0 : remaining.vertical) + delta.vertical,
            horizontal: (horizontalReversed ? 0 : remaining.horizontal) + delta.horizontal,
            lineVertical: (verticalReversed ? 0 : remaining.lineVertical) + delta.lineVertical,
            lineHorizontal: (horizontalReversed ? 0 : remaining.lineHorizontal) + delta.lineHorizontal
        )
    }

    mutating func reset() { self = Self() }

    /// The frame for `time`; nil when idle. The animation ends once less than half a pixel would be left.
    mutating func step(at time: Double) -> InputScrollFrame? {
        guard let last = lastTime else { return nil }
        let elapsed = min(max(time - last, 0), Self.maxFrameGap)
        lastTime = max(last, time)
        let keep = exp(-elapsed / Self.timeConstant)
        let finished = abs(remaining.vertical * keep) < 0.5 && abs(remaining.horizontal * keep) < 0.5
        let move = finished ? remaining : remaining.scaled(1 - keep)
        remaining = finished ? InputScrollStep() : remaining - move
        if finished { lastTime = nil }
        return InputScrollFrame(
            vertical: pixelVertical.take(move.vertical),
            horizontal: pixelHorizontal.take(move.horizontal),
            lineVertical: wholeLineVertical.take(move.lineVertical),
            lineHorizontal: wholeLineHorizontal.take(move.lineHorizontal),
            fixedVertical: move.lineVertical,
            fixedHorizontal: move.lineHorizontal
        )
    }

    private static func reverses(_ current: Double, _ new: Double) -> Bool {
        current != 0 && new != 0 && (current < 0) != (new < 0)
    }
}

/// Carries the fraction of a scaled wheel line, so slow speeds still move by whole lines over time.
nonisolated struct InputScrollLineCarry: Equatable, Sendable {
    private(set) var remainder = 0.0

    mutating func take(_ lines: Double) -> Double {
        guard lines != 0 else { return 0 }
        if remainder != 0, (remainder < 0) != (lines < 0) { remainder = 0 }
        let total = remainder + lines
        // Summed frame shares can land a hair below a whole value; that is still the whole value.
        let whole = abs(total - total.rounded()) < 1e-9 ? total.rounded() : total.rounded(.towardZero)
        remainder = total - whole
        return whole
    }
}

nonisolated enum InputScrollPolicy {
    static func profile(for kind: InputDeviceDescriptor.Kind, settings: InputDevicesSettings) -> InputScrollProfile {
        switch settings.eventOverride {
        case .automatic: kind == .mouse ? settings.mouse : settings.trackpad
        case .mouse: settings.mouse
        case .trackpad: settings.trackpad
        }
    }

    static func transform(
        vertical: Double,
        horizontal: Double,
        isContinuous: Bool,
        isPhased: Bool = true,
        shiftHeld: Bool = false,
        device: String? = nil,
        settings: InputDevicesSettings
    ) -> InputScrollResult? {
        // Trackpads always send a scroll or momentum phase; phase-less continuous events come from smooth wheels.
        let profile = device.flatMap { settings.mice?[$0] }
            ?? profile(for: isContinuous && isPhased ? .trackpad : .mouse, settings: settings)
        // Native stepped sliders can save one ULP beyond their endpoints.
        guard vertical != 0 || horizontal != 0,
              settings.scrollControlEnabled, profile.enabled, profile.speed.isFinite,
              ((0.35).nextDown...(3.0).nextUp).contains(profile.speed) else { return nil }
        let convert = shiftHeld && profile.shiftScrollsHorizontally && profile.horizontalEnabled
            && horizontal == 0 && vertical != 0
        let sourceVertical = convert ? 0 : vertical
        let sourceHorizontal = convert ? vertical : horizontal
        return InputScrollResult(
            vertical: sourceVertical * profile.speed * (profile.reverseVertical ? -1 : 1),
            horizontal: profile.horizontalEnabled
                ? sourceHorizontal * profile.speed * (profile.reverseHorizontal ? -1 : 1)
                : 0,
            shouldSmooth: profile.smooth && !isContinuous,
            shiftConverted: convert
        )
    }
}

nonisolated struct InputDeviceDescriptor: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case mouse = "Mouse"
        case trackpad = "Trackpad"

        var icon: String {
            switch self {
            case .mouse: "computermouse"
            case .trackpad: "rectangle.and.hand.point.up.left"
            }
        }
    }

    let id: String
    let name: String
    let kind: Kind
    let transport: String
    let isBuiltIn: Bool
    let manufacturer: String?
    let vendorID: Int
    let productID: Int
    let versionNumber: Int?
    let locationID: Int
    let serialNumber: String?
    let pointerResolutionDPI: Double?
    let pollingRateHz: Double?
    let buttonCount: Int?
    let maxInputReportSize: Int?
    let systemTrackingSpeed: Double?
    var modelNumber: String? = nil
    var batteryPercent: Int? = nil
    /// Extra buttons and wheel tilt; nil when the device reports no buttons.
    var controls: InputMouseControls? = nil

    var mouseKey: String? {
        kind == .mouse ? Self.mouseKey(vendor: vendorID, product: productID, serial: serialNumber, location: locationID) : nil
    }

    var vendorName: String? {
        if let manufacturer, !manufacturer.isEmpty { return manufacturer }
        return Self.knownVendors[vendorID]
    }

    func scrollProfileNote(for override: InputEventOverride) -> String? {
        guard override == .automatic, kind == .mouse,
              name.localizedCaseInsensitiveContains("Magic Mouse") || Self.knownVendors[vendorID] == "Apple"
                || manufacturer?.localizedCaseInsensitiveContains("Apple") == true else { return nil }
        return InputEventOverride.magicMouseNote
    }

    var firmwareVersion: String? {
        versionNumber.map { Self.firmwareVersion($0) }
    }

    var connectionSummary: String {
        let name: String
        switch transport.lowercased() {
        case "fifo", "spi", "i2c": name = "Internal"
        case let value where value.hasPrefix("bluetooth"): name = "Bluetooth"
        default: name = transport
        }
        guard let batteryPercent else { return name }
        return "\(name) · \(batteryPercent)%"
    }

    nonisolated static func firmwareVersion(_ value: Int) -> String {
        String(format: "%X.%02X", value >> 8, value & 0xFF)
    }

    /// One name for the same mouse after a restart or a new connection: its serial number, else its port. Nil without either.
    nonisolated static func mouseKey(vendor: Int, product: Int, serial: String?, location: Int) -> String? {
        if let serial, !serial.isEmpty, serial != "0" { return "\(vendor)-\(product)-\(serial)" }
        return location == 0 ? nil : "\(vendor)-\(product)-port\(location)"
    }

    nonisolated static let knownVendors: [Int: String] = [
        0x046D: "Logitech", 0x05AC: "Apple", 0x004C: "Apple", 0x045E: "Microsoft", 0x1532: "Razer",
        0x1B1C: "Corsair", 0x1038: "SteelSeries", 0x3434: "Keychron", 0x04F2: "Chicony",
        0x0951: "HyperX", 0x03F0: "HP", 0x413C: "Dell", 0x17EF: "Lenovo", 0x0B05: "ASUS",
        0x2516: "Cooler Master", 0x24AE: "Rapoo", 0x093A: "PixArt", 0x0458: "Genius"
    ]

    nonisolated static func kind(name: String, usagePage: Int, usage: Int) -> Kind? {
        guard usagePage == kHIDPage_GenericDesktop,
              usage == kHIDUsage_GD_Mouse || usage == kHIDUsage_GD_Pointer else { return nil }
        let normalizedName = name.lowercased()
        return normalizedName.contains("trackpad") || normalizedName.contains("touchpad") ? .trackpad : .mouse
    }

    nonisolated static func fixedPointResolution(_ rawValue: Int?) -> Double? {
        guard let rawValue, rawValue > 0 else { return nil }
        return rawValue >= 65_536 ? Double(rawValue) / 65_536 : Double(rawValue)
    }

    nonisolated static func pollingRate(pointerRate: Int?, reportIntervalMicroseconds: Int?) -> Double? {
        if let pointerRate, pointerRate > 0 { return Double(pointerRate) }
        guard let interval = reportIntervalMicroseconds, interval > 0 else { return nil }
        return 1_000_000 / Double(interval)
    }
}

/// The mouse that sent an event. Each connection is looked up once; nil falls back to the shared settings.
nonisolated struct InputSenderCache {
    private var senders: [Int64: String?] = [:]
    /// The registry ID of the device that sent the event. The SDK has no name for this field.
    private static let senderField = CGEventField(rawValue: 87)

    mutating func mouse(behind event: CGEvent) -> String? {
        guard let field = Self.senderField else { return nil }
        let sender = event.getIntegerValueField(field)
        guard sender > 0 else { return nil }
        if let known = senders[sender] { return known }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(UInt64(sender)))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        func property(_ key: String) -> Any? {
            IORegistryEntrySearchCFProperty(service, kIOServicePlane, key as CFString, kCFAllocatorDefault,
                                            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))
        }
        let key = InputDeviceDescriptor.mouseKey(vendor: property(kIOHIDVendorIDKey) as? Int ?? 0, product: property(kIOHIDProductIDKey) as? Int ?? 0,
                                                 serial: property(kIOHIDSerialNumberKey) as? String, location: property(kIOHIDLocationIDKey) as? Int ?? 0)
        if senders.count >= 32 { senders.removeAll() }
        senders[sender] = .some(key)
        return key
    }

    /// The wheel tilt an event carries, on any thread. macOS flips the numbers when natural scrolling is on.
    static func tilt(of event: CGEvent) -> Int? {
        func value(_ line: CGEventField, _ point: CGEventField) -> Double {
            let lines = Double(event.getIntegerValueField(line))
            return lines == 0 ? event.getDoubleValueField(point) : lines
        }
        let horizontal = value(.scrollWheelEventDeltaAxis2, .scrollWheelEventPointDeltaAxis2)
        guard horizontal != 0 else { return nil }
        return InputButtonSettings.tilt(
            horizontal: horizontal,
            vertical: value(.scrollWheelEventDeltaAxis1, .scrollWheelEventPointDeltaAxis1),
            hasPhase: event.getIntegerValueField(.scrollWheelEventScrollPhase) != 0
                || event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0,
            isInverted: NSEvent(cgEvent: event)?.isDirectionInvertedFromDevice == true
        )
    }
}

@Observable
@MainActor
final class InputDevicesManager {
    static private(set) var current: InputDevicesManager?
    // Settings pages can outlive the running tool. Reuse their manager while any page retains it.
    private static weak var last: InputDevicesManager?
    static var shared: InputDevicesManager {
        if let current { return current }
        let manager = last ?? InputDevicesManager()
        current = manager
        last = manager
        manager.observePermissions()
        if !manager.deviceWatchers.isEmpty { manager.updateDeviceNotifier() }
        return manager
    }

    /// One scan when the tool starts, away from the main thread. It opens no device and leaves nothing running.
    static func scanOnce() {
        guard known.isEmpty, !DemoMode.isActive, SettingsManager.shared.isToolEnabled("input-devices") else { return }
        Task {
            let found = await Task.detached(priority: .utility) { connectedDevices() }.value
            guard known.isEmpty else { return }
            known = found
            if let manager = current ?? last, manager.devices.isEmpty { manager.devices = found }
        }
    }

    /// At launch only saved rules need a manager. On restart an open page also needs it.
    static func startTrackingIfNeeded() {
        defer { if AppletHooks.find("input-devices") == nil { scanOnce() } }
        guard AppletHooks.find("input-devices") == nil, SettingsManager.shared.isToolEnabled("input-devices"),
              last != nil || InputDevicesSettings.decoded(from: UserDefaults.standard.data(forKey: settingsKey)).needsInterception
        else { return }
        let manager = shared
        if manager.deviceWatchers.isEmpty { manager.applyInterceptionState() }
        else { manager.refresh() }
    }

    private static let settingsKey = "inputDevices.settings"

    private(set) var settings: InputDevicesSettings
    /// The devices of the last scan, so a page that opens shows them at once and the scan only corrects them.
    private static var known: [InputDeviceDescriptor] = []
    private(set) var devices: [InputDeviceDescriptor] = InputDevicesManager.known
    private(set) var permissionGranted = PermissionCenter.shared.isGranted(.accessibility)
    private(set) var interceptionActive = false
    private(set) var errorMessage: String?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    private var screenObserver: NSObjectProtocol?
    private var permissionObserver: NSObjectProtocol?
    private var tapRetries = 0
    @ObservationIgnored private var tapRetryTask: Task<Void, Never>?
    private var deviceWatchers = Set<UUID>()
    private var watchesDevices = false
    private var rescanQueued = false
    nonisolated private static let deviceQueue = DispatchQueue(label: "MacPowerToys.input-devices", qos: .utility)
    nonisolated(unsafe) private static var deviceNotifier: IOHIDManager?
    nonisolated(unsafe) private static var knownDevices = Set<IOHIDDevice>()
    private static let permissionWatchID = UUID()
    nonisolated private static let scrollTap = ScrollEventTap()
    private var scrollTap: ScrollEventTap { Self.scrollTap }
    nonisolated private static let buttonTap = InputButtonTap()

    var blockedClicks: Int { Self.buttonTap.blockedClicks }

    /// The settings page waits for a button press, so the rules and custom scrolling pause.
    func setListening(_ listening: Bool) {
        Self.buttonTap.setListening(listening)
        var current = settings
        if listening { current.scrollControlEnabled = false }
        scrollTap.snapshot.withLockUnchecked { $0.settings = current }
    }

    private init() {
        settings = .decoded(from: UserDefaults.standard.data(forKey: Self.settingsKey))
    }

    private func observePermissions() {
        permissionGranted = PermissionCenter.shared.isGranted(.accessibility)
        permissionObserver = NotificationCenter.default.addObserver(forName: .permissionsChanged, object: nil, queue: .main) { _ in
            Task { @MainActor in InputDevicesManager.current?.followPermission() }
        }
    }

    private func followPermission() {
        if DemoMode.isActive { return }
        let granted = PermissionCenter.shared.isGranted(.accessibility)
        guard granted != permissionGranted else { return }
        permissionGranted = granted
        applyInterceptionState()
    }

    var eventTapOwnerCount: Int { eventTap == nil ? 0 : 1 }
    var deviceNotifierOwnerCount: Int { watchesDevices ? 1 : 0 }

    /// Disables the scroll tap at once from any thread; `stop()` later releases it on the main actor.
    nonisolated static func disableScrollTap() {
        scrollTap.disable()
        buttonTap.disable()
    }

    /// Undoes `disableScrollTap()` after a refused quit, also when Input Control owns the manager.
    static func enableTaps() {
        scrollTap.enable()
        current?.applyInterceptionState()
    }

    func refresh() {
        guard Self.current === self, SettingsManager.shared.isToolEnabled("input-devices") else { return }
        if DemoMode.blocks("input-devices.hardware-scan") { return }
        permissionGranted = PermissionCenter.shared.isGranted(.accessibility)
        applyInterceptionState()
        updateDeviceNotifier()
        guard refreshTask == nil else { return }
        refreshTask = Task {
            let snapshot = await Task.detached(priority: .userInitiated) { Self.connectedDevices() }.value
            guard !Task.isCancelled else { return }
            Self.known = snapshot
            if devices != snapshot { devices = snapshot }
            refreshTask = nil
            if rescanQueued {
                rescanQueued = false
                refresh()
            }
        }
    }

    /// A device list on screen registers here, so plugging in or removing a mouse or trackpad refreshes it.
    func watchDevices(_ id: UUID, visible: Bool) {
        if visible { deviceWatchers.insert(id) } else { deviceWatchers.remove(id) }
        updateDeviceNotifier()
        if visible, SettingsManager.shared.isToolEnabled("input-devices") { refresh() }
    }

    private func updateDeviceNotifier() {
        let wanted = Self.current === self && !deviceWatchers.isEmpty && SettingsManager.shared.isToolEnabled("input-devices") && !DemoMode.isActive
        guard wanted != watchesDevices else { return }
        watchesDevices = wanted
        Self.deviceQueue.async { Self.setDeviceNotifier(active: wanted) }
    }

    /// A change that lands during a scan gets one more scan after it.
    private func devicesChanged() {
        guard watchesDevices else { return }
        if refreshTask == nil { refresh() } else { rescanQueued = true }
    }

    /// Runs on `deviceQueue`, which owns the notifier, so HID matching stays off the main thread. It never opens a device.
    nonisolated private static func setDeviceNotifier(active: Bool) {
        if !active, let notifier = deviceNotifier {
            IOHIDManagerCancel(notifier)
            deviceNotifier = nil
            knownDevices = []
        }
        guard active, deviceNotifier == nil else { return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching = [kHIDUsage_GD_Mouse, kHIDUsage_GD_Pointer].map {
            [kIOHIDPrimaryUsagePageKey: kHIDPage_GenericDesktop, kIOHIDPrimaryUsageKey: $0]
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matching as CFArray)
        // Activation reports every device already connected; the caller's scan covers those.
        knownDevices = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
        IOHIDManagerRegisterDeviceMatchingCallback(manager, hidDeviceMatched, nil)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, hidDeviceRemoved, nil)
        IOHIDManagerSetDispatchQueue(manager, deviceQueue)
        // IOKit requires the manager to stay alive until its cancel handler runs.
        let retained = Unmanaged.passRetained(manager)
        IOHIDManagerSetCancelHandler(manager) { retained.release() }
        IOHIDManagerActivate(manager)
        deviceNotifier = manager
    }

    nonisolated private static let hidDeviceMatched: IOHIDDeviceCallback = { _, _, _, device in
        guard InputDevicesManager.knownDevices.insert(device).inserted else { return }
        Task { @MainActor in InputDevicesManager.current?.devicesChanged() }
    }

    nonisolated private static let hidDeviceRemoved: IOHIDDeviceCallback = { _, _, _, device in
        guard InputDevicesManager.knownDevices.remove(device) != nil else { return }
        Task { @MainActor in InputDevicesManager.current?.devicesChanged() }
    }

    func update(_ change: (inout InputDevicesSettings) -> Void) {
        let tracked = settings.tracksScrolling
        change(&settings)
        // Launch and Pro read the saved on/off switch, so only the other changes, such as slider steps, wait.
        if settings.tracksScrolling != tracked { saveSettings() } else { scheduleSave() }
        applyInterceptionState()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.saveSettings()
        }
    }

    private func saveSettings() {
        saveTask?.cancel()
        saveTask = nil
        guard let data = settings.encoded else { return }
        UserDefaults.standard.set(data, forKey: Self.settingsKey)
    }

    /// Writes a change that still waits for its delayed save; quit and `stop()` call it.
    func flushSettings() {
        if saveTask != nil { saveSettings() }
    }

    func stop() {
        guard Self.current === self else { return }
        flushSettings()
        Self.current = nil
        if let permissionObserver { NotificationCenter.default.removeObserver(permissionObserver) }
        permissionObserver = nil
        refreshTask?.cancel()
        refreshTask = nil
        tapRetryTask?.cancel()
        tapRetryTask = nil
        rescanQueued = false
        updateDeviceNotifier()
        PermissionCenter.shared.watch(Self.permissionWatchID, kind: nil)
        Self.buttonTap.stop()
        KeyboardCleaning.shared.unlock()
        stopInterception()
    }

    /// Custom scrolling is on for at least one profile, so it needs Accessibility.
    var wantsScrollTap: Bool {
        settings.tracksScrolling && SettingsManager.shared.isToolEnabled("input-devices")
    }

    var wantsAccessibility: Bool {
        settings.needsInterception && SettingsManager.shared.isToolEnabled("input-devices")
    }

    private func applyButtonTap() {
        guard !DemoMode.isActive else { return }
        let allowed = permissionGranted && SettingsManager.shared.isToolEnabled("input-devices")
        if !Self.buttonTap.apply(allowed ? settings.buttons : nil) {
            errorMessage = "macOS did not allow button control yet. Trying again."
            scheduleTapRetry()
        }
    }

    private func applyInterceptionState() {
        guard Self.current === self else { return }
        let current = settings
        scrollTap.snapshot.withLockUnchecked { $0.settings = current }
        let wantsTap = wantsScrollTap
        // While scrolling waits for Accessibility, re-read it every 2 s even with no window open (only while missing).
        PermissionCenter.shared.watch(Self.permissionWatchID, kind: wantsAccessibility ? .accessibility : nil)
        defer { applyButtonTap() }
        guard wantsTap, permissionGranted else {
            stopInterception()
            errorMessage = nil
            return
        }
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: true)
            errorMessage = nil
            return
        }
        stopInterception()
        errorMessage = nil
        if DemoMode.blocks("input-devices.scroll-tap") {
            interceptionActive = true
            return
        }

        let mask = CGEventMask(1) << CGEventType.scrollWheel.rawValue
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: ScrollEventTap.callback,
            userInfo: Unmanaged.passUnretained(scrollTap).toOpaque()
        ) else {
            errorMessage = "macOS did not allow scroll control yet. Trying again."
            scheduleTapRetry()
            return
        }
        tapRetries = 0
        // The newest tap gets events first. The button tap must see a wheel tilt before scrolling changes it, so
        // `applyButtonTap` makes a new one after this.
        Self.buttonTap.stop()

        let source: CFRunLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        scrollTap.snapshot.withLockUnchecked {
            $0.poster = ScrollPoster()
            $0.tap = tap
        }
        EventTapThread.shared.add(source)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        runLoopSource = source
        interceptionActive = true
        installDisplayLinks()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in InputDevicesManager.current?.installDisplayLinks() }
        }
    }

    /// A grant can reach `AXIsProcessTrusted` a moment before the window server accepts a new tap, so a failed
    /// create retries every second for 30 s instead of waiting for the next permission change.
    private func scheduleTapRetry() {
        // The scroll and button taps can both fail in one pass; they share one retry.
        guard tapRetryTask == nil else { return }
        guard tapRetries < 30 else {
            errorMessage = "macOS did not allow scroll control. Click Fix in Accessibility, then try again."
            return
        }
        tapRetries += 1
        tapRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            // Either tap may be the one that failed, and applying again is safe.
            guard let self, !Task.isCancelled else { return }
            tapRetryTask = nil
            permissionGranted = PermissionCenter.shared.isGranted(.accessibility)
            applyInterceptionState()
        }
    }

    func fixAccessibility() {
        tapRetries = 0
        PermissionCenter.shared.fixAccessibility()
    }

    private func installDisplayLinks() {
        guard eventTap != nil else { return }
        var links: [(CGRect, CADisplayLink)] = []
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let link = screen.displayLink(target: scrollTap, selector: #selector(ScrollEventTap.displayFrame(_:)))
            links.append((CGDisplayBounds(number.uint32Value), link))
        }
        scrollTap.useDisplayLinks(links)
    }

    private func stopInterception() {
        scrollTap.snapshot.withLockUnchecked {
            $0.poster.cancel()
            $0.tap = nil
            $0.generation &+= 1
        }
        if let runLoopSource { EventTapThread.shared.remove(runLoopSource) }
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            CFMachPortInvalidate(eventTap)
        }
        if eventTap != nil { scrollTap.useDisplayLinks([]) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        eventTap = nil
        runLoopSource = nil
        interceptionActive = false
    }

    fileprivate func scrollTapWasDisabled(timeout: Bool, trusted: Bool) {
        EventTapThread.logDisabled(source: "Input Control", timeout: timeout, trusted: trusted)
        guard !trusted else { return }
        permissionGranted = false
        applyInterceptionState()
        // The shared state may not change (a brief false read), so follow it after the refresh either way.
        Task {
            await PermissionCenter.shared.refresh()
            followPermission()
        }
    }

    nonisolated private static func connectedDevices() -> [InputDeviceDescriptor] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, nil)
        guard let values = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else { return [] }

        return values.compactMap { device in
            let name = property(kIOHIDProductKey, on: device) as? String ?? "Pointing Device"
            let usagePage = (property(kIOHIDPrimaryUsagePageKey, on: device) as? NSNumber)?.intValue ?? 0
            let usage = (property(kIOHIDPrimaryUsageKey, on: device) as? NSNumber)?.intValue ?? 0
            guard let kind = InputDeviceDescriptor.kind(name: name, usagePage: usagePage, usage: usage) else { return nil }
            let vendor = (property(kIOHIDVendorIDKey, on: device) as? NSNumber)?.intValue ?? 0
            let product = (property(kIOHIDProductIDKey, on: device) as? NSNumber)?.intValue ?? 0
            let location = (property(kIOHIDLocationIDKey, on: device) as? NSNumber)?.intValue ?? 0
            let version = (property(kIOHIDVersionNumberKey, on: device) as? NSNumber)?.intValue
            let reportInterval = (property(kIOHIDReportIntervalKey, on: device) as? NSNumber)?.intValue
            return InputDeviceDescriptor(
                id: "\(vendor)-\(product)-\(location)-\(name)",
                name: name,
                kind: kind,
                transport: property(kIOHIDTransportKey, on: device) as? String ?? "Unknown connection",
                isBuiltIn: (property(kIOHIDBuiltInKey, on: device) as? NSNumber)?.boolValue ?? false,
                manufacturer: property(kIOHIDManufacturerKey, on: device) as? String,
                vendorID: vendor,
                productID: product,
                versionNumber: version.flatMap { $0 > 0 ? $0 : nil },
                locationID: location,
                serialNumber: property(kIOHIDSerialNumberKey, on: device) as? String,
                pointerResolutionDPI: InputDeviceDescriptor.fixedPointResolution(
                    (property("HIDPointerResolution", on: device) as? NSNumber)?.intValue
                        ?? (registryProperty("HIDPointerResolution", on: device) as? NSNumber)?.intValue
                ),
                pollingRateHz: InputDeviceDescriptor.pollingRate(
                    pointerRate: (property("HIDPointerReportRate", on: device) as? NSNumber)?.intValue
                        ?? (registryProperty("HIDPointerReportRate", on: device) as? NSNumber)?.intValue,
                    reportIntervalMicroseconds: reportInterval
                ),
                buttonCount: (property("HIDPointerButtonCount", on: device) as? NSNumber)?.intValue
                    ?? (registryProperty("HIDPointerButtonCount", on: device) as? NSNumber)?.intValue,
                maxInputReportSize: (property(kIOHIDMaxInputReportSizeKey, on: device) as? NSNumber)?.intValue,
                systemTrackingSpeed: (UserDefaults.standard.object(
                    forKey: kind == .mouse ? "com.apple.mouse.scaling" : "com.apple.trackpad.scaling"
                ) as? NSNumber)?.doubleValue,
                modelNumber: (property("ModelNumber", on: device) as? String).flatMap { $0.isEmpty ? nil : $0 },
                batteryPercent: ((property("BatteryPercent", on: device) as? NSNumber)
                    ?? (ancestorProperty("BatteryPercent", on: device) as? NSNumber))?.intValue,
                controls: kind == .mouse ? controls(of: device) : nil
            )
        }
        .sorted { ($0.kind.rawValue, $0.name) < ($1.kind.rawValue, $1.name) }
    }

    /// Reads the element list macOS already has. This does not open the device, so it needs no permission.
    nonisolated private static func controls(of device: IOHIDDevice) -> InputMouseControls? {
        guard let elements = IOHIDDeviceCopyMatchingElements(device, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement]
        else { return nil }
        var usages = Set<Int>(), pan = false
        for element in elements {
            let usage = Int(IOHIDElementGetUsage(element))
            switch Int(IOHIDElementGetUsagePage(element)) {
            case kHIDPage_Button: usages.insert(usage)
            // An array element is a list of media keys that only happens to include this number.
            case kHIDPage_Consumer where usage == kHIDUsage_Csmr_ACPan && !IOHIDElementIsArray(element): pan = true
            default: break
            }
        }
        return usages.isEmpty ? nil : InputMouseControls(usages: usages, pan: pan)
    }

    nonisolated private static func property(_ key: String, on device: IOHIDDevice) -> Any? {
        IOHIDDeviceGetProperty(device, key as CFString)
    }

    nonisolated private static func ancestorProperty(_ key: String, on device: IOHIDDevice) -> Any? {
        IORegistryEntrySearchCFProperty(
            IOHIDDeviceGetService(device),
            kIOServicePlane,
            key as CFString,
            kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        )
    }

    nonisolated private static func registryProperty(_ key: String, on device: IOHIDDevice) -> Any? {
        IORegistryEntrySearchCFProperty(
            IOHIDDeviceGetService(device),
            kIOServicePlane,
            key as CFString,
            kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively)
        )
    }
}

/// Runs the scroll tap on `EventTapThread`. The main actor writes `snapshot`; everything else is tap-thread state.
nonisolated final class ScrollEventTap: NSObject, @unchecked Sendable {
    nonisolated struct Snapshot {
        var settings = InputDevicesSettings()
        var tap: CFMachPort?
        var poster = ScrollPoster()
        var generation = 0
    }

    static let syntheticEventTag: Int64 = 0x4D_50_54_49_4E_50_55_54

    let snapshot = OSAllocatedUnfairLock(uncheckedState: Snapshot())

    private var verticalLines = InputScrollLineCarry()
    private var horizontalLines = InputScrollLineCarry()
    private var animator = InputScrollAnimator()
    private var animatorGeneration = 0
    private var displayLinks: [(CGRect, CADisplayLink)] = []
    private weak var activeLink: CADisplayLink?
    private var syntheticFlags: CGEventFlags = []
    private var senders = InputSenderCache()

    static let callback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        return Unmanaged<ScrollEventTap>.fromOpaque(userInfo).takeUnretainedValue().handle(type: type, event: event)
    }

    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let timeout = type == .tapDisabledByTimeout
            DispatchQueue.global(qos: .userInteractive).async { [self] in
                let trusted = AXIsProcessTrusted()
                let current = snapshot.withLockUnchecked { $0 }
                guard let tap = current.tap else { return }
                if trusted { CGEvent.tapEnable(tap: tap, enable: true) }
                Task { @MainActor in
                    InputDevicesManager.current?.scrollTapWasDisabled(timeout: timeout, trusted: trusted)
                }
            }
            return Unmanaged.passUnretained(event)
        }
        guard type == .scrollWheel, let state = snapshot.withLockIfAvailableUnchecked({ $0 })
        else { return Unmanaged.passUnretained(event) }
        let tag = event.getIntegerValueField(.eventSourceUserData)
        state.poster.received(tag)
        guard !ScrollPoster.isSynthetic(tag), event.getIntegerValueField(.eventSourceUnixProcessID) == 0
        else { return Unmanaged.passUnretained(event) }
        processScroll(event, state: state)
        return Unmanaged.passUnretained(event)
    }

    /// Stops interception at once from any thread, for example at the start of app termination.
    func disable() {
        let tap = snapshot.withLockUnchecked { state in
            state.generation &+= 1
            state.poster.cancel()
            return state.tap
        }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
    }

    /// Undoes `disable()` after a refused quit. A cancelled poster refuses every frame for good, so smooth scrolling
    /// gets a new one. The manager turns the tap itself back on.
    func enable() {
        snapshot.withLockUnchecked { $0.poster = ScrollPoster() }
    }

    private func processScroll(_ event: CGEvent, state: Snapshot) {
        let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let phased = event.getIntegerValueField(.scrollWheelEventScrollPhase) != 0
            || event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0
        let pointVertical = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
        let pointHorizontal = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2)
        let lineVertical = Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis1))
        let lineHorizontal = Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis2))
        let vertical = pointVertical == 0 ? lineVertical * 10 : pointVertical
        let horizontal = pointHorizontal == 0 ? lineHorizontal * 10 : pointHorizontal
        guard let result = InputScrollPolicy.transform(
            vertical: vertical,
            horizontal: horizontal,
            isContinuous: continuous,
            isPhased: phased,
            shiftHeld: event.flags.contains(.maskShift),
            device: state.settings.mice?.isEmpty == false ? senders.mouse(behind: event) : nil,
            settings: state.settings
        ) else { return }

        if result.shiftConverted { event.flags.remove(.maskShift) }
        let horizontalSource = result.shiftConverted ? vertical : horizontal
        let horizontalLineSource = result.shiftConverted ? lineVertical : lineHorizontal
        let verticalScale = vertical == 0 ? 0 : result.vertical / vertical
        let horizontalScale = horizontalSource == 0 ? 0 : result.horizontal / horizontalSource
        if result.shouldSmooth, !displayLinks.isEmpty, state.poster.state() != .refused {
            let fixedVertical = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            let fixedHorizontal = result.shiftConverted
                ? fixedVertical : event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
            let notch = InputScrollStep(
                vertical: result.vertical,
                horizontal: result.horizontal,
                lineVertical: (fixedVertical == 0 ? lineVertical : fixedVertical) * verticalScale,
                lineHorizontal: (fixedHorizontal == 0 ? horizontalLineSource : fixedHorizontal) * horizontalScale
            )
            Self.write(smooth(notch, from: event, generation: state.generation), to: event)
            return
        }
        let full = InputScrollStep(
            vertical: result.vertical,
            horizontal: result.horizontal,
            lineVertical: verticalLines.take(lineVertical * verticalScale),
            lineHorizontal: horizontalLines.take(horizontalLineSource * horizontalScale)
        )
        Self.write(full, to: event, vertical: vertical, horizontal: horizontalSource,
                   shiftConverted: result.shiftConverted)
    }

    /// Writes a smoothing frame. Every event of a smoothed notch, the real one included, is a phase-less
    /// continuous pixel event, so apps never mix AppKit's own line animation with our frames.
    static func write(_ frame: InputScrollFrame, to event: CGEvent) {
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(frame.lineVertical))
        event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64(frame.lineHorizontal))
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: frame.vertical)
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: frame.horizontal)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: frame.fixedVertical)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: frame.fixedHorizontal)
    }

    /// Scales the real event to `target`; a Shift conversion moves the vertical source onto the horizontal axis.
    static func write(_ target: InputScrollStep, to event: CGEvent, vertical: Double, horizontal: Double,
                      shiftConverted: Bool) {
        let verticalScale = vertical == 0 ? 0 : target.vertical / vertical
        let horizontalScale = horizontal == 0 ? 0 : target.horizontal / horizontal
        let pointVertical = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
        let fixedVertical = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        let pointHorizontal = shiftConverted
            ? pointVertical : event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2)
        let fixedHorizontal = shiftConverted
            ? fixedVertical : event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
        // Line deltas first: setting them makes CoreGraphics recompute the point and fixed-point deltas.
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(target.lineVertical))
        event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64(target.lineHorizontal))
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: pointVertical * verticalScale)
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: pointHorizontal * horizontalScale)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: fixedVertical * verticalScale)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: fixedHorizontal * horizontalScale)
    }

    /// Adds a notch to the animation and returns the frame the real event carries now.
    private func smooth(_ notch: InputScrollStep, from event: CGEvent, generation: Int) -> InputScrollFrame {
        if animatorGeneration != generation {
            animator.reset()
            animatorGeneration = generation
        }
        let now = CACurrentMediaTime()
        animator.add(notch, at: now)
        syntheticFlags = event.flags
        let frame = animator.step(at: now) ?? InputScrollFrame()
        if animator.isActive { runDisplayLink(under: event.location) } else { pauseDisplayLink() }
        return frame
    }

    /// Frames follow the refresh of the screen under the pointer, so ProMotion displays get 120 Hz.
    private func runDisplayLink(under point: CGPoint) {
        guard let link = (displayLinks.first { $0.0.contains(point) } ?? displayLinks.first)?.1 else { return }
        guard activeLink !== link else { return }
        pauseDisplayLink()
        activeLink = link
        nonisolated(unsafe) let target = link
        Self.frames.perform { target.isPaused = false }
    }

    private func pauseDisplayLink() {
        guard let link = activeLink else { return }
        activeLink = nil
        nonisolated(unsafe) let target = link
        Self.frames.perform { target.isPaused = true }
    }

    @objc func displayFrame(_ link: CADisplayLink) {
        let timestamp = link.timestamp
        let id = ObjectIdentifier(link)
        EventTapThread.shared.perform { [self] in advance(id, at: timestamp) }
    }

    private func advance(_ id: ObjectIdentifier, at timestamp: CFTimeInterval) {
        guard let activeLink, ObjectIdentifier(activeLink) == id,
              let state = snapshot.withLockIfAvailableUnchecked({ $0 }) else { return }
        guard state.tap != nil, state.generation == animatorGeneration, state.settings.scrollControlEnabled else {
            animator.reset()
            return pauseDisplayLink()
        }
        switch state.poster.state() {
        case .waiting: return
        case .refused:
            animator.reset()
            return pauseDisplayLink()
        case .ready: break
        }
        let frame = animator.step(at: timestamp)
        if !animator.isActive { pauseDisplayLink() }
        guard let frame, !frame.isZero else { return }
        state.poster.post(frame, flags: syntheticFlags)
    }

    // Display link registration and changes can call WindowServer. Keep them off the input loop.
    private static let frames = EventTapThread()

    func useDisplayLinks(_ links: [(CGRect, CADisplayLink)]) {
        nonisolated(unsafe) let links = links
        let frames = Self.frames
        EventTapThread.shared.perform { [self] in
            pauseDisplayLink()
            nonisolated(unsafe) let old = displayLinks
            frames.perform {
                old.forEach { $0.1.invalidate() }
                links.forEach { _, link in
                    link.isPaused = true
                    link.add(to: .current, forMode: .common)
                }
            }
            displayLinks = links
        }
    }
}

#if MPT_DEMO
extension InputDevicesManager {
    func demoSeed(devices: [InputDeviceDescriptor], settings: InputDevicesSettings) {
        self.devices = devices
        self.settings = settings
        permissionGranted = true
        applyInterceptionState()
    }
}
#endif
