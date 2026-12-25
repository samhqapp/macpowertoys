import AppKit
import ApplicationServices
import os

/// Blocks every key while the keyboard is wiped. The mouse keeps working, so Unlock can always be clicked;
/// holding Escape, the timeout, sleep, a locked screen and quitting also end it. Nothing is saved.
@Observable
@MainActor
final class KeyboardCleaning {
    static let shared = KeyboardCleaning()

    private(set) var isLocked = false
    private(set) var errorMessage: String?

    nonisolated private final class Box: @unchecked Sendable {
        let state = OSAllocatedUnfairLock(uncheckedState: (lock: InputCleaningLock(), tap: CFMachPort?.none))

        func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
            let unchanged = Unmanaged.passUnretained(event)
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if AXIsProcessTrusted(), let tap = state.withLockUnchecked({ $0.tap }) {
                    CGEvent.tapEnable(tap: tap, enable: true)
                } else {
                    Task { @MainActor in KeyboardCleaning.shared.unlock() }
                }
                return unchanged
            }
            let now = CACurrentMediaTime()
            let swallow: Bool
            switch type {
            case .keyDown, .keyUp:
                let key = Int(event.getIntegerValueField(.keyboardEventKeycode))
                let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                swallow = state.withLockUnchecked {
                    $0.lock.swallows(key: key, isDown: type == .keyDown, isRepeat: isRepeat, at: now)
                }
            case .flagsChanged:
                swallow = state.withLockUnchecked { $0.lock.isLocked }
            default:
                // System-defined events of subtype 8 are the media, volume and brightness keys.
                swallow = NSEvent(cgEvent: event)?.subtype.rawValue == 8 && state.withLockUnchecked { $0.lock.isLocked }
            }
            return swallow ? nil : unchanged
        }
    }

    @ObservationIgnored private let box = Box()
    @ObservationIgnored private var source: CFRunLoopSource?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    func lock() {
        guard !isLocked, SettingsManager.shared.isToolEnabled("input-devices") else { return }
        errorMessage = nil
        if !DemoMode.blocks("input-devices.keyboard-lock"), !startTap() {
            errorMessage = "The keyboard was not locked. Allow Accessibility, then try again."
            PermissionCenter.shared.fixAccessibility()
            return
        }
        box.state.withLockUnchecked { $0.lock.lock(at: CACurrentMediaTime()) }
        isLocked = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.box.state.withLockUnchecked({ $0.lock.expire(at: CACurrentMediaTime()) }) { self.unlock() }
            }
        }
        // Common modes: an open menu or a dragged slider must not stop the safety exit.
        if let timer { RunLoop.main.add(timer, forMode: .common) }
        let workspace = NSWorkspace.shared.notificationCenter
        let names: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.willSleepNotification),
            (workspace, NSWorkspace.screensDidSleepNotification),
            (workspace, NSWorkspace.sessionDidResignActiveNotification),
            (DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked")),
        ]
        observers = names.map { center, name in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { KeyboardCleaning.shared.unlock() }
            })
        }
        LogManager.shared.info("Keyboard locked for cleaning.", source: "Input Control")
    }

    func unlock() {
        guard isLocked else { return }
        isLocked = false
        timer?.invalidate()
        timer = nil
        observers.forEach { $0.0.removeObserver($0.1) }
        observers = []
        let tap = box.state.withLockUnchecked { state in
            state.lock.unlock()
            defer { state.tap = nil }
            return state.tap
        }
        if let source { EventTapThread.shared.remove(source) }
        source = nil
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        LogManager.shared.info("Keyboard unlocked.", source: "Input Control")
    }

    private func startTap() -> Bool {
        if DemoMode.blocks("input.keyboard-cleaning") { return false }
        let systemDefined = CGEventMask(1) << 14
        let mask = [CGEventType.keyDown, .keyUp, .flagsChanged].reduce(systemDefined) { $0 | CGEventMask(1) << $1.rawValue }
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, info in
                guard let info else { return Unmanaged.passUnretained(event) }
                return Unmanaged<Box>.fromOpaque(info).takeUnretainedValue().handle(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(box).toOpaque()
        ) else { return false }
        let created: CFRunLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        box.state.withLockUnchecked { $0.tap = tap }
        EventTapThread.shared.add(created)
        CGEvent.tapEnable(tap: tap, enable: true)
        source = created
        return true
    }
}
