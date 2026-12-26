import AppKit
import ApplicationServices
import Carbon.HIToolbox
import os

/// Middle click, button rules and the click filter. The tap runs on `EventTapThread` and exists only while one of
/// them is set.
nonisolated final class InputButtonTap: @unchecked Sendable {
    private struct Snapshot {
        var settings = InputButtonSettings()
        var frontmost: String?
        var tap: CFMachPort?
        var blocked = 0
        var listening = false
    }

    private let snapshot = OSAllocatedUnfairLock(uncheckedState: Snapshot())
    private let touch = OSAllocatedUnfairLock(initialState: (fingers: 0, detector: InputTapDetector()))

    // Tap-thread state.
    private var engine = InputButtonEngine()
    private var senders = InputSenderCache()
    private var tilts = InputTiltGate()
    private var autoscroll: (anchor: CGPoint, timer: CFRunLoopTimer)?
    private var swallowRelease: Int?
    /// Where the left button went down, while that press can still become a force click.
    private var leftPress: CGPoint?
    /// The held press became a middle press, so its pressure events stay away from the app (no Look Up).
    private var forced = false

    /// AppKit's pressure event; `CGEventType` has no case for it.
    private static let pressure = NSEvent.EventType.pressure.rawValue

    // Main-actor state.
    @MainActor private var source: CFRunLoopSource?
    @MainActor private var observers: [NSObjectProtocol] = []
    @MainActor private var multitouch: InputMultitouch?
    /// The tap gets scroll events only while a wheel tilt has an action, so other scrolls never wait for it.
    @MainActor private var seesTilt = false

    var blockedClicks: Int { snapshot.withLockUnchecked { $0.blocked } }

    /// While the settings page waits for a button, every press goes through as the mouse sent it.
    func setListening(_ listening: Bool) { snapshot.withLockUnchecked { $0.listening = listening } }

    /// Starts, updates or (with nil or nothing set) removes the tap. False when macOS refused to create it.
    @MainActor @discardableResult
    func apply(_ settings: InputButtonSettings?) -> Bool {
        guard let settings, settings.isActive else {
            stop()
            return true
        }
        if source != nil, seesTilt != settings.remapsTilt { stop() }
        snapshot.withLockUnchecked { $0.settings = settings }
        if settings.usesTrackpadFingers {
            if multitouch == nil {
                multitouch = InputMultitouch { [weak self] fingers, x, y, time in
                    self?.touched(fingers: fingers, x: x, y: y, at: time)
                }
            }
        } else {
            multitouch?.stop()
            multitouch = nil
            touch.withLock { $0 = (0, InputTapDetector()) }
        }
        if source != nil {
            if let tap = snapshot.withLockUnchecked({ $0.tap }) { CGEvent.tapEnable(tap: tap, enable: true) }
            return true
        }
        if DemoMode.blocks("input.button-tap") { return false }

        seesTilt = settings.remapsTilt
        var types: [CGEventType] = [.leftMouseDown, .leftMouseUp, .leftMouseDragged,
                                    .rightMouseDown, .rightMouseUp, .rightMouseDragged,
                                    .otherMouseDown, .otherMouseUp, .otherMouseDragged]
        if seesTilt { types.append(.scrollWheel) }
        let mask = types.reduce(CGEventMask(1) << Self.pressure) { $0 | CGEventMask(1) << $1.rawValue }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, info in
                guard let info else { return Unmanaged.passUnretained(event) }
                return Unmanaged<InputButtonTap>.fromOpaque(info).takeUnretainedValue().handle(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        let created: CFRunLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        snapshot.withLockUnchecked {
            $0.tap = tap
            $0.frontmost = frontmost
        }
        EventTapThread.shared.add(created)
        CGEvent.tapEnable(tap: tap, enable: true)
        source = created

        let center = NSWorkspace.shared.notificationCenter
        observers = [
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let app = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                self?.snapshot.withLockUnchecked { $0.frontmost = app }
            },
            // shortcut: a trackpad plugged in later is picked up at the next wake or settings change.
            // Observe device connections if newly attached trackpads need to work immediately.
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.multitouch?.restart() }
            },
        ]
        return true
    }

    @MainActor func stop() {
        multitouch?.stop()
        multitouch = nil
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers = []
        let tap = snapshot.withLockUnchecked { state in
            defer { state.tap = nil }
            return state.tap
        }
        if let source { EventTapThread.shared.remove(source) }
        source = nil
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        EventTapThread.shared.perform { [self] in
            stopAutoscroll()
            engine = InputButtonEngine()
            swallowRelease = nil
            leftPress = nil
            forced = false
        }
    }

    /// Stops interception at once from any thread, at the start of app termination.
    func disable() {
        if let tap = snapshot.withLockUnchecked({ $0.tap }) { CGEvent.tapEnable(tap: tap, enable: false) }
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let unchanged = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if AXIsProcessTrusted(), let tap = snapshot.withLockUnchecked({ $0.tap }) {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            let timeout = type == .tapDisabledByTimeout
            Task { @MainActor in
                EventTapThread.logDisabled(source: "Input Control", timeout: timeout, trusted: AXIsProcessTrusted())
            }
            return unchanged
        }
        guard !ScrollPoster.isSynthetic(event.getIntegerValueField(.eventSourceUserData)),
              event.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return unchanged }

        if UInt(type.rawValue) == Self.pressure {
            if let start = leftPress, NSEvent(cgEvent: event)?.stage == 2,
               engine.forceClick(settings: snapshot.withLockUnchecked({ $0.settings })) {
                leftPress = nil
                forced = true
                Self.turnIntoMiddlePress(at: start, flags: event.flags)
            }
            return forced ? nil : unchanged
        }

        var state = snapshot.withLockUnchecked { $0 }
        if state.listening { state.settings = InputButtonSettings() }
        if type == .scrollWheel { return runTilt(event, state: state) ? nil : unchanged }

        let phase: InputButtonEngine.Phase
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: phase = .press
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: phase = .drag
        case .leftMouseUp, .rightMouseUp, .otherMouseUp: phase = .release
        default: return unchanged
        }
        let button: Int
        switch type {
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp: button = 0
        case .rightMouseDown, .rightMouseDragged, .rightMouseUp: button = 1
        default: button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
        }

        if phase == .release, swallowRelease == button {
            swallowRelease = nil
            return nil
        }
        let fingers = touch.withLock { touch in
            if phase == .press { touch.detector.clicked() }
            return touch.fingers
        }
        let modifier = Self.flag(for: state.settings.modifierClick)
        let context = InputButtonEngine.Context(
            app: state.frontmost,
            mouse: phase == .press && !state.settings.mice.isEmpty ? senders.mouse(behind: event) : nil,
            fingers: fingers,
            modifierHeld: modifier.map(event.flags.contains) == true
        )
        let output = engine.handle(phase, button: button, at: CACurrentMediaTime(), context: context, settings: state.settings)
        let blocked = engine.filter.blocked
        if blocked != state.blocked { snapshot.withLockUnchecked { $0.blocked = blocked } }

        // Any real press ends autoscroll; a ghost press the filter dropped does not.
        if phase == .press, output != .drop, autoscroll != nil {
            stopAutoscroll()
            swallowRelease = button
            return nil
        }
        if button == 0 {
            switch phase {
            case .press:
                leftPress = output == .pass ? event.location : nil
                forced = false
            case .drag:
                if let start = leftPress, !InputForceClick.isStill(from: start, to: event.location) { leftPress = nil }
            case .release:
                leftPress = nil
                forced = false
            }
        }
        switch output {
        case .pass: return unchanged
        case .drop: return nil
        case .asMiddle:
            event.type = phase == .press ? .otherMouseDown : phase == .drag ? .otherMouseDragged : .otherMouseUp
            event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(CGMouseButton.center.rawValue))
            if let modifier { event.flags.remove(modifier) }
            return unchanged
        case .perform(let action):
            perform(action, at: event.location)
            return nil
        }
    }

    /// True when the scroll was a wheel tilt with an action, which must then not scroll as well.
    private func runTilt(_ event: CGEvent, state: Snapshot) -> Bool {
        guard state.settings.remapsTilt, let tilt = InputSenderCache.tilt(of: event) else { return false }
        let mouse = state.settings.mice.isEmpty ? nil : senders.mouse(behind: event)
        let action = state.settings.action(button: tilt, app: state.frontmost, mouse: mouse)
        guard action != .system else { return false }
        if tilts.starts(tilt, at: CACurrentMediaTime()) {
            if action == .middleClick { Self.clickMiddle(at: event.location) } else { perform(action, at: event.location) }
        }
        return true
    }

    private static func flag(for modifier: InputClickModifier) -> CGEventFlags? {
        switch modifier {
        case .off: nil
        case .function: .maskSecondaryFn
        case .control: .maskControl
        case .option: .maskAlternate
        case .command: .maskCommand
        }
    }

    private func perform(_ action: InputButtonAction, at point: CGPoint) {
        switch action {
        case .back: Self.press(key: 33, flags: .maskCommand)       // ⌘[
        case .forward: Self.press(key: 30, flags: .maskCommand)    // ⌘]
        case .shortcut(let text):
            guard let shortcut = GlobalShortcut(text: text), shortcut.isSet,
                  let key = CGKeyCode(exactly: shortcut.keyCode) else { return }
            Self.press(key: key, flags: shortcut.eventFlags)
        case .missionControl:
            DispatchQueue.main.async {
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Mission Control.app"),
                                                   configuration: NSWorkspace.OpenConfiguration())
            }
        case .autoscroll: startAutoscroll(at: point)
        case .system, .middleClick, .off: break
        }
    }

    /// The app already has the left press, so release it somewhere harmless, then press the middle button where it was.
    private static func turnIntoMiddlePress(at point: CGPoint, flags: CGEventFlags) {
        let away = InputForceClick.cancelPoint(from: point, in: CGDisplayBounds(CGMainDisplayID()))
        for (type, location, button) in [(CGEventType.leftMouseUp, away, CGMouseButton.left),
                                         (.otherMouseDown, point, .center)] {
            guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: location,
                                      mouseButton: button) else { return }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: ScrollEventTap.syntheticEventTag)
            event.post(tap: .cgSessionEventTap)
        }
    }

    private static func press(key: CGKeyCode, flags: CGEventFlags) {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else { return }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: ScrollEventTap.syntheticEventTag)
            event.post(tap: .cgSessionEventTap)
        }
    }

    /// Moving the pointer away from where autoscroll began scrolls, faster with distance. Any click ends it.
    private func startAutoscroll(at anchor: CGPoint) {
        stopAutoscroll()
        guard let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent(), 1.0 / 60, 0, 0, { _ in
            guard let pointer = CGEvent(source: nil)?.location else { return }
            let vertical = InputAutoscroll.delta(offset: pointer.y - anchor.y)
            let horizontal = InputAutoscroll.delta(offset: pointer.x - anchor.x)
            guard vertical != 0 || horizontal != 0,
                  let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                      wheel1: Int32(vertical), wheel2: Int32(horizontal), wheel3: 0) else { return }
            event.setIntegerValueField(.eventSourceUserData, value: ScrollEventTap.syntheticEventTag)
            event.post(tap: .cgSessionEventTap)
        }) else { return }
        CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .commonModes)
        autoscroll = (anchor, timer)
    }

    private func stopAutoscroll() {
        if let timer = autoscroll?.timer { CFRunLoopTimerInvalidate(timer) }
        autoscroll = nil
    }

    private func touched(fingers: Int, x: Double, y: Double, at time: Double) {
        let tapped = touch.withLock { touch in
            touch.fingers = fingers
            return touch.detector.frame(fingers: fingers, x: x, y: y, at: time)
        }
        guard tapped, snapshot.withLockUnchecked({ $0.settings.threeFingerTap }),
              let point = CGEvent(source: nil)?.location else { return }
        Self.clickMiddle(at: point)
    }

    private static func clickMiddle(at point: CGPoint) {
        for type in [CGEventType.otherMouseDown, .otherMouseUp] {
            guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point,
                                      mouseButton: .center) else { return }
            event.setIntegerValueField(.eventSourceUserData, value: ScrollEventTap.syntheticEventTag)
            event.post(tap: .cgSessionEventTap)
        }
    }
}

private extension GlobalShortcut {
    nonisolated var eventFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if carbonModifiers & UInt32(controlKey) != 0 { flags.insert(.maskControl) }
        if carbonModifiers & UInt32(optionKey) != 0 { flags.insert(.maskAlternate) }
        if carbonModifiers & UInt32(shiftKey) != 0 { flags.insert(.maskShift) }
        if carbonModifiers & UInt32(cmdKey) != 0 { flags.insert(.maskCommand) }
        return flags
    }
}

/// Finger counts from the private MultitouchSupport framework; public APIs do not report them system-wide.
/// Without the framework the three-finger options do nothing.
@MainActor
final class InputMultitouch {
    typealias Handler = @Sendable (_ fingers: Int, _ x: Double, _ y: Double, _ time: Double) -> Void
    private typealias Callback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
    private typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    private typealias Register = @convention(c) (UnsafeMutableRawPointer, Callback) -> Void
    private typealias Start = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32
    private typealias Stop = @convention(c) (UnsafeMutableRawPointer) -> Int32

    /// The C callback carries no context, so one handler is shared.
    nonisolated private static let handler = OSAllocatedUnfairLock<Handler?>(initialState: nil)
    nonisolated(unsafe) private static let library = dlopen(
        "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY)

    private var devices: CFArray?

    /// One contact record is 96 bytes: state at 20, then the normalized position at 32 and 36.
    nonisolated private static let callback: Callback = { _, contacts, count, time, _ in
        var fingers = 0, x = 0.0, y = 0.0
        if let contacts {
            for index in 0..<Int(count) {
                let contact = contacts + index * 96
                guard contact.load(fromByteOffset: 20, as: Int32.self) == 4 else { continue }
                fingers += 1
                x += Double(contact.load(fromByteOffset: 32, as: Float.self))
                y += Double(contact.load(fromByteOffset: 36, as: Float.self))
            }
        }
        let handler = InputMultitouch.handler.withLock { $0 }
        handler?(fingers, x / Double(max(fingers, 1)), y / Double(max(fingers, 1)), time)
        return 0
    }

    init(_ handler: @escaping Handler) {
        Self.handler.withLock { $0 = handler }
        start()
    }

    func restart() {
        stop()
        start()
    }

    private func symbol<T>(_ name: String, as type: T.Type) -> T? {
        guard let library = Self.library, let pointer = dlsym(library, name) else { return nil }
        return unsafeBitCast(pointer, to: type)
    }

    private func start() {
        guard let create = symbol("MTDeviceCreateList", as: CreateList.self),
              let register = symbol("MTRegisterContactFrameCallback", as: Register.self),
              let start = symbol("MTDeviceStart", as: Start.self),
              let list = create()?.takeRetainedValue() else { return }
        devices = list
        forEachDevice(list) {
            register($0, Self.callback)
            _ = start($0, 0)
        }
    }

    func stop() {
        guard let devices, let unregister = symbol("MTUnregisterContactFrameCallback", as: Register.self),
              let stop = symbol("MTDeviceStop", as: Stop.self) else { return }
        forEachDevice(devices) {
            unregister($0, Self.callback)
            _ = stop($0)
        }
        self.devices = nil
    }

    private func forEachDevice(_ list: CFArray, _ body: (UnsafeMutableRawPointer) -> Void) {
        for index in 0..<CFArrayGetCount(list) {
            if let device = CFArrayGetValueAtIndex(list, index) { body(UnsafeMutableRawPointer(mutating: device)) }
        }
    }
}
