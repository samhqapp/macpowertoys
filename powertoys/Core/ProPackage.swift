import SamUI
import SwiftUI

#if !MPT_PRO
/// The free build has no Pro tools. For Pro builds, the Makefile copies sources from `PRO_ROOT`
/// into the ignored `powertoys/Pro` folder and sets `MPT_PRO` to use their `ProPackage` implementation.
enum ProPackage {
    static let tools: [any Tool] = []
    static func start() {}
    static func openWebURL(_ url: URL, sourceBundleID: String?, modifiers: NSEvent.ModifierFlags) async {
        await OpenWithBrowsers.openFallback(url)
    }
    static func setEnabled(_ enabled: Bool, toolID: String) {}
    /// Opens a Pro tool's own window. False when the tool has none, so its main-window page opens instead.
    @MainActor static func openWindow(toolID: String, activate: Bool) -> Bool { false }
    @MainActor static func prepareForQuit() {}
    static func settingsView(for toolID: String) -> AnyView? { nil }
    /// A Pro tool's menu panel tab body.
    static func trayView(for toolID: String) -> AnyView? { nil }
    /// The Pro tools page of the main window (prices and Buy buttons) and its sidebar row.
    static let hasProPage = false
    static func proPage(open: @escaping (String) -> Void) -> AnyView? { nil }
    /// A Pro tool that lives in this repo: its view, or its locked page without a license or trial. `locked` replaces
    /// that page. RSync UI gates only what syncs on its own.
    @MainActor static func gate(_ toolID: String, canvas: SamWindowCanvas? = nil, panel: Bool = false, _ content: AnyView, locked: AnyView? = nil) -> AnyView { content }
    /// True when that tool's Pro part may run. The free build has no Pro tools.
    static func allows(_ toolID: String) -> Bool { true }
    /// True when this build can download rclone itself.
    static let installsRclone = false
    /// Downloads the pinned rclone into the app's `Tools` folder, where `RcloneBinary` finds it.
    @Sendable static func installRclone(progress: @escaping @Sendable (Double) -> Void) async throws { throw CocoaError(.featureUnsupported) }
    /// Color Picker Pro themes: the window body and its canvas, or nil for the free applet.
    @MainActor static func colorPickerWindow() -> AnyView? { nil }
    static var colorPickerCanvas: SamWindowCanvas? { nil }
    /// Shows the borderless Color Picker quick panel. False when the build has none.
    @MainActor static func showColorPickerQuick(anchor: CGRect? = nil) -> Bool { false }
    /// Starts the Pro drop loupe. False in the free build, so the system color sampler picks.
    @MainActor static func pickColorWithLoupe(onPick: @escaping (NSColor) -> Void, onEnd: @escaping () -> Void) -> Bool { false }
    /// Pro rows on the Color Picker settings page (what opens after a pick). Nil in the free build.
    @MainActor static func colorPickerSettings() -> AnyView? { nil }
    /// The Pro "Copy format" row (every format and own templates). Nil in the free build, so its own row shows.
    @MainActor static func colorPickerFormatRow() -> AnyView? { nil }
    /// The text a pick or "copy last" puts on the clipboard in Pro (format and color profile per front app). Nil: free format.
    @MainActor static func colorPickerText(_ sample: ColorSample) -> String? { nil }
}

/// What the app must know about separate apps that only the Pro checkout has. The free build knows none.
nonisolated enum PrivateCompanions {
    /// Per tool ID: the setting keys (as prefixes) and files it kept inside MacPowerToys (`Companion.copyHostSettings`).
    static let ownKeys: [String: [String]] = [:]
    static let ownFiles: [String: [String]] = [:]
    /// The bundle ID of the app that can leave sandbox recovery on in the root helper (`SeparateAppLeftovers`).
    static let recoveryClient: String? = nil
}
#endif

/// Register metadata and factories only. A nil tool reuses the public catalog entry and its preferences.
nonisolated struct AppletHooks: Sendable {
    let id: String
    var tool: (@MainActor @Sendable () -> any Tool)?
    var openWindow: (@MainActor @Sendable (_ activate: Bool) -> Void)?
    /// What a double-click on the tool's row in the main window shows. Nil opens the tool as its Open tile does.
    var openPopup: (@MainActor @Sendable () -> Void)?
    var closeWindows: (@MainActor @Sendable () -> Void)?
    /// Receives the original URL without activation. The applet validates its path, query and authorization.
    var handleURL: (@MainActor @Sendable (URL) -> Void)?
    var settings: (@MainActor @Sendable () -> AnyView)?
    #if MPT_EXTRAS
    /// The same settings as data, for MacPowerToys' window. Only a separate app has them.
    var separateSettings: (@MainActor @Sendable () -> [SeparateAppSettingGroup])?
    /// The app's own tab in the MacPowerToys menu. Without one, the menu has a row on Home.
    var separateTab: (@MainActor @Sendable () -> SeparateAppTabSource)?
    /// The help text of a button that opens the app's own window. It stands in the MacPowerToys menu while that menu holds the
    /// app, and in the app's own popover otherwise. Nil shows no button.
    var menuButton: String?
    #endif
    var panel: (@MainActor @Sendable (_ separate: Bool) -> AnyView)?
    /// Outer width in points for both menu-bar placements. Use a Sam UI panel metric.
    var panelWidth: CGFloat?
    /// In the combined menu, the tool's tab keeps the width of Home. `panelWidth` is then the width of its own panel only.
    var fitsMenu = false
    /// The tool's own panel shows the blurred desktop behind it. The combined panel stays solid.
    var glassPanel = false
    /// The tool draws the whole panel of its own icon, with no bar above it: the shape, Settings and a way to close.
    /// Its height must stay the same while it is open.
    var drawsOwnPanel = false
    /// True while a click on the menu bar icon opens the panel and a right click runs the `onClick` action: the two swapped.
    var clickOpensPanel: (@MainActor @Sendable () -> Bool)?
    /// True while another program of the same app shows its menu bar icon.
    var hidesIcon: (@MainActor @Sendable () -> Bool)?
    var glyph: String?
    var image: (@MainActor @Sendable () -> NSImage?)?
    var actions: [AppletAction] = []
    /// Only restore tracking the user has turned on. Stop must release existing resources without creating any.
    var startTracking: (@MainActor @Sendable () -> Void)?
    var stop: (@MainActor @Sendable () -> Void)?

    static let all = ProPackage.applets.filter { Companion.shows($0.id) }
    static func find(_ id: String) -> Self? { all.first { $0.id == id } }
    static let actions = all.flatMap { applet in
        applet.actions.map { (id: "\(applet.id).\($0.name)", action: $0) }
    }
}

nonisolated struct AppletAction: Sendable {
    /// Local name. The host prefixes it with the tool ID for URLs and saved shortcuts.
    let name: String
    var onClick = false
    var allowsURL = false
    var shortcutTitle: String?
    var defaultShortcut: GlobalShortcut = .unset
    let run: @MainActor @Sendable (ToolActionRequest) -> Void
}

nonisolated protocol AppletProvider {
    static var applets: [AppletHooks] { get }
}

extension AppletProvider {
    nonisolated static var applets: [AppletHooks] { [] }
}

extension ProPackage: AppletProvider {
    nonisolated static let proPageID = "pro-tools"
    static let proPageTitle = "Pro tools"
    static let settingsIDs = Set(tools.map(\.id) + AppletHooks.all.filter { $0.settings != nil }.map(\.id))

    /// The price of one tool on its own, such as "$9.99/yr". Nil when it has none.
    @MainActor static func price(_ toolID: String) -> String? {
        #if MPT_PRO
        ProLicense.tools[toolID] == nil ? nil : MarketplacePrice.short(ProLicense.price(toolID))
        #else
        nil
        #endif
    }

    /// The price of every Pro tool together. Nil in the free build.
    @MainActor static var proPrice: String? {
        #if MPT_PRO
        MarketplacePrice.short(ProLicense.proPrice)
        #else
        nil
        #endif
    }

    /// Every Pro tool, whether its code ships in Pro or is gated here.
    @MainActor static func sells(_ toolID: String) -> Bool {
        #if MPT_PRO
        ProLicenseModel.toolIDs.contains(toolID)
        #else
        false
        #endif
    }
}
