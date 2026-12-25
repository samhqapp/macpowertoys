import Foundation
import SamUI

extension SamWindowCanvas {
    /// SamUI's wide size: the device drawings and the button rules sit side by side.
    static var inputDevicesWindow: Self {
        let size = DemoMode.inputDevicesSize ?? inputDevices.size
        return Self(width: size.width, height: size.height).linear
    }

    #if MPT_EXTRAS
    /// The fan curve on its own, as wide as its page is in the main window.
    static let fanWindow = Self(width: 687, height: 760, sidebarWidth: 0, isApplet: true)
    #endif

    /// Sidebar windows use their `linear` form, so the lights share the 44 pt toolbar centerline with the sidebar title.
    static func appTool(_ id: String) -> Self? {
        switch id {
        case "input-devices": .inputDevicesWindow
        case "main": .mainWindow
        case "rclone", "logs": tool(id)?.linear
        case "color-picker": ProPackage.colorPickerCanvas ?? tool(id)
        #if MPT_EXTRAS
        case FanPageView.pageID: .fanWindow
        #endif
        default: tool(id)
        }
    }
}
