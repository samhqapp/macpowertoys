import AppKit
import Carbon.HIToolbox

private enum HotkeyBezelLocalizationKey: String {
    case rulerFloated = "HotkeyBezel.RulerFloated"
    case rulerUnfloated = "HotkeyBezel.RulerUnfloated"
    case rulersGrouped = "HotkeyBezel.RulersGrouped"
    case rulersUngrouped = "HotkeyBezel.RulersUngrouped"
    case shadowEnabled = "HotkeyBezel.ShadowEnabled"
    case shadowDisabled = "HotkeyBezel.ShadowDisabled"
    case flipHorizontal = "HotkeyBezel.FlipHorizontal"
    case flipVertical = "HotkeyBezel.FlipVertical"
    case unitsFormat = "HotkeyBezel.UnitsFormat"
    case pixelsUnit = "Unit.Pixels.Abbreviation"
    case millimetersUnit = "Unit.Millimeters.Abbreviation"
    case inchesUnit = "Unit.Inches.Abbreviation"

    var localizedString: String {
        NSLocalizedString(rawValue, comment: comment)
    }

    private var comment: String {
        switch self {
        case .rulerFloated:
            return "Hotkey status bezel text indicating the ruler now floats above other windows"
        case .rulerUnfloated:
            return "Hotkey status bezel text indicating the ruler no longer floats above other windows"
        case .rulersGrouped:
            return "Hotkey status bezel text indicating rulers are grouped"
        case .rulersUngrouped:
            return "Hotkey status bezel text indicating rulers are ungrouped"
        case .shadowEnabled:
            return "Hotkey status bezel text indicating ruler shadow is enabled"
        case .shadowDisabled:
            return "Hotkey status bezel text indicating ruler shadow is disabled"
        case .flipHorizontal:
            return "Hotkey status bezel text indicating the horizontal ruler was flipped"
        case .flipVertical:
            return "Hotkey status bezel text indicating the vertical ruler was flipped"
        case .unitsFormat:
            return "Hotkey status bezel format for the selected measurement unit"
        case .pixelsUnit:
            return "Pixels unit abbreviation"
        case .millimetersUnit:
            return "Millimeters unit abbreviation"
        case .inchesUnit:
            return "Inches unit abbreviation"
        }
    }
}

extension AppDelegate {
    static func isFreeRulerWindowIdentifier(_ identifier: String?) -> Bool {
        guard let identifier else { return false }
        return identifier == "ruler-window" || identifier == RulerSpaceMarkWindow.identifier
    }

    func installFreeRulerRouting() {
        guard !freeRulerRoutingDidInstall else { return }
        freeRulerRoutingDidInstall = true

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleFreeRulerToolAction(_:)),
            name: .toolActionRequested,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleFreeRulerSettingsCommand(_:)),
            name: .commandOpenSettings,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(freeRulerWindowDidResignKey(_:)),
            name: NSWindow.didResignKeyNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(freeRulerVisibilityDidChange(_:)),
            name: NSWindow.didChangeOcclusionStateNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(freeRulerScreensDidChange(_:)),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(freeRulerVisibilityDidChange(_:)),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
        freeRulerKeyMonitor = NSEvent.addLocalMonitorForEvents(
            matching: .keyDown,
            handler: makeFreeRulerKeyMonitorHandler()
        )
        freeRulerModifierMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.updateRulerSpaceCapture(modifiers: event.modifierFlags, keyWindow: NSApp.keyWindow,
                                          pressedMouseButtons: NSEvent.pressedMouseButtons)
            return event
        }
    }

    /// Only with a ruler or a mark in front, so Shift keeps its meaning while you type anywhere else.
    func updateRulerSpaceCapture(modifiers: NSEvent.ModifierFlags, keyWindow: NSWindow?, pressedMouseButtons: Int) {
        let modifiers = modifiers.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        rulerSpaceMarks.setCapturing(modifiers == .shift && pressedMouseButtons == 0
            && Self.isFreeRulerWindowIdentifier(keyWindow?.identifier?.rawValue))
    }

    private func removeFreeRulerRouting() {
        guard freeRulerRoutingDidInstall else { return }
        freeRulerRoutingDidInstall = false
        if let freeRulerKeyMonitor { NSEvent.removeMonitor(freeRulerKeyMonitor) }
        freeRulerKeyMonitor = nil
        if let freeRulerModifierMonitor { NSEvent.removeMonitor(freeRulerModifierMonitor) }
        freeRulerModifierMonitor = nil
        for name in [Notification.Name.toolActionRequested, .commandOpenSettings,
                     NSWindow.didResignKeyNotification, NSWindow.didChangeOcclusionStateNotification,
                     NSApplication.didChangeScreenParametersNotification] {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
        }
        NSWorkspace.shared.notificationCenter.removeObserver(self, name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    func makeFreeRulerKeyMonitorHandler(
        keyWindowProvider: @escaping () -> NSWindow? = { NSApp.keyWindow }
    ) -> (NSEvent) -> NSEvent? {
        { [weak self] event in
            guard let self else { return event }
            return self.handleFreeRulerWindowKeyDown(
                event,
                keyWindow: keyWindowProvider()
            )
        }
    }

    func handleFreeRulerWindowKeyDown(
        _ event: NSEvent,
        keyWindow: NSWindow? = NSApp.keyWindow
    ) -> NSEvent? {
        let isRulerWindow = Self.isFreeRulerWindowIdentifier(keyWindow?.identifier?.rawValue)
        let modifiers = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting(.capsLock)
        let isTransitionClose = Int(event.keyCode) == kVK_ANSI_W
            && modifiers == .command
            && FreeRulerCommandContext.shared.isActive
            && rulerManager.hasRulers
        guard isRulerWindow || isTransitionClose else { return event }

        switch (Int(event.keyCode), modifiers) {
        case (kVK_ANSI_Comma, .command):
            openRulerSettings(self)
        case (kVK_ANSI_W, .command):
            closeKeyWindow(self, keyWindow: isRulerWindow ? keyWindow : nil)
        default:
            return event
        }
        return nil
    }

    @objc private func handleFreeRulerToolAction(_ notification: Notification) {
        guard let action = notification.object as? ToolActionID else { return }
        performFreeRulerAction(action, activateApp: notification.userInfo?["activateApp"] as? Bool ?? true)
    }

    func performFreeRulerAction(_ action: ToolActionID, activateApp: Bool) {
        switch action {
        case .rulerOpen:
            openFreeRuler(activateApp: activateApp)
        case .rulerSettings:
            openRulerSettings(self, activateApp: activateApp)
        default:
            break
        }
    }

    @objc private func handleFreeRulerSettingsCommand(_ notification: Notification) {
        guard Self.isFreeRulerWindowIdentifier(NSApp.keyWindow?.identifier?.rawValue) else { return }
        openRulerSettings(self)
    }

    @objc private func freeRulerWindowDidResignKey(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.updateFreeRulerMenuContext(for: NSApp.keyWindow)
        }
    }

    func updateFreeRulerMenuContext(for window: NSWindow?) {
        let isRulerContext = Self.isFreeRulerWindowIdentifier(window?.identifier?.rawValue)
        FreeRulerCommandContext.shared.update(isActive: isRulerContext)
        if !isRulerContext { rulerSpaceMarks.setCapturing(false) }
    }
}

extension AppDelegate {
    func openFreeRuler(activateApp: Bool = true) {
        initializeFreeRulerIfNeeded()
        showRulers(activateApp: activateApp)
        if activateApp { NSApp.activate(ignoringOtherApps: true) }
        updateFreeRulerMenuContext(for: NSApp.keyWindow)
    }

    func initializeFreeRulerIfNeeded() {
        guard !freeRulerDidInitialize else { return }
        if AppRuntime.isUITesting {
            resetFreeRulerPreferences()
        }
        subscribeToPrefs()
        updateDisplay()
        rulerManager.setApplicationActive(NSApp.isActive)
        restoreSavedRulers()
        freeRulerDidInitialize = true
        // An app that is already in front gets no activation event, so the tick timer would never start.
        updateMouseTickActivation(NSApp.isActive)
    }

    func updateFreeRulerForApplicationActivation(_ isActive: Bool) {
        guard freeRulerDidInitialize else { return }

        rulerManager.setApplicationActive(isActive)
        for controller in rulerManager.controllers {
            if isActive {
                controller.foreground()
            } else {
                controller.background()
            }
        }

        updateMouseTickActivation(isActive)
    }

    private func updateMouseTickActivation(_ isActive: Bool) {
        if isActive {
            mouseTickTimerPolicy.applicationDidBecomeActive()
            rulerCursorController.applicationDidBecomeActive()
        } else {
            mouseTickTimerPolicy.applicationDidResignActive()
            rulerCursorController.applicationDidResignActive()
        }
        updateMouseTickTimer()
    }

    func prepareFreeRulerForTermination() {
        guard freeRulerDidInitialize else { return }

        rulerSetSaveTask?.cancel()
        saveRulerSetState()
        prefs.save()
    }

    private func resetFreeRulerPreferences() {
        let defaults = Prefs.userDefaults
        [
            "groupRulers",
            "floatRulers",
            "rulerShadow",
            "foregroundOpacity",
            "backgroundOpacity",
            "borderOpacity",
            "rulerColor",
            "unit",
            "zeroCorner",
            Prefs.rulerSetStateKey,
            Prefs.lastClosedRulerKey,
            "NSWindow Frame horizontal-ruler",
            "NSWindow Frame vertical-ruler",
        ].forEach(defaults.removeObject(forKey:))

        prefs.groupRulers = Prefs.defaultGroupRulers
        prefs.floatRulers = true
        prefs.rulerShadow = false
        prefs.foregroundOpacity = 90
        prefs.backgroundOpacity = 50
        prefs.borderOpacity = Prefs.defaultBorderOpacity
        prefs.rulerColor = Prefs.defaultRulerFillColor
        prefs.unit = .pixels
        prefs.zeroCorner = Prefs.defaultZeroCorner
    }

    func subscribeToPrefs() {
        freeRulerObservers = [
            prefs.observe(\Prefs.unit, options: .new) { prefs, changed in
                self.updateUnitMenu()
                self.redrawDefaultBackedRulers()
            },
            prefs.observe(\Prefs.floatRulers, options: .new) { prefs, changed in
                self.rulerManager.controllers.forEach { $0.updateIsFloatingPanel() }
                self.updateFloatRulersMenuItem()
            },
            prefs.observe(\Prefs.groupRulers, options: .new) { prefs, changed in
                self.updateGroupRulersMenuItem()
            },
            prefs.observe(\Prefs.rulerShadow, options: .new) { prefs, changed in
                self.rulerManager.controllers.forEach { $0.updateHasShadow() }
                self.updateRulerShadowMenuItem()
            },
            prefs.observe(\Prefs.rulerColor, options: .new) { prefs, changed in
                self.redrawDefaultBackedRulers()
            },
            prefs.observe(\Prefs.zeroCorner, options: .new) { prefs, changed in
                self.redrawDefaultBackedRulers()
            },
        ]
    }

    func updateDisplay() {
        if rulerManager.hasRulers { installFreeRulerRouting() }
        else {
            removeFreeRulerRouting()
            rulerSpaceMarks.removeAll()
        }
        let activeController = rulerManager.activeController
        let settings = activeRulerSettings
        rulerSpaceMarks.update(unit: settings.unit, floats: prefs.floatRulers)
        FreeRulerCommandContext.shared.update(.init(
            hasRuler: activeController != nil,
            horizontalVisible: activeController?.state.isWingVisible(.horizontal) ?? false,
            verticalVisible: activeController?.state.isWingVisible(.vertical) ?? false,
            unit: settings.unit,
            floatRulers: prefs.floatRulers,
            rulerShadow: prefs.rulerShadow,
            groupRulers: prefs.groupRulers
        ))
    }

    func updateUnitMenu() {
        updateDisplay()
    }

    func redrawRulers() {
        for controller in rulerManager.controllers {
            controller.redrawForPreferenceChange()
        }
    }

    func redrawDefaultBackedRulers() {
        redrawRulers()
    }

    func updateFloatRulersMenuItem() {
        updateDisplay()
    }

    func updateGroupRulersMenuItem() {
        updateDisplay()
    }

    func updateRulerShadowMenuItem() {
        updateDisplay()
    }

    private var activeRulerSettings: RulerSettings {
        return rulerManager.activeController?.state.settings ?? RulerSettings(defaults: prefs)
    }

    /// The main Ruler page saves the defaults; this carries the same change to every open ruler.
    func updateOpenRulers(_ update: (inout RulerSettings) -> Void) {
        rulerManager.controllers.forEach { $0.updateSettings(update) }
        updateDisplay()
    }

    func resizeOpenRulersToDefaults() {
        for controller in rulerManager.controllers {
            controller.updateDimensions(
                horizontalLength: prefs.effectiveDefaultHorizontalLength(),
                verticalLength: prefs.effectiveDefaultVerticalLength()
            )
        }
    }

    func createRulersIfNeeded() {
        guard !rulerManager.hasRulers else { return }

        guard var lastRuler = prefs.loadLastClosedRuler() else {
            rulerManager.createRuler()
            return
        }
        // Back where it was closed, in today's page settings.
        let zeroCorner = lastRuler.settings.zeroCorner
        lastRuler.settings = RulerSettings(defaults: prefs)
        lastRuler.settings.zeroCorner = zeroCorner
        rulerManager.addRuler(state: lastRuler)
    }

    func showRulers(activateApp: Bool = true) {
        createRulersIfNeeded()
        rulerManager.moveOffscreenRulers()
        rulerManager.showAll(activateApp: activateApp)
        updateMouseTickTimer()
    }

    func restoreSavedRulers() {
        if let restoredState = prefs.loadRulerSetState() {
            rulerManager.restore(
                restoredState.rulers,
                activeRulerID: restoredState.activeRulerID
            )
            return
        }

        if prefs.loadLastClosedRuler() == nil, let migratedState = migratedLegacyRulerState() {
            rulerManager.restore([migratedState], activeRulerID: migratedState.id)
        }
    }

    /// A drag changes the state on every mouse event; one save follows the last change.
    func scheduleRulerSetSave() {
        rulerSetSaveTask?.cancel()
        rulerSetSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.saveRulerSetState()
        }
    }

    func saveRulerSetState() {
        prefs.saveRulerSetState(
            rulers: rulerManager.states,
            activeRulerID: rulerManager.activeRulerID
        )
    }

    private func migratedLegacyRulerState() -> RulerInstanceState? {
        let defaults = Prefs.userDefaults
        let horizontalAutosaveName = "horizontal-ruler"
        let verticalAutosaveName = "vertical-ruler"
        let hasLegacyAutosave = defaults.object(forKey: "NSWindow Frame \(horizontalAutosaveName)") != nil
            || defaults.object(forKey: "NSWindow Frame \(verticalAutosaveName)") != nil
        guard hasLegacyAutosave else { return nil }

        let settings = RulerSettings(defaults: prefs)
        let horizontalFrame = legacyAutosavedFrame(
            name: horizontalAutosaveName,
            fallback: getDefaultContentRect(orientation: .horizontal, zeroCorner: settings.zeroCorner)
        )
        let verticalFrame = legacyAutosavedFrame(
            name: verticalAutosaveName,
            fallback: getDefaultContentRect(orientation: .vertical, zeroCorner: settings.zeroCorner)
        )

        return RulerInstanceState(
            settings: settings,
            layout: RulerLayoutState(
                horizontalFrame: horizontalFrame,
                verticalFrame: verticalFrame,
                zeroCorner: settings.zeroCorner
            )
        )
    }

    private func legacyAutosavedFrame(name: String, fallback: NSRect) -> NSRect {
        let window = NSWindow(
            contentRect: fallback,
            styleMask: [.borderless, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        _ = window.setFrameUsingName(NSWindow.FrameAutosaveName(name))
        let frame = window.frame
        window.close()
        return frame
    }

    func toggleRuler(orientation: Orientation) {
        createRulersIfNeeded()

        let controller = rulerManager.activeController ?? rulerManager.createRuler()
        controller.toggleWing(orientation)
        updateDisplay()
        updateMouseTickTimer()
    }

    // The tick timer runs only for a ruler the user can see: on screen, on this Space, not occluded.
    private var hasVisibleRuler: Bool {
        rulerManager.controllers.contains {
            $0.isVisible && $0.rulerWindow.isOnActiveSpace
                && $0.rulerWindow.occlusionState.contains(.visible)
        }
    }

    @objc func freeRulerVisibilityDidChange(_ notification: Notification) {
        guard freeRulerDidInitialize else { return }
        if let window = notification.object as? NSWindow, !(window is RulerWindow) { return }
        updateMouseTickTimer()
    }

    @objc private func freeRulerScreensDidChange(_ notification: Notification) {
        NSScreen.forgetDisplayScales()
        guard freeRulerDidInitialize else { return }
        rulerManager.moveOffscreenRulers()
        redrawRulers()
        rulerSpaceMarks.screensDidChange()
    }

    @IBAction func setUnitPixels(_ sender: Any) {
        setUnit(.pixels)
    }
    @IBAction func setUnitMillimetres(_ sender: Any) {
        setUnit(.millimeters)
    }
    @IBAction func setUnitInches(_ sender: Any) {
        setUnit(.inches)
    }
    @IBAction func cycleUnits(_ sender: Any) {
        let nextUnit: Unit
        switch activeRulerSettings.unit {
        case .pixels:
            nextUnit = .millimeters
        case .millimeters:
            nextUnit = .inches
        case .inches:
            nextUnit = .pixels
        }

        setUnit(nextUnit)
        showHotkeyBezel(format: .unitsFormat, unitLabel(nextUnit), on: bezelScreen(for: sender))
    }

    @IBAction func toggleFloatRulers(_ sender: Any) {
        prefs.floatRulers = !prefs.floatRulers
        showHotkeyBezel(
            prefs.floatRulers ? .rulerFloated : .rulerUnfloated,
            on: bezelScreen(for: sender)
        )
    }

    @IBAction func toggleGroupRulers(_ sender: Any) {
        prefs.groupRulers = !prefs.groupRulers
        showGroupRulersHotkeyBezel(on: bezelScreen(for: sender))
    }
    @IBAction func toggleRulerShadow(_ sender: Any) {
        prefs.rulerShadow = !prefs.rulerShadow
        showHotkeyBezel(
            prefs.rulerShadow ? .shadowEnabled : .shadowDisabled,
            on: bezelScreen(for: sender)
        )
    }

    @IBAction func openRulerSettings(_ sender: Any) {
        openRulerSettings(sender, activateApp: true)
    }

    /// Ruler settings live on the main window's Ruler page.
    private func openRulerSettings(_ sender: Any, activateApp: Bool) {
        ToolActionRouter.shared.openMainPage(toolID: "ruler", activateApp: activateApp)
    }

    @IBAction func newRuler(_ sender: Any) {
        let controller = rulerManager.createRuler()
        controller.show()
        updateMouseTickTimer()
    }

    @IBAction func cycleRulers(_ sender: Any) {
        guard rulerManager.cycleActiveRuler() != nil else { return }

        updateDisplay()
    }

    @IBAction func closeKeyWindow(_ sender: Any) {
        closeKeyWindow(sender, keyWindow: NSApp.keyWindow)
    }

    func closeFreeRulerToolWindows() {
        for controller in rulerManager.controllers {
            rulerManager.close(controller)
        }
        updateMouseTickTimer()
    }

    private func closeKeyWindow(_ sender: Any, keyWindow: NSWindow?) {
        // A mark belongs to the rulers: Command-W closes the active ruler.
        let keyWindow = keyWindow is RulerSpaceMarkWindow ? nil : keyWindow
        if let controller = rulerManager.controller(containing: keyWindow) {
            rulerManager.close(controller)
            updateMouseTickTimer()
            return
        }

        if FreeRulerCommandContext.shared.isActive,
           rulerManager.hasRulers,
           keyWindow == nil,
           rulerManager.closeActiveRuler() {
            updateMouseTickTimer()
            return
        }

        keyWindow?.performClose(sender)
    }

    @IBAction func alignRulersAtMouseLocation(_ sender: Any) {
        var mouseLoc = NSEvent.mouseLocation
        mouseLoc.x = mouseLoc.x.rounded()
        mouseLoc.y = mouseLoc.y.rounded()

        createRulersIfNeeded()

        if let controller = rulerManager.activeController {
            controller.align(at: mouseLoc)
        }
    }

    @IBAction func resetRulerPositions(_ sender: Any) {
        createRulersIfNeeded()

        if let controller = rulerManager.activeController {
            controller.resetPosition()
            updateDisplay()
            updateMouseTickTimer()
        }
    }

    @IBAction func toggleHorizontalRuler(_ sender: Any) {
        toggleRuler(orientation: .horizontal)
    }

    @IBAction func toggleVerticalRuler(_ sender: Any) {
        toggleRuler(orientation: .vertical)
    }

    @IBAction func flipHorizontalRuler(_ sender: Any) {
        flipRulers(along: .horizontal)
        showHorizontalOriginHotkeyBezel(on: bezelScreen(for: sender))
    }

    @IBAction func flipVerticalRuler(_ sender: Any) {
        flipRulers(along: .vertical)
        showVerticalOriginHotkeyBezel(on: bezelScreen(for: sender))
    }

    func flipRulers(along orientation: Orientation) {
        createRulersIfNeeded()

        if let controller = rulerManager.activeController {
            let flippedCorner = controller.state.settings.zeroCorner.flipped(along: orientation)
            controller.prepareForZeroCornerChange(to: flippedCorner)
            controller.redrawForPreferenceChange()
            updateDisplay()
        }
    }

    private func setUnit(_ unit: Unit) {
        prefs.unit = unit
        updateOpenRulers { $0.unit = unit }
    }

    func performRulerHotkey(
        keyCode: Int,
        modifierFlags: NSEvent.ModifierFlags,
        sender: Any
    ) -> Bool {
        if let controller = sender as? RulerController {
            rulerManager.markActive(controller)
        }

        let keyboardModifiers = modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting(.capsLock)

        if keyboardModifiers == .shift {
            switch keyCode {
            case kVK_ANSI_H:
                flipHorizontalRuler(sender)
            case kVK_ANSI_V:
                flipVerticalRuler(sender)
            default:
                return false
            }

            return true
        }

        if keyboardModifiers == .command {
            switch keyCode {
            case kVK_ANSI_N:
                newRuler(sender)
            case kVK_ANSI_Grave:
                cycleRulers(sender)
            default:
                return false
            }

            return true
        }

        guard keyboardModifiers.isEmpty else { return false }

        switch keyCode {
        case kVK_ANSI_H:
            toggleHorizontalRuler(sender)
        case kVK_ANSI_V:
            toggleVerticalRuler(sender)
        case kVK_ANSI_U:
            cycleUnits(sender)
        case kVK_ANSI_G:
            toggleGroupRulers(sender)
        case kVK_ANSI_O:
            alignRulersAtMouseLocation(sender)
        default:
            return false
        }

        return true
    }

    private func showHotkeyBezel(_ key: HotkeyBezelLocalizationKey, on screen: NSScreen?) {
        hotkeyBezel.show(key.localizedString, on: screen)
    }

    private func showHotkeyBezel(format key: HotkeyBezelLocalizationKey, _ value: String, on screen: NSScreen?) {
        hotkeyBezel.show(String(format: key.localizedString, value), on: screen)
    }

    private func showGroupRulersHotkeyBezel(on screen: NSScreen?) {
        showHotkeyBezel(prefs.groupRulers ? .rulersGrouped : .rulersUngrouped, on: screen)
    }

    private func showHorizontalOriginHotkeyBezel(on screen: NSScreen?) {
        showHotkeyBezel(.flipHorizontal, on: screen)
    }

    private func showVerticalOriginHotkeyBezel(on screen: NSScreen?) {
        showHotkeyBezel(.flipVertical, on: screen)
    }

    private func bezelScreen(for sender: Any) -> NSScreen? {
        if let rulerController = sender as? RulerController {
            return rulerController.rulerWindow.screen
        }

        if let activeController = rulerManager.activeController {
            return activeController.rulerWindow.screen
        }

        return nil
    }

    private func unitLabel(_ unit: Unit) -> String {
        switch unit {
        case .pixels:
            return HotkeyBezelLocalizationKey.pixelsUnit.localizedString
        case .millimeters:
            return HotkeyBezelLocalizationKey.millimetersUnit.localizedString
        case .inches:
            return HotkeyBezelLocalizationKey.inchesUnit.localizedString
        }
    }

}

// MARK: - Timer
extension AppDelegate {

    func suspendMouseTickUpdates(owner: AnyObject) {
        mouseTickTimerPolicy.suspend(owner: owner)
        updateMouseTickTimer()
    }

    func resumeMouseTickUpdates(owner: AnyObject) {
        mouseTickTimerPolicy.resume(owner: owner)
        updateMouseTickTimer()
    }

    func suppressMouseTickDrawing(owner: AnyObject) {
        guard !mouseTickDrawingSuppressedOwners.contains(owner) else { return }

        mouseTickDrawingSuppressedOwners.add(owner)
        updateMouseTickDrawingVisibility()
    }

    func unsuppressMouseTickDrawing(owner: AnyObject) {
        guard mouseTickDrawingSuppressedOwners.contains(owner) else { return }

        mouseTickDrawingSuppressedOwners.remove(owner)
        updateMouseTickDrawingVisibility()
    }

    private func updateMouseTickDrawingVisibility() {
        setMouseTickDrawingEnabled(!hasMouseTickDrawingSuppressedOwners)
    }

    private var hasMouseTickDrawingSuppressedOwners: Bool {
        guard mouseTickDrawingSuppressedOwners.count > 0 else { return false }
        return mouseTickDrawingSuppressedOwners.anyObject != nil
    }

    private func setMouseTickDrawingEnabled(_ isEnabled: Bool) {
        for controller in rulerManager.controllers {
            controller.setMouseTickDrawingEnabled(isEnabled)
        }
    }

    private func updateMouseTickTimer() {
        mouseTickTimerPolicy.updateVisibleRulers(hasVisibleRuler)

        guard let timeInterval = mouseTickTimerPolicy.desiredInterval else {
            stopTimer()
            return
        }

        startTimer(timeInterval: timeInterval)
    }

    private func startTimer(timeInterval: TimeInterval) {
        guard timer == nil || timerInterval != timeInterval else { return }

        timer?.invalidate()
        timerInterval = timeInterval

        timer = Timer.scheduledTimer(
            timeInterval: timeInterval,
            target: self,
            selector: #selector(self.onInterval),
            userInfo: nil,
            repeats: true
        )
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
        timerInterval = nil
    }

    @objc func onInterval() {
        self.updateMouseLocation()
    }

    private func updateMouseLocation() {
        let mouseLoc = NSEvent.mouseLocation

        for controller in rulerManager.controllers where controller.isVisible {
            controller.drawMouseTick(at: mouseLoc)
        }
    }

}
