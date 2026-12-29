import SamUI
import SwiftUI

/// What the drop-down knows and shows. The panel never takes the keyboard, so its keys come through the presenter.
@Observable
@MainActor
final class PlacementMenuSession {
    let modes: [MenuBarDisplayMode]
    let desk: MenuBarDesk
    var mode: MenuBarDisplayMode
    /// The row under the pointer or picked with the arrow keys. The picture shows this place.
    var highlighted: MenuBarDisplayMode?
    @ObservationIgnored var pick: (MenuBarDisplayMode) -> Void = { _ in }
    @ObservationIgnored private var leaving: Task<Void, Never>?

    init(modes: [MenuBarDisplayMode], mode: MenuBarDisplayMode, desk: MenuBarDesk) {
        self.modes = modes
        self.mode = mode
        self.desk = desk
    }

    var shown: MenuBarDisplayMode { highlighted ?? mode }

    func hover(_ row: MenuBarDisplayMode, _ isInside: Bool) {
        leaving?.cancel()
        if isInside { highlighted = row; return }
        // Waits a moment, so the picture does not jump back while the pointer moves between two rows. Only the row
        // that the pointer left loses its highlight: the arrow keys or the next row may have moved it since.
        leaving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(140))
            if !Task.isCancelled, self?.highlighted == row { self?.highlighted = nil }
        }
    }

    func move(_ step: Int) {
        leaving?.cancel()
        guard let index = modes.firstIndex(of: shown) else { highlighted = modes.first; return }
        highlighted = modes[(index + step + modes.count) % modes.count]
    }
}

@Observable
@MainActor
final class PlacementMenuPresenter {
    private(set) var isOpen = false
    @ObservationIgnored private var panel: PlacementPanel?
    @ObservationIgnored private var session: PlacementMenuSession?
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var closing: Task<Void, Never>?

    func toggle(under anchor: PlacementAnchor, trailing: CGFloat, modes: [MenuBarDisplayMode], mode: MenuBarDisplayMode, desk: MenuBarDesk,
                onPick: @escaping (MenuBarDisplayMode) -> Void) {
        if isOpen { return close() }
        guard let window = anchor.view?.window, let rect = anchor.screenRect else { return }
        let session = PlacementMenuSession(modes: modes, mode: mode, desk: desk)
        session.pick = { [weak self, weak session] picked in
            guard let self, let session else { return }
            let isNew = picked != session.mode
            session.mode = picked
            onPick(picked)
            // The picture shows the new place before the list goes.
            self.closing?.cancel()
            self.closing = Task { [weak self] in
                if isNew { try? await Task.sleep(for: .milliseconds(700)) }
                if !Task.isCancelled { self?.close() }
            }
        }
        let host = NSHostingView(rootView: PlacementMenuView(session: session).samFocusPolicy())
        host.frame.size = CGSize(width: PlacementMenuView.width, height: PlacementMenuView.height(rows: modes.count))
        let panel = PlacementPanel(host, over: window)
        let end = PlacementPanel.origin(size: host.frame.size, under: rect, trailing: trailing, on: window.screen)
        self.panel = panel
        self.session = session
        isOpen = true
        watch(window, anchor)

        // Fade and settle: from the edge of the button 5 points down, with a soft stop. Reduce Motion only fades.
        let moves = !SamMotion.reducesMotion
        panel.setFrameOrigin(CGPoint(x: end.x, y: end.y + (moves ? PlacementMetrics.gap : 0)))
        panel.alphaValue = 0
        window.addChildWindow(panel, ordered: .above)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.08
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
            panel.animator().setFrame(CGRect(origin: end, size: host.frame.size), display: true)
        } completionHandler: { MainActor.assumeIsolated { panel.invalidateShadow() } }
    }

    func close(animated: Bool = true) {
        closing?.cancel()
        closing = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        session = nil
        if isOpen { isOpen = false }
        guard let panel else { return }
        self.panel = nil
        // While it fades, the pointer already belongs to what is under it.
        panel.ignoresMouseEvents = true
        let remove = {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            panel.contentView = nil
        }
        guard animated else { return remove() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.1
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0
        } completionHandler: { MainActor.assumeIsolated(remove) }
    }

    /// True when the list used the key.
    func handle(keyCode: UInt16) -> Bool {
        guard let session else { return false }
        switch keyCode {
        case 125: session.move(1)
        case 126: session.move(-1)
        case 36, 76: session.pick(session.shown)
        case 53: close()
        default: return false
        }
        return true
    }

    private func watch(_ window: NSWindow, _ anchor: PlacementAnchor) {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        monitors = [
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
                let isPlain = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
                guard isPlain, event.window === window, self?.handle(keyCode: event.keyCode) == true else { return event }
                return nil
            },
            NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self, weak anchor] event in
                guard let self, event.window !== self.panel else { return event }
                // The button itself closes the list with its own click.
                if let view = anchor?.view, event.window === view.window, view.bounds.contains(view.convert(event.locationInWindow, from: nil)) { return event }
                self.close()
                return event
            },
            NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in self?.close() },
        ].compactMap { $0 }
        let center = NotificationCenter.default
        observers = [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.willCloseNotification, NSWindow.didResignKeyNotification].map {
            center.addObserver(forName: $0, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.close() } }
        } + [center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }]
    }
}

/// The drop-down: one picture of the desktop, and under it the places to pick from.
struct PlacementMenuView: View {
    static let width: CGFloat = 380
    private static let padding: CGFloat = 6, pictureHeight: CGFloat = 198, rowHeight: CGFloat = 32
    static func height(rows: Int) -> CGFloat { 3 * padding + pictureHeight + CGFloat(rows) * rowHeight }

    @Bindable var session: PlacementMenuSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(spacing: Self.padding) {
            MenuBarDeskView(desk: session.desk, mode: session.shown)
                .frame(width: Self.width - 2 * Self.padding, height: Self.pictureHeight)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(PlacementPaint.pictureLine, lineWidth: 0.5) }
                .accessibilityHidden(true)
            rows
        }
        .padding(Self.padding)
        .background(PlacementPaint.menu, in: shape)
        .overlay { shape.strokeBorder(PlacementPaint.menuRing, lineWidth: 0.5) }
        .clipShape(shape)
        .accessibilityElement(children: .contain).accessibilityLabel("Menu bar icon")
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(session.modes) { row in
                let isPicked = row == session.mode
                Button { session.pick(row) } label: {
                    HStack(spacing: 12) {
                        Text(row.title).fontWeight(.medium).frame(width: 66, alignment: .leading)
                        Text(row.detail).foregroundStyle(PlacementPaint.detail)
                        Spacer(minLength: 0)
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).opacity(isPicked ? 1 : 0)
                    }
                    .font(.system(size: 13)).foregroundStyle(PlacementPaint.ink).lineLimit(1)
                    .padding(.horizontal, 12)
                    .frame(height: Self.rowHeight)
                    .background(row == session.highlighted && !isPicked ? PlacementPaint.rowHover : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { session.hover(row, $0) }
                .accessibilityAddTraits(isPicked ? .isSelected : [])
                .accessibilityIdentifier("placement.\(row.id)")
            }
        }
        .background(alignment: .top) {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(PlacementPaint.rowPicked).frame(height: Self.rowHeight)
                .offset(y: CGFloat(session.modes.firstIndex(of: session.mode) ?? 0) * Self.rowHeight)
                .animation(reduceMotion ? nil : .timingCurve(0.22, 1, 0.36, 1, duration: 0.18), value: session.mode)
        }
    }
}

/// What the picture needs to know about the tool and the user's menu bar.
struct MenuBarDesk {
    struct Entry: Identifiable {
        let id: String
        let name: String
        let image: NSImage?
    }
    let tool: Entry
    let summary: String
    let logo: AnyView
    /// The user's other tools in the MacPowerToys menu.
    var others: [Entry] = []
    /// The bundle ID of a separate app that shows a temperature beside its icon.
    var readingFrom: String?
    var reading: String?
    /// Off in tests and pictures of the app: the desktop picture then is a plain one.
    var showsWallpaper = true

    @MainActor static func entry(_ tool: IndividualMenuBarTool) -> Entry {
        Entry(id: tool.id, name: tool.title, image: IndividualMenuBarController.shared.previewImage(for: tool))
    }

    @MainActor static func entry(_ tool: SeparateAppTool) -> Entry {
        let glyph = tool.page?.glyph.flatMap(NSImage.init(data:))
        glyph?.isTemplate = true
        return Entry(id: tool.id, name: tool.name, image: glyph ?? StatusItemIcon.symbol(tool.icon))
    }

    @MainActor static func others(without id: String) -> [Entry] {
        let settings = SettingsManager.shared, apps = SeparateApps.shared.tools.filter { $0.page?.isInCombinedMenu == true }
        return (IndividualMenuBarTool.allCases.filter { $0.usesMenuBarMode(.combined, enabled: settings.isToolEnabled($0.id)) }.map(entry)
            + apps.map(entry)).filter { $0.id != id }
    }
}

/// The top right corner of the Mac's screen with the tool in one place.
struct MenuBarDeskView: View {
    let desk: MenuBarDesk
    let mode: MenuBarDisplayMode
    @State private var wallpaper: NSImage?
    @State private var reading: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let scale: CGFloat = 0.82, panelWidth: CGFloat = 236

    var body: some View {
        GeometryReader { room in
            let size = CGSize(width: room.size.width / Self.scale, height: room.size.height / Self.scale)
            ZStack(alignment: .topTrailing) {
                backdrop(room.size)
                ZStack(alignment: .topTrailing) {
                    window(size).opacity(mode == .none ? 1 : 0).offset(y: mode == .none || reduceMotion ? 0 : 14)
                    menuBar
                }
                .frame(width: size.width, height: size.height, alignment: .topTrailing)
                .scaleEffect(Self.scale, anchor: .topTrailing)
                .frame(width: room.size.width, height: room.size.height, alignment: .topTrailing)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: mode)
        .task {
            guard desk.showsWallpaper, let id = (NSApp.keyWindow?.screen ?? .main)?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { return }
            wallpaper = await StageWallpaperCache.shared.image(for: id.uint32Value, quietly: true)
        }
        .task {
            guard let app = desk.readingFrom else { return }
            while !Task.isCancelled {
                DistributedNotificationCenter.default().postNotificationName(SeparateAppPage.watchNotification, object: app, userInfo: nil, deliverImmediately: true)
                try? await Task.sleep(for: .seconds(SeparateAppPage.watchInterval))
            }
        }
        .onReceive(DistributedNotificationCenter.default().publisher(for: SeparateAppPage.readingNotification, object: (desk.readingFrom ?? "") as NSString)) { note in
            guard desk.readingFrom != nil, let text = note.userInfo?[SeparateAppPage.readingKey] as? String,
                  let next = try? JSONDecoder().decode(SeparateAppPage.Reading.self, from: Data(text.utf8)), let degrees = next.x else { return }
            reading = "\(Int(degrees.rounded()))°"
        }
    }

    @ViewBuilder private func backdrop(_ size: CGSize) -> some View {
        if let wallpaper {
            Image(nsImage: wallpaper).resizable().scaledToFill().frame(width: size.width, height: size.height, alignment: .top).clipped()
        } else {
            PlacementPaint.sky
        }
    }

    private var menuBar: some View {
        HStack(spacing: 0) {
            item(isLit: mode.includes(.separate)) {
                HStack(spacing: 3) {
                    glyph(desk.tool.image, side: 16)
                    if let reading = reading ?? desk.reading { Text(reading).monospacedDigit() }
                }
            }
            .overlay(alignment: .top) { ownPanel.modifier(Settles(isShown: mode == .separate)) }
            .opacity(mode.includes(.separate) ? 1 : 0)
            .offset(x: mode.includes(.separate) || reduceMotion ? 0 : 12)
            item(isLit: mode.includes(.combined)) { glyph(StatusItemIcon.main, side: 16) }
                .overlay(alignment: .top) { mainPanel.modifier(Settles(isShown: mode.includes(.combined))) }
            item { Image(systemName: "battery.75percent").font(.system(size: 16)) }
            item { Image(systemName: "wifi").font(.system(size: 13)) }
            item { Image(systemName: "switch.2").font(.system(size: 13)) }
            item {
                HStack(spacing: 8) {
                    Text(Date.now.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()).replacingOccurrences(of: ",", with: ""))
                    Text(Date.now.formatted(date: .omitted, time: .shortened))
                }
            }
        }
        .font(.system(size: 13, weight: .medium)).foregroundStyle(.white).lineLimit(1).fixedSize()
        .padding(.trailing, 5)
        .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24, alignment: .trailing)
        // macOS puts this soft shade behind white menu bar text.
        .background(alignment: .top) {
            LinearGradient(stops: [.init(color: .black.opacity(0.34), location: 0), .init(color: .black.opacity(0.2), location: 0.6), .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom).frame(height: 34)
        }
    }

    private func item(isLit: Bool = false, @ViewBuilder _ content: () -> some View) -> some View {
        content().padding(.horizontal, 7).frame(height: 22)
            .background { Glow(isLit: isLit, mode: mode, rest: 0.18, color: .white).padding(.horizontal, 0.5) }
    }

    @ViewBuilder private func glyph(_ image: NSImage?, side: CGFloat) -> some View {
        if let image {
            Image(nsImage: image).renderingMode(image.isTemplate ? .template : .original).resizable().scaledToFit().frame(width: side, height: side)
        }
    }

    // MARK: What hangs under the icons

    private var mainPanel: some View {
        panel {
            HStack(spacing: 7) {
                glyph(StatusItemIcon.main, side: 14)
                Text("MacPowerToys").fontWeight(.semibold)
            }
            .padding(.horizontal, 6).frame(height: 24)
        } card: {
            row(desk.tool, isLit: mode.includes(.combined))
            ForEach(desk.others.prefix(4)) { row($0, isLit: false) }
        }
    }

    private var ownPanel: some View {
        panel {
            HStack(spacing: 7) {
                desk.logo
                Text(desk.tool.name).fontWeight(.semibold)
            }
            .padding(.horizontal, 6).frame(height: 24)
        } card: {
            Text(desk.summary).font(.system(size: 12)).foregroundStyle(PlacementPaint.detail).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 7).padding(.vertical, 6)
        }
    }

    /// The card follows the corner of the panel, and a lit row the one of its card.
    private static let panelRadius: CGFloat = 13
    private static let cardRadius = SamCorner.inner(panelRadius, gap: 7, normal: 9)
    private static let rowRadius = SamCorner.inner(cardRadius, gap: 3, normal: 6)

    private func panel(@ViewBuilder head: () -> some View, @ViewBuilder card: () -> some View) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.panelRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            head()
            VStack(alignment: .leading, spacing: 0) { card() }
                .padding(3).frame(maxWidth: .infinity, alignment: .leading)
                .background(PlacementPaint.card, in: RoundedRectangle(cornerRadius: Self.cardRadius, style: .continuous))
        }
        .font(.system(size: 13)).foregroundStyle(PlacementPaint.ink)
        .padding(7).frame(width: Self.panelWidth)
        .background { shape.fill(PlacementPaint.panel).shadow(color: PlacementPaint.panelShadow, radius: 14, y: 8) }
        .overlay { shape.strokeBorder(PlacementPaint.panelRing, lineWidth: 0.5) }
        .fixedSize().offset(y: 26)
    }

    private func row(_ entry: MenuBarDesk.Entry, isLit: Bool) -> some View {
        HStack(spacing: 8) {
            glyph(entry.image, side: 14)
            Text(entry.name)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 7).frame(height: 28)
        .background { Glow(isLit: isLit, mode: mode, rest: 0.6, color: PlacementPaint.glow, radius: Self.rowRadius) }
    }

    /// With no icon left, the tool is found in the MacPowerToys window.
    private func window(_ size: CGSize) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 14, style: .continuous)
        return HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 7) {
                    ForEach(PlacementPaint.windowButtons, id: \.self) { Circle().fill($0).frame(width: 11, height: 11) }
                    Text("MacPowerToys").fontWeight(.semibold).padding(.leading, 5)
                }
                .padding(.leading, 6)
                HStack(spacing: 8) {
                    glyph(desk.tool.image, side: 15)
                    Text(desk.tool.name).fontWeight(.medium)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8).frame(height: 28)
                .background(PlacementPaint.glow.opacity(0.6), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .padding(.horizontal, 8).padding(.top, 14).frame(width: 176, alignment: .leading)
            PlacementPaint.panelRing.frame(width: 0.5)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 9) {
                    desk.logo.scaleEffect(1.5, anchor: .leading).padding(.trailing, 9)
                    Text(desk.tool.name).font(.system(size: 19, weight: .semibold))
                }
                Text(desk.summary).foregroundStyle(PlacementPaint.detail).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 48).padding(.horizontal, 20)
            Spacer(minLength: 0)
        }
        .font(.system(size: 13)).foregroundStyle(PlacementPaint.ink).lineLimit(1)
        .frame(width: size.width - 26, height: size.height - 46, alignment: .topLeading)
        .background { shape.fill(PlacementPaint.panel).shadow(color: PlacementPaint.panelShadow, radius: 14, y: 8) }
        .overlay { shape.strokeBorder(PlacementPaint.panelRing, lineWidth: 0.5) }
        .padding(.top, 46)
    }
}

/// A quiet light behind the icon or row the picked place adds. It swells a little once, for 0.3 seconds, then stays.
private struct Glow: View {
    let isLit: Bool
    let mode: MenuBarDisplayMode
    let rest: Double
    let color: Color
    var radius: CGFloat = 6
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let light = isLit ? rest : 0, swells = !reduceMotion
        RoundedRectangle(cornerRadius: radius, style: .continuous).fill(color)
            .keyframeAnimator(initialValue: 1.0, trigger: mode) { view, swell in
                view.opacity(light * (swells ? swell : 1))
            } keyframes: { _ in
                CubicKeyframe(1.7, duration: 0.1)
                CubicKeyframe(1, duration: 0.2)
            }
    }
}

/// A panel fades in and settles 5 points down.
private struct Settles: ViewModifier {
    let isShown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.opacity(isShown ? 1 : 0).offset(y: isShown || reduceMotion ? 0 : -5)
    }
}
