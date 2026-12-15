enum PermissionCenter { static var canPostEvents: Bool { fatalError("Never post live input") } }
struct InputDevicesManager {
    static let current: Self? = nil
    func scrollTapWasDisabled(timeout: Bool, trusted: Bool) {}
}
struct LogManager {
    static let shared = Self()
    func warning(_ text: String, source: String) {}
}

@main enum InputTapChecks {
    @MainActor static func main() async {
        let keys = GlobalShortcutManager()
        let scroll = ScrollEventTap()
        let done = DispatchSemaphore(value: 0)
        let chord = GlobalShortcut(keyCode: UInt32(kVK_ANSI_3), carbonModifiers: UInt32(shiftKey | cmdKey), keyLabel: "3")
        keys.reservedSnapshot.withLockUnchecked { $0.shortcuts = [(chord, 3)] }
        let releaseWheel = DispatchSemaphore(value: 0)
        EventTapThread.shared.perform {
            precondition(releaseWheel.wait(timeout: .now() + 2) == .success, "The keyboard shared the stalled wheel loop")
        }
        GlobalShortcutManager.keyLoop.perform {
            func keyEvent() -> CGEvent {
                let key = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_3), keyDown: true)!
                key.flags = [.maskCommand, .maskShift]
                return key
            }
            func pass(_ key: CGEvent) -> Bool {
                keys.processReservedShortcutEvent(type: .keyDown, event: key)?.takeUnretainedValue() === key
            }
            let repost = keyEvent()
            precondition(pass(repost), "An untagged self-post must also pass")
            repost.setIntegerValueField(.eventSourceUserData, value: ScrollEventTap.syntheticEventTag)
            precondition(ScrollPoster.isSynthetic(repost.getIntegerValueField(.eventSourceUserData)), "Tag lost on key")
            precondition(pass(repost), "A repost must not start another pick")
            let key = keyEvent()
            key.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
            precondition(key.getIntegerValueField(.eventSourceUnixProcessID) == 0 && chord.matches(keyCode: UInt32(key.getIntegerValueField(.keyboardEventKeycode)), flags: key.flags))
            precondition(!pass(key), "The reserved chord must suppress the system screenshot")
            key.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
            precondition(!pass(key), "A held chord must stay suppressed")
            key.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
            key.flags = []
            let original = key.copy()!
            precondition(pass(key) && key.flags == original.flags && key.type == original.type)
            releaseWheel.signal()
        }
        EventTapThread.shared.perform {
            let key = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
            key.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
            checkOtherTaps(key)
            func wheelEvent() -> CGEvent {
                CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 2, wheel2: 0, wheel3: 0)!
            }
            func passWheel(_ wheel: CGEvent) {
                let before = wheel.data!
                precondition(scroll.handle(type: .scrollWheel, event: wheel)?.takeUnretainedValue() === wheel)
                precondition(before as Data == wheel.data! as Data, "Pass-through changed the wheel event")
            }
            let ordinary = wheelEvent()
            ordinary.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
            passWheel(ordinary)
            scroll.snapshot.withLockUnchecked {
                $0.settings.scrollControlEnabled = true
                $0.settings.mouse.reverseVertical = true
            }
            let wheel = wheelEvent()
            wheel.setIntegerValueField(.eventSourceUserData, value: ScrollEventTap.syntheticEventTag)
            passWheel(wheel)
            passWheel(wheelEvent())
            let poster = scroll.snapshot.withLockUnchecked { $0.poster }
            precondition(poster.reserve(1) && !poster.reserve(2))
            let echo = wheelEvent()
            echo.setIntegerValueField(.eventSourceUserData, value: poster.tag)
            precondition(echo.getIntegerValueField(.eventSourceUserData) == poster.tag)
            passWheel(echo)
            precondition(poster.state() == .ready, "The returning frame must release the next one")
            precondition(poster.reserve(1) && poster.state(now: 300_000_001) == .refused)
            poster.received(poster.tag)
            precondition(!poster.reserve(400_000_000), "A late echo must not restart a stopped poster")
            let physical = wheelEvent()
            physical.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
            let line = physical.getIntegerValueField(.scrollWheelEventDeltaAxis1)
            _ = scroll.handle(type: .scrollWheel, event: physical)
            precondition(line != 0 && physical.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -line,
                         "A refused poster must keep the full real notch")
            let denied = ScrollPoster()
            denied.post(InputScrollFrame(vertical: 1), flags: [], allowed: { false })
            ScrollPoster.queue.async {
                precondition(denied.state() == .refused, "Refused posting must stop the animation")
                denied.post(InputScrollFrame(vertical: 1), flags: [])
                done.signal()
            }
        }
        precondition(done.wait(timeout: .now() + 1) == .success, "An input callback waited on main")
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        precondition(keys.actions == [3], "The shortcut must dispatch once")
        print("PASS reserved screenshot, ordinary input, stalled main, repost and refusal")
    }
}
