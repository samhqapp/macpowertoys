import AppKit
import SamUI
import SwiftUI

/// The window shortcuts switch and, while it is on, one recorder per placement.
struct StageWindowShortcutsSection: View {
    @State private var shortcuts = GlobalShortcutManager.shared

    private static let rectangleProBundleID = "com.knollsoft.Hookshot"
    private static let actions = GlobalShortcutAction.allCases.filter { $0.windowAction != nil }

    var body: some View {
        SamLinearAppletSection("Window shortcuts", systemImage: "rectangle.split.2x1") {
            SamLinearAppletRow("Use window shortcuts", detail: switchDetail, systemImage: "keyboard") {
                Toggle("Use window shortcuts", isOn: $shortcuts.windowShortcutsEnabled)
                    .toggleStyle(SamLinearSwitchStyle())
                    .labelsHidden()
            }
            if shortcuts.windowShortcutsEnabled {
                ForEach(Self.actions) { action in
                    SamLinearAppletRow(action.title, systemImage: action.windowAction?.systemImage ?? "macwindow") {
                        ShortcutRecorderField(action: action)
                    }
                }
            }
        }
    }

    private var switchDetail: String {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.rectangleProBundleID).isEmpty
            ? "Moves the front window to halves, thirds and quarters, beside an always-shown strip."
            : "Rectangle Pro is running and uses the same keys."
    }
}

private extension StageWindowAction {
    var systemImage: String {
        switch self {
        case .leftHalf: "rectangle.lefthalf.filled"
        case .rightHalf: "rectangle.righthalf.filled"
        case .topHalf: "rectangle.tophalf.filled"
        case .bottomHalf: "rectangle.bottomhalf.filled"
        case .topLeft: "rectangle.inset.topleft.filled"
        case .topRight: "rectangle.inset.topright.filled"
        case .bottomLeft: "rectangle.inset.bottomleft.filled"
        case .bottomRight: "rectangle.inset.bottomright.filled"
        case .maximize: "rectangle.inset.filled"
        case .center: "rectangle.center.inset.filled"
        case .left80: "rectangle.leadinghalf.inset.filled"
        case .right80: "rectangle.trailinghalf.inset.filled"
        case .centerHalf: "rectangle.split.3x1"
        case .firstThird: "rectangle.leftthird.inset.filled"
        case .centerThird: "rectangle.split.3x1.fill"
        case .lastThird: "rectangle.rightthird.inset.filled"
        case .firstTwoThirds: "rectangle.lefthalf.inset.filled.arrow.left"
        case .lastTwoThirds: "rectangle.righthalf.inset.filled.arrow.right"
        case .nextDisplay: "display.2"
        }
    }
}
