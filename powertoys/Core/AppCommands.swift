//
//  AppCommands.swift
//  powertoys
//

import AppKit
import Combine
import SamUI
import SwiftUI

extension Notification.Name {
    static let commandOpenSettings = Notification.Name("commandOpenSettings")
}

struct AppCommandAction {
    let title: String
    let perform: () -> Void
}

private struct AppNewTransferKey: FocusedValueKey { typealias Value = () -> Void }
private struct AppRefreshKey: FocusedValueKey { typealias Value = () -> Void }
private struct AppUploadKey: FocusedValueKey { typealias Value = () -> Void }
private struct AppQuickLookKey: FocusedValueKey { typealias Value = () -> Void }
private struct AppCopyPathKey: FocusedValueKey { typealias Value = () -> Void }
private struct AppInspectKey: FocusedValueKey { typealias Value = () -> Void }
private struct AppOpenSettingsKey: FocusedValueKey { typealias Value = () -> Void }
private struct AppGlobalSearchKey: FocusedValueKey { typealias Value = () -> Void }
private struct AppFindKey: FocusedValueKey { typealias Value = AppCommandAction }

extension FocusedValues {
    var appNewTransfer: (() -> Void)? {
        get { self[AppNewTransferKey.self] }
        set { self[AppNewTransferKey.self] = newValue }
    }
    var appRefresh: (() -> Void)? {
        get { self[AppRefreshKey.self] }
        set { self[AppRefreshKey.self] = newValue }
    }
    var appUpload: (() -> Void)? {
        get { self[AppUploadKey.self] }
        set { self[AppUploadKey.self] = newValue }
    }
    var appQuickLook: (() -> Void)? {
        get { self[AppQuickLookKey.self] }
        set { self[AppQuickLookKey.self] = newValue }
    }
    var appCopyPath: (() -> Void)? {
        get { self[AppCopyPathKey.self] }
        set { self[AppCopyPathKey.self] = newValue }
    }
    var appInspect: (() -> Void)? {
        get { self[AppInspectKey.self] }
        set { self[AppInspectKey.self] = newValue }
    }
    var appOpenSettings: (() -> Void)? {
        get { self[AppOpenSettingsKey.self] }
        set { self[AppOpenSettingsKey.self] = newValue }
    }
    var appGlobalSearch: (() -> Void)? {
        get { self[AppGlobalSearchKey.self] }
        set { self[AppGlobalSearchKey.self] = newValue }
    }
    var appFind: AppCommandAction? {
        get { self[AppFindKey.self] }
        set { self[AppFindKey.self] = newValue }
    }
}

@MainActor
final class FreeRulerCommandContext: ObservableObject {
    struct Snapshot: Equatable {
        var hasRuler = false
        var horizontalVisible = false
        var verticalVisible = false
        var unit: Unit = .pixels
        var floatRulers = true
        var rulerShadow = false
        var groupRulers = false
    }

    static let shared = FreeRulerCommandContext()

    @Published private var snapshot = Snapshot()
    @Published private(set) var isActive = false

    var hasRuler: Bool { snapshot.hasRuler }
    var horizontalVisible: Bool { snapshot.horizontalVisible }
    var verticalVisible: Bool { snapshot.verticalVisible }
    var unit: Unit { snapshot.unit }
    var floatRulers: Bool { snapshot.floatRulers }
    var rulerShadow: Bool { snapshot.rulerShadow }
    var groupRulers: Bool { snapshot.groupRulers }

    var showsHostCommands: Bool { !isActive }

    func update(_ snapshot: Snapshot) {
        guard self.snapshot != snapshot else { return }
        self.snapshot = snapshot
    }

    func update(isActive: Bool) {
        guard self.isActive != isActive else { return }
        self.isActive = isActive
    }
}

struct FreeRulerCommandShortcut: Equatable {
    let key: Character
    let modifiers: EventModifiers

    init(_ key: Character, modifiers: EventModifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }
}

@MainActor
enum FreeRulerCommand: CaseIterable {
    case newRuler
    case horizontalWing
    case verticalWing
    case rulerSettings
    case pixels
    case millimeters
    case inches
    case cycleUnits
    case flipHorizontal
    case flipVertical
    case floatRuler
    case rulerShadow
    case groupRulers
    case alignAtMouse
    case resetPosition

    static let rulerMenu: [Self] = [.newRuler, .horizontalWing, .verticalWing, .rulerSettings]
    static let unitMenu: [Self] = [.pixels, .millimeters, .inches, .cycleUnits]
    static let optionsMenu: [Self] = [
        .flipHorizontal,
        .flipVertical,
        .floatRuler,
        .rulerShadow,
        .groupRulers,
        .alignAtMouse,
        .resetPosition,
    ]

    var action: Selector {
        switch self {
        case .newRuler: #selector(AppDelegate.newRuler(_:))
        case .horizontalWing: #selector(AppDelegate.toggleHorizontalRuler(_:))
        case .verticalWing: #selector(AppDelegate.toggleVerticalRuler(_:))
        case .rulerSettings: #selector(AppDelegate.openRulerSettings(_:))
        case .pixels: #selector(AppDelegate.setUnitPixels(_:))
        case .millimeters: #selector(AppDelegate.setUnitMillimetres(_:))
        case .inches: #selector(AppDelegate.setUnitInches(_:))
        case .cycleUnits: #selector(AppDelegate.cycleUnits(_:))
        case .flipHorizontal: #selector(AppDelegate.flipHorizontalRuler(_:))
        case .flipVertical: #selector(AppDelegate.flipVerticalRuler(_:))
        case .floatRuler: #selector(AppDelegate.toggleFloatRulers(_:))
        case .rulerShadow: #selector(AppDelegate.toggleRulerShadow(_:))
        case .groupRulers: #selector(AppDelegate.toggleGroupRulers(_:))
        case .alignAtMouse: #selector(AppDelegate.alignRulersAtMouseLocation(_:))
        case .resetPosition: #selector(AppDelegate.resetRulerPositions(_:))
        }
    }

    var shortcut: FreeRulerCommandShortcut? {
        switch self {
        case .newRuler: .init("n", modifiers: .command)
        case .horizontalWing: .init("h")
        case .verticalWing: .init("v")
        case .rulerSettings, .pixels, .millimeters, .inches, .floatRuler, .rulerShadow: nil
        case .cycleUnits: .init("u")
        case .flipHorizontal: .init("h", modifiers: .shift)
        case .flipVertical: .init("v", modifiers: .shift)
        case .groupRulers: .init("g")
        case .alignAtMouse: .init("o")
        case .resetPosition: .init("r", modifiers: .command)
        }
    }

    func title(in context: FreeRulerCommandContext) -> String {
        switch self {
        case .newRuler: "New Ruler"
        case .horizontalWing: context.horizontalVisible ? "Hide Horizontal Ruler" : "Show Horizontal Ruler"
        case .verticalWing: context.verticalVisible ? "Hide Vertical Ruler" : "Show Vertical Ruler"
        case .rulerSettings: "Ruler Settings…"
        case .pixels: "Pixels"
        case .millimeters: "Millimeters"
        case .inches: "Inches"
        case .cycleUnits: "Cycle Units"
        case .flipHorizontal: "Flip Horizontal"
        case .flipVertical: "Flip Vertical"
        case .floatRuler: "Float Ruler"
        case .rulerShadow: "Show Ruler Shadow"
        case .groupRulers: "Group Rulers"
        case .alignAtMouse: "Align Ruler at Mouse Location"
        case .resetPosition: "Reset Ruler Position"
        }
    }

    func isEnabled(in context: FreeRulerCommandContext) -> Bool {
        switch self {
        case .horizontalWing:
            !context.horizontalVisible || context.verticalVisible
        case .verticalWing:
            !context.verticalVisible || context.horizontalVisible
        default:
            true
        }
    }

    func selection(in context: FreeRulerCommandContext) -> Bool? {
        switch self {
        case .pixels: context.unit == .pixels
        case .millimeters: context.unit == .millimeters
        case .inches: context.unit == .inches
        case .floatRuler: context.floatRulers
        case .rulerShadow: context.rulerShadow
        case .groupRulers: context.groupRulers
        default: nil
        }
    }

    func perform() {
        NSApp.sendAction(action, to: AppDelegate.current, from: NSApplication.shared)
    }
}

struct AppCommands: Commands {
    @ObservedObject private var ruler = FreeRulerCommandContext.shared
    @FocusedValue(\.appNewTransfer) private var newTransfer
    @FocusedValue(\.appRefresh) private var refresh
    @FocusedValue(\.appUpload) private var upload
    @FocusedValue(\.appQuickLook) private var quickLook
    @FocusedValue(\.appCopyPath) private var copyPath
    @FocusedValue(\.appInspect) private var inspect
    @FocusedValue(\.appOpenSettings) private var openSettings
    @FocusedValue(\.appGlobalSearch) private var globalSearch
    @FocusedValue(\.appFind) private var find
    @State private var quitTitle = Self.quitMenuTitle(toolID: nil)

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            if ruler.showsHostCommands {
                Button("Settings…") {
                    if let openSettings { openSettings() }
                    else { openCurrentSettings() }
                }
                .keyboardShortcut(",", modifiers: .command)
            } else {
                Button("Ruler Settings…") {
                    AppDelegate.current?.openRulerSettings(NSApplication.shared)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }

        CommandGroup(replacing: .newItem) {
            if ruler.showsHostCommands {
                Button("New Transfer") {
                    newTransfer?()
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(newTransfer == nil)
            }
        }

        CommandGroup(replacing: .appInfo) {
            Button("About \(AppIdentity.displayName)") { MacPowerToysAbout.show() }
        }

        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") {
                // A separate app shows its own answer: its Settings may be in the MacPowerToys window.
                if Companion.isActive { MacPowerToysAbout.show() } else { openAbout() }
                HostUpdateChecker.shared.check()
            }
            .disabled(HostUpdateChecker.shared.isChecking)
        }

        // SwiftUI's own list opens its scene, a second copy beside the window the router already shows.
        CommandGroup(replacing: .singleWindowList) {
            Button(AppIdentity.displayName) { ToolActionRouter.shared.open(toolID: "main") }
                .keyboardShortcut("0", modifiers: .command)
            ForEach(ToolActionRouter.windowIDs.subtracting(["main"]).filter { Companion.shows($0) }.sorted(), id: \.self) { id in
                Button(ToolRegistry.tool(for: id)?.name ?? id) { ToolActionRouter.shared.open(toolID: id) }
                    .disabled(!SettingsManager.shared.isToolEnabled(id))
            }
        }

        CommandGroup(after: .help) {
            Button("Ask on the forum") { NSWorkspace.shared.open(MacPowerToysAbout.forum.url) }
            Button("Email support") { NSWorkspace.shared.open(HostAppMetadata.supportEmailURL) }
        }

        CommandGroup(after: .textEditing) {
            Button(find?.title ?? "Find") { find?.perform() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(find == nil)
            Button("Global Search") { globalSearch?() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(globalSearch == nil)
        }

        CommandMenu("Actions") {
            Button("Refresh") { refresh?() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(refresh == nil)
            Button("Upload…") { upload?() }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(upload == nil)
            Button("Quick Look") { quickLook?() }
                .keyboardShortcut("y", modifiers: .command)
                .disabled(quickLook == nil)
            Button("Copy Path") { copyPath?() }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(copyPath == nil)
            Button("Inspect Process") { inspect?() }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(inspect == nil)
        }

        CommandGroup(replacing: .appTermination) {
            Button(quitTitle) {
                AppDelegate.current?.handleQuitCommand()
            }
            .keyboardShortcut("q", modifiers: .command)
            .onAppear(perform: updateQuitTitle)
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                updateQuitTitle()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
                updateQuitTitle()
            }

            Button("Quit \(AppIdentity.displayName)") { AppDelegate.current?.quitFromStatusItem() }
                .keyboardShortcut("q", modifiers: [.command, .option])
        }

        CommandMenu("Utilities") {
            Toggle("Awake", isOn: Binding(
                get: { SettingsManager.shared.isToolEnabled("awake") && AwakeService.shared.isActive },
                set: { _ in ToolActionRouter.shared.execute(ToolActionRequest(action: .awakeToggle)) }
            ))
            .keyboardShortcut("a", modifiers: [.command, .option, .control])
            .disabled(!SettingsManager.shared.isToolEnabled("awake"))

            Button("Pick Color") {
                ToolActionRouter.shared.execute(ToolActionRequest(action: .colorPickerPick))
            }
            .keyboardShortcut("c", modifiers: [.command, .option, .control])
            .disabled(!SettingsManager.shared.isToolEnabled("color-picker") || ColorPickerService.shared.isPicking)

            Button("Extract Text") {
                ToolActionRouter.shared.execute(ToolActionRequest(action: .textExtractorCapture))
            }
            .keyboardShortcut("t", modifiers: [.command, .option, .control])
            .disabled(!SettingsManager.shared.isToolEnabled("text-extractor")
                      || TextExtractorService.shared.state == .selecting
                      || TextExtractorService.shared.state == .recognizing)
        }
    }

    private func openAbout() {
        ToolActionRouter.shared.open(toolID: "main", page: "settings-about")
    }

    private func openCurrentSettings() {
        let window = NSApp.keyWindow ?? NSApp.mainWindow
        if let toolID = AppDelegate.quitCommandToolID(for: window) {
            ToolActionRouter.shared.open(toolID: toolID, page: "settings")
        } else {
            ToolActionRouter.shared.open(toolID: "main", page: "settings")
        }
    }

    private func updateQuitTitle() {
        quitTitle = Self.quitMenuTitle(toolID: AppDelegate.quitCommandToolID(for: NSApp.keyWindow ?? NSApp.mainWindow))
    }

    static func quitMenuTitle(toolID: String?) -> String {
        if let toolID, let tool = ToolRegistry.tool(for: toolID) { return "Close \(tool.name)" }
        return "Press ⌘Q again to quit"
    }
}

struct FreeRulerCommands: Commands {
    @ObservedObject private var ruler = FreeRulerCommandContext.shared

    var body: some Commands {
        if ruler.isActive {
            CommandMenu("Ruler") {
                commandButton(.newRuler)
                Divider()
                commandButton(.horizontalWing)
                commandButton(.verticalWing)
                Divider()
                commandButton(.rulerSettings)
            }

            CommandMenu("Unit") {
                commandToggle(.pixels)
                commandToggle(.millimeters)
                commandToggle(.inches)
                Divider()
                commandButton(.cycleUnits)
            }

            CommandMenu("Options") {
                Menu("Flip") {
                    commandButton(.flipHorizontal)
                    commandButton(.flipVertical)
                }
                commandToggle(.floatRuler)
                commandToggle(.rulerShadow)
                Divider()
                commandToggle(.groupRulers)
                commandButton(.alignAtMouse)
                commandButton(.resetPosition)
            }
        }
    }

    private func commandButton(_ command: FreeRulerCommand) -> some View {
        Button(command.title(in: ruler)) { command.perform() }
            .freeRulerShortcut(command.shortcut)
            .disabled(!command.isEnabled(in: ruler))
    }

    private func commandToggle(_ command: FreeRulerCommand) -> some View {
        Toggle(command.title(in: ruler), isOn: selectionBinding(command))
            .freeRulerShortcut(command.shortcut)
            .disabled(!command.isEnabled(in: ruler))
    }

    private func selectionBinding(_ command: FreeRulerCommand) -> Binding<Bool> {
        let isSelected = command.selection(in: ruler) ?? false
        return Binding(
            get: { isSelected },
            set: { selected in
                if selected != isSelected { command.perform() }
            }
        )
    }
}

private extension View {
    @ViewBuilder
    func freeRulerShortcut(_ shortcut: FreeRulerCommandShortcut?) -> some View {
        if let shortcut {
            keyboardShortcut(KeyEquivalent(shortcut.key), modifiers: shortcut.modifiers)
        } else {
            self
        }
    }
}
