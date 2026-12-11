import AppKit
import SamUI
import SwiftUI
import UniformTypeIdentifiers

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
        let targetFrame = display.stripPanelFrame(edge: displayConfig.stripEdge, cardSize: service.config.cardSize)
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
        } else if isHiddenOffEdge != shouldHide || abs(panel.frame.width - targetFrame.width) > 1 || abs(panel.frame.height - targetFrame.height) > 1 {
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
    func cardAppKitFrame(at index: Int, visibleCount: Int, cardSize: StageCardSize) -> CGRect {
        let count = max(1, visibleCount)
        let clamped = min(max(0, index), count - 1)
        let totalHeight = CGFloat(count) * cardSize.cardHeight + CGFloat(max(0, count - 1)) * cardSize.cardSpacing
        let topY = restingFrame.midY + totalHeight / 2
        let cardY = topY - CGFloat(clamped + 1) * cardSize.cardHeight - CGFloat(clamped) * cardSize.cardSpacing
        let cardX = restingFrame.midX - cardSize.cardWidth / 2
        return CGRect(x: cardX, y: cardY, width: cardSize.cardWidth, height: cardSize.cardHeight)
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

    var body: some View {
        let cardSize = service.config.cardSize
        let visibleSets = Array(recentSets.prefix(service.config.maxVisibleSets))
        let overflowSets = recentSets.count > service.config.maxVisibleSets

        VStack(spacing: 0) {
            Spacer(minLength: 0)
            if isDropTarget {
                dropIndicator
            }
            if !visibleSets.isEmpty {
                Group {
                    if overflowSets {
                        ScrollView(.vertical) {
                            cardStack(sets: recentSets, cardSize: cardSize)
                        }
                        .thinScrollIndicators()
                        .frame(maxHeight: CGFloat(service.config.maxVisibleSets) * (cardSize.cardHeight + cardSize.cardSpacing) + 28)
                    } else {
                        cardStack(sets: visibleSets, cardSize: cardSize)
                    }
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 10)
                .background(railBackground)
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
    private var railBackground: some View {
        if service.config.stripBacking == .frostedRail || isDropTarget {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(nsColor: NSColor(white: 0.10, alpha: isDropTarget ? 0.78 : 0.62)))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(
                            isDropTarget ? SamLinearColor.accent.opacity(0.85) : Color.white.opacity(0.14),
                            lineWidth: isDropTarget ? 1.5 : 1
                        )
                )
                .shadow(color: .black.opacity(0.32), radius: 18, y: 8)
        }
    }

    private var dropIndicator: some View {
        Text("Drop to Stage Strip")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule(style: .continuous)
                    .fill(SamLinearColor.accent)
            )
            .padding(.bottom, 8)
    }

    private func cardStack(sets: [StageSet], cardSize: StageCardSize) -> some View {
        VStack(spacing: cardSize.cardSpacing) {
            ForEach(sets) { set in
                StageStripCard(
                    set: set,
                    config: service.config,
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
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
    }
}

private struct StageStripCard: View {
    let set: StageSet
    let config: StageManagerConfig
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
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: set.primaryBundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }

    private var effectiveTiltDegrees: Double {
        let base = config.tiltStyle.degrees
        let signed = (edge == .left) ? base : -base
        return isHovered ? signed * 0.35 : signed
    }

    var body: some View {
        let size = config.cardSize
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        VStack(spacing: 4) {
            ZStack(alignment: edge == .left ? .bottomLeading : .bottomTrailing) {
                cardPreview(size: size)
                    .rotation3DEffect(
                        .degrees(effectiveTiltDegrees),
                        axis: (x: 0, y: 1, z: 0),
                        anchor: edge == .left ? .leading : .trailing,
                        perspective: 0.48
                    )
                    .shadow(
                        color: .black.opacity(isHovered ? 0.48 : 0.34),
                        radius: isHovered ? 14 : 9,
                        x: edge == .left ? 4 : -4,
                        y: isHovered ? 6 : 4
                    )

                if config.showAppBadges {
                    Image(nsImage: appIcon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: size.badgeSize, height: size.badgeSize)
                        .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
                        .offset(x: edge == .left ? -6 : 6, y: 6)
                }

                if config.showWindowCountBadge && set.windowCount > 1 {
                    Text("\(set.windowCount)")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color(nsColor: NSColor(white: 0.14, alpha: 0.92)))
                                .overlay(Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75))
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge == .left ? .topTrailing : .topLeading)
                        .padding(5)
                }

                if isHovered {
                    Button(action: onAddToStage) {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(
                                Circle()
                                    .fill(Color(nsColor: NSColor(white: 0.14, alpha: 0.92)))
                                    .overlay(Circle().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75))
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Add \(set.primaryAppName) to current stage (Shift+Click)")
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge == .left ? .bottomTrailing : .bottomLeading)
                    .padding(6)
                }
            }
            .frame(width: size.cardWidth, height: size.cardHeight)
            .contentShape(Rectangle())
            .onTapGesture(perform: onActivate)

            if config.showTitlesOnHover && isHovered {
                Text(set.primaryTitle)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color(nsColor: NSColor(white: 0.11, alpha: 0.88)))
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                            )
                    )
                    .frame(maxWidth: size.cardWidth + 12)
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

    @ViewBuilder
    private func cardPreview(size: StageCardSize) -> some View {
        ZStack {
            if set.windowCount > 1 && config.stackStyle == .fanned {
                secondaryCardSurface(size: size)
                    .offset(x: edge == .left ? 8 : -8, y: -7)
                    .opacity(0.78)
            } else if set.windowCount > 1 && config.stackStyle == .cascade {
                secondaryCardSurface(size: size)
                    .offset(x: edge == .left ? 10 : -10, y: -10)
                    .opacity(0.84)
            }

            if set.windowCount > 1 && config.stackStyle == .splitGrid, let second = secondaryThumbnail {
                HStack(spacing: 2) {
                    thumbnailOrFallback(image: primaryThumbnail)
                    thumbnailOrFallback(image: second)
                }
                .frame(width: size.cardWidth, height: size.cardHeight)
                .clipShape(RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous))
                .overlay(cardBorder(radius: size.cornerRadius))
            } else {
                thumbnailOrFallback(image: primaryThumbnail)
                    .frame(width: size.cardWidth, height: size.cardHeight)
                    .clipShape(RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous))
                    .overlay(cardBorder(radius: size.cornerRadius))
            }
        }
    }

    private func secondaryCardSurface(size: StageCardSize) -> some View {
        thumbnailOrFallback(image: secondaryThumbnail)
            .frame(width: size.cardWidth - 8, height: size.cardHeight - 8)
            .clipShape(RoundedRectangle(cornerRadius: max(6, size.cornerRadius - 2), style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: max(6, size.cornerRadius - 2), style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
            )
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
                VStack(spacing: 6) {
                    Image(nsImage: appIcon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 34, height: 34)
                    Text(set.primaryAppName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.82))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                }
            }
        }
    }

    private func cardBorder(radius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .strokeBorder(
                isHovered ? Color.white.opacity(0.42) : Color.white.opacity(0.18),
                lineWidth: isHovered ? 1.25 : 0.75
            )
    }
}
