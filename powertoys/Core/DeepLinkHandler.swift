//
//  DeepLinkHandler.swift
//  powertoys
//

import Foundation
import SwiftUI
import Darwin
import SamUI
import SamPermissions

@Observable
@MainActor
final class DeepLinkHandler {
    static let shared = DeepLinkHandler()
    private static let maximumPendingLinkCount = 32
    private static let iso8601Formatter = ISO8601DateFormatter()
    private static let localizedDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    private var pendingLinks: [(url: URL, activateApp: Bool)] = []
    private var openWindowAction: OpenWindowAction?

    private init() {}

    func setOpenWindowAction(_ action: OpenWindowAction) {
        guard openWindowAction == nil else { return }
        self.openWindowAction = action
        ToolActionRouter.shared.configure(openWindow: action)
        processPendingLinks()
    }

    /// Links open behind the front app. `activateApp` is only for a click in one of our own helper apps.
    func handle(url: URL, activateApp: Bool = false) {
        // Links can write diagnostics, change the fan, and open windows; the demo plays only its own scenes.
        if DemoMode.blocks("deep-link") { return }
        LogManager.shared.debug(
            "Handling deep link: \(url.scheme ?? "unknown")://\(url.host ?? "")\(url.path)",
            source: "DeepLinkHandler"
        )

        guard Self.isSupportedScheme(url.scheme) else {
            LogManager.shared.warning("Invalid scheme: \(url.scheme ?? "nil")", source: "DeepLinkHandler")
            return
        }

        if Self.isResourceCountsDiagnosticsURL(url) {
            do {
                try ResourceDiagnostics.appendCurrentSnapshot()
                LogManager.shared.info("Recorded resource owner counts.", source: "DeepLinkHandler")
            } catch {
                LogManager.shared.error("Could not record resource owner counts.", source: "DeepLinkHandler")
            }
            return
        }

        #if MPT_EXTRAS
        if url.host == "fan", FanPageView.isAvailable, ProPackage.allows(FanPageView.pageID) {
            // Any web page can open a URL; only a local shell can set this default.
            guard UserDefaults.standard.bool(forKey: "MPTAllowFanLinks") else {
                LogManager.shared.warning("Fan link ignored: MPTAllowFanLinks is off.", source: "DeepLinkHandler")
                return
            }
            if let preset = FanPreset(name: String(url.path.dropFirst()).capitalized) {
                Task { await FanControlService.shared.selectFromLink(preset) }
            } else {
                LogManager.shared.warning("Unknown fan route: \(url.path). Use fan/auto, fan/curve, or fan/max.",
                                          source: "DeepLinkHandler")
            }
            return
        }
        #endif

        switch DiagnosticsRoute.parse(url) {
        case .timings:
            let records = SamPanelTimings.shared.records
            let sourceCommit = Bundle.main.object(forInfoDictionaryKey: "MPTSourceCommit") as? String ?? "unknown"
            Task {
                do {
                    try await Task.detached(priority: .utility) {
                        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                        let directory = root.appendingPathComponent("MacPowerToys/Diagnostics", isDirectory: true)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        let data = try JSONEncoder().encode(records)
                        let object: [String: Any] = ["sourceCommit": sourceCommit, "endpoint": "display-submitted",
                            "timings": try JSONSerialization.jsonObject(with: data)]
                        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
                            .write(to: directory.appendingPathComponent("timings.json"), options: .atomic)
                    }.value
                } catch {
                    LogManager.shared.error("Could not record panel timings.", source: "DeepLinkHandler")
                }
            }
            return
        case .openAttention(let sample):
            AttentionBell.diagnosticSample = sample
            NotificationCenter.default.post(name: AttentionBell.openNotification, object: nil)
            return
        case .openIndividualPanel(let id):
            if let tool = IndividualMenuBarTool(rawValue: id) {
                IndividualMenuBarController.shared.show(tool: tool, diagnostic: true)
            }
            return
        case .openPanel(let panel, let tab):
            DiagnosticsMenuPanels.shared.open(panel, tab: tab)
            return
        case .appearance(let appearance):
            UserDefaults.standard.set(appearance.rawValue, forKey: AppAppearance.storageKey)
            appearance.apply()
            return
        case .closePanels:
            DiagnosticsMenuPanels.shared.close()
            return
        case .closeWindow(let id):
            guard id == "ruler" || id == "main" || AppDelegate.quitCommandToolID(for: id) == id else { return }
            AppDelegate.closeAllToolWindows(id)
            return
        case .nativeClose(let id):
            Self.nativeCloseWindow(id: id, windows: NSApp.windows)
            return
        case .snapshot(let id):
            Self.snapshot(id: id)
            return
        default: break
        }

        guard openWindowAction != nil else {
            if pendingLinks.count == Self.maximumPendingLinkCount { pendingLinks.removeFirst() }
            pendingLinks.append((url, activateApp))
            LogManager.shared.debug("Queued pending deep link", source: "DeepLinkHandler")
            return
        }

        processURL(url, activateApp: activateApp)
    }

    /// Website shots on a 1x screen: draws a window's frame view (traffic lights included) at 2x into
    /// `<MPTDiagnosticSnapshotDir>/<id>-<light|dark>.png`. Any web page can open a URL; only a local shell can set
    /// that folder, so the route does nothing without it. Nothing is activated or moved.
    static func snapshot(id: String) {
        guard let folder = UserDefaults.standard.string(forKey: "MPTDiagnosticSnapshotDir"), folder.hasPrefix("/"),
              let window = NSApp.windows.first(where: { $0.isVisible && AppDelegate.window($0, belongsTo: id) }),
              let view = window.contentView?.superview ?? window.contentView else {
            LogManager.shared.warning("Snapshot skipped: no MPTDiagnosticSnapshotDir or no visible \(id) window.",
                                      source: "DeepLinkHandler")
            return
        }
        let bounds = view.bounds
        guard let flat = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2), pixelsHigh: Int(bounds.height * 2),
                                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let rounded = flat.copy() as? NSBitmapImageRep else { return }
        flat.size = bounds.size
        view.cacheDisplay(in: bounds, to: flat)
        // The frame view draws square corners; clip to the window's own corner radius like a screen capture.
        rounded.size = bounds.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rounded)
        NSColor.clear.set(); bounds.fill(using: .copy)
        NSBezierPath(roundedRect: bounds, xRadius: Self.windowCornerRadius, yRadius: Self.windowCornerRadius).addClip()
        flat.draw(in: bounds)
        NSGraphicsContext.restoreGraphicsState()
        let dark = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        guard let data = rounded.representation(using: .png, properties: [:]) else { return }
        let url = URL(fileURLWithPath: folder).appendingPathComponent("\(id)-\(dark ? "dark" : "light").png")
        Task.detached(priority: .utility) {
            do { try data.write(to: url) } catch {
                await LogManager.shared.warning("Snapshot not saved: \(error.localizedDescription)", source: "DeepLinkHandler")
            }
        }
    }

    private static let windowCornerRadius: CGFloat = 16

    static func nativeCloseWindow(id: String, windows: [NSWindow]) {
        guard SamWindowCanvas.appTool(id) != nil,
              let window = windows.first(where: {
                  AppDelegate.window($0, belongsTo: id) && ($0.isVisible || $0.isMiniaturized)
              }) else { return }
        window.performClose(nil)
    }

    func handleCLIArguments(_ args: [String] = CommandLine.arguments) {
        LogManager.shared.debug("Processing CLI arguments: \(args)", source: "DeepLinkHandler")

        if let openIndex = args.firstIndex(of: "--open"),
           args.count > openIndex + 1 {
            let toolId = args[openIndex + 1]
            openTool(id: toolId)
        }

        SamPermissions.shared.handleLaunch(args)

        if let actionIndex = args.firstIndex(of: "--action"), args.count > actionIndex + 1,
           let action = ToolActionID(rawValue: args[actionIndex + 1]) {
            ToolActionRouter.shared.execute(ToolActionRequest(action: action, activateApp: false))
        }

        if SettingsManager.shared.isToolEnabled("awake")
            && (args.contains("--awake") || args.contains("--time-limit") || args.contains("--expire-at")) {
            applyAwakeArguments(args)
        }
    }

    /// Checks every value before changing anything, so bad input leaves the session and display setting as they are.
    private func applyAwakeArguments(_ args: [String]) {
        let timeLimit = Self.awakeValue(after: "--time-limit", in: args)
        let expireAt = Self.awakeValue(after: "--expire-at", in: args)
        let displayOn = Self.awakeValue(after: "--display-on", in: args)
        var processID = Self.awakeValue(after: "--pid", in: args).map { Int32($0) ?? 0 }
        if processID == nil, args.contains("--use-parent-pid") { processID = getppid() }
        guard Self.awakeArgumentsAreValid(timeLimit: timeLimit, expireAt: expireAt, displayOn: displayOn) else {
            LogManager.shared.warning("Ignored Awake arguments with an invalid time, date, or display value.",
                                      source: "DeepLinkHandler")
            return
        }
        let service = AwakeService.shared
        if let processID, !service.attach(to: processID) {
            LogManager.shared.warning("Ignored Awake arguments: process \(processID) is not running or never exits.",
                                      source: "DeepLinkHandler")
            return
        }
        if let displayOn = displayOn.flatMap(Bool.init) { service.setKeepDisplayOn(displayOn) }
        if let seconds = timeLimit.flatMap(TimeInterval.init) {
            service.setMode(.timed, duration: seconds)
        } else if let date = expireAt.flatMap(Self.parseDate) {
            service.setMode(.until, until: date)
        } else {
            service.setMode(.indefinite)
        }
    }

    /// A given time must be a positive duration, a date must lie ahead, and the display flag must read true or false.
    static func awakeArgumentsAreValid(timeLimit: String?, expireAt: String?, displayOn: String?,
                                       now: Date = Date()) -> Bool {
        let seconds = timeLimit.flatMap(TimeInterval.init)
        let date = expireAt.flatMap(Self.parseDate)
        return (timeLimit == nil || seconds.map { $0 > 0 && AwakeService.isValidDuration($0) } == true)
            && (expireAt == nil || date.map { $0 > now } == true)
            && (displayOn == nil || displayOn.flatMap(Bool.init) != nil)
    }

    // Only an omitted option gets a default. Empty and ambiguous values must fail validation.
    static func awakeValue(after flag: String, in arguments: [String]) -> String? {
        let matches = arguments.indices.filter { arguments[$0] == flag || arguments[$0].hasPrefix("\(flag)=") }
        guard let index = matches.first else { return nil }
        guard matches.count == 1 else { return "" }
        if arguments[index] == flag { return arguments.dropFirst(index + 1).first ?? "" }
        return String(arguments[index].dropFirst(flag.count + 1))
    }

    static func parseDate(_ value: String) -> Date? {
        iso8601Formatter.date(from: value) ?? localizedDateFormatter.date(from: value)
    }

    func processPendingLinks() {
        guard openWindowAction != nil else { return }

        for link in pendingLinks {
            processURL(link.url, activateApp: link.activateApp)
        }
        pendingLinks.removeAll()
    }

    private func processURL(_ url: URL, activateApp: Bool) {
        if ToolActionRouter.shared.execute(url: url, activateApp: activateApp) { return }

        switch url.host {
        case "open":
            LogManager.shared.warning("Unknown open route: \(url.path)", source: "DeepLinkHandler")

        case "run":
            LogManager.shared.warning(
                "Unknown action route: \(url.path). Use run/<action>, for example run/ruler.settings.",
                source: "DeepLinkHandler")

        default:
            LogManager.shared.warning("Unknown deep link host: \(url.host ?? "nil")", source: "DeepLinkHandler")
        }
    }

    private func openTool(id toolId: String) {
        LogManager.shared.info("Opening tool via deep link: \(toolId)", source: "DeepLinkHandler")
        ToolActionRouter.shared.open(toolID: toolId, activateApp: false)
    }
}
