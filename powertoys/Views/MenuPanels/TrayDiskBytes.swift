import CoreGraphics
import Foundation

/// Disk sizes in decimal units, apart from the layout so `make props` checks them without Sam UI.
extension TrayPopoverLayout {
    nonisolated static func diskBytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    nonisolated static func compactDiskBytes(_ bytes: Int64, fractionLength: Int = 1) -> String {
        guard bytes > 0 else { return "0 KB" }
        let units = ["B", "KB", "MB", "GB", "TB", "PB", "EB"]
        let precision = pow(10.0, Double(fractionLength))
        var value = Double(bytes)
        var index = 0
        while (value * precision).rounded() >= 1_000 * precision && index < units.count - 1 {
            value /= 1_000
            index += 1
        }
        return "\(value.formatted(.number.grouping(.never).precision(.fractionLength(0...fractionLength)))) \(units[index])"
    }
}
