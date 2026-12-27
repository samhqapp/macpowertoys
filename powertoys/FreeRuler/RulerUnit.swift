import Foundation

@objc enum Unit: Int {
    case pixels
    case millimeters
    case inches

    var abbreviation: String {
        switch self {
        case .pixels: "px"
        case .millimeters: "mm"
        case .inches: "in"
        }
    }
}

enum Orientation: String {
    case horizontal
    case vertical
}
