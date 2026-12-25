import AppKit

fileprivate let mmPerIn: CGFloat = 25.4
private var displayScales: [CGDirectDisplayID: CGSize] = [:]

public extension NSScreen {

    // This is the same as what CoreGraphics assumes if no EDID data is available from the display device
    // https://developer.apple.com/documentation/coregraphics/1456599-cgdisplayscreensize
    static let defaultDpi: CGFloat = 72.0
    static let defaultDpmm: CGFloat = defaultDpi / mmPerIn

    var dpmm: CGSize {
        guard let resolution = (deviceDescription[.size] as? NSValue)?.sizeValue,
              let screenNumber = (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else {
            return NSScreen.dpmm(resolution: .zero, physicalSize: .zero)
        }
        // Rulers read this on every draw; a display change clears it.
        if let known = displayScales[screenNumber] { return known }
        let scale = NSScreen.dpmm(resolution: resolution, physicalSize: CGDisplayScreenSize(screenNumber))
        displayScales[screenNumber] = scale
        return scale
    }

    /// A display that was just removed, and some virtual ones, report no physical size.
    static func dpmm(resolution: CGSize, physicalSize: CGSize) -> CGSize {
        guard physicalSize.width > 0, physicalSize.height > 0 else {
            return CGSize(width: defaultDpmm, height: defaultDpmm)
        }
        return CGSize(width: resolution.width / physicalSize.width,
                      height: resolution.height / physicalSize.height)
    }

    static func forgetDisplayScales() {
        displayScales.removeAll()
    }

    var dpi: CGSize {
        return CGSize(width: mmPerIn * dpmm.width,
                      height: mmPerIn * dpmm.height)
    }

}
