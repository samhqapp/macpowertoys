import Foundation
import SamUI

extension SamWindowCanvas {
    // ponytail: input-devices keeps the Mac Tweaks size here because DESIGN.md says 820 x 660 and SamUI 2.4.7 `inputDevices` is 1080 x 660; call tool(_:) again once SamUI matches DESIGN.md
    static var inputDevicesWindow: Self {
        let size = DemoMode.inputDevicesSize ?? macTweaks.size
        return Self(width: size.width, height: size.height).linear
    }

    /// Sidebar windows use their `linear` form, so the lights share the 44 pt toolbar centerline with the sidebar title.
    static func appTool(_ id: String) -> Self? {
        switch id {
        case "input-devices": .inputDevicesWindow
        case "main": .mainWindow
        case "rclone", "logs", "mac-tweaks": tool(id)?.linear
        case "color-picker": ProPackage.colorPickerCanvas ?? tool(id)
        default: tool(id)
        }
    }
}
