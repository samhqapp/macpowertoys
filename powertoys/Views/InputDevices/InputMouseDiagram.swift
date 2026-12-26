import SamUI
import SwiftUI

/// The mouse from above with a key for each extra button. A click on a key or on the part it points to picks the
/// button; the hover is shared with the button's row.
struct InputMouseDiagram: View {
    let buttons: [Int]
    let selected: Int?
    @Binding var hovered: Int?
    let name: (Int) -> String
    let pick: (Int) -> Void

    /// Where a button sits on the drawing, in millimeters, and where its key goes.
    private struct Spot {
        var part: CGRect
        var angle = 0.0
        var isLeft: Bool
        var y: CGFloat
        /// Where the line from the key ends, down from the top of the part; nil is its middle.
        var reach: CGFloat?
        var edge: CGPoint { CGPoint(x: isLeft ? part.minX : part.maxX, y: reach.map { part.minY + $0 } ?? part.midY) }
    }

    /// The standard places. Where an extra button really sits differs from mouse to mouse, so those are a guide.
    private static let spots: [Int: Spot] = [
        InputButtonSettings.tiltLeft: Spot(part: CGRect(x: 19.8, y: 19.8, width: 4.6, height: 7.4), isLeft: true, y: 24),
        7: Spot(part: CGRect(x: 5.6, y: 25, width: 3.4, height: 11.5), angle: 6, isLeft: true, y: 54),
        4: Spot(part: CGRect(x: 2.1, y: 50.2, width: 3.4, height: 11.5), angle: 3, isLeft: true, y: 84),
        3: Spot(part: CGRect(x: 1.7, y: 63.7, width: 3.4, height: 11.5), angle: 3, isLeft: true, y: 114),
        5: Spot(part: CGRect(x: 2.6, y: 77.6, width: 3.4, height: 10.5), angle: -6, isLeft: true, y: 144),
        // The wheel's line ends near its top, clear of the tilt arrow beside its middle.
        2: Spot(part: CGRect(x: 28, y: 12, width: 6, height: 23), isLeft: false, y: 24, reach: 3),
        InputButtonSettings.tiltRight: Spot(part: CGRect(x: 37.6, y: 19.8, width: 4.6, height: 7.4), isLeft: false, y: 54),
        6: Spot(part: CGRect(x: 28, y: 40, width: 6, height: 6), isLeft: false, y: 84),
        8: Spot(part: CGRect(x: 28, y: 49, width: 6, height: 6), isLeft: false, y: 114),
        9: Spot(part: CGRect(x: 56.9, y: 63.7, width: 3.4, height: 11.5), angle: -3, isLeft: false, y: 144),
    ]
    private static let keysInRow = 4
    private static let height: CGFloat = 178
    private static let scale: CGFloat = 154 / 116
    private static let shell = CGSize(width: 62 * scale, height: 154)
    /// From the center of the mouse to the near end of a key.
    private static let reach: CGFloat = 62
    private static let hitMargin: CGFloat = 5

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var placed: [Int] { buttons.filter { Self.spots[$0] != nil } }
    private var others: [Int] { buttons.filter { Self.spots[$0] == nil } }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                let center = proxy.size.width / 2
                mouse.position(x: center, y: Self.height / 2)
                ForEach(placed, id: \.self) { button in
                    if let spot = Self.spots[button] { hotspot(button, spot, center: center) }
                }
            }
            .frame(height: Self.height)
            if !others.isEmpty {
                VStack(spacing: SamLinearSpace.small) {
                    ForEach(Array(stride(from: 0, to: others.count, by: Self.keysInRow)), id: \.self) { first in
                        HStack(spacing: SamLinearSpace.small) {
                            ForEach(others.dropFirst(first).prefix(Self.keysInRow), id: \.self) { key($0) }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding([.horizontal, .bottom], SamLinearMetrics.appletRowPadding)
            }
        }
        .animation(reduceMotion ? nil : SamMotion.animation(SamMotion.selection), value: selected)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mouse buttons")
    }

    private func isLit(_ button: Int) -> Bool { button == selected || button == hovered }

    private func hover(_ button: Int, _ inside: Bool) {
        if inside { hovered = button } else if hovered == button { hovered = nil }
    }

    private var mouse: some View {
        ZStack {
            InputMouseShell().fill(SamLinearColor.flatKey)
            InputMouseSeams().stroke(SamLinearColor.lineStrong, lineWidth: 1)
            RoundedRectangle(cornerRadius: 6).fill(SamLinearColor.flatKey)
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(SamLinearColor.lineStrong, lineWidth: 1) }
                .frame(width: 9 * Self.scale, height: 27 * Self.scale)
                .position(x: 31 * Self.scale, y: 23.5 * Self.scale)
            InputMouseShell().stroke(SamLinearColor.lineStrong, lineWidth: 1)
            if !buttons.contains(2) { part(2, Self.spots[2]!).position(x: 31 * Self.scale, y: 23.5 * Self.scale) }
        }
        .frame(width: Self.shell.width, height: Self.shell.height)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func hotspot(_ button: Int, _ spot: Spot, center: CGFloat) -> some View {
        let origin = CGPoint(x: center - Self.shell.width / 2, y: (Self.height - Self.shell.height) / 2)
        let end = CGPoint(x: origin.x + spot.edge.x * Self.scale, y: origin.y + spot.edge.y * Self.scale)
        let start = CGPoint(x: center + (spot.isLeft ? -Self.reach : Self.reach), y: spot.y)
        Path { line in
            line.move(to: start)
            line.addLine(to: CGPoint(x: start.x + (spot.isLeft ? 10 : -10), y: start.y))
            line.addLine(to: end)
        }
        .stroke(isLit(button) ? SamLinearColor.accent : SamLinearColor.lineStrong, lineWidth: 1)
        .allowsHitTesting(false).accessibilityHidden(true)
        part(button, spot)
            .contentShape(Rectangle().inset(by: -Self.hitMargin))
            .onTapGesture { pick(button) }
            .onHover { hover(button, $0) }
            .accessibilityHidden(true)
            .position(x: origin.x + spot.part.midX * Self.scale, y: origin.y + spot.part.midY * Self.scale)
        let room = max(0, center - Self.reach - SamLinearMetrics.appletRowPadding)
        key(button)
            .frame(width: room, alignment: spot.isLeft ? .trailing : .leading)
            .position(x: spot.isLeft ? start.x - room / 2 : start.x + room / 2, y: spot.y)
    }

    private func part(_ button: Int, _ spot: Spot) -> some View {
        let fill = isLit(button) ? SamLinearColor.accent : SamLinearColor.tertiary
        return Group {
            if button < 0 {
                InputTiltArrow(pointsLeft: button == InputButtonSettings.tiltLeft).fill(fill)
            } else {
                RoundedRectangle(cornerRadius: min(spot.part.width / 2, 3) * Self.scale).fill(fill)
            }
        }
        .frame(width: spot.part.width * Self.scale, height: spot.part.height * Self.scale)
        .rotationEffect(.degrees(spot.angle))
    }

    private func key(_ button: Int) -> some View {
        Button { pick(button) } label: { Text(name(button)).lineLimit(1).truncationMode(.tail) }
            .buttonStyle(InputHotspotKeyStyle(isSelected: button == selected, isLit: isLit(button)))
            .focusEffectDisabled()
            .onHover { hover(button, $0) }
            .help(name(button))
            .accessibilityAddTraits(button == selected ? .isSelected : [])
    }
}

/// A 24 pt key beside the drawing: a flat key at rest, accent with white text once picked.
private struct InputHotspotKeyStyle: ButtonStyle {
    let isSelected: Bool
    let isLit: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        configuration.label
            .linearText(SamLinearMetrics.control, weight: .medium, color: isSelected ? SamLinearColor.pushProminentInk : SamLinearColor.ink)
            .padding(.horizontal, 9)
            .frame(height: SamLinearMetrics.appletButton)
            .background {
                shape.fill(isSelected ? SamLinearColor.accent : SamLinearColor.flatKey)
                    .overlay { shape.fill(configuration.isPressed ? SamLinearColor.pressed : isLit && !isSelected ? SamLinearColor.selection : .clear) }
                    .overlay { shape.strokeBorder(isSelected ? .clear : SamLinearColor.flatLine, lineWidth: 1) }
            }
            .contentShape(shape)
    }
}

/// The outline of a mouse, 62 by 116 mm.
private struct InputMouseShell: Shape {
    func path(in rect: CGRect) -> Path {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        var path = Path()
        path.move(to: at(31, 0))
        path.addCurve(to: at(59, 30), control1: at(50, 0), control2: at(58, 13))
        path.addCurve(to: at(62, 74), control1: at(60.2, 46), control2: at(62, 60))
        path.addCurve(to: at(31, 116), control1: at(62, 100), control2: at(50, 116))
        path.addCurve(to: at(0, 74), control1: at(12, 116), control2: at(0, 100))
        path.addCurve(to: at(3, 30), control1: at(0, 60), control2: at(1.8, 46))
        path.addCurve(to: at(31, 0), control1: at(4, 13), control2: at(12, 0))
        path.closeSubpath()
        return path.applying(CGAffineTransform(scaleX: rect.width / 62, y: rect.height / 116))
    }
}

/// The gap between the left and right button, and the one behind them.
private struct InputMouseSeams: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 1.9, y: 45.6))
        path.addCurve(to: CGPoint(x: 60.1, y: 45.6), control1: CGPoint(x: 17, y: 52), control2: CGPoint(x: 45, y: 52))
        path.move(to: CGPoint(x: 31, y: 0))
        path.addLine(to: CGPoint(x: 31, y: 50.4))
        return path.applying(CGAffineTransform(scaleX: rect.width / 62, y: rect.height / 116))
    }
}

private struct InputTiltArrow: Shape {
    let pointsLeft: Bool

    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: pointsLeft ? rect.minX : rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: pointsLeft ? rect.maxX : rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: pointsLeft ? rect.maxX : rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}
