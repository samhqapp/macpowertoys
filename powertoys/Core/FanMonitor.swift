#if MPT_EXTRAS
import AppKit
import UserNotifications

/// The light 5 s check that runs while the app runs, page open or not: the heat alert (`FanAlert`) and the menu bar
/// temperature (owner, 2026-12-05, "Temperature only, with a smaller icon"). Each tick reads only the CPU and GPU
/// dies plus the two picked sensors, about 135 SMC keys, off the main thread.
@MainActor
final class FanMonitor: NSObject {
    static let shared = FanMonitor()
    static let menuBarKey = "fan.menuBarTemperature"
    private static let interval: Duration = .seconds(5)
    private static let iconSize: CGFloat = 12
    private static let iconGap: CGFloat = 3

    private var task: Task<Void, Never>?
    private var gate = FanAlertGate()
    private var input = FanInput()
    private var statusItem: NSStatusItem?
    private var lastCelsius: Double?

    /// The temperature goes with the app's own icon, so Combined and Hidden take both away.
    static var showsMenuBar: Bool { UserDefaults.standard.bool(forKey: menuBarKey) && SeparateAppSettings.menuBarMode.includes(.separate) }

    static func needsMonitoring(alert: Bool, menuBar: Bool) -> Bool {
        alert || menuBar
    }

    func start() {
        if DemoMode.blocks("fan.monitor") { return }
        guard Self.needsMonitoring(alert: FanAlert.saved().enabled, menuBar: Self.showsMenuBar) else {
            stop()
            if FanControlService.current?.isBoosting == true { FanControlService.current?.endBoost() }
            return
        }
        guard task == nil, !FanControlService.shared.hasNoFans else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: Self.interval)
            }
        }
        updateStatusItem()
    }

    func stop() {
        task?.cancel()
        task = nil
        removeStatusItem()
    }

    /// The page's "Show in the menu bar" switch.
    func setMenuBar(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.menuBarKey)
        start()
        updateStatusItem()
    }

    private func tick() async {
        let alert = FanAlert.saved(), sensor = FanSensor.saved()
        // With the alert and the menu bar temperature both off, nothing uses a reading, so the SMC is left alone.
        guard alert.enabled || Self.showsMenuBar else {
            if FanControlService.shared.isBoosting { FanControlService.shared.endBoost() }
            return
        }
        let reading = await Task.detached(priority: .utility) { () -> FanTemperatures? in
            let sample = UserDefaults.standard.double(forKey: CPUTemperatureSensor.diagnosticKey)
            if sample > 0 { return FanTemperatures(cpu: sample, gpu: nil, hottest: sample) }
            return SMCSession().map { CPUTemperatureSensor.read($0, sensor: sensor, also: alert.sensor) }
        }.value
        guard !Task.isCancelled, let reading else { return }
        input.update(reading, sensor: sensor, elapsed: Self.interval / .seconds(1))
        lastCelsius = input.driving?.celsius
        updateStatusItem()
        guard let heat = reading.celsius(alert.sensor) else { return }
        let service = FanControlService.shared
        if service.isBoosting, !alert.enabled || alert.isCool(heat) { service.endBoost() }
        guard gate.shouldSend(heat, alert: alert, now: ProcessInfo.processInfo.systemUptime) else { return }
        let boosted = alert.boost && service.startBoost()
        LogManager.shared.warning("Fan alert: \(alert.sensor.name) \(Int(heat)) °C, line \(alert.celsius) °C"
                                  + (boosted ? ", fans at Max" : ""), source: "Fan")
        Self.notify(alert: alert, celsius: heat, boosted: boosted)
    }

    private static func notify(alert: FanAlert, celsius: Double, boosted: Bool) {
        if DemoMode.blocks("notification.post") { return }
        Task {
            guard await PermissionCenter.allowNotifications() else { return }
            let content = UNMutableNotificationContent()
            content.title = "Your Mac is running hot"
            content.body = "\(alert.sensor.name) is at \(Int(celsius.rounded())) °C."
                + (boosted ? " The fans run at Max until it is \(Int(FanAlert.cooler)) °C cooler." : "")
            try? await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: "fan.heat-alert", content: content, trigger: nil))
        }
    }

    // MARK: Menu bar item

    private func updateStatusItem() {
        guard Self.showsMenuBar, task != nil else { return removeStatusItem() }
        let item = statusItem ?? makeStatusItem()
        statusItem = item
        let text = lastCelsius.map { "\(Int($0.rounded()))°" } ?? "—°"
        guard let button = item.button, button.attributedTitle.string != text else { return }
        button.attributedTitle = NSAttributedString(string: text, attributes: [.font: Self.font])
        button.setAccessibilityValue(lastCelsius.map { "\(Int($0.rounded())) degrees" } ?? "No reading")
    }

    private static var font: NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
    }

    /// A fixed width that fits "100°", so the item never jumps as the digits change.
    private static var length: CGFloat {
        let widest = ("100°" as NSString).size(withAttributes: [.font: font]).width
        return (iconSize + iconGap + widest + 2 * 4).rounded(.up)
    }

    private func makeStatusItem() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: Self.length)
        item.autosaveName = "MacPowerToys.fan-temperature"
        guard let button = item.button else { return item }
        let image = NSImage(systemSymbolName: "fan", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: Self.iconSize, weight: .regular))
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageLeading
        button.alignment = .left
        button.identifier = NSUserInterfaceItemIdentifier("fan-menu.temperature")
        button.setAccessibilityIdentifier("fan-menu.temperature")
        button.setAccessibilityLabel("Fan temperature")
        button.toolTip = "Fan: open the Fan page"
        button.target = self
        button.action = #selector(openFanPage)
        button.sendAction(on: StatusItemClick.actionMask)
        return item
    }

    private func removeStatusItem() {
        guard let statusItem else { return }
        NSStatusBar.system.removeStatusItem(statusItem)
        self.statusItem = nil
    }

    @objc private func openFanPage() {
        if StatusItemClick.isSecondary(NSApp.currentEvent), let menu = AppDelegate.current?.statusItemContextMenu() {
            return StatusItemClick.showMenu(menu, for: statusItem)
        }
        ToolActionRouter.shared.open(toolID: FanPageView.pageID)
    }
}
#endif
