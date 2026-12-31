import SwiftUI
import SamUI

/// Everything installed with its state, size and price, then what the sources offer, then the sources.
struct MarketplaceSettingsView: View {
    private var manager: MarketplaceManager { .shared }
    private var inventory: MarketplaceInventory { .shared }
    @State private var newSourceText = ""
    @State private var sourceError: String?
    @State private var toolError: String?
    @State private var removalTarget: MarketplaceSource?
    @State private var removal: AppRemovalPlan?
    @State private var operation: Task<Void, Never>?
    @State private var busyID: String?
    @State private var refreshing = false
    @State private var showsIncluded = false
    @State private var sources: [MarketplaceSource] = []
    @State private var available: [MarketplaceEntry] = []
    @State private var updates: [String: MarketplaceEntry] = [:]
    @State private var included: [any Tool] = []

    private var busy: Bool { busyID != nil || refreshing }

    var body: some View {
        VStack(alignment: .leading, spacing: SamLinearMetrics.sectionGap) {
            if let toolError { SamBanner(toolError, tone: .error).textSelection(.enabled) }
            installedSection
            availableSection
            sourcesSection
        }
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .marketplaceSourcesChanged)) { _ in refreshPresentation() }
        .onReceive(NotificationCenter.default.publisher(for: .marketplaceReceiptsChanged)) { _ in Task { await inventory.refresh(); refreshPresentation() } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in inventory.readRunning() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in inventory.readRunning() }
        .onChange(of: inventory.apps.map(\.id)) { refreshPresentation() }
        .onDisappear { operation?.cancel(); operation = nil }
        .appRemovalSheet($removal)
        .confirmationDialog("Remove \(removalTarget?.displayName ?? "source")?", isPresented: sourceRemovalPresented, titleVisibility: .visible) {
            sourceRemovalButtons
        } message: {
            Text("Remove the source only to keep its apps. Removing associated apps also quits them and moves them to the Trash, but their settings stay on this Mac. To take those too, remove each app in the list first.")
        }
    }

    private func load() async {
        await manager.restore()
        #if !MPT_EXTRAS || MPT_DEMO
        await manager.addBuiltInSource()
        #endif
        await SeparateApps.shared.scan()
        await inventory.load()
        refreshPresentation()
        #if MPT_DEMO
        showsIncluded = DemoMarketplace.showsIncluded
        if let app = inventory.apps.first(where: { $0.id == DemoMarketplace.removing }) { removal = await AppRemover.plan(for: app) }
        #endif
        async let sizes: Void = inventory.refresh()
        SettingsSyncManager.shared.retryUnaddedSources()
        let stale = sources.filter { manager.needsRefresh($0) }
        if !stale.isEmpty {
            refreshing = true
            for source in stale where !Task.isCancelled { await manager.refresh(source.url) }
            refreshing = false
            refreshPresentation()
        }
        await sizes
    }

    // MARK: Installed

    private var installedSection: some View {
        let trees = inventory.trees.filter(\.isInstalled)
        return VStack(alignment: .leading, spacing: SamLinearMetrics.sectionCaptionBelow) {
            SamLinearSectionCaption("Installed", count: inventory.apps.count + 1)
            SamCard {
                MarketplaceColumns { Text("App") } state: { Text("State") } size: { Text("Size") } price: { Text("Price") } actions: { EmptyView() }
                    .linearText(SamLinearMetrics.caption, color: SamLinearColor.muted)
                    .frame(height: 28).padding(.horizontal, SamMetrics.compactCardPadding)
                    .overlay(alignment: .bottom) { SamLinearColor.lineSoft.frame(height: 1) }
                    .accessibilityHidden(true)
                hostRow
                ForEach(trees) { tree in treeRows(tree, isLast: tree.id == trees.last?.id) }
            }
            if !included.isEmpty {
                SamLinearSlimDisclosure("Tools inside MacPowerToys", systemImage: "square.grid.2x2", isExpanded: $showsIncluded) {
                    SamCard { ForEach(included, id: \.id) { tool in includedRow(tool) } }
                }.padding(.top, 6)
            }
        }
    }

    private var hostRow: some View {
        row(icon: MainToolIcon.app, hasMargin: true, name: "MacPowerToys", detail: "Version \(inventory.hostVersion)",
            help: "The app you are in now.", bytes: inventory.hostBytes, price: inventory.hostPrice,
            isLast: inventory.apps.isEmpty) { stateText(true) } actions: { EmptyView() }
    }

    /// An app with its parts and add-ons under it.
    @ViewBuilder private func treeRows(_ tree: MarketplaceTree, isLast: Bool) -> some View {
        itemRow(tree.top, place: tree.children.isEmpty ? .alone : .top, isLast: isLast && tree.children.isEmpty)
        ForEach(tree.children) { child in
            let isEnd = child.id == tree.children.last?.id
            itemRow(child, place: .child(isFirst: child.id == tree.children.first?.id, isEnd: isEnd), isLast: isLast && isEnd)
        }
    }

    @ViewBuilder private func itemRow(_ item: MarketplaceItem, place: MarketplaceTreePlace, isLast: Bool) -> some View {
        switch item {
        case .installed(let app): installedRow(app, place: place, isLast: isLast)
        case .missing(let app): missingRow(app, place: place, isLast: isLast)
        }
    }

    /// A part is in the price of its app. An add-on comes on top of it.
    private func priceText(_ price: String?, partOf: String?, addOnTo: String?) -> String? {
        if partOf != nil { return price ?? "Included" }
        return addOnTo == nil ? price : price.map(MarketplacePrice.added)
    }

    private func installedRow(_ app: InstalledApp, place: MarketplaceTreePlace, isLast: Bool) -> some View {
        let version = app.version.isEmpty ? "" : "Version \(app.version)"
        // An add-on works through its app. One that runs already can still be turned off.
        let isStuck = app.addOnTo.map { base in !inventory.apps.contains { $0.id == base && inventory.isRunning($0) } } ?? false && !inventory.isRunning(app)
        return row(icon: MarketplaceIcon.image(app), hasMargin: app.icon == nil, name: app.name,
                   detail: place.isChild ? nil : version, note: isStuck ? "Cannot run" : nil,
                   help: place.isChild && !version.isEmpty ? "\(app.summary)\n\(version)" : app.summary, bytes: app.bytes,
                   price: priceText(app.price, partOf: app.partOf, addOnTo: app.addOnTo), isIncluded: app.partOf != nil, place: place, isLast: isLast) {
            if app.isOnlyWindow {
                Button("Open") { openWindow(app) }.buttonStyle(SamButtonStyle(.neutral)).fixedSize().disabled(busy).help("Open \(app.name)")
            } else if app.partOf == nil {
                Toggle(app.name, isOn: Binding(get: { inventory.isRunning(app) }, set: { setRunning($0, app) }))
                    .labelsHidden().toggleStyle(SamSwitchStyle()).disabled(busy || isStuck)
                    .help(isStuck ? app.addOnTo.map { "\(has($0) ? "Turn on" : "Install") \(inventory.name(of: $0)) first" } ?? "" : "")
            } else { stateText(inventory.isRunning(app)) }
        } actions: {
            if let update = updates[app.id] {
                Button("Update") { install(update) }.buttonStyle(SamButtonStyle(.neutral)).disabled(busy)
                    .help("Update to version \(update.manifest?.version ?? "?")")
            }
            // The demo finds no separate apps, so it goes by the bundle ID.
            let hasPage = SeparateApps.shared.tool(app.id) != nil || DemoMode.isActive && app.bundleID.hasPrefix("com.surajmandal.macpowertoys.") && app.addOnTo == nil
            if app.partOf == nil, hasPage {
                SamLinearIconButton(systemImage: "gearshape", help: "\(app.name) settings") { ToolActionRouter.shared.openMainPage(toolID: app.id) }
            } else if app.partOf == nil, !app.isOnlyWindow {
                SamLinearIconButton(systemImage: "arrow.up.right", help: "Open \(app.name)") { open(app, activates: true) }
            }
            if app.partOf == nil {
                SamLinearIconButton(systemImage: "trash", help: "Remove \(app.name)", busy: busyID == app.id ? "Working" : nil) { askToRemove(app) }
                    .disabled(busy).accessibilityIdentifier("marketplace.remove.\(app.id)")
            }
        }
    }

    /// An app of a private list that is not here. It installs from a source that has it; the list itself holds no download.
    private func missingRow(_ app: PrivateListing.App, place: MarketplaceTreePlace, isLast: Bool) -> some View {
        let entry = available.first { $0.id == app.id }
        let needs = app.addOnTo.flatMap { has($0) ? nil : "Install \(inventory.name(of: $0)) first" }
        let help = needs ?? entry.map { $0.status == .incompatible ? requirement($0) : "Install \(app.name)" } ?? "No download yet"
        return row(icon: nil, name: app.name, detail: place.isChild ? nil : "Not installed", isDim: true, help: app.summary, bytes: nil, showsSize: false,
                   price: priceText(app.price?.text ?? entry?.manifest?.price?.text, partOf: app.partOf, addOnTo: app.addOnTo),
                   isIncluded: app.partOf != nil, place: place, isLast: isLast) { EmptyView() } actions: {
            // A part comes with its app.
            if app.partOf == nil {
                Button("Install") { if let entry { install(entry) } }.buttonStyle(SamButtonStyle(.neutral))
                    .disabled(busy || needs != nil || entry == nil || entry?.status == .incompatible).help(help)
            }
        }
    }

    private func includedRow(_ tool: any Tool) -> some View {
        let settings = SettingsManager.shared
        return row(icon: MainToolIcon.image(for: tool, size: MarketplaceColumnMetrics.icon), name: tool.name, detail: nil, help: tool.description,
                   bytes: nil, showsSize: false, price: inventory.price(ofTool: tool.id),
                   isLast: tool.id == included.last?.id) {
            Toggle(tool.name, isOn: Binding(get: { settings.isToolEnabled(tool.id) }, set: { settings.setToolEnabled($0, for: tool.id) }))
                .labelsHidden().toggleStyle(SamSwitchStyle()).disabled(settings.isToolTransitioning(tool.id))
        } actions: {
            SamLinearIconButton(systemImage: "gearshape", help: "\(tool.name) settings") { ToolActionRouter.shared.openMainPage(toolID: tool.id) }
            // Holds the place of the trash, so the gear is in one column in both lists.
            SamLinearIconButton(systemImage: "trash", help: "") {}.hidden().accessibilityHidden(true)
        }
    }

    private func has(_ id: String) -> Bool { inventory.apps.contains { $0.id == id } }

    private func stateText(_ on: Bool) -> some View {
        Text(on ? "On" : "Off").linearText(color: SamLinearColor.secondary)
    }

    private func row<State: View, Actions: View>(
        icon: Image?, hasMargin: Bool = false, name: String, detail: String?, note: String? = nil, isDim: Bool = false, help: String,
        bytes: Int64?, showsSize: Bool = true, price: String?, isIncluded: Bool = false, place: MarketplaceTreePlace = .alone, isLast: Bool,
        @ViewBuilder state: () -> State, @ViewBuilder actions: () -> Actions
    ) -> some View {
        let iconSize = place.isChild ? MarketplaceColumnMetrics.childIcon : MarketplaceColumnMetrics.icon
        return MarketplaceColumns {
            HStack(spacing: place.isChild ? MarketplaceColumnMetrics.childGap : SamCatalogMetrics.gap) {
                Group {
                    if let icon { icon.resizable().scaleEffect(hasMargin ? MarketplaceColumnMetrics.iconMargin : 1) } else { MarketplaceIcon.placeholder(iconSize) }
                }.toolIconTile(size: iconSize).opacity(isDim ? 0.55 : 1).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: SamCatalogMetrics.titleGap) {
                    HStack(spacing: SamMetrics.actionSpacing) {
                        Text(name).linearText(weight: .medium, color: isDim ? SamLinearColor.muted : SamLinearColor.ink).lineLimit(1).layoutPriority(1)
                        if let note { Text(note).linearText(SamLinearMetrics.caption, color: SamLinearColor.muted).lineLimit(1) }
                    }
                    if let detail, !detail.isEmpty { Text(detail).linearText(SamLinearMetrics.caption, color: SamLinearColor.muted).lineLimit(1) }
                }.help(help)
            }
        } state: { state() } size: {
            // The row keeps its place while a big app is still being added up.
            Text(showsSize ? bytes?.formatted(.byteCount(style: .file)) ?? "…" : "").linearText(color: SamLinearColor.secondary)
        } price: {
            Text(price ?? "No price").linearText(color: price == nil || isIncluded ? SamLinearColor.muted : SamLinearColor.ink).lineLimit(1)
        } actions: { actions() }
        .frame(height: detail == nil ? SamMetrics.settingRow : SamMetrics.captionedSettingRow)
        .padding(.leading, place.isChild ? MarketplaceColumnMetrics.childInset : SamMetrics.compactCardPadding)
        .padding(.trailing, SamMetrics.compactCardPadding)
        .samRowHover()
        .overlay(alignment: .bottom) {
            if !isLast { SamLinearColor.lineSoft.frame(height: 1).padding(.leading, place.continuesBelow ? MarketplaceColumnMetrics.childInset : 0) }
        }
        .overlay {
            if case .child(let isFirst, let isEnd) = place {
                MarketplaceTreeLine(isFirst: isFirst, isEnd: isEnd).stroke(SamLinearColor.tertiary, lineWidth: 1).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    // MARK: More apps

    private var availableSection: some View {
        VStack(alignment: .leading, spacing: SamLinearMetrics.sectionCaptionBelow) {
            // An app of a tree has its row there, with the Install button of its source.
            let all = inventory.trees, trees = all.filter { !$0.isInstalled }
            let others = available.filter { entry in !all.contains { $0.items.contains { $0.id == entry.id } } }
            let count = others.count + trees.reduce(0) { $0 + $1.items.count }
            SamLinearSectionCaption("More apps", count: count == 0 ? nil : count)
            SamCard {
                ForEach(trees) { tree in treeRows(tree, isLast: tree.id == trees.last?.id && others.isEmpty) }
                if trees.isEmpty && others.isEmpty {
                    // What a source still offers has its row in a tree above.
                    Text(!available.isEmpty ? "Every other app is in the list above." : noMoreApps)
                        .linearText(color: SamLinearColor.muted)
                        .frame(maxWidth: .infinity, minHeight: SamMetrics.settingRow, alignment: .leading)
                        .padding(.horizontal, SamMetrics.compactCardPadding)
                }
                ForEach(others) { entry in availableRow(entry, isLast: entry.id == others.last?.id) }
            }
        }
    }

    private var noMoreApps: String {
        if sources.contains(where: { $0.lastError != nil }), manager.catalogs.isEmpty { return "The app list could not load. See Sources below." }
        if sources.contains(where: { $0.isComingSoon == true }) { return "More apps are coming soon." }
        return manager.catalogs.isEmpty ? "No source has loaded a list yet." : "Every app in your sources is installed."
    }

    private func availableRow(_ entry: MarketplaceEntry, isLast: Bool) -> some View {
        HStack(spacing: SamCatalogMetrics.gap) {
            MarketplaceToolIcon(entry: entry)
            VStack(alignment: .leading, spacing: SamCatalogMetrics.titleGap) {
                Text(entry.name).linearText(weight: .medium).lineLimit(1)
                Text(entry.status == .incompatible ? requirement(entry) : entry.summary)
                    .linearText(SamLinearMetrics.caption, color: SamLinearColor.muted).lineLimit(1).help(entry.summary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(entry.manifest?.price?.text ?? "No price").linearText(color: entry.manifest?.price == nil ? SamLinearColor.muted : SamLinearColor.ink)
            if busyID == entry.id { ProgressView().controlSize(.small).accessibilityLabel("Installing \(entry.name)") }
            Button("Install") { install(entry) }.buttonStyle(SamButtonStyle(.neutral)).disabled(busy || entry.status == .incompatible)
                .frame(minWidth: MarketplaceColumnMetrics.actions, alignment: .trailing)
        }
        .frame(height: SamMetrics.captionedSettingRow)
        .padding(.horizontal, SamMetrics.compactCardPadding)
        .samRowHover()
        .overlay(alignment: .bottom) { if !isLast { SamLinearColor.lineSoft.frame(height: 1) } }
    }

    private func requirement(_ entry: MarketplaceEntry) -> String {
        "Needs MacPowerToys \(entry.manifest?.minHostVersion ?? "?") and macOS \(entry.manifest?.minMacOSVersion ?? "?")"
    }

    // MARK: Sources

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: SamLinearMetrics.sectionCaptionBelow) {
            SamLinearSectionCaption("Sources")
            SamCard {
                ForEach(sources) { source in sourceRow(source) }
                ForEach(inventory.privateLists, id: \.file) { list in
                    HStack(spacing: SamCatalogMetrics.gap) {
                        Text(list.name).linearText(weight: .medium).lineLimit(1)
                        Spacer()
                        Text("Only on this Mac").linearText(SamLinearMetrics.caption, color: SamLinearColor.muted)
                    }
                    .frame(height: SamMetrics.settingRow).padding(.horizontal, SamMetrics.compactCardPadding)
                    .overlay(alignment: .bottom) { SamLinearColor.lineSoft.frame(height: 1) }
                }
                sourceEntry
            }
        }
    }

    private var sourceEntry: some View {
        VStack(alignment: .leading, spacing: SamMetrics.actionSpacing) {
            HStack(spacing: SamMetrics.actionSpacing) {
                SamTextField("https://raw.githubusercontent.com/user/repo/main/catalog.json", text: $newSourceText, onSubmit: addSource)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Catalog URL")
                    .accessibilityHint(sourceError ?? "")
                Button(busyID == "add-source" ? "Adding…" : "Add source", action: addSource)
                    .buttonStyle(SamButtonStyle(.neutral))
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(busy || newSourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let sourceError { SamBanner(sourceError, tone: .error) }
        }
        .padding(SamMetrics.compactCardPadding)
    }

    private func sourceRow(_ source: MarketplaceSource) -> some View {
        HStack(spacing: SamCatalogMetrics.gap) {
            VStack(alignment: .leading, spacing: SamCatalogMetrics.titleGap) {
                HStack(spacing: SamCatalogMetrics.gap) {
                    Text(source.displayName).linearText(weight: .medium).lineLimit(1).layoutPriority(1).help(source.displayName)
                    Text(source.url.absoluteString).samText(.mono).lineLimit(1).truncationMode(.middle)
                        .help(source.url.absoluteString).textSelection(.enabled)
                }
                Text(sourceState(source)).linearText(SamLinearMetrics.caption, color: source.lastError == nil ? SamLinearColor.muted : SamLinearColor.warning)
                    .lineLimit(1).help(source.lastError ?? "")
            }.frame(maxWidth: .infinity, alignment: .leading)
            SamLinearIconButton(systemImage: "arrow.clockwise", help: "Refresh \(source.displayName)",
                                busy: busyID == source.id || refreshing && source.lastRefreshed == nil ? "Refreshing" : nil) {
                run(id: source.id) { await manager.refresh(source.url) }
            }.disabled(busy)
            if !source.isBuiltIn {
                SamLinearIconButton(systemImage: "trash", help: "Remove \(source.displayName)") { removalTarget = source }.disabled(busy)
            }
        }
        .frame(height: SamMetrics.captionedSettingRow)
        .padding(.horizontal, SamMetrics.compactCardPadding)
        .overlay(alignment: .bottom) { SamLinearColor.lineSoft.frame(height: 1) }
        .contextMenu {
            Button("Refresh source") { run(id: source.id) { await manager.refresh(source.url) } }.disabled(busy)
            Button("Copy URL") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(source.url.absoluteString, forType: .string) }
            if !source.isBuiltIn { Button("Remove source…", role: .destructive) { removalTarget = source }.disabled(busy) }
        }
    }

    private func sourceState(_ source: MarketplaceSource) -> String {
        if let error = source.lastError { return "Not loaded: \(error)" }
        if source.isComingSoon == true { return "Coming soon" }
        guard let refreshed = source.lastRefreshed else { return "Not loaded yet" }
        return "Updated " + refreshed.formatted(.relative(presentation: .named))
    }

    private var sourceRemovalPresented: Binding<Bool> {
        Binding(get: { removalTarget != nil }, set: { if !$0 { removalTarget = nil } })
    }

    @ViewBuilder private var sourceRemovalButtons: some View {
        if let source = removalTarget {
            Button("Remove source only") { run(id: source.id) { try await manager.removeSourceOnly(source.url) } }
            Button("Remove source and associated apps", role: .destructive) {
                run(id: source.id) {
                    let failed = try await manager.removeSourceAndApps(source.url)
                    if !failed.isEmpty { toolError = "Could not remove: " + failed.joined(separator: ", ") }
                }
            }
        }
        Button("Cancel", role: .cancel) {}
    }

    // MARK: Actions

    private func askToRemove(_ app: InstalledApp) {
        run(id: app.id) { removal = await AppRemover.plan(for: app) }
    }

    private func setRunning(_ on: Bool, _ app: InstalledApp) {
        run(id: app.id) {
            if let tool = SeparateApps.shared.tool(app.id) { try await SeparateApps.shared.setRunning(on, tool) }
            else if on { open(app, activates: false) }
            else { try await manager.shutDown(app.app, bundleID: app.bundleID) }
            inventory.readRunning()
        }
    }

    private func openWindow(_ app: InstalledApp) {
        if let tool = SeparateApps.shared.tool(app.id) { SeparateApps.shared.openWindow(of: tool) } else { open(app, activates: true) }
    }

    private func open(_ app: InstalledApp, activates: Bool) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activates
        NSWorkspace.shared.openApplication(at: app.app, configuration: configuration) { _, error in
            guard let message = error?.localizedDescription else { return }
            Task { @MainActor in toolError = message }
        }
    }

    private func addSource() {
        guard !busy else { return }
        let text = newSourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), url.scheme?.lowercased() == "https", url.host != nil,
              url.user == nil, url.password == nil else { sourceError = "Enter a valid https:// catalog URL."; return }
        sourceError = nil
        run(id: "add-source") {
            do { try await manager.addSource(url); newSourceText = "" }
            catch { sourceError = Self.describe(error) }
        }
    }

    private func install(_ entry: MarketplaceEntry) {
        guard let manifest = entry.manifest, let url = entry.sourceURL,
              let source = sources.first(where: { $0.url == url }) else { return }
        run(id: entry.id) { try await manager.installTool(manifest, from: source) }
    }

    private func run(id: String, action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busyID = id
        toolError = nil
        operation = Task {
            defer { busyID = nil; operation = nil; refreshPresentation() }
            do { try Task.checkCancellation(); try await action() }
            catch is CancellationError { }
            catch { if !Task.isCancelled { toolError = Self.describe(error) } }
        }
    }

    private func refreshPresentation() {
        sources = manager.sources
        let entries = manager.entries, apps = Set(inventory.apps.map(\.id))
        available = entries.filter { $0.receipt == nil && !apps.contains($0.id) }
        updates = Dictionary(entries.filter { $0.status == .updateAvailable }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        included = ToolRegistry.builtInTools.filter { !apps.contains($0.id) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case MarketplaceSourceError.invalidURL: "Enter a valid https:// catalog URL."
        case MarketplaceSourceError.duplicateSource: "This source is already added."
        case let MarketplaceSourceError.httpStatus(code): "The server returned HTTP \(code)."
        case MarketplaceSourceError.catalogTooLarge: "The catalog exceeds the size limit."
        case let MarketplaceCatalogError.invalidValue(field): "The catalog has an invalid value: \(field)."
        case MarketplaceCatalogError.malformedJSON: "The catalog is not valid catalog JSON."
        case let MarketplaceCatalogError.unsupportedFormatVersion(version): "Catalog format version \(version) is not supported."
        case let MarketplaceCatalogError.duplicateToolID(id): "The catalog declares the tool ID \(id) twice."
        case let MarketplaceCatalogError.reservedToolID(id): "The tool ID \(id) is reserved by a built-in tool."
        case MarketplaceInstallError.incompatible: "This tool requires a newer MacPowerToys or macOS version."
        case MarketplaceInstallError.checksumMismatch: "The downloaded archive does not match the catalog checksum."
        case let MarketplaceInstallError.downloadFailed(reason): "Download failed: \(reason)."
        case let MarketplaceInstallError.unsafeArchiveEntry(entry): "The archive contains an unsafe entry: \(entry)."
        case MarketplaceInstallError.notSingleAppBundle: "The archive must contain exactly one .app bundle."
        case let MarketplaceInstallError.teamIDMismatch(team): "The app is signed by an unexpected team (\(team))."
        case MarketplaceInstallError.notNotarized: "The app is not notarized by Apple."
        case let MarketplaceInstallError.bundleIDMismatch(id): "The app has an unexpected bundle identifier (\(id))."
        case MarketplaceInstallError.architectureUnsupported: "This app does not support this Mac's architecture."
        case MarketplaceInstallError.appMissing: "The installed app is missing. Reinstall it from its source."
        case MarketplaceInstallError.toolStillRunning: "Quit the tool and try again. Its files are unchanged."
        case let MarketplaceInstallError.commandFailed(detail): "Verification failed: \(detail)"
        default: (error as NSError).localizedDescription
        }
    }
}

private enum MarketplaceColumnMetrics {
    static let icon: CGFloat = 28
    /// An app icon has a clear margin: its tile is 824 of 1024 px. This makes that tile as large as the others.
    static let iconMargin: CGFloat = 1024 / 824
    static let state: CGFloat = 40
    static let size: CGFloat = 72
    static let price: CGFloat = 104
    static let actions: CGFloat = 64
    static let childIcon: CGFloat = 22
    static let childGap: CGFloat = 10
    /// Where a part or an add-on starts, 26 pt in from the middle of the icon above it.
    static let childInset: CGFloat = 52
}

/// Where a row stands in its tree.
private enum MarketplaceTreePlace {
    case alone, top, child(isFirst: Bool, isEnd: Bool)

    var isChild: Bool { if case .child = self { true } else { false } }
    /// The next row belongs to the same tree, so the separator starts after the line.
    var continuesBelow: Bool { switch self { case .alone: false; case .top: true; case .child(_, let isEnd): !isEnd } }
}

/// The line from an app to one of its parts: down from the icon above, then around a soft corner to the icon of this row.
private struct MarketplaceTreeLine: Shape {
    let isFirst: Bool, isEnd: Bool

    func path(in rect: CGRect) -> Path {
        // Half points keep a 1 pt line sharp. One point of overlap closes the gap between two rows.
        let x = SamMetrics.compactCardPadding + MarketplaceColumnMetrics.icon / 2 + 0.5, y = rect.midY + 0.5, radius: CGFloat = 8
        var path = Path()
        path.move(to: CGPoint(x: x, y: isFirst ? -11 : -1))
        if !isEnd {
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
            path.move(to: CGPoint(x: x, y: y - radius))
        }
        path.addLine(to: CGPoint(x: x, y: y - radius))
        path.addQuadCurve(to: CGPoint(x: x + radius, y: y), control: CGPoint(x: x, y: y))
        path.addLine(to: CGPoint(x: MarketplaceColumnMetrics.childInset - 4, y: y))
        return path
    }
}

/// The columns that the header and every installed row share.
private struct MarketplaceColumns<Name: View, State: View, Size: View, Price: View, Actions: View>: View {
    @ViewBuilder let name: Name
    @ViewBuilder let state: State
    @ViewBuilder let size: Size
    @ViewBuilder let price: Price
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: SamCatalogMetrics.gap) {
            name.frame(maxWidth: .infinity, alignment: .leading)
            state.frame(width: MarketplaceColumnMetrics.state, alignment: .leading)
            size.frame(width: MarketplaceColumnMetrics.size, alignment: .trailing)
            price.frame(width: MarketplaceColumnMetrics.price, alignment: .trailing)
            HStack(spacing: SamMetrics.actionSpacing) { actions }.fixedSize().frame(minWidth: MarketplaceColumnMetrics.actions, alignment: .trailing)
        }
    }
}

private enum MarketplaceIcon {
    static func image(_ app: InstalledApp) -> Image {
        Image(nsImage: (app.icon.flatMap(NSImage.init(contentsOf:)) ?? NSWorkspace.shared.icon(forFile: app.app.path)).smoothed())
    }

    static func placeholder(_ size: CGFloat = MarketplaceColumnMetrics.icon) -> some View {
        Image(systemName: "shippingbox").samText(.sectionTitle)
            .frame(width: MarketplaceColumnMetrics.icon, height: MarketplaceColumnMetrics.icon)
            .background(SamColor.raised)
            .scaleEffect(size / MarketplaceColumnMetrics.icon)
    }
}

private struct MarketplaceToolIcon: View {
    let entry: MarketplaceEntry
    @State private var iconURL: URL?

    var body: some View {
        Group {
            if let icon = iconURL.flatMap(NSImage.init(contentsOf:)) {
                Image(nsImage: icon.smoothed()).resizable().scaledToFit()
            } else { placeholder }
        }
        .toolIconTile(size: MarketplaceColumnMetrics.icon)
        .task(id: [entry.id, entry.sourceURL?.absoluteString, entry.manifest?.iconURL.absoluteString]) {
            guard let source = entry.sourceURL ?? entry.receipt?.sourceURL else { return }
            iconURL = await MarketplaceManager.shared.cachedIconURL(for: entry.id, source: source)
            if let manifest = entry.manifest, !Task.isCancelled {
                iconURL = await MarketplaceManager.shared.fetchIconIfNeeded(for: manifest, source: source)
            }
        }
        .accessibilityHidden(true)
    }

    private var placeholder: some View { MarketplaceIcon.placeholder() }
}
