import SamUI
import SwiftUI

/// One part of the menu panel's Home: a card, or a row that shares a card with the rows next to it.
struct HomePart: Identifiable {
    let id: String
    let name: String
    var isRow = false
    let content: AnyView

    init(_ id: String, name: String, isRow: Bool = false, @ViewBuilder content: () -> some View) {
        self.id = id
        self.name = name
        self.isRow = isRow
        self.content = AnyView(content())
    }
}

/// Home's parts from top to bottom. A drag that starts anywhere on a part moves it, and the others slide to open its new
/// place. A plain gesture and not a drag session, so the menu panel stays open. VoiceOver gets Move up and Move down.
struct HomeReorderStack: View {
    let parts: [HomePart]
    let move: ([String]) -> Void

    private struct Drag: Equatable { let id: String; var distance: CGFloat }
    /// A part on its way from where it was dropped to its new place.
    private struct Landing: Equatable { let id: String; var distance: CGFloat; var isMoving = false }

    static let layout = HomeStackLayout(gap: TrayPopoverLayout.style.blockGap, rowPadding: 4)
    private static let dragStart: CGFloat = 4
    private static let slide: TimeInterval = 0.2
    /// The radius of `SamLinearList(style: .panel)` under fill steps.
    private static let cardRadius = SamLinearPanelStyle.groupRadius

    @State private var heights: [String: CGFloat] = [:]
    @State private var drag: Drag?
    @State private var landing: Landing?
    /// Whether the press that goes on now moves its part. Nil until the pointer has moved far enough to tell.
    @State private var movesPart: Bool?
    @GestureState private var isPressed = false
    @State private var space = UUID()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let rest = parts.map { HomeStackLayout.Part(id: $0.id, isRow: $0.isRow) }
        let shown = drag.map { Self.layout.order(rest, heights: heights, dragging: $0.id, by: $0.distance) } ?? rest
        let from = Self.layout.frames(rest, heights: heights), to = Self.layout.frames(shown, heights: heights)
        VStack(spacing: 0) {
            ForEach(Array(parts.enumerated()), id: \.element.id) { index, part in
                let slot = (to.tops[part.id] ?? 0) - (from.tops[part.id] ?? 0)
                let isLifted = drag?.id == part.id || landing?.id == part.id
                part.content
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[part.id] = $0 }
                    .background { if isLifted { lift(part) } else if part.isRow { card(part.id, in: shown) } }
                    .offset(y: offset(part.id, slot: slot, rest: from))
                    .animation(slideAnimation(part.id), value: offset(part.id, slot: slot, rest: from))
                    // The dragged row's new place in its card stays filled under it.
                    .background { if isLifted, part.isRow { card(part.id, in: shown).offset(y: slot) } }
                    .zIndex(isLifted ? 1 : 0)
                    .simultaneousGesture(dragGesture(part.id, parts: rest),
                                         including: parts.count < 2 ? .subviews : drag?.id == part.id ? .gesture : .all)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(part.name)
                    .accessibilityActions {
                        if index > 0 { Button("Move up") { step(index, by: -1) } }
                        if index < parts.count - 1 { Button("Move down") { step(index, by: 1) } }
                    }
                    .accessibilityIdentifier("tray.home.\(part.id)")
                    .padding(.top, Self.layout.space(above: index, in: rest))
                    .padding(.bottom, Self.layout.space(below: index, in: rest))
            }
        }
        // A row that leaves its card makes the stack a little taller, and the panel follows during the drag.
        .frame(height: drag == nil ? nil : to.height, alignment: .top)
        .coordinateSpace(.named(space))
        // Also after a press that macOS cancels, which has no end.
        .onChange(of: isPressed) { if !isPressed { (movesPart, drag) = (nil, nil) } }
        // A tool that turns on or off makes the places of a drag wrong. A move only changes the order.
        .onChange(of: Set(parts.map(\.id))) { (movesPart, drag, landing) = (isPressed ? false : nil, nil, nil) }
        .onChange(of: landing) { _, landing in
            guard let landing, !landing.isMoving else { return }
            self.landing = Landing(id: landing.id, distance: 0, isMoving: true)
        }
        .task(id: landing?.isMoving) {
            guard landing?.isMoving == true else { return }
            try? await Task.sleep(for: .seconds(Self.slide))
            if !Task.isCancelled { landing = nil }
        }
    }

    private func offset(_ id: String, slot: CGFloat, rest: HomeStackLayout.Frames) -> CGFloat {
        if let drag { return drag.id == id ? banded(drag.distance, id, rest: rest) : slot }
        return landing?.id == id ? landing?.distance ?? 0 : 0
    }

    /// The dragged part follows the pointer inside the stack. Past the first or the last place it gives only a little.
    private func banded(_ distance: CGFloat, _ id: String, rest: HomeStackLayout.Frames) -> CGFloat {
        let top = rest.tops[id] ?? 0
        return SamMotion.rubberBand(distance, in: -top...max(-top, rest.height - (heights[id] ?? 0) - top))
    }

    /// On a drop the parts already stand in their new places, so only the dropped one still moves.
    private func slideAnimation(_ id: String) -> Animation? {
        guard !reduceMotion else { return nil }
        let slides = if let drag { drag.id != id } else { landing?.id == id && landing?.isMoving == true }
        return slides ? SamMotion.animation(Self.slide) : nil
    }

    private func card(_ id: String, in parts: [HomeStackLayout.Part]) -> some View {
        let index = parts.firstIndex { $0.id == id } ?? 0
        let top = Self.layout.startsCard(index, in: parts), bottom = Self.layout.endsCard(index, in: parts)
        return UnevenRoundedRectangle(topLeadingRadius: top ? Self.cardRadius : 0, bottomLeadingRadius: bottom ? Self.cardRadius : 0,
                                      bottomTrailingRadius: bottom ? Self.cardRadius : 0, topTrailingRadius: top ? Self.cardRadius : 0)
            .fill(SamLinearColor.fillGroup)
            .padding(.top, top ? -Self.layout.rowPadding : 0)
            .padding(.bottom, bottom ? -Self.layout.rowPadding : 0)
    }

    private func lift(_ part: HomePart) -> some View {
        RoundedRectangle(cornerRadius: Self.cardRadius).fill(part.isRow ? SamLinearColor.fillGroup : SamLinearColor.fillShell)
            .shadow(color: SamLinearColor.fillTileShadow, radius: 8, y: 2)
    }

    /// It runs beside the clicks of the part, so a click that slips sideways still reaches its control. Once the part is
    /// lifted, only the drag goes on.
    private func dragGesture(_ id: String, parts: [HomeStackLayout.Part]) -> some Gesture {
        DragGesture(minimumDistance: Self.dragStart, coordinateSpace: .named(space))
            .updating($isPressed) { _, isPressed, _ in isPressed = true }
            .onChanged { value in
                if movesPart == nil { movesPart = HomeOrder.isDrag(value.translation) }
                guard movesPart == true else { return }
                landing = nil
                drag = Drag(id: id, distance: value.translation.height)
            }
            .onEnded { value in
                // A press shorter than one frame never shows in `isPressed`.
                movesPart = nil
                guard drag?.id == id else { return }
                let distance = value.translation.height
                let next = Self.layout.order(parts, heights: heights, dragging: id, by: distance)
                let rest = Self.layout.frames(parts, heights: heights)
                let new = Self.layout.frames(next, heights: heights).tops[id] ?? 0
                drag = nil
                landing = reduceMotion ? nil : Landing(id: id, distance: (rest.tops[id] ?? 0) + banded(distance, id, rest: rest) - new)
                if next != parts { move(next.map(\.id)) }
            }
    }

    private func step(_ index: Int, by step: Int) {
        var ids = parts.map(\.id)
        ids.swapAt(index, index + step)
        move(ids)
    }
}
