import SamUI
import SwiftUI

/// The colors of the titlebar control, its drop-down and its tooltip.
/// shortcut: one control owns these, move them into Sam UI when a second app needs the control.
enum PlacementPaint {
    private static func color(_ name: String, _ light: UInt32, _ dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) -> Color {
        Color(nsColor: SamLinearColor.dynamic("placement.\(name)", light: light, lightAlpha: lightAlpha, dark: dark, darkAlpha: darkAlpha))
    }
    private static func fade(_ top: Color, _ bottom: Color) -> LinearGradient {
        LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
    }

    static let well = fade(color("wellTop", 0xD3D3D8, 0x29292D), color("wellBottom", 0xDADADF, 0x303035))
    static let wellShade = color("wellShade", 0x000000, 0x000000, lightAlpha: 0.11, darkAlpha: 0.45)
    static let key = fade(color("keyTop", 0xFFFFFF, 0xF1F1F4), color("keyBottom", 0xFCFCFD, 0xDEDEE3))
    static let keyRim = fade(color("keyRimTop", 0xFFFFFF, 0xFFFFFF), color("keyRimBottom", 0xF6F6F8, 0xD2D2D8))
    static let keyShadow = color("keyShadow", 0x000000, 0x000000, lightAlpha: 0.18, darkAlpha: 0.4)
    static let rest = fade(color("restTop", 0xE6E6EA, 0x434348), color("restBottom", 0xE3E3E7, 0x3C3C41))
    static let restRim = fade(color("restRimTop", 0xEFEFF2, 0x515157), color("restRimBottom", 0xE4E4E8, 0x45454B))
    static let hoverShade = color("hoverShade", 0x000000, 0x000000, lightAlpha: 0.04, darkAlpha: 0.07)
    static let pressShade = color("pressShade", 0x000000, 0x000000, lightAlpha: 0.08, darkAlpha: 0.13)
    static let word = color("word", 0x18181B, 0x18181B), wordOff = color("wordOff", 0x5F5F67, 0xB6B6BE)
    static let state = color("state", 0x18181B, 0xF4F4F6), stateOff = color("stateOff", 0x333339, 0xDCDCE1)
    static let power = color("power", 0xC4423A, 0xEE5B50), powerOff = color("powerOff", 0x66666E, 0x9999A1)
    static let powerHover = color("powerHover", 0xCBCBD1, 0x38383D), powerPress = color("powerPress", 0xC1C1C7, 0x434348)

    static let menu = color("menu", 0xF7F7F8, 0x1E1E21), menuRing = color("menuRing", 0xCFCFD3, 0x4A4A4F)
    static let rowPicked = color("rowPicked", 0xDFDFE3, 0x3A3A3F), rowHover = color("rowHover", 0xECECEE, 0x2A2A2E)
    static let ink = color("ink", 0x1D1D1F, 0xEDEDEF), detail = color("detail", 0x5B5B63, 0xA8A8B0)
    static let pictureLine = color("pictureLine", 0x000000, 0xFFFFFF, lightAlpha: 0.17, darkAlpha: 0.14)

    static let tip = color("tip", 0xFFFFFF, 0x242428), tipRing = color("tipRing", 0xC6C6CB, 0x46464C)
    static let tipTitle = color("tipTitle", 0x1B1B1F, 0xF2F2F4), tipLine = color("tipLine", 0x55555C, 0xB9B9C0)

    static let panel = color("panel", 0xF0F0F2, 0x151517), panelRing = color("panelRing", 0x000000, 0xFFFFFF, lightAlpha: 0.2, darkAlpha: 0.2)
    static let card = color("card", 0xFFFFFF, 0x202023), glow = color("glow", 0x000000, 0xFFFFFF, lightAlpha: 0.1, darkAlpha: 0.15)
    static let panelShadow = color("panelShadow", 0x000000, 0x000000, lightAlpha: 0.24, darkAlpha: 0.45)
    static let windowButtons = [SamColor.closeLight, color("minimizeLight", 0xFEBC2E, 0xF4BE2F), color("zoomLight", 0x28C840, 0x2FC146)]
    static let sky = fade(color("skyTop", 0x5C7FA8, 0x263750), color("skyBottom", 0xA9BFD3, 0x55708C))
}

enum PlacementMetrics {
    static let height: CGFloat = 26, inset: CGFloat = 2, radius: CGFloat = 9, partRadius: CGFloat = 7
    static let triggerWidth: CGFloat = 94, powerWidth: CGFloat = 50, partHeight: CGFloat = 22
    /// Below the control, for the drop-down and the tooltip.
    static let gap: CGFloat = 5
}

/// The right side of a tool page's titlebar: where the tool's icon stands in the menu bar, then On and Off.
/// It keeps one width in every state.
struct MenuBarPlacementControl: View {
    let name: String
    let toolID: String
    /// The places the tool knows. Empty for a tool without a menu bar icon, which then shows only On and Off.
    let modes: [MenuBarDisplayMode]
    @Binding var mode: MenuBarDisplayMode
    @Binding var isOn: Bool
    let desk: () -> MenuBarDesk
    @State private var menu = PlacementMenuPresenter()
    @State private var isTriggerHovered = false
    @State private var isPowerHovered = false
    @State private var trigger = PlacementAnchor()
    @State private var power = PlacementAnchor()
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: PlacementMetrics.inset) {
            if !modes.isEmpty { placeButton }
            powerSwitch
        }
        .padding(PlacementMetrics.inset)
        .background {
            RoundedRectangle(cornerRadius: PlacementMetrics.radius, style: .continuous)
                .fill(PlacementPaint.well.shadow(.inner(color: PlacementPaint.wellShade, radius: 1, y: 0.5)))
        }
        .opacity(isEnabled ? 1 : SamMetrics.disabledOpacity)
        .fixedSize()
        .onDisappear { menu.close(animated: false); PlacementTip.shared.hide() }
    }

    private var fade: Animation? { reduceMotion ? nil : .easeOut(duration: 0.14) }

    private var placeButton: some View {
        Button {
            PlacementTip.shared.hide()
            menu.toggle(under: trigger, trailing: PlacementMetrics.powerWidth + 2 * PlacementMetrics.inset, modes: modes, mode: mode, desk: desk()) { picked in
                mode = picked
                if !isOn { isOn = true }
            }
        } label: { EmptyView() }
        .buttonStyle(PlacementPart { isPressed in
            let shape = RoundedRectangle(cornerRadius: PlacementMetrics.partRadius, style: .continuous)
            HStack(spacing: 0) {
                Text(mode.title)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    .opacity(isTriggerHovered || menu.isOpen ? 1 : isOn ? 0.62 : 0.85)
            }
            .foregroundStyle(isOn ? PlacementPaint.word : PlacementPaint.wordOff)
            // The word changes color in one step while the key passes middle gray, so it stays readable.
            .animation(reduceMotion ? nil : .linear(duration: 0.01).delay(isOn ? 0.025 : 0.07), value: isOn)
            .padding(.leading, 11).padding(.trailing, 8)
            .frame(width: PlacementMetrics.triggerWidth, height: PlacementMetrics.partHeight)
            .background {
                ZStack {
                    shape.fill(PlacementPaint.rest).overlay { shape.strokeBorder(PlacementPaint.restRim, lineWidth: 0.5) }
                    shape.fill(PlacementPaint.key).overlay { shape.strokeBorder(PlacementPaint.keyRim, lineWidth: 0.5) }
                        .opacity(isOn ? 1 : 0).animation(fade, value: isOn)
                    shape.fill(isPressed ? PlacementPaint.pressShade : PlacementPaint.hoverShade)
                        .opacity(isPressed || isTriggerHovered || menu.isOpen ? 1 : 0)
                }
                .compositingGroup()
                .shadow(color: PlacementPaint.keyShadow, radius: 1, y: 0.5)
            }
        })
        .background(PlacementAnchorView(anchor: trigger))
        .onHover { hovering in
            isTriggerHovered = hovering
            tip(hovering && !menu.isOpen, mode.title, mode.detail, under: trigger, trailing: PlacementMetrics.powerWidth + 2 * PlacementMetrics.inset)
        }
        .accessibilityLabel("Menu bar icon").accessibilityValue(mode.title).accessibilityHint(mode.detail)
        .accessibilityIdentifier("tool.\(toolID).placement")
    }

    private var powerSwitch: some View {
        Toggle("Enable \(name)", isOn: Binding(get: { isOn }, set: { on in
            PlacementTip.shared.hide()
            menu.close()
            isOn = on
        }))
        .toggleStyle(PlacementPowerStyle(isHovered: isPowerHovered))
        .background(PlacementAnchorView(anchor: power))
        .onHover { hovering in
            isPowerHovered = hovering
            tip(hovering, isOn ? "Turn \(name) off completely" : "Turn \(name) on",
                isOn ? "It will use no memory or processor." : "It uses no memory or processor now.", under: power, trailing: PlacementMetrics.inset)
        }
        .accessibilityIdentifier("tool.\(toolID).enabled")
    }

    private func tip(_ shows: Bool, _ title: String, _ line: String, under anchor: PlacementAnchor, trailing: CGFloat) {
        if shows, isEnabled { PlacementTip.shared.schedule(title, line, under: anchor, trailing: trailing) } else { PlacementTip.shared.hide() }
    }
}

private struct PlacementPart<Content: View>: ButtonStyle {
    @ViewBuilder let content: (_ isPressed: Bool) -> Content
    func makeBody(configuration: Configuration) -> some View { content(configuration.isPressed).contentShape(Rectangle()) }
}

private struct PlacementPowerStyle: ToggleStyle {
    let isHovered: Bool

    func makeBody(configuration: Configuration) -> some View {
        let isOn = configuration.isOn
        Button { configuration.isOn.toggle() } label: { EmptyView() }
            .buttonStyle(PlacementPart { isPressed in
                HStack(spacing: 4) {
                    Image(systemName: "power").font(.system(size: 10.5, weight: .semibold)).frame(width: 12)
                        .foregroundStyle(isOn ? PlacementPaint.power : PlacementPaint.powerOff)
                    Text(isOn ? "On" : "Off").foregroundStyle(isOn ? PlacementPaint.state : PlacementPaint.stateOff)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 8)
                .frame(width: PlacementMetrics.powerWidth, height: PlacementMetrics.partHeight)
                .background {
                    RoundedRectangle(cornerRadius: PlacementMetrics.partRadius, style: .continuous)
                        .fill(isPressed ? PlacementPaint.powerPress : PlacementPaint.powerHover).opacity(isPressed || isHovered ? 1 : 0)
                }
            })
            .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

/// Where a part of the control stands on the screen.
@MainActor
final class PlacementAnchor {
    weak var view: NSView?
    var screenRect: CGRect? { view.flatMap { view in view.window?.convertToScreen(view.convert(view.bounds, to: nil)) } }
}

struct PlacementAnchorView: NSViewRepresentable {
    let anchor: PlacementAnchor

    private final class Marker: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> NSView {
        let view = Marker()
        anchor.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
}

/// A title and one line under the control. Sam UI's own tooltip holds only one string.
@MainActor
final class PlacementTip {
    static let shared = PlacementTip()
    private var panel: NSPanel?
    private var pending: Task<Void, Never>?

    func schedule(_ title: String, _ line: String, under anchor: PlacementAnchor, trailing: CGFloat) {
        hide()
        pending = Task { [weak self, weak anchor] in
            try? await Task.sleep(for: .seconds(SamTooltipMetrics.delay))
            guard !Task.isCancelled, let anchor else { return }
            self?.show(title, line, under: anchor, trailing: trailing)
        }
    }

    func hide() {
        pending?.cancel()
        pending = nil
        panel?.parent?.removeChildWindow(panel!)
        panel?.orderOut(nil)
        panel = nil
    }

    private func show(_ title: String, _ line: String, under anchor: PlacementAnchor, trailing: CGFloat) {
        guard let rect = anchor.screenRect, let window = anchor.view?.window, window.isVisible else { return }
        let host = NSHostingView(rootView: PlacementTipBubble(title: title, line: line))
        host.frame.size = host.fittingSize
        let panel = PlacementPanel(host, over: window)
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = true
        panel.setFrameOrigin(PlacementPanel.origin(size: host.frame.size, under: rect, trailing: trailing, on: window.screen))
        window.addChildWindow(panel, ordered: .above)
        self.panel = panel
    }
}

struct PlacementTipBubble: View {
    let title: String
    let line: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(PlacementPaint.tipTitle)
            Text(line).font(.system(size: 11)).foregroundStyle(PlacementPaint.tipLine)
        }
        .fixedSize()
        .frame(minWidth: 196, alignment: .leading)
        .padding(EdgeInsets(top: 7, leading: 10, bottom: 8, trailing: 10))
        .background(PlacementPaint.tip, in: shape)
        .overlay { shape.strokeBorder(PlacementPaint.tipRing, lineWidth: 0.5) }
    }
}

/// A borderless panel that never takes the keyboard from the window under it.
final class PlacementPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(_ host: NSView, over window: NSWindow) {
        super.init(contentRect: host.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        contentView = SamHostingContainer(host)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.transient, .ignoresCycle]
        acceptsMouseMovedEvents = true
        appearance = window.effectiveAppearance
    }

    /// Below `rect` with its right edge `trailing` points further right, above it when the screen ends below.
    static func origin(size: CGSize, under rect: CGRect, trailing: CGFloat, on screen: NSScreen?) -> CGPoint {
        let bounds = screen?.visibleFrame ?? .infinite, gap = PlacementMetrics.inset + PlacementMetrics.gap
        var origin = CGPoint(x: rect.maxX + trailing - size.width, y: rect.minY - gap - size.height)
        if origin.y < bounds.minY { origin.y = rect.maxY + gap }
        origin.x = max(bounds.minX, min(origin.x, bounds.maxX - size.width))
        return origin
    }
}
