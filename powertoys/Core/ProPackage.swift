import SamUI
import SwiftUI

#if !MPT_PRO
/// The free build has no Pro tools. With the private macpowertoys-pro checkout next to this repo, the Makefile copies
/// its sources into the ignored `powertoys/Pro` folder and sets `MPT_PRO`; that code supplies the real `ProPackage`.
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
    static func marketplaceCard() -> AnyView? { nil }
    /// A Pro tool that lives in this repo (RSync UI, Portman): its view, or its locked page without a license or trial.
    @MainActor static func gate(_ toolID: String, canvas: SamWindowCanvas? = nil, panel: Bool = false, _ content: AnyView) -> AnyView { content }
    /// True when that tool may run its work in the background. The free build has no Pro tools.
    static func allows(_ toolID: String) -> Bool { true }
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
#endif

extension ProPackage {
    /// Every Pro tool, whether its code ships in Pro or is gated here (RSync UI, Portman).
    @MainActor static func sells(_ toolID: String) -> Bool {
        #if MPT_PRO
        ProLicenseModel.toolIDs.contains(toolID)
        #else
        false
        #endif
    }
}
