import Foundation

final class MouseTickTimerPolicy {
    let foregroundInterval: TimeInterval
    let backgroundInterval: TimeInterval
    /// The demo draws its own ticks; a timer would overwrite them with the real pointer.
    private let isDemo: Bool

    private var hasApplicationState = false
    private var appIsActive = false
    private var hasVisibleRulers = false
    private let suspendedOwners = NSHashTable<AnyObject>.weakObjects()

    init(foregroundInterval: TimeInterval, backgroundInterval: TimeInterval, isDemo: Bool = DemoMode.isActive) {
        self.foregroundInterval = foregroundInterval
        self.backgroundInterval = backgroundInterval
        self.isDemo = isDemo
    }

    var desiredInterval: TimeInterval? {
        guard !isDemo, hasApplicationState, hasVisibleRulers, !hasSuspendedOwners else { return nil }
        return appIsActive ? foregroundInterval : backgroundInterval
    }

    private var hasSuspendedOwners: Bool {
        guard suspendedOwners.count > 0 else { return false }
        return suspendedOwners.anyObject != nil
    }

    func applicationDidBecomeActive() {
        hasApplicationState = true
        appIsActive = true
    }

    func applicationDidResignActive() {
        hasApplicationState = true
        appIsActive = false
    }

    func updateVisibleRulers(_ hasVisibleRulers: Bool) {
        self.hasVisibleRulers = hasVisibleRulers
    }

    func suspend(owner: AnyObject) {
        suspendedOwners.add(owner)
    }

    func resume(owner: AnyObject) {
        suspendedOwners.remove(owner)
    }
}
