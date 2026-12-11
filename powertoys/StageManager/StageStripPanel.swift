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
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenNone, .stationary, .ignoresCycle]
        animationBehavior = .none
    }
}

/// Manages one display's Stage Strip panel, smooth off-edge auto-hide slide, and card rect lookup.
@MainActor
final class StageStripController {
    let displayID: StageDisplayID
    private var panel: StageStripWindow?
    private var hostView: NSHostingView<AnyView>?
    private(set) var isHiddenOffEdge = false
    private(set) var isPointerHovering = false
    private var restingFrame: CGRect = .zero

    var onHoverChanged: ((Bool) -> Void)?

    init(displayID: StageDisplayID) {
        self.displayID = displayID
    }

    func update(
        display: StageConnectedDisplay,
        displayConfig: StageDisplayConfig,
        service: StageManagerService,
        shouldHide: Bool,
        isDropHighlighted: Bool
    ) {
        let targetFrame = display.stripPanelFrame(
            edge: displayConfig.stripEdge,
            cardSize: service.config.cardSize,
            stripStyle: service.config.stripStyle
        )
        restingFrame = targetFrame

        if panel == nil {
            let newPanel = StageStripWindow(frame: targetFrame)
            let root = AnyView(
                StageStripView(
                    displayID: displayID,
                    service: service,
                    onHoverChanged: { [weak self] hovering in
                        self?.isPointerHovering = hovering
                        self?.onHoverChanged?(hovering)
                    }
                )
                .samAppAppearance()
                .samFocusPolicy()
            )
            let host = NSHostingView(rootView: root)
            host.frame = CGRect(origin: .zero, size: targetFrame.size)
            host.autoresizingMask = [.width, .height]
            newPanel.contentView = host
            panel = newPanel
            hostView = host
        }

        guard let panel else { return }
        if !panel.isVisible {
            panel.setFrame(frameForVisibility(hidden: shouldHide, edge: displayConfig.stripEdge, base: targetFrame), display: false)
            panel.alphaValue = shouldHide ? 0 : 1
            isHiddenOffEdge = shouldHide
            panel.orderFrontRegardless()
        } else if isHiddenOffEdge != shouldHide
            || abs(panel.frame.width - targetFrame.width) > 1
            || abs(panel.frame.height - targetFrame.height) > 1
            || abs(panel.frame.minX - frameForVisibility(hidden: shouldHide, edge: displayConfig.stripEdge, base: targetFrame).minX) > 1 {
            applyVisibility(
                hidden: shouldHide,
                edge: displayConfig.stripEdge,
                base: targetFrame,
                motion: service.config.motionStyle
            )
        }
        panel.ignoresMouseEvents = shouldHide && !isDropHighlighted
    }

    /// Estimates the global AppKit rect of the Nth strip card for exact 3D fly-to-strip targeting.
    func cardAppKitFrame(
        at index: Int,
        visibleCount: Int,
        cardSize: StageCardSize,
        stripStyle: StageStripStyle
    ) -> CGRect {
        let count = max(1, visibleCount)
        let clamped = min(max(0, index), count - 1)
        let dims = stripStyle.effectiveCardSize(base: cardSize)
        let spacing = stripStyle.effectiveSpacing(base: cardSize)
        let labelAllowance: CGFloat = stripStyle.showsPersistentAppLabel ? 16 : 0
        let cellHeight = dims.height + labelAllowance
        let totalHeight = CGFloat(count) * cellHeight + CGFloat(max(0, count - 1)) * spacing
        let topY = restingFrame.midY + totalHeight / 2
        let cardY = topY - CGFloat(clamped + 1) * cellHeight - CGFloat(clamped) * spacing + labelAllowance
        let cardX = restingFrame.midX - dims.width / 2
        return CGRect(x: cardX, y: cardY, width: dims.width, height: dims.height)
    }

    func hideCompletely() {
        panel?.orderOut(nil)
    }

    func tearDown() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
        panel = nil
        hostView = nil
        isHiddenOffEdge = false
        isPointerHovering = false
    }

    private func applyVisibility(hidden: Bool, edge: StageStripEdge, base: CGRect, motion: StageMotionStyle) {
        guard let panel else { return }
        isHiddenOffEdge = hidden
        let target = frameForVisibility(hidden: hidden, edge: edge, base: base)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let duration = reduceMotion ? 0.08 : motion.stripSlideDuration

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = hidden ? 0.0 : 1.0
        }
    }

    private func frameForVisibility(hidden: Bool, edge: StageStripEdge, base: CGRect) -> CGRect {
        guard hidden else { return base }
        let slideOut = base.width + 18
        let offsetX: CGFloat = (edge == .left) ? -slideOut : slideOut
        return base.offsetBy(dx: offsetX, dy: 0)
    }
}

// MARK: - SwiftUI Strip View

private struct StageStripView: View {
    let displayID: StageDisplayID
    @Bindable var service: StageManagerService
    let onHoverChanged: (Bool) -> Void

    @State private var hoveredSetID: UUID?

    private var displayConfig: StageDisplayConfig {
        let name = service.displayTracker.display(for: displayID)?.name ?? "Display"
        return service.config.displayConfig(for: displayID, name: name)
    }

    private var recentSets: [StageSet] {
        service.recentSets(for: displayID)
    }

    private var isDropTarget: Bool {
        service.dropHighlightedDisplayID == displayID
    }

    private var effectiveMaxSets: Int {
        if service.config.stripStyle == .compactStrip {
            return max(service.config.maxVisibleSets, 7)
        }
        return service.config.maxVisibleSets
    }

    var body: some View {
        let cardSize = service.config.cardSize
        let stripStyle = service.config.stripStyle
        let dims = stripStyle.effectiveCardSize(base: cardSize)
        let spacing = stripStyle.effectiveSpacing(base: cardSize)
        let visibleSets = Array(recentSets.prefix(effectiveMaxSets))
        let overflowSets = recentSets.count > effectiveMaxSets

        VStack(spacing: 0) {
            Spacer(minLength: 0)
            if isDropTarget {
                dropIndicator
            }
            if !visibleSets.isEmpty {
                Group {
                    if overflowSets {
                        ScrollView(.vertical) {
                            cardStack(sets: recentSets, dims: dims, spacing: spacing)
                        }
                        .thinScrollIndicators()
                        .frame(maxHeight: CGFloat(effectiveMaxSets) * (dims.height + spacing + (stripStyle.showsPersistentAppLabel ? 16 : 0)) + 20)
                    } else {
                        cardStack(sets: visibleSets, dims: dims, spacing: spacing)
                    }
                }
                .padding(.vertical, stripStyle.showsBackingRail ? 8 : 6)
                .padding(.horizontal, stripStyle.showsBackingRail ? 7 : 6)
                .background(railBackground(style: stripStyle))
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            onHoverChanged(hovering)
        }
        .animation(
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeOut(duration: 0.16),
            value: recentSets.map(\.id)
        )
    }

    @ViewBuilder
    private func railBackground(style: StageStripStyle) -> some View {
        if style.showsBackingRail || isDropTarget {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: NSColor(white: 0.10, alpha: isDropTarget ? 0.88 : 0.84)))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(
                            isDropTarget ? SamLinearColor.accent.opacity(0.9) : Color.white.opacity(0.14),
                            lineWidth: isDropTarget ? 1.5 : 1
                        )
                )
                .shadow(color: .black.opacity(0.36), radius: 16, y: 6)
        }
    }

    private var dropIndicator: some View {
        Text("Drop to Stage Strip")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(SamLinearColor.accent)
            )
            .padding(.bottom, 6)
    }

    private func cardStack(sets: [StageSet], dims: CGSize, spacing: CGFloat) -> some View {
        VStack(spacing: spacing) {
            ForEach(sets) { set in
                StageStripCard(
                    set: set,
                    config: service.config,
                    cardDims: dims,
                    edge: displayConfig.stripEdge,
                    thumbnails: service.thumbnails,
                    isHovered: hoveredSetID == set.id,
                    onActivate: {
                        let shiftHeld = NSEvent.modifierFlags.contains(.shift)
                        if shiftHeld {
                            service.addSetToCurrentStage(setID: set.id, on: displayID)
                        } else {
                            service.activateSet(setID: set.id, on: displayID)
                        }
                    },
                    onAddToStage: {
                        service.addSetToCurrentStage(setID: set.id, on: displayID)
                    },
                    onPinApp: {
                        service.pinBundleID(set.primaryBundleID)
                    },
                    onExcludeApp: {
                        service.excludeBundleID(set.primaryBundleID)
                    }
                )
                .onHover { isOver in
                    hoveredSetID = isOver ? set.id : (hoveredSetID == set.id ? nil : hoveredSetID)
                    if isOver {
                        service.refreshThumbnailsOnHover(for: set)
                    }
                }
            }
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 4)
    }
}

private struct StageStripCard: View {
    let set: StageSet
    let config: StageManagerConfig
    let cardDims: CGSize
    let edge: StageStripEdge
    let thumbnails: StageThumbnailStore
    let isHovered: Bool
    let onActivate: () -> Void
    let onAddToStage: () -> Void
    let onPinApp: () -> Void
    let onExcludeApp: () -> Void

    private var primaryThumbnail: NSImage? {
        _ = thumbnails.revision
        guard let firstID = set.windowIDs.first else { return nil }
        return thumbnails.image(for: firstID)
    }

    private var secondaryThumbnail: NSImage? {
        _ = thumbnails.revision
        guard set.windowIDs.count > 1 else { return nil }
        return thumbnails.image(for: set.windowIDs[1])
    }

    private var appIcon: NSImage {
        StageAppIconCache.icon(for: set.primaryBundleID)
    }

    private var effectiveTiltDegrees: Double {
        if config.stripStyle.forcesFlatTilt { return 0 }
        let base = config.tiltStyle.degrees
        let styleMultiplier: Double = switch config.stripStyle {
        case .nativeFloating: 1.0
        case .compactRail: 0.45
        case .flatMinimal: 0.0
        case .compactStrip: 0.85
        }
        let signed = (edge == .left ? 1.0 : -1.0) * base * styleMultiplier
        // Native Stage Manager straightens on hover (and Cascade flattens cleanly).
        if isHovered { return config.stackStyle == .fanned ? 0 : signed * 0.15 }
        return signed
    }

    private var badgeSize: CGFloat {
        config.stripStyle.effectiveBadgeSize(base: config.cardSize)
    }

    private var cornerRadius: CGFloat {
        config.stripStyle == .compactStrip || config.stripStyle == .compactRail
            ? max(6, config.cardSize.cornerRadius - 2)
            : config.cardSize.cornerRadius
    }

    var body: some View {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        VStack(spacing: config.stripStyle.showsPersistentAppLabel ? 3 : 4) {
            ZStack(alignment: edge == .left ? .bottomLeading : .bottomTrailing) {
                cardPreview
                    .rotation3DEffect(
                        .degrees(effectiveTiltDegrees),
                        axis: (x: 0, y: 1, z: 0),
                        anchor: edge == .left ? .leading : .trailing,
                        perspective: 0.48
                    )
                    .shadow(
                        color: .black.opacity(isHovered ? 0.50 : 0.34),
                        radius: isHovered ? 14 : 8,
                        x: edge == .left ? 4 : -4,
                        y: isHovered ? 6 : 4
                    )

                if config.showAppBadges {
                    Image(nsImage: appIcon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: badgeSize, height: badgeSize)
                        .shadow(color: .black.opacity(0.35), radius: 3, y: 2)
                        .offset(
                            x: config.stripStyle == .flatMinimal ? (edge == .left ? 4 : -4) : (edge == .left ? -5 : 5),
                            y: config.stripStyle == .flatMinimal ? -4 : 5
                        )
                }

                if config.showWindowCountBadge && set.windowCount > 1 {
                    Text("\(set.windowCount)")
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color(nsColor: NSColor(white: 0.13, alpha: 0.94)))
                                .overlay(Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75))
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge == .left ? .topTrailing : .topLeading)
                        .padding(4)
                }

                if isHovered {
                    Button(action: onAddToStage) {
                        Image(systemName: "plus")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 20, height: 20)
                            .background(
                                Circle()
                                    .fill(Color(nsColor: NSColor(white: 0.14, alpha: 0.94)))
                                    .overlay(Circle().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75))
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Add \(set.primaryAppName) to current stage (Shift+Click)")
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge == .left ? .bottomTrailing : .bottomLeading)
                    .padding(5)
                }
            }
            .frame(width: cardDims.width, height: cardDims.height)
            .contentShape(Rectangle())
            .onTapGesture(perform: onActivate)

            if config.stripStyle.showsPersistentAppLabel {
                Text(set.primaryAppName)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(isHovered ? 0.98 : 0.76))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: cardDims.width)
            } else if config.showTitlesOnHover && isHovered {
                hoverPill
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isHovered)
        .contextMenu {
            Button("Switch to \(set.primaryAppName)") { onActivate() }
            Button("Add to Current Stage") { onAddToStage() }
            Divider()
            Button("Pin \(set.primaryAppName) (Always Visible)") { onPinApp() }
            Button("Exclude \(set.primaryAppName) from Stage Manager") { onExcludeApp() }
        }
    }

    private var hoverPill: some View {
        let label = config.stackStyle == .cascade && set.windowCount > 1
            ? "\(set.primaryAppName) · \(set.windowCount)"
            : set.primaryTitle
        return Text(label)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.white)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(nsColor: NSColor(white: 0.11, alpha: 0.92)))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
                    )
            )
            .frame(maxWidth: cardDims.width + 10)
    }

    private var cardPreview: some View {
        let backOffsetX: CGFloat
        let backOffsetY: CGFloat
        switch config.stackStyle {
        case .fanned:
            // Fanned at rest; straightens & aligns cleanly on hover like macOS Stage Manager.
            let spread: CGFloat = isHovered ? 4 : 8
            backOffsetX = (edge == .left ? spread : -spread)
            backOffsetY = isHovered ? -4 : -7
        case .cascade:
            // Deck offset at rest; spreads slightly wider on hover so both windows peek clearly.
            let spread: CGFloat = isHovered ? 12 : 8
            backOffsetX = (edge == .left ? spread : -spread)
            backOffsetY = isHovered ? -11 : -8
        }

        return ZStack {
            if set.windowCount > 1 {
                thumbnailOrFallback(image: secondaryThumbnail)
                    .frame(width: cardDims.width - 8, height: cardDims.height - 8)
                    .clipShape(RoundedRectangle(cornerRadius: max(5, cornerRadius - 2), style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: max(5, cornerRadius - 2), style: .continuous)
                            .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
                    )
                    .offset(x: backOffsetX, y: backOffsetY)
                    .opacity(isHovered ? 0.90 : 0.78)
            }

            thumbnailOrFallback(image: primaryThumbnail)
                .frame(width: cardDims.width, height: cardDims.height)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            isHovered ? Color.white.opacity(0.42) : Color.white.opacity(0.18),
                            lineWidth: isHovered ? 1.25 : 0.75
                        )
                )
        }
    }

    @ViewBuilder
    private func thumbnailOrFallback(image: NSImage?) -> some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                Color(nsColor: NSColor(white: 0.16, alpha: 0.96))
                VStack(spacing: 5) {
                    Image(nsImage: appIcon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 28, height: 28)
                    Text(set.primaryAppName)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.84))
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                }
            }
        }
    }
}
