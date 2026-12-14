import AppKit
import SamUI
import SwiftUI
import UniformTypeIdentifiers

/// Cached bundle icon lookup so SwiftUI strip and tray bodies never hit LaunchServices on every render.
@MainActor
enum StageAppIconCache {
    private static var icons: [String: NSImage] = [:]
    private static let fallback = NSWorkspace.shared.icon(for: .applicationBundle)

    static func icon(for bundleID: String) -> NSImage {
        if let cached = icons[bundleID] { return cached }
        let resolved: NSImage
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            resolved = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            resolved = fallback
        }
        if icons.count > 128 { icons.removeAll(keepingCapacity: true) }
        icons[bundleID] = resolved
        return resolved
    }
}

/// Non-activating borderless floating panel for one managed display's Stage Strip.
/// Never steals focus, never shows in Cmd+Tab, follows desktop Spaces, hides in full-screen.
final class StageStripWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(frame: CGRect) {
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        level = Self.restingLevel
        collectionBehavior = [.canJoinAllSpaces, .fullScreenNone, .stationary, .ignoresCycle]
        animationBehavior = .none
    }

    /// Like macOS, the strip sits behind app windows, above the desktop; the edge reveal brings it to the front.
    static let restingLevel = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
}

/// Manages one display's Stage Strip panel, its off-edge auto-hide slide, and card rect lookup.
@MainActor
final class StageStripController {
    let displayID: StageDisplayID
    private var panel: StageStripWindow?
    private var hostView: NSHostingView<AnyView>?
    private(set) var isHiddenOffEdge = false
    private(set) var isPointerHovering = false
    private(set) var restingFrame: CGRect = .zero
    private var cardFrames: [UUID: CGRect] = [:]
    private var isFadingOut = false

    var onHoverChanged: ((Bool) -> Void)?

    init(displayID: StageDisplayID) {
        self.displayID = displayID
    }

    func update(
        display: StageConnectedDisplay,
        displayConfig: StageDisplayConfig,
        service: StageManagerService,
        shouldHide: Bool,
        isRaised: Bool,
        isDropHighlighted: Bool,
        takesClicks: Bool
    ) {
        let targetFrame = display.stripPanelFrame(edge: displayConfig.stripEdge, cardWidth: service.stripCardWidth)
        restingFrame = targetFrame

        if panel == nil {
            let newPanel = StageStripWindow(frame: targetFrame)
            let root = AnyView(
                StageStripView(
                    displayID: displayID,
                    service: service,
                    onCardFrame: { [weak self] id, frame in self?.cardFrames[id] = frame },
                    onHoverChanged: { [weak self] hovering in
                        self?.isPointerHovering = hovering
                        self?.onHoverChanged?(hovering)
                    }
                )
                .samAppAppearance()
                .samFocusPolicy()
            )
            let host = NSHostingView(rootView: root)
            // Turned cards are wider flat than the strip; their size must never push back on the panel's frame.
            host.sizingOptions = []
            host.frame = CGRect(origin: .zero, size: targetFrame.size)
            host.autoresizingMask = [.width, .height]
            newPanel.contentView = host
            panel = newPanel
            hostView = host
        }

        guard let panel else { return }
        let level = isRaised ? NSWindow.Level.floating : StageStripWindow.restingLevel
        if panel.level != level { panel.level = level }
        let placed = frameForVisibility(hidden: shouldHide, edge: displayConfig.stripEdge, base: targetFrame)
        if !panel.isVisible || isFadingOut {
            if panel.isVisible {
                panel.setFrame(placed, display: true)
            } else {
                panel.setFrame(placed, display: false)
                panel.alphaValue = 0
                panel.orderFrontRegardless()
            }
            isFadingOut = false
            isHiddenOffEdge = shouldHide
            if !shouldHide { fade(to: 1) }
        } else if isHiddenOffEdge != shouldHide {
            applyVisibility(hidden: shouldHide, target: placed)
        } else if !panel.frame.equalTo(placed) {
            // A width drag or display change follows at once; only the auto-hide slide animates.
            panel.setFrame(placed, display: true)
        }
        panel.ignoresMouseEvents = !isDropHighlighted && (shouldHide || !takesClicks)
    }

    /// Runs the pending SwiftUI update now, so a card shown this turn is in the same commit as the copy leaving.
    func drawNow() {
        hostView?.layoutSubtreeIfNeeded()
        hostView?.displayIfNeeded()
    }

    /// The strip's card rows: its full width over the card stack and the scroll view's padding. Only there does the
    /// strip take clicks and hold its edge reveal; the column above and below lets clicks through to the desktop.
    static func cardRowsFrame(in strip: CGRect, visibleCount: Int, cardWidth: CGFloat) -> CGRect {
        guard visibleCount > 0 else { return .null }
        let spacing = StageStripLook.spacing(cardWidth: cardWidth)
        let rowHeight = StageStripLook.cardSize(width: cardWidth).height + spacing
        let height = min(strip.height, CGFloat(visibleCount) * rowHeight + spacing)
        return CGRect(x: strip.minX, y: strip.midY - height / 2, width: strip.width, height: height)
    }

    /// SwiftUI reports the actual hit areas in strip coordinates, including the scroll offset.
    func card(at point: CGPoint) -> UUID? {
        let local = CGPoint(x: point.x - restingFrame.minX, y: restingFrame.maxY - point.y)
        return cardFrames.first { $0.value.contains(local) }?.key
    }

    /// The global AppKit rect of the Nth strip card, where a window flies to or from.
    func cardAppKitFrame(at index: Int, visibleCount: Int, cardWidth: CGFloat, edge: StageStripEdge) -> CGRect {
        let count = max(1, visibleCount)
        let clamped = min(max(0, index), count - 1)
        let size = StageStripLook.cardSize(width: cardWidth)
        let spacing = StageStripLook.spacing(cardWidth: cardWidth)
        let totalHeight = CGFloat(count) * size.height + CGFloat(count - 1) * spacing
        let topY = restingFrame.midY + totalHeight / 2
        let cardY = topY - CGFloat(clamped + 1) * size.height - CGFloat(clamped) * spacing
        let cardX = edge == .left ? restingFrame.minX + StageStripLook.outerPadding
                                  : restingFrame.maxX - StageStripLook.outerPadding - size.width
        return CGRect(x: cardX, y: cardY, width: size.width, height: size.height)
    }

    /// Fades the strip out, then takes it off screen; a show during the fade cancels it.
    func hideCompletely() {
        guard let panel, panel.isVisible, !isFadingOut else { return }
        isFadingOut = true
        fade(to: 0) { [weak self] in
            guard let self, self.isFadingOut else { return }
            self.isFadingOut = false
            self.panel?.orderOut(nil)
        }
    }

    private func fade(to alpha: CGFloat, then completion: (@MainActor () -> Void)? = nil) {
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = SamMotion.reducesMotion ? StageStripLook.reducedFlyDuration : StageStripLook.stripSlideDuration
            ctx.timingFunction = alpha > 0 ? SamMotion.easeOutTiming : SamMotion.easeInTiming
            panel.animator().alphaValue = alpha
        }, completionHandler: {
            Task { @MainActor in completion?() }
        })
    }

    func tearDown() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
        panel = nil
        hostView = nil
        isHiddenOffEdge = false
        isPointerHovering = false
        isFadingOut = false
    }

    private func applyVisibility(hidden: Bool, target: CGRect) {
        guard let panel else { return }
        isHiddenOffEdge = hidden
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = SamMotion.reducesMotion ? StageStripLook.reducedFlyDuration : StageStripLook.stripSlideDuration
            ctx.timingFunction = hidden ? SamMotion.easeInTiming : SamMotion.easeOutTiming
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = hidden ? 0.0 : 1.0
        }
    }

    private func frameForVisibility(hidden: Bool, edge: StageStripEdge, base: CGRect) -> CGRect {
        guard hidden else { return base }
        let slideOut = base.width + StageStripLook.screenInset * 3
        return base.offsetBy(dx: edge == .left ? -slideOut : slideOut, dy: 0)
    }
}

// MARK: - SwiftUI Strip View

private struct StageStripView: View {
    let displayID: StageDisplayID
    @Bindable var service: StageManagerService
    let onCardFrame: (UUID, CGRect?) -> Void
    let onHoverChanged: (Bool) -> Void

    @State private var hoveredSetID: UUID?

    private var edge: StageStripEdge {
        let name = service.displayTracker.display(for: displayID)?.name ?? "Display"
        return service.config.displayConfig(for: displayID, name: name).stripEdge
    }

    private var recentSets: [StageSet] {
        service.recentSets(for: displayID)
    }

    private var isDropTarget: Bool {
        service.dropHighlightedDisplayID == displayID
    }

    var body: some View {
        let cardWidth = service.stripCardWidth
        let size = StageStripLook.cardSize(width: cardWidth)
        let spacing = StageStripLook.spacing(cardWidth: cardWidth)
        let maxSets = service.config.maxVisibleSets

        VStack(spacing: 0) {
            Spacer(minLength: 0)
            if !recentSets.isEmpty || isDropTarget {
                Group {
                    if recentSets.count > maxSets {
                        ScrollView(.vertical) {
                            cardStack(sets: recentSets, size: size, spacing: spacing)
                        }
                        .thinScrollIndicators()
                        .frame(maxHeight: CGFloat(maxSets) * (size.height + spacing) + spacing)
                    } else {
                        cardStack(sets: recentSets, size: size, spacing: spacing)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(edge == .left ? .leading : .trailing, StageStripLook.outerPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge == .left ? .leading : .trailing)
        .coordinateSpace(.named(StageStripLook.cameraSpace))
        .contentShape(Rectangle())
        .overlay(alignment: edge == .left ? .trailing : .leading) {
            StageStripResizeHandle(edge: edge, service: service)
        }
        .onHover { hovering in
            if !hovering { hoveredSetID = nil }
            onHoverChanged(hovering)
        }
        .onChange(of: isDropTarget) { _, dragging in
            if dragging { hoveredSetID = nil }
        }
        // A clicked card leaves the strip without a hover exit; left set, it came back later still grown and in
        // full color, and its landing copy (flown to the plain pose) swapped for a bigger card.
        .onChange(of: recentSets.map(\.id)) { _, ids in
            if let hovered = hoveredSetID, !ids.contains(hovered) { hoveredSetID = nil }
        }
        // A switch swaps two cards in place under the flying copies; only a set opening or closing slides the list.
        .animation(SamMotion.reducesMotion || service.isTransitioning
                   ? nil : .spring(duration: StageStripLook.reorderDuration, bounce: 0),
                   value: recentSets.map(\.id))
    }

    private func cardStack(sets: [StageSet], size: CGSize, spacing: CGFloat) -> some View {
        VStack(alignment: edge == .left ? .leading : .trailing, spacing: spacing) {
            ForEach(sets) { set in
                StageStripCard(
                    set: set,
                    cardSize: size,
                    edge: edge,
                    thumbnails: service.thumbnails,
                    // The copy lands in the plain pose; a card grown under a resting pointer would pop.
                    isHovered: (isDropTarget ? service.dropHighlightedSetID : hoveredSetID) == set.id
                        && service.landingSetID != set.id,
                    isLanding: service.landingSetID == set.id,
                    style: service.config.stripStyle,
                    onActivate: {
                        if NSEvent.modifierFlags.contains(.shift) {
                            service.addSetToCurrentStage(setID: set.id, on: displayID)
                        } else {
                            service.activateSet(setID: set.id, on: displayID)
                        }
                    },
                    onAddToStage: { service.addSetToCurrentStage(setID: set.id, on: displayID) },
                    onPinApp: { service.pinBundleID(set.primaryBundleID) },
                    onExcludeApp: { service.excludeBundleID(set.primaryBundleID) }
                )
                .onGeometryChange(for: CGRect.self) { proxy in
                    let frame = proxy.frame(in: .named(StageStripLook.cameraSpace))
                    guard let clip = proxy.bounds(of: .scrollView) else { return frame }
                    return frame.intersection(clip.offsetBy(dx: frame.minX, dy: frame.minY))
                } action: { onCardFrame(set.id, $0) }
                .onDisappear { onCardFrame(set.id, nil) }
                .simultaneousGesture(DragGesture(coordinateSpace: .named(StageStripLook.cameraSpace)).onEnded { drag in
                    service.dropCard(set.id, on: displayID, at: drag.location)
                })
                .onHover { isOver in
                    guard !isDropTarget else { return }
                    hoveredSetID = isOver ? set.id : (hoveredSetID == set.id ? nil : hoveredSetID)
                    if isOver { service.refreshThumbnailsOnHover(for: set) }
                }
            }
        }
        .padding(.vertical, spacing / 2)
    }
}

/// The strip's inner edge: drag it to make the window sets smaller or larger.
private struct StageStripResizeHandle: View {
    let edge: StageStripEdge
    let service: StageManagerService
    @State private var dragStart: (mouseX: CGFloat, width: CGFloat)?
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Color.clear
            .frame(width: StageStripLook.resizeHandleWidth)
            .frame(maxHeight: .infinity)
            .overlay {
                Capsule()
                    .fill(SamLinearColor.quietKnob)
                    .shadow(color: SamLinearColor.quietKnobShadow, radius: 2, y: 1)
                    .frame(width: StageStripLook.grabberSize.width, height: StageStripLook.grabberSize.height)
                    .opacity(isHovered || dragStart != nil ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: StageStripLook.hoverDuration), value: isHovered || dragStart != nil)
            }
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .pointerStyle(.columnResize)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { _ in
                        // Screen coordinates: the panel moves under the pointer while a right-edge strip widens.
                        let mouseX = NSEvent.mouseLocation.x
                        let start = dragStart ?? (mouseX, service.stripCardWidth)
                        dragStart = start
                        let delta = (mouseX - start.mouseX) * (edge == .left ? 1 : -1)
                        service.resizeStrip(cardWidth: start.width + delta * StageStripLook.cardWidthPerStripPoint(),
                                            commit: false)
                    }
                    .onEnded { _ in
                        dragStart = nil
                        service.resizeStrip(cardWidth: service.stripCardWidth, commit: true)
                    }
            )
            .help("Drag to resize the strip")
    }
}

/// One window set, drawn like macOS Stage Manager: the windows lean in toward the screen with a soft shadow,
/// the app icon hangs off the outer bottom corner, and hover grows the set a little and brings back full color, like macOS.
private struct StageStripCard: View {
    let set: StageSet
    let cardSize: CGSize
    let edge: StageStripEdge
    let thumbnails: StageThumbnailStore
    let isHovered: Bool
    /// Its window is still flying in; the card shows the moment it lands.
    let isLanding: Bool
    let style: StageStripStyle
    let onActivate: () -> Void
    let onAddToStage: () -> Void
    let onPinApp: () -> Void
    let onExcludeApp: () -> Void

    private var sign: Double { edge == .left ? 1 : -1 }
    private var cornerRadius: CGFloat { StageStripLook.cornerRadius(cardWidth: cardSize.width) }
    private var badgeSize: CGFloat { StageStripLook.badgeSize(cardWidth: cardSize.width) }
    private var appIcon: NSImage { StageAppIconCache.icon(for: set.primaryBundleID) }

    private func thumbnail(_ index: Int) -> NSImage? {
        _ = thumbnails.revision
        guard set.windowIDs.indices.contains(index) else { return nil }
        return thumbnails.image(for: set.windowIDs[index])
    }

    var body: some View {
        StageSwitchMeter.cardDraws += 1
        return ZStack(alignment: edge == .left ? .bottomLeading : .bottomTrailing) {
            windowStack
                .contrast(style.contrast(hovered: isHovered))
                .shadow(color: .black.opacity(Double(isHovered ? StageStripLook.hoverShadowOpacity : StageStripLook.shadowOpacity)),
                        radius: isHovered ? StageStripLook.hoverShadowRadius : StageStripLook.shadowRadius,
                        y: isHovered ? StageStripLook.hoverShadowDrop : StageStripLook.shadowDrop)

            Image(nsImage: appIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: badgeSize, height: badgeSize)
                .shadow(color: .black.opacity(0.3), radius: 3, y: 2)
                .offset(x: sign * -badgeSize / 4, y: badgeSize / 4)
        }
        .frame(width: cardSize.width, height: cardSize.height)
        .scaleEffect(isHovered ? style.hoverScale : 1, anchor: edge == .left ? .leading : .trailing)
        .opacity(isLanding ? 0 : 1)
        .transaction(value: isLanding) { $0.animation = nil }
        // Laid out at its turned width: at its flat width the strip content is wider than the panel, and the window
        // grows to fit it (220 pt cards made a 237 pt strip, not 229 pt). This is also its hover and click area.
        .frame(width: hitWidth, alignment: edge == .left ? .leading : .trailing)
        .contentShape(Rectangle())
        .onTapGesture(perform: onActivate)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(set.primaryAppName)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Add to Current Stage", onAddToStage)
        .animation(SamMotion.reducesMotion ? nil : .spring(duration: StageStripLook.hoverDuration, bounce: 0), value: isHovered)
        .contextMenu {
            Button("Switch to \(set.primaryAppName)") { onActivate() }
            Button("Add to Current Stage") { onAddToStage() }
            Divider()
            Button("Pin \(set.primaryAppName) (Always Visible)") { onPinApp() }
            Button("Exclude \(set.primaryAppName) from Window Control") { onExcludeApp() }
        }
    }

    private var backCount: Int { min(set.windowCount, StageStripLook.maxStackedWindows) - 1 }

    /// A wide window that overflows its slot still hovers and clicks along its whole reach, up to the resize edge.
    private var hitWidth: CGFloat {
        StageStripLook.cardHitWidth(flatWidths: (0...max(0, backCount)).map { fittedSize(thumbnail($0)).width },
                                    cardWidth: cardSize.width, style: style)
    }

    private func fittedSize(_ image: NSImage?) -> CGSize {
        let windowSize = image?.size ?? CGSize(width: StageStripLook.placeholderWindowAspect, height: 1)
        return StageStripLook.windowFrame(inSlot: CGRect(origin: .zero, size: cardSize), windowSize: windowSize, edge: edge).size
    }

    private var windowStack: some View {
        let shift = style.backShift(hovered: isHovered)
        return ZStack {
            // Every window shares the outer bottom corner; back ones step toward the screen and up, so none sticks out.
            ForEach(Array(stride(from: backCount, through: 1, by: -1)), id: \.self) { depth in
                windowImage(thumbnail(depth))
                    .colorMultiply(Color(white: pow(StageStripLook.backWindowColor, Double(depth))))
                    .blur(radius: StageStripLook.backWindowBlur)
                    .scaleEffect(pow(StageStripLook.backWindowScale, CGFloat(depth)), anchor: windowAnchor)
                    .offset(x: sign * shift * CGFloat(depth), y: -shift * StageStripLook.backWindowLift * CGFloat(depth))
            }
            windowImage(thumbnail(0))
        }
        .frame(width: cardSize.width, height: cardSize.height)
    }

    /// Windows sit on the slot's outer bottom corner, so the app icon always hangs off the window itself.
    private var windowAlignment: Alignment { edge == .left ? .bottomLeading : .bottomTrailing }
    private var windowAnchor: UnitPoint { edge == .left ? .bottomLeading : .bottomTrailing }

    /// Shows the window at the slot's height and its own shape, never cropped or stretched; a wide window overflows
    /// the slot toward the screen. It turns about its outer edge toward the strip's one camera at the strip's middle.
    private func windowImage(_ image: NSImage?) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let fitted = fittedSize(image)
        let degrees = sign * style.tilt(hovered: isHovered)
        let anchorX: CGFloat = edge == .left ? 0 : 1
        // SwiftUI sets the camera from the larger side; scaled to the slot width, as the flight copy does.
        let perspective = StageStripLook.perspective * max(fitted.width, fitted.height) / max(1, cardSize.width)
        return Group {
            if let image {
                Image(nsImage: image).resizable()
            } else {
                ZStack {
                    SamLinearColor.window
                    Image(nsImage: appIcon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: badgeSize, height: badgeSize)
                }
            }
        }
        .frame(width: fitted.width, height: fitted.height)
        .clipShape(shape)
        .visualEffect { content, proxy in
            // The strip's bounds in this window's own space, after the hover grow and back-window shifts around it.
            let stripMidY = proxy.bounds(of: .named(StageStripLook.cameraSpace))?.midY ?? proxy.size.height / 2
            let anchorY = StageStripLook.cameraAnchorY(windowMinY: 0, windowHeight: proxy.size.height, cameraY: stripMidY)
            return content.rotation3DEffect(.degrees(degrees), axis: (x: 0, y: 1, z: 0),
                                            anchor: UnitPoint(x: anchorX, y: anchorY), perspective: perspective)
        }
        .frame(width: cardSize.width, height: cardSize.height, alignment: windowAlignment)
    }
}
