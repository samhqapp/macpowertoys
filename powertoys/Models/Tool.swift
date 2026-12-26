//
//  Tool.swift
//  powertoys
//
//  Created by Suraj Mandal on 2026-01-02.
//

import Foundation
import SamUI

// MARK: - Tool Protocol

protocol Tool: Identifiable {
    var id: String { get }
    var name: String { get }
    var description: String { get }
    var summary: String { get }
    var icon: String { get }
    var logoAsset: String { get }
    var iconFileURL: URL? { get }
    var category: ToolCategory { get }
    var manual: [ToolManualSection] { get }
    var hasTrayTab: Bool { get }
    var searchKeywords: [String] { get }
}

extension Tool {
    var summary: String { description }
    var hasTrayTab: Bool { AppletHooks.find(id)?.panel != nil }
    var iconFileURL: URL? { nil }
    var searchKeywords: [String] { [] }
}

// MARK: - Manual

/// One How to use checklist: steps, then shortcuts, then notes. The title shows only when a tool has more than one.
struct ToolManualSection: Identifiable {
    let title: String
    var steps: [SamLinearChecklistStep] = []
    var keys: [SamLinearChecklistKey] = []
    var notes: [String] = []

    var id: String { title }
}

private typealias Step = SamLinearChecklistStep
private typealias Key = SamLinearChecklistKey

// MARK: - Tool Category

enum ToolCategory: String, CaseIterable, Identifiable {
    // Case order is the sidebar and overview order.
    case all = "All Tools"
    case system = "System"
    case dev = "Developer"
    case text = "Text"
    case files = "Files"
    /// Tools that only read and report. They stay last.
    case troubleshooting = "Troubleshooting"

    var id: String { rawValue }

}

// MARK: - Cloud Sync Tool

struct RcloneTool: Tool {
    let id = "rclone"
    let name = "RSync UI"
    let summary = "Sync folders to cloud and remote storage"
    let description = "Sync folders to the cloud with live progress and automatic retries."
    let icon = ToolGlyph.cloudSync.symbol
    let logoAsset = "CloudSyncLogo"
    let category = ToolCategory.files
    let hasTrayTab = true

    let manual: [ToolManualSection] = [
        ToolManualSection(title: "Connect storage", steps: [
            Step("plus.circle", "Open Remotes and click Add Remote. In the RSync UI window, click + next to Remotes."),
            Step("server.rack", "Pick a storage type, fill in its settings, and click Connect."),
            Step("person.badge.key", "For Google Drive, Dropbox, and similar, sign in when the browser opens."),
        ]),
        ToolManualSection(title: "Move files", steps: [
            Step("arrow.left.arrow.right", "Click New Transfer and pick the source and the target."),
            Step("doc.on.doc", "Copy adds new files. Sync makes the target match the source and deletes extras. Move deletes the source files."),
            Step("chart.bar", "Watch the progress live. A failed transfer tries again by itself."),
            Step("folder", "Click a remote to browse it. Drag files in to upload them, or out to download them."),
        ], keys: [
            Key(["⌘", "N"], "New transfer"), Key(["Space"], "Quick Look the selected file"),
            Key(["⌘", ","], "Ignore rules, speed limits, and retries"),
        ]),
        ToolManualSection(title: "Dev Sync", steps: [
            Step("externaldrive", "Open Dev Sync and click Set Up Dev Sync. Pick your dev folder and a folder on an external drive."),
            Step("arrow.right", "One-Way copies your projects to the drive. Two-Way syncs changes both ways."),
            Step("eye", "Check the preview. Nothing changes until you confirm it."),
        ], notes: [
            "Files that Git ignores are not copied, but .env files are still backed up unless you turn that off.",
            "Every overwritten or deleted file is kept for a while, so you can get it back.",
        ])
    ]

    static let shared = RcloneTool()
}

// MARK: - Logs Tool

#if MPT_EXTRAS
struct LogsTool: Tool {
    let id = "logs"
    let name = "Event Viewer"
    let summary = "Read app and system logs in one place"
    let description = "See MacPowerToys activity and recent macOS errors and faults."
    let icon = ToolGlyph.logs.symbol
    let logoAsset = "LogsLogo"
    let category = ToolCategory.troubleshooting

    let manual: [ToolManualSection] = [
        ToolManualSection(title: "Read logs", steps: [
            Step("sidebar.left", "Pick Internal Logs for MacPowerToys, or System Issues for recent macOS errors."),
            Step("line.3.horizontal.decrease", "Filter by level, or search the messages."),
            Step("text.cursor", "Select any text to copy it into a bug report."),
        ], keys: [
            Key(["⌘", "F"], "Search"), Key(["⌘", ","], "Open settings"),
        ], notes: [
            "Internal logs are deleted after two days. System Issues are read fresh each time and never saved.",
        ])
    ]

    static let shared = LogsTool()
}
#endif

// MARK: - Ruler Tool

struct RulerTool: Tool {
    let id = "ruler"
    let name = "Ruler"
    let summary = "Measure on-screen distances in px, mm, or in"
    let description = "Measure the screen with rulers in pixels, millimeters, or inches."
    let icon = ToolGlyph.ruler.symbol
    let logoAsset = "RulerLogo"
    let category = ToolCategory.dev
    let hasTrayTab = true

    let manual = [
        ToolManualSection(title: "Rulers", steps: [
            Step("hand.draw", "Drag the ruler to move it."),
            Step("arrow.up.left.and.arrow.down.right", "Drag an end or a corner to make it longer or shorter."),
            Step("arrow.left.and.right", "Press the arrow keys to move 1 pixel. Hold Shift to move 10."),
            Step("ruler", "Click a ruler, then hold Shift and drag between two edges to mark the space."),
            Step("doc.on.doc", "Click the number on a mark to copy it. Drag an end to change it."),
        ], keys: [
            Key(["⇧", "Drag"], "Mark the space between two edges"), Key(["⌫"], "Delete the selected mark"),
            Key(["⌘", "N"], "New ruler"), Key(["⌘", "`"], "Next ruler"),
            Key(["H"], "Hide or show the top wing"), Key(["V"], "Hide or show the side wing"),
            Key(["U"], "Change the unit"), Key(["G"], "Drag touching rulers together"),
            Key(["O"], "Line up at the pointer"), Key(["⌘", ","], "Ruler settings"),
        ])
    ]

    static let shared = RulerTool()
}

// MARK: - Awake Tool

struct AwakeTool: Tool {
    let id = "awake"
    let name = "Awake"
    let summary = "Keep your Mac awake for a set time"
    let description = "Keep your Mac awake until you turn it off, or for a set time."
    let icon = ToolGlyph.awake.symbol
    let logoAsset = "AwakeLogo"
    let category = ToolCategory.system
    let hasTrayTab = true

    let manual = [
        ToolManualSection(title: "Keep awake", steps: [
            Step("power", "Turn on Keep awake."),
            Step("timer", "Pick how long: a set time, until a set hour, or until you turn it off."),
            Step("display", "Turn on Keep display on to keep the screen lit too."),
            Step("app", "Under Options, pick an app or enter a process ID to stop when it ends."),
            Step("moon", "Use Sleep timer to put the Mac to sleep after a set time."),
        ], keys: [
            Key(["⌃", "⌥", "⌘", "A"], "Turn Awake on or off"),
        ], notes: [
            "Indefinitely turns on again each time MacPowerToys opens, until you turn it off.",
            "The Mac still sleeps when you close the lid, the battery is low, or it gets too hot.",
            "Awake never changes your Energy settings.",
        ])
    ]

    static let shared = AwakeTool()
}

// MARK: - Color Picker Tool

struct ColorPickerTool: Tool {
    let id = "color-picker"
    let name = "Color Picker"
    let summary = "Pick and save colors from anywhere on screen"
    let description = "Pick any color on screen, copy it, and keep a searchable history."
    let icon = ToolGlyph.colorPicker.symbol
    let logoAsset = "ColorPickerLogo"
    let category = ToolCategory.dev
    let hasTrayTab = true

    let manual = [
        ToolManualSection(title: "Pick a color", steps: [
            Step("command", "Press ⇧⌘3, or click Pick Color."),
            Step("eyedropper", "Click any pixel on the screen."),
            Step("doc.on.clipboard", "The color is copied. It is HEX unless you change Copy format."),
            Step("clock.arrow.circlepath", "Open History to copy it again as RGB, HSL, CSS, SwiftUI, or NSColor."),
        ], keys: [
            Key(["⇧", "⌘", "3"], "Pick a color from anywhere"), Key(["esc"], "Stop picking"),
        ], notes: [
            "Colors are saved as sRGB, the web standard. A wide color outside sRGB is saved as the nearest sRGB color, so it can differ from Digital Color Meter.",
        ])
    ]

    static let shared = ColorPickerTool()
}

// MARK: - Text Extractor Tool

struct TextExtractorTool: Tool {
    let id = "text-extractor"
    let name = "Text Extractor"
    let summary = "Copy text from any part of the screen"
    let description = "Select text anywhere on screen and copy it. Runs fully on your Mac."
    let icon = ToolGlyph.textExtractor.symbol
    let logoAsset = "TextExtractorLogo"
    let category = ToolCategory.text
    let hasTrayTab = true

    let manual = [
        ToolManualSection(title: "Copy text", steps: [
            Step("command", "Press ⇧⌘2, or click Extract Text."),
            Step("rectangle.dashed", "Drag a box around the text on the screen."),
            Step("doc.on.clipboard", "Let go. The text is copied, and a small card shows it."),
            Step("photo", "For an image or a PDF, click From Clipboard, or drop the file on the menu bar icon."),
            Step("lock.shield", "Allow Screen Recording the first time macOS asks."),
        ], keys: [
            Key(["⇧", "⌘", "2"], "Copy text from anywhere"), Key(["⇧"], "Move the box while you drag"), Key(["esc"], "Stop"),
        ], notes: [
            "The text is read on this Mac. The screen image is deleted right after.",
            "A box stays on one display. Copy text on each display separately.",
        ])
    ]

    static let shared = TextExtractorTool()
}

// MARK: - Input Devices Tool

struct InputDevicesTool: Tool {
    let id = "input-devices"
    let name = "Input Control"
    let summary = "Scrolling, buttons, and keyboard cleaning"
    let description = "Set scrolling and buttons, or lock the keyboard for cleaning."
    let searchKeywords = ["mouse", "trackpad scrolling", "side buttons", "extra buttons", "wheel tilt", "middle click"]
    let icon = ToolGlyph.inputDevices.symbol
    let logoAsset = "InputDevicesLogoA"
    let category = ToolCategory.system
    let hasTrayTab = true

    let manual = [
        ToolManualSection(title: "Scrolling", steps: [
            Step("switch.2", "Turn on Use custom scrolling."),
            Step("lock.shield", "Allow Accessibility when macOS asks."),
            Step("computermouse", "Set direction, speed, and sideways scrolling for each profile."),
            Step("wand.and.stars", "Turn on Smoothing to make a mouse wheel scroll smoothly."),
        ], notes: [
            InputEventOverride.automaticHelp,
            "Input Control never records or saves keys, clicks, or where the pointer goes.",
            "Scrolling sent by other apps, such as mouse tools or remote control, stays as it is.",
        ]),
        ToolManualSection(title: "Buttons and clicks", steps: [
            Step("cursorarrow.click", "Pick a mouse, then what each button does. Add an app to change it there."),
            Step("computermouse", "Button not in the list? Under More options, click Detect and press it."),
            Step("hand.tap", "Turn on three-finger click or tap, or Force Click, for a middle click on the trackpad."),
            Step("cursorarrow.click.2", "Under Advanced, block the double clicks of a worn mouse."),
        ], notes: [
            "If a three-finger gesture also does something in macOS, turn that off in Trackpad settings.",
        ]),
        ToolManualSection(title: "Keyboard cleaning", steps: [
            Step("lock", "Click Lock, then wipe the keyboard."),
            Step("lock.open", "Click Unlock, or hold Esc for 3 seconds."),
        ], notes: [
            "The keyboard unlocks by itself after 5 minutes, at sleep, and when the screen locks.",
        ])
    ]

    static let shared = InputDevicesTool()
}

#if MPT_EXTRAS
struct PortmanTool: Tool {
    let id = "portman"
    let name = "Portman"
    let summary = "See and stop processes that hold ports"
    let description = "See local dev servers and forward private SSH ports to this Mac."
    let icon = ToolGlyph.portman.symbol
    let logoAsset = "PortmanLogo"
    let category = ToolCategory.dev
    let hasTrayTab = false

    let manual = [
        ToolManualSection(title: "Local servers", steps: [
            Step("menubar.rectangle", "Click Portman in the menu bar to see the dev servers that hold a port."),
            Step("cursorarrow.click", "Click a server to see its memory, CPU, and project."),
            Step("stop.circle", "Click Clean up to stop the servers you pick. It first shows how much memory you get back."),
        ], keys: [
            Key(["⌥", "⌘", "P"], "Open Portman"),
        ]),
        ToolManualSection(title: "SSH ports", steps: [
            Step("network", "Type an SSH host, or pick one from your SSH config, and scan it."),
            Step("checkmark.circle", "Pick the ports and the local port numbers."),
            Step("arrow.left.arrow.right", "Each port now opens on this Mac at 127.0.0.1."),
        ], notes: [
            "SSH uses your own keys. A tunnel ends when you stop it or quit MacPowerToys.",
        ])
    ]

    static let shared = PortmanTool()
}
#endif

// MARK: - Stage Manager Tool

struct StageManagerTool: Tool {
    let id = "stage-manager"
    let name = "Window Control"
    let summary = "Switch and arrange windows on each monitor"
    let description = "Switch windows from a strip and arrange them with shortcuts."
    let icon = ToolGlyph.stageManager.symbol
    let logoAsset = "StageManagerLogo"
    let category = ToolCategory.system
    let hasTrayTab = true
    let searchKeywords = ["window control", "stage manager", "monitor", "display", "strip", "workspace", "windows"]

    let manual = [
        ToolManualSection(title: "Set up monitors", steps: [
            Step("display", "Pick any monitor on the display map and turn Window Control on for that display only."),
            Step("lock.shield", "Allow Accessibility so Window Control can group and switch windows on that monitor."),
            Step("camera.viewfinder", "Allow Screen Recording to see window previews in the strip."),
            Step("sidebar.left", "Pick the left or right edge for the strip, and when it hides."),
        ], keys: [
            Key(["⇧", "Click"], "Open windows from the strip beside the ones already open"),
        ], notes: [
            "Monitors with Window Control off work as usual.",
            "Window Control pauses while a full-screen app or a game is open.",
        ])
    ]

    static let shared = StageManagerTool()
}

// MARK: - Marketplace Tool

struct MarketplaceTool: Tool {
    let receipt: MarketplaceReceipt
    let iconFileURL: URL?

    var id: String { receipt.toolID }
    var name: String { receipt.name }
    var description: String { receipt.summary }
    var icon: String { "shippingbox" }
    var logoAsset: String { "" }
    var category: ToolCategory { receipt.category.toolCategory }
    var manual: [ToolManualSection] {
        receipt.manual.map { ToolManualSection(title: $0.title, steps: $0.points.map { SamLinearChecklistStep("checkmark.circle", $0) }) }
    }
}

// MARK: - Available Tools

struct ToolRegistry {
    /// Fits 2 lines beside the Open tile at the minimum window width; marketplace.schema.json caps `summary` the same.
    static let maxDescriptionLength = 70

    static let builtInTools: [any Tool] = {
        var tools: [any Tool] = [
            RcloneTool.shared,
            RulerTool.shared,
            AwakeTool.shared,
            ColorPickerTool.shared,
            TextExtractorTool.shared,
            InputDevicesTool.shared,
            StageManagerTool.shared
        ]
        #if MPT_EXTRAS
        tools += [LogsTool.shared, PortmanTool.shared]
        #endif
        return (tools + ProPackage.tools).filter { Companion.shows($0.id) } + AppletHooks.all.compactMap { $0.tool?() }
    }()

    static var allTools: [any Tool] {
        let separate = SeparateApps.shared.tools
        return builtInTools + separate + MarketplaceManager.shared.installedTools.filter { tool in !separate.contains { $0.id == tool.id } }
    }

    static func tools(for category: ToolCategory) -> [any Tool] {
        if category == .all {
            return allTools
        }
        return allTools.filter { $0.category == category }
    }

    static func tool(for id: String) -> (any Tool)? {
        allTools.first { $0.id == id }
    }
}
