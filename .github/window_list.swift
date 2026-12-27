// Prints "<window id> <layer> <width>x<height> <title>" for each window on screen of the process given as the argument.
import CoreGraphics
import Foundation

let pid = CommandLine.arguments.dropFirst().first.flatMap { Int($0) } ?? 0
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
for window in windows where window[kCGWindowOwnerPID as String] as? Int == pid {
    let bounds = window[kCGWindowBounds as String] as? [String: Double] ?? [:]
    let width = Int(bounds["Width"] ?? 0), height = Int(bounds["Height"] ?? 0)
    print(window[kCGWindowNumber as String] ?? 0, window[kCGWindowLayer as String] ?? 0, "\(width)x\(height)",
          window[kCGWindowName as String] ?? "")
}
