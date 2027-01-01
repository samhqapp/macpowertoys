import SamUI
import SwiftUI

/// One thing that needs the user, with the click that fixes it.
struct AttentionItem: Identifiable {
    let id: String
    let title: String
    let line: String
    /// A second, lighter key left of Fix, such as Use Auto.
    var other: (title: String, run: () -> Void)?
    let fix: () -> Void

    init(id: String, title: String, line: String, other: (title: String, run: () -> Void)? = nil, fix: @escaping () -> Void) {
        self.id = id
        self.title = title
        self.line = line
        self.other = other
        self.fix = fix
    }

    @MainActor static var current: [AttentionItem] {
        var items: [AttentionItem] = []
        if InputDevicesManager.current?.wantsAccessibility == true, let problem = PermissionCenter.shared.accessibilityProblem {
            items.append(AttentionItem(id: "accessibility", title: "Input Control is off", line: problem) {
                InputDevicesManager.current?.fixAccessibility()
            })
        }
        #if MPT_EXTRAS
        let hasFans = FanPageView.isAvailable && !FanControlService.shared.hasNoFans
        let saved = FanControlService.savedPreset
        if hasFans, let lost = FanControlService.shared.controlLost {
            items.append(AttentionItem(id: "fan-lost", title: "\(saved.rawValue) stopped", line: lost,
                                       other: ("Use Auto", { FanControlService.shared.useAutomatic() })) {
                Task { await FanControlService.shared.fixControl() }
            })
        }
        if hasFans, saved != .auto, FanHelperService.shared.canInstall {
            items.append(AttentionItem(id: "fan-saved", title: "Fans stay on Auto",
                                       line: "\(saved.rawValue) needs the fan helper. Click Fix to install it; macOS asks for your password.") {
                Task {
                    if await FanHelperService.shared.install() == nil { await FanControlService.shared.restoreSavedPreset() }
                }
            })
        }
        if hasFans, FanHelperService.shared.status == .notResponding {
            items.append(AttentionItem(id: "fan-helper", title: "Fan helper is not responding",
                                       line: "Fans stay read only. Click Fix to reinstall the helper; macOS asks for your password.") {
                Task {
                    if await FanHelperService.shared.install() == nil { await FanControlService.shared.restoreSavedPreset() }
                }
            })
        }
        #endif
        return items
    }
}

/// The header bell left of Settings: a red dot while an item needs attention, and a
/// popover with one plain line and a Fix key per item.
struct AttentionBell: View {
    /// For a bar whose icons have no face: 30 pt, and the bell itself gets darker under the pointer.
    var isPlain = false
    @State private var isHovered = false
    @State private var isOpen = false
    // shortcut: dot size and inset live here, not in SamUI; move them there when a second badge appears.
    private static let dotSize: CGFloat = 7
    private static let dotInset: CGFloat = 4
    static let listWidth: CGFloat = 312
    static let openNotification = Notification.Name("AttentionBell.open")
    /// Set by the diagnostics link `popover/attention?sample`: adds a no-op notice, so a focus or look check has
    /// both keys.
    static var diagnosticSample = false
    private static let sampleItem = AttentionItem(id: "sample", title: "Sample notice",
                                                  line: "This notice shows how a tool asks for attention.",
                                                  other: ("Later", {})) {}

    var body: some View {
        let items = AttentionItem.current + (Self.diagnosticSample ? [Self.sampleItem] : [])
        let help = items.isEmpty ? "Nothing needs attention" : "\(items.count) need attention"
        Group {
            if isPlain {
                Button { isOpen.toggle() } label: {
                    Image(systemName: "bell").font(.system(size: 15)).foregroundStyle(isHovered || isOpen ? SamLinearColor.ink : SamLinearColor.secondary)
                        .frame(width: 30, height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain).focusEffectDisabled().samHover($isHovered).help(help).accessibilityLabel(help)
            } else {
                SamLinearIconButton(systemImage: "bell", help: help, size: SamLinearMetrics.iconTab) { isOpen.toggle() }
            }
        }
        .overlay(alignment: .topTrailing) {
            if !items.isEmpty {
                Circle().fill(SamLinearColor.destructiveText).frame(width: Self.dotSize, height: Self.dotSize)
                    .offset(x: -Self.dotInset, y: Self.dotInset)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier("panel.attention")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            AttentionList(items: items) { isOpen = false }.samFocusPolicy().samOpaquePopover()
        }
        .onReceive(NotificationCenter.default.publisher(for: Self.openNotification)) { _ in isOpen = true }
        .onChange(of: isOpen) { if !isOpen { Self.diagnosticSample = false } }
    }
}

private struct AttentionList: View {
    let items: [AttentionItem]
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: SamLinearMetrics.appletRowGap) {
            Text(items.isEmpty ? "Nothing needs your attention." : "Needs attention")
                .linearText(SamLinearMetrics.caption, weight: .semibold, color: SamLinearColor.secondary)
            ForEach(items) { item in
                SamLinearBanner(.warning, title: item.title, message: item.line, actionsBelow: true) {
                    HStack(spacing: SamLinearMetrics.pushButtonGap) {
                        if let other = item.other {
                            Button(other.title) {
                                close()
                                other.run()
                            }
                            .buttonStyle(SamLinearButtonStyle(.push))
                        }
                        Button("Fix") {
                            close()
                            item.fix()
                        }
                        .buttonStyle(SamLinearButtonStyle(.pushProminent))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(SamLinearMetrics.appletRowPadding)
        .frame(width: AttentionBell.listWidth)
    }
}
