import AppKit
import Foundation
import SamUI
import SwiftUI

enum MenuBarDisplayMode: String, CaseIterable, Identifiable {
    case combined
    case separate
    case both
    /// Saved as "none" since the first version.
    case none

    var id: String { rawValue }

    var title: String {
        switch self {
        case .combined: "Combined"
        case .separate: "Separate"
        case .both: "Both"
        case .none: "Hidden"
        }
    }

    /// One line for the titlebar's drop-down and tooltip.
    var detail: String {
        switch self {
        case .combined: "A row in the MacPowerToys menu"
        case .separate: "Its own icon in the menu bar"
        case .both: "A row and its own icon"
        case .none: "Only in the MacPowerToys window"
        }
    }

    /// Whether a tool with this setting stands in `place`. Both puts it in the menu and gives it an icon of its own.
    nonisolated func includes(_ place: Self) -> Bool {
        self == place || (self == .both && (place == .combined || place == .separate))
    }
}

struct IndividualMenuBarRefreshPlan: Equatable {
    let insertions: [IndividualMenuBarTool]
    let removals: [IndividualMenuBarTool]

    init(current: Set<IndividualMenuBarTool>, desired: [IndividualMenuBarTool]) {
        let desiredSet = Set(desired)
        insertions = desired.filter { !current.contains($0) }
        removals = IndividualMenuBarTool.allCases.filter {
            current.contains($0) && !desiredSet.contains($0)
        }
    }
}

nonisolated struct IndividualMenuBarTool: RegisteredID, Identifiable, Sendable {
    let rawValue: String
    private init(_ id: String) { rawValue = id }
    static let cloudSync = Self("rclone")
    static let awake = Self("awake")
    static let colorPicker = Self("color-picker")
    static let textExtractor = Self("text-extractor")
    static let inputDevices = Self("input-devices")
    static let stageManager = Self("stage-manager")
    static let ruler = Self("ruler")
    private static let builtIns: [Self] = [.cloudSync, .awake, .colorPicker, .textExtractor, .inputDevices, .stageManager, .ruler]
    /// Tools that are in the combined menu until the user moves them.
    private static let startsCombined: Set<String> = ["rclone", "awake", "ruler", "open-with"]
    /// Tools with their own icon until the user moves them: files are dropped on Convert Control's.
    private static let startsSeparate: Set<String> = ["media-control"]
    static let allCases = builtIns + AppletHooks.all.filter { $0.panel != nil }
        .map { Self($0.id) }.filter { !builtIns.contains($0) }

    var id: String { rawValue }
    var preferenceKey: String { "tool.\(rawValue).menuBarDisplayMode" }
    var legacyPreferenceKey: String { "tool.\(rawValue).showMenuBarIcon" }
    var autosaveName: String { "MacPowerToys.\(rawValue)" }

    func displayMode(in defaults: UserDefaults = .standard) -> MenuBarDisplayMode {
        #if MPT_EXTRAS
        if Companion.toolID == rawValue { return MainActor.assumeIsolated { SeparateAppSettings.menuBarMode } }
        #endif
        if let rawValue = defaults.string(forKey: preferenceKey),
           let mode = MenuBarDisplayMode(rawValue: rawValue) {
            return mode
        }
        if defaults.bool(forKey: legacyPreferenceKey) || Self.startsSeparate.contains(rawValue) {
            return .separate
        }
        return Self.startsCombined.contains(rawValue) ? .combined : .none
    }

    func usesMenuBarMode(
        _ mode: MenuBarDisplayMode,
        enabled: Bool,
        in defaults: UserDefaults = .standard
    ) -> Bool {
        enabled && displayMode(in: defaults).includes(mode)
    }

    @MainActor var title: String {
        switch self {
        case .cloudSync: "RSync UI"
        case .awake: "Awake"
        case .colorPicker: "Color Picker"
        case .textExtractor: "Text Extractor"
        case .inputDevices: "Input Control"
        case .stageManager: "Window Control"
        default: ToolRegistry.tool(for: id)?.name ?? id
        }
    }

    @MainActor var symbol: String {
        switch self {
        case .cloudSync: ToolGlyph.cloudSync.symbol
        case .awake: ToolGlyph.awake.symbol
        case .colorPicker: ToolGlyph.colorPicker.symbol
        case .textExtractor: ToolGlyph.textExtractor.symbol
        case .inputDevices: ToolGlyph.inputDevices.symbol
        case .stageManager: ToolGlyph.stageManager.symbol
        default: ToolRegistry.tool(for: id)?.icon ?? "square.grid.2x2"
        }
    }

    /// Traced `MenuBarGlyph*` asset; Awake swaps between its open and closed eye.
    var menuBarGlyph: String {
        if let glyph = AppletHooks.find(id)?.glyph { return glyph }
        return switch self {
        case .cloudSync: "MenuBarGlyphCloud"
        case .awake: "MenuBarGlyphAwakeOpen"
        case .colorPicker: "MenuBarGlyphColorPicker"
        case .textExtractor: "MenuBarGlyphTextExtractor"
        case .inputDevices: "MenuBarGlyphInputDevices"
        case .stageManager: "MenuBarGlyphStageManager"
        case .ruler: "SidebarGlyphRuler"
        default: ""
        }
    }

    /// The tool's own "Animate menu bar icon" switch; only tools with a motion have one.
    var animationPreferenceKey: String? {
        switch self {
        case .awake: "tool.awake.animatedMenuBarIcon"
        case .cloudSync: "tool.rclone.animatedMenuBarIcon"
        default: nil
        }
    }

    /// On/off tools run their action on left click and open the panel on right click.
    var quickAction: ToolActionID? {
        if let action = AppletHooks.find(id)?.actions.first(where: \.onClick) {
            return ToolActionID(rawValue: "\(id).\(action.name)")
        }
        return switch self {
        case .awake: .awakeToggle
        case .colorPicker: .colorPickerPick
        case .textExtractor: .textExtractorCapture
        case .ruler: .rulerOpen
        default: nil
        }
    }
}

/// Awake's menu bar symbol, chosen on the Awake page. The accent pulses briefly when Awake turns on.
enum AwakeMenuBarStyle: String, CaseIterable {
    case eye
    case cup

    static let key = "tool.awake.menuBarStyle"

    var title: String { self == .eye ? "Eye" : "Cup" }
    var on: String { self == .eye ? "MenuBarGlyphAwakeOpen" : "MenuBarGlyphAwakeCup" }
    var accent: String { self == .eye ? "MenuBarGlyphAwakeRays" : "MenuBarGlyphAwakeSteam" }
    var off: String { self == .eye ? "MenuBarGlyphAwakeClosed" : "MenuBarGlyphAwakeCup" }
}

@MainActor
final class IndividualMenuBarController: NSObject {
    static let shared = IndividualMenuBarController()
    static weak var current: IndividualMenuBarController?

    private let defaults = UserDefaults.standard
    private var statusItems: [IndividualMenuBarTool: NSStatusItem] = [:]
    private var popovers: [IndividualMenuBarTool: SamMenuPresenter] = [:]
    private lazy var textDropTarget = ImageDropTarget(
        canAccept: { TextExtractorService.shared.canExtract },
        openPanel: { [weak self] in
            if self?.popovers[.textExtractor]?.isShown != true { self?.show(tool: .textExtractor) }
        },
        accept: { TextExtractorService.shared.extract($0) }
    )
    private var observers: [NSObjectProtocol] = []
    private var pulseRays: NSImageView?
    private var pulseStyle: AwakeMenuBarStyle?
    private var cloudBudget = MenuBarAttentionBudget()
    private var awakeBudget = MenuBarAttentionBudget(policy: .awake)
    private var awakeTimer: Timer?
    private var cloudDraw: NSImageView?
    private var cloudTimer: Timer?
    private var screensAsleep = false
    static let animatedIconsKey = "menuBar.animatedIcons"

    var statusItemOwnerCount: Int { statusItems.count }
    var observerOwnerCount: Int { observers.count }

    private override init() {
        super.init()
        Self.current = self
    }

    private var lastPreferences: [String?] = []

    private func menuPreferences() -> [String?] {
        var keys = [Self.animatedIconsKey, AwakeMenuBarStyle.key]
        #if MPT_EXTRAS
        keys.append(SeparateAppPage.menuBarID)
        #endif
        for tool in IndividualMenuBarTool.allCases {
            keys.append(tool.preferenceKey)
            keys.append(tool.legacyPreferenceKey)
            if let key = tool.animationPreferenceKey { keys.append(key) }
        }
        return keys.map { defaults.string(forKey: $0) }
    }

    func start() {
        guard observers.isEmpty else {
            refresh()
            return
        }

        let center = NotificationCenter.default
        observers = [
            center.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: defaults,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.menuPreferences() != self.lastPreferences else { return }
                    self.refresh()
                }
            },
            center.addObserver(
                forName: .toolEnablementChanged,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            },
            center.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, (note.object as? NSWindow) === self.statusItems[.awake]?.button?.window else { return }
                    self.updateAwakeIcon()
                }
            }
        ]
        let workspace = NSWorkspace.shared.notificationCenter
        for (name, asleep) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false)] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.screensAsleep = asleep
                    self?.updateAwakeIcon()
                    self?.updateCloudIcon()
                }
            })
        }
        refresh()
    }

    func stop() {
        observers.forEach {
            NotificationCenter.default.removeObserver($0)
            NSWorkspace.shared.notificationCenter.removeObserver($0)
        }
        observers.removeAll()
        cloudTimer?.invalidate()
        cloudTimer = nil
        awakeTimer?.invalidate()
        awakeTimer = nil
        stopPulse()
        stopCloudDraw()
        popovers.values.forEach { $0.performClose(nil) }
        popovers.removeAll()
        statusItems.values.forEach(NSStatusBar.system.removeStatusItem)
        statusItems.removeAll()
    }

    func refresh() {
        lastPreferences = menuPreferences()
        let desired = IndividualMenuBarTool.allCases.filter {
            $0.usesMenuBarMode(
                .separate,
                enabled: SettingsManager.shared.isToolEnabled($0.id),
                in: defaults
            ) && AppletHooks.find($0.id)?.hidesIcon?() != true
        }
        let plan = IndividualMenuBarRefreshPlan(current: Set(statusItems.keys), desired: desired)
        for tool in plan.insertions {
            statusItems[tool] = makeStatusItem(for: tool)
        }
        for tool in plan.removals {
            if tool == .awake { awakeFollower.stop() }
            if tool == .cloudSync { cloudFollower.stop() }
            popovers.removeValue(forKey: tool)?.performClose(nil)
            if let item = statusItems.removeValue(forKey: tool) {
                NSStatusBar.system.removeStatusItem(item)
            }
        }
        // Awake and RSync UI are read, and so created, only for a menu bar item that exists.
        if statusItems[.awake] != nil { awakeFollower.start() }
        if statusItems[.cloudSync] != nil { cloudFollower.start() }
        updateAwakeIcon()
        updateCloudIcon()
    }

    private lazy var cloudFollower: ObservationFollower = ObservationFollower(reading: { _ = RcloneJobManager.shared.jobs.map(\.state) }) { [weak self] in
        guard let self, !self.observers.isEmpty, self.statusItems[.cloudSync] != nil else { return false }
        self.updateCloudIcon()
        return true
    }

    private func cloudActivity() -> MenuBarAttentionBudget.Activity {
        let manager = RcloneJobManager.shared
        let moving = manager.jobs.filter { $0.state.isActive && $0.state != .paused }
        if !moving.isEmpty { return .running(eta: moving.compactMap(\.displayEta).max()) }
        if manager.jobs.contains(where: { $0.state == .paused }) { return .paused }
        return manager.hasUnseenFailure ? .failed : .idle
    }

    /// RSync UI's cloud draws and erases only inside the attention budget's play window.
    private func updateCloudIcon() {
        cloudTimer?.invalidate()
        cloudTimer = nil
        guard let button = statusItems[.cloudSync]?.button else { return stopCloudDraw() }
        let motion = animates(.cloudSync) && !screensAsleep && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let glyph = cloudBudget.update(cloudActivity(), now: Date(), motionAllowed: motion)
        switch glyph {
        case .idle, .working:
            stopCloudDraw()
            button.image = StatusItemIcon.glyph("MenuBarGlyphCloud")
        case .error:
            stopCloudDraw()
            button.image = StatusItemIcon.glyph("MenuBarGlyphCloudError")
        case .animating:
            if cloudDraw == nil { startCloudDraw(in: button, loop: true) }
            if let end = cloudBudget.windowEnd, end != .distantFuture {
                cloudTimer = Timer.scheduledTimer(withTimeInterval: end.timeIntervalSinceNow, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.updateCloudIcon() }
                }
            }
        case .finishing:
            startCloudDraw(in: button, loop: false)
            cloudTimer = Timer.scheduledTimer(withTimeInterval: Self.cloudCycle / 2, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateCloudIcon() }
            }
        }
    }

    private static let cloudCycle: CFTimeInterval = 3.2

    /// The cloud outline revealed by a stroked mask on the glyph's own path: strokeEnd draws it, strokeStart
    /// erases it. Masking the template image keeps the menu bar's own tint.
    private func startCloudDraw(in button: NSStatusBarButton, loop: Bool) {
        stopCloudDraw()
        guard let cloud = StatusItemIcon.glyph("MenuBarGlyphCloud") else { return }
        button.image = NSImage(size: cloud.size, flipped: false) { _ in true }
        button.image?.isTemplate = true
        button.wantsLayer = true
        let view = NSImageView(image: cloud)
        view.imageScaling = .scaleNone
        view.frame = button.bounds
        view.wantsLayer = true
        let origin = CGPoint(x: (button.bounds.width - cloud.size.width) / 2, y: (button.bounds.height - cloud.size.height) / 2)
        let mask = CAShapeLayer()
        mask.frame = view.bounds
        mask.path = Self.cloudPath(origin: origin, height: cloud.size.height)
        mask.fillColor = nil
        mask.strokeColor = NSColor.black.cgColor
        mask.lineWidth = 2.4
        mask.lineCap = .round
        mask.lineJoin = .round
        mask.strokeEnd = loop ? 0 : 1
        view.layer?.mask = mask
        button.addSubview(view)
        let ease = CAMediaTimingFunction(name: .easeInEaseOut)
        if loop {
            let draw = CAKeyframeAnimation(keyPath: "strokeEnd")
            draw.values = [0, 1, 1]
            draw.keyTimes = [0, 0.5, 1]
            draw.timingFunctions = [ease, ease]
            let erase = CAKeyframeAnimation(keyPath: "strokeStart")
            erase.values = [0, 0, 1]
            erase.keyTimes = [0, 0.5, 1]
            erase.timingFunctions = [ease, ease]
            let group = CAAnimationGroup()
            group.animations = [draw, erase]
            group.duration = Self.cloudCycle
            group.repeatCount = .infinity
            mask.add(group, forKey: "draw")
        } else {
            let draw = CABasicAnimation(keyPath: "strokeEnd")
            draw.fromValue = 0
            draw.toValue = 1
            draw.duration = Self.cloudCycle / 2
            draw.timingFunction = ease
            mask.add(draw, forKey: "draw")
        }
        cloudDraw = view
    }

    /// `MenuBarGlyphCloud.svg`'s paths (SVG units, y down) placed in the layer (y up).
    private static func cloudPath(origin: CGPoint, height: CGFloat) -> CGPath {
        let path = CGMutablePath()
        func arc(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ start: CGFloat, _ end: CGFloat, clockwise: Bool = true) {
            path.addArc(center: CGPoint(x: x, y: y), radius: radius, startAngle: start, endAngle: end, clockwise: clockwise)
        }
        func line(_ points: (CGFloat, CGFloat)...) {
            path.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
        }
        path.move(to: CGPoint(x: 3.6, y: 13))
        path.addLine(to: CGPoint(x: 10.9, y: 13))
        arc(10.889, 10.3, 2.7, 1.5668, -1.3426)
        arc(7.838, 9.012, 3.9, -0.3513, -2.8525)
        arc(4.289, 10.493, 2.6, -1.6437, 1.8392)
        path.move(to: CGPoint(x: 9.3, y: 3.6))
        arc(10.04, 6.507, 3, -1.8202, -0.3072, clockwise: false)
        arc(12.773, 7.896, 2.3, -1.5154, 0.9013, clockwise: false)
        line((6, 11.2), (6, 8))
        line((4.8, 9.1), (6, 7.9), (7.2, 9.1))
        line((9, 8), (9, 11.2))
        line((7.8, 10.1), (9, 11.3), (10.2, 10.1))
        var transform = CGAffineTransform(translationX: origin.x, y: origin.y + height).scaledBy(x: 1, y: -1)
        return path.copy(using: &transform) ?? path
    }

    private func stopCloudDraw() {
        cloudDraw?.removeFromSuperview()
        cloudDraw = nil
    }

    private lazy var awakeFollower: ObservationFollower = ObservationFollower(reading: { _ = AwakeService.shared.isActive }) { [weak self] in
        guard let self, !self.observers.isEmpty, self.statusItems[.awake] != nil else { return false }
        self.updateAwakeIcon()
        return true
    }

    private func animates(_ tool: IndividualMenuBarTool) -> Bool {
        func flag(_ key: String) -> Bool { defaults.object(forKey: key) as? Bool ?? true }
        guard let key = tool.animationPreferenceKey else { return false }
        return flag(Self.animatedIconsKey) && flag(key)
    }

    /// Open eye with rays (or cup with steam) while Awake holds the Mac awake, closed eye (or plain cup)
    /// otherwise. The accent pulses only inside the attention budget's short window after Awake turns on.
    private func updateAwakeIcon() {
        awakeTimer?.invalidate()
        awakeTimer = nil
        guard let button = statusItems[.awake]?.button else { return stopPulse() }
        let active = AwakeService.shared.isActive
        let visible = !screensAsleep && button.window?.occlusionState.contains(.visible) ?? false
        let motion = animates(.awake) && visible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let glyph = awakeBudget.update(active ? .running(eta: nil) : .idle, now: Date(), motionAllowed: motion)
        let style = AwakeMenuBarStyle(rawValue: defaults.string(forKey: AwakeMenuBarStyle.key) ?? "") ?? .eye
        guard glyph == .animating else {
            stopPulse()
            button.image = active ? StatusItemIcon.glyph(style.on, accent: style.accent, opacity: 1) : StatusItemIcon.glyph(style.off)
            return
        }
        if let end = awakeBudget.windowEnd {
            awakeTimer = Timer.scheduledTimer(withTimeInterval: end.timeIntervalSinceNow, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateAwakeIcon() }
            }
        }
        guard pulseRays == nil || pulseStyle != style else { return }
        stopPulse()
        button.image = StatusItemIcon.glyph(style.on)
        button.wantsLayer = true
        let rays = NSImageView(image: StatusItemIcon.glyph(style.accent) ?? NSImage())
        rays.imageScaling = .scaleNone
        rays.frame = button.bounds
        rays.autoresizingMask = [.width, .height]
        rays.wantsLayer = true
        button.addSubview(rays)
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.3
        pulse.duration = 1
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        rays.layer?.add(pulse, forKey: "pulse")
        pulseRays = rays
        pulseStyle = style
    }

    private func stopPulse() {
        pulseRays?.removeFromSuperview()
        pulseRays = nil
    }

    func refreshIcon(for id: String) {
        guard let tool = IndividualMenuBarTool(rawValue: id), let button = statusItems[tool]?.button,
              SettingsManager.shared.isToolEnabled(id) else { return }
        button.image = statusImage(for: tool)
    }

    /// The icon the tool shows, or would show, in the menu bar now. It never starts a tool that is off.
    func previewImage(for tool: IndividualMenuBarTool) -> NSImage? {
        let isOn = SettingsManager.shared.isToolEnabled(tool.id)
        if tool == .awake {
            let style = AwakeMenuBarStyle(rawValue: defaults.string(forKey: AwakeMenuBarStyle.key) ?? "") ?? .eye
            guard isOn, AwakeService.shared.isActive else { return StatusItemIcon.glyph(style.off) }
            return StatusItemIcon.glyph(style.on, accent: style.accent, opacity: 1)
        }
        return isOn ? statusImage(for: tool) : StatusItemIcon.glyph(tool.menuBarGlyph) ?? StatusItemIcon.symbol(tool.symbol)
    }

    private func statusImage(for tool: IndividualMenuBarTool) -> NSImage? {
        AppletHooks.find(tool.id)?.image?() ?? StatusItemIcon.glyph(tool.menuBarGlyph) ?? StatusItemIcon.symbol(tool.symbol)
    }

    private func makeStatusItem(for tool: IndividualMenuBarTool) -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = tool.autosaveName
        guard let button = item.button else { return item }

        button.image = statusImage(for: tool)
        button.imagePosition = .imageOnly
        button.identifier = NSUserInterfaceItemIdentifier("individual-menu.\(tool.id)")
        button.setAccessibilityIdentifier("individual-menu.\(tool.id)")
        button.setAccessibilityLabel(tool.title)
        button.target = self
        button.action = #selector(activate(_:))
        button.sendAction(on: StatusItemClick.actionMask)
        button.toolTip = tool.title
        if tool == .textExtractor { textDropTarget.attach(to: button.window) }
        return item
    }

    @objc private func activate(_ sender: NSStatusBarButton) {
        guard let identifier = sender.identifier?.rawValue,
              let tool = IndividualMenuBarTool.allCases.first(where: {
                  identifier == "individual-menu.\($0.id)"
              }) else { return }

        switch Self.clickResult(for: tool, secondary: StatusItemClick.isSecondary(NSApp.currentEvent),
                                 opensPanel: AppletHooks.find(tool.id)?.clickOpensPanel?() ?? false) {
        case .execute(let action):
            // Text Extractor dismisses all panels and waits for any fade before taking the picture.
            if action != .textExtractorCapture { popovers[tool]?.performClose(nil) }
            SamPanelTimings.shared.cancel(panel: tool.id)
            ToolActionRouter.shared.execute(ToolActionRequest(action: action))
        case .appMenu:
            popovers[tool]?.performClose(nil)
            SamPanelTimings.shared.cancel(panel: tool.id)
            if let menu = AppDelegate.current?.statusItemContextMenu(for: tool) {
                StatusItemClick.showMenu(menu, for: statusItems[tool])
            }
        case .togglePanel:
            // Pro: the Color Picker panel is the quick panel in the chosen theme.
            if tool == .colorPicker, showColorPickerQuick() { return }
            if let popover = popovers[tool], popover.isShown {
                popover.performClose(nil)
                SamPanelTimings.shared.cancel(panel: tool.id)
            } else {
                show(tool: tool)
            }
        }
    }

    enum ClickResult: Equatable {
        case execute(ToolActionID)
        case togglePanel
        case appMenu
    }

    /// A one-action item runs its action on left click and opens its panel on right
    /// click, or the other way round with `opensPanel`; a panel-only item toggles its panel on left click and shows
    /// the app menu on right click.
    nonisolated static func clickResult(for tool: IndividualMenuBarTool, secondary: Bool, opensPanel: Bool = false) -> ClickResult {
        guard let action = tool.quickAction else { return secondary ? .appMenu : .togglePanel }
        return secondary == opensPanel ? .execute(action) : .togglePanel
    }

    /// The tool's menu bar icon in screen coordinates, or nil when its icon is not shown.
    func iconRect(for tool: IndividualMenuBarTool) -> CGRect? {
        guard let button = statusItems[tool]?.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    /// Toggles Pro's quick Color Picker panel under its icon. False when the build has none. The quick panel is not a
    /// SamMenuPresenter, so every opener (status item, shortcut, link) closes the open menu panels here.
    func showColorPickerQuick() -> Bool {
        guard ProPackage.showColorPickerQuick(anchor: iconRect(for: .colorPicker)) else { return false }
        DiagnosticsMenuPanels.shared.closeMenuPanels()
        return true
    }

    func show(tool: IndividualMenuBarTool, diagnostic: Bool = false) {
        guard let button = statusItems[tool]?.button else { return }
        MenuPanelRelease.shared.cancel(tool.id)
        if diagnostic {
            SamPanelTimings.shared.begin(panel: tool.id, tab: tool.id, input: "diagnostics")
        } else { SamPanelTimings.shared.beginOpenIfNeeded(panel: tool.id) }
        let ceiling = (button.window?.screen?.visibleFrame.height ?? 800) * SamMenuMetrics.heightFraction
        let width = TrayPopoverLayout.width(for: AppletHooks.find(tool.id))
        let popover = popovers[tool] ?? makePopover(for: tool, maximumHeight: ceiling)
        popovers[tool] = popover
        guard let host = popover.contentViewController as? NSHostingController<AnyView> else { return }
        host.rootView = content(for: tool, maximumHeight: ceiling, popover: popover)
        let fitting = host.sizeThatFits(in: NSSize(width: width, height: ceiling))
        // The panel sizes the host through its container; sizing the host first drew it half a width to the right.
        popover.contentSize = NSSize(width: width, height: min(fitting.height, ceiling))
        host.view.layoutSubtreeIfNeeded()
        if diagnostic {
            popover.showInBackground(relativeTo: button.bounds, of: button)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    private func makePopover(for tool: IndividualMenuBarTool, maximumHeight: CGFloat) -> SamMenuPresenter {
        let popover = SamMenuPresenter()
        popover.contentViewController = NSHostingController(rootView: content(for: tool, maximumHeight: maximumHeight, popover: popover))
        popover.onClose = { [weak self, weak popover] in
            MenuPanelRelease.shared.schedule(tool.id) { [weak self, weak popover] in
                guard let self, let popover, !popover.isShown, self.popovers[tool] === popover else { return }
                self.popovers[tool] = nil
            }
        }
        return popover
    }

    private func content(for tool: IndividualMenuBarTool, maximumHeight: CGFloat, popover: SamMenuPresenter) -> AnyView {
        let width = TrayPopoverLayout.width(for: AppletHooks.find(tool.id))
        return AnyView(IndividualToolMenuPanel(tool: tool)
            .environment(\.samMenuMaximumHeight, maximumHeight)
            .appSegments()
            .onSamMenuHeightChange { [weak popover] height in
                let size = NSSize(width: width, height: height)
                if popover?.contentSize != size { popover?.contentSize = size }
            })
    }
}

/// Calls `changed` each time what `read` touches changes, from `start()` until `stop()` or until `changed` returns
/// false. `withObservationTracking` cannot be cancelled, so each start gets a number and a registration from before
/// the last stop ends itself. Without that, an icon that left the menu bar and came back was followed twice, and
/// every later change ran twice.
@MainActor
final class ObservationFollower {
    private let read: () -> Void
    private let changed: () -> Bool
    private var run = 0
    private(set) var isOn = false

    init(reading read: @escaping () -> Void, changed: @escaping () -> Bool) {
        self.read = read
        self.changed = changed
    }

    func start() {
        guard !isOn else { return }
        isOn = true
        run += 1
        let started = run
        withObservationTracking { read() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, started == self.run else { return }
                self.isOn = false
                if self.changed() { self.start() }
            }
        }
    }

    func stop() {
        isOn = false
        run += 1
    }
}
