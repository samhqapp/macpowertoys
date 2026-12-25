import SwiftUI
import SamUI

struct MarketplaceSettingsView: View {
    private var manager: MarketplaceManager { MarketplaceManager.shared }
    @State private var newSourceText = ""
    @State private var sourceError: String?
    @State private var toolError: String?
    @State private var removalTarget: MarketplaceSource?
    @State private var uninstallTarget: MarketplaceEntry?
    @State private var operation: Task<Void, Never>?
    @State private var busyID: String?
    @State private var refreshing = false
    @State private var sources: [MarketplaceSource] = []
    @State private var installed: [MarketplaceEntry] = []
    @State private var available: [MarketplaceEntry] = []

    private var busy: Bool { busyID != nil || refreshing }

    var body: some View {
        VStack(alignment: .leading, spacing: SamMetrics.cardGap) {
            if let toolError { SamBanner(toolError, tone: .error).textSelection(.enabled) }
            toolCards
            sourcesCard
            sourceEntry
        }
        .task {
            await manager.restore()
            #if !MPT_EXTRAS
            await manager.addSeparateApps()
            #endif
            refreshPresentation()
            SettingsSyncManager.shared.retryUnaddedSources()
            let stale = sources.filter { manager.needsRefresh($0) }
            guard !stale.isEmpty else { return }
            refreshing = true
            defer { refreshing = false; refreshPresentation() }
            for source in stale {
                guard !Task.isCancelled else { return }
                await manager.refresh(source.url)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .marketplaceSourcesChanged)) { _ in refreshPresentation() }
        .onReceive(NotificationCenter.default.publisher(for: .marketplaceReceiptsChanged)) { _ in refreshPresentation() }
        .onDisappear { operation?.cancel(); operation = nil }
        .confirmationDialog(removalTitle, isPresented: removalPresented, titleVisibility: .visible) {
            removalButtons
        } message: {
            Text(removalTarget == nil
                 ? "This quits the tool and deletes its app. Its settings stay on this Mac. If it changed other apps or macOS, turn that off in the tool first."
                 : "Remove the source only to keep its apps. Removing associated apps also quits and deletes them. Their settings stay on this Mac.")
        }
    }

    private var toolCards: some View {
        let layout = installed.isEmpty && available.isEmpty
            ? AnyLayout(HStackLayout(alignment: .top, spacing: SamMetrics.cardGap))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: SamMetrics.cardGap))
        return layout {
            toolsCard("Installed tools", entries: installed,
                      empty: "Tools you install from your sources appear here.")
                .frame(maxWidth: .infinity)
            toolsCard("Available tools", entries: available,
                      empty: "Add a catalog URL below to find more tools.")
                .frame(maxWidth: .infinity)
        }
    }

    private var sourcesCard: some View {
        VStack(alignment: .leading, spacing: SamMetrics.actionSpacing) {
            HStack {
                SamSectionTitle("Sources")
                if refreshing { ProgressView().controlSize(.small).accessibilityLabel("Refreshing sources") }
            }
            SamSettingRow("Built-in tools", separator: !sources.isEmpty) {
                Text(String(ToolRegistry.builtInTools.count)).samText(.caption)
            }
            ForEach(sources) { source in sourceRow(source) }
        }
        .environment(\.samCardPadding, 0)
    }

    private var sourceEntry: some View {
        VStack(alignment: .leading, spacing: SamMetrics.actionSpacing) {
            HStack(spacing: SamMetrics.actionSpacing) {
                Text("Catalog URL").samText(.row).fixedSize()
                SamTextField("https://raw.githubusercontent.com/user/repo/main/catalog.json", text: $newSourceText,
                                 onSubmit: addSource)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Catalog URL")
                    .accessibilityHint(sourceError ?? "")
                Button(busyID == "add-source" ? "Adding…" : "Add source", action: addSource)
                    .buttonStyle(SamButtonStyle(.primary))
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(busy || newSourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .frame(height: SamMetrics.settingRow)
            if let sourceError {
                SamBanner(sourceError, tone: .error)
            }
        }
    }

    private func sourceRow(_ source: MarketplaceSource) -> some View {
        VStack(alignment: .leading, spacing: SamMetrics.actionSpacing) {
            HStack(spacing: SamCatalogMetrics.gap) {
                Text(source.displayName).samText(.cardTitle).lineLimit(1).help(source.displayName)
                Text(source.url.absoluteString).samText(.mono).lineLimit(1).truncationMode(.middle)
                    .help(source.url.absoluteString).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                if let refreshed = source.lastRefreshed, source.lastError == nil {
                    Text(refreshed.formatted(.relative(presentation: .named))).samText(.caption)
                        .fixedSize()
                        .help("Last updated \(refreshed.formatted())")
                }
                if busyID == source.id { ProgressView().controlSize(.small) }
                Button { run(id: source.id) { await manager.refresh(source.url) } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(SamButtonStyle(.icon)).help("Refresh \(source.displayName)")
                    .accessibilityLabel("Refresh \(source.displayName)").disabled(busy)
                Button { removalTarget = source } label: { Image(systemName: "trash") }
                    .buttonStyle(SamButtonStyle(.icon)).help("Remove \(source.displayName)")
                    .accessibilityLabel("Remove \(source.displayName)").disabled(busy)
            }
            if let error = source.lastError { SamBanner(error, tone: .error).textSelection(.enabled) }
        }
        .padding(SamMetrics.cardPadding)
        .overlay(alignment: .bottom) { SamColor.lineSoft.frame(height: 1) }
        .contextMenu {
            Button("Refresh source") { run(id: source.id) { await manager.refresh(source.url) } }.disabled(busy)
            Button("Copy URL") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(source.url.absoluteString, forType: .string) }
            Button("Remove source…", role: .destructive) { removalTarget = source }.disabled(busy)
        }
    }

    private func toolsCard(_ title: String, entries: [MarketplaceEntry], empty: String) -> some View {
        VStack(alignment: .leading, spacing: SamMetrics.actionSpacing) {
            HStack {
                SamSectionTitle(title)
                Text(String(entries.count)).samText(.caption)
            }
            if entries.isEmpty { SamEmptyState("No tools here", systemImage: "shippingbox", caption: empty) }
            else {
                LazyVStack(spacing: 0) { ForEach(entries) { entry in toolRow(entry) } }
            }
        }
    }

    private func toolRow(_ entry: MarketplaceEntry) -> some View {
        let versionText = version(entry)
        return HStack(spacing: SamCatalogMetrics.gap) {
            MarketplaceToolIcon(entry: entry)
            VStack(alignment: .leading, spacing: SamCatalogMetrics.titleGap) {
                HStack(spacing: SamMetrics.actionSpacing) {
                    Text(entry.name).samText(.cardTitle).lineLimit(1).help(entry.name)
                    Spacer(minLength: SamMetrics.actionSpacing)
                    Text(status(entry)).samText(.caption)
                }
                Text(entry.summary).samText(.row, color: SamColor.secondary).lineLimit(2).help(entry.summary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(versionText).samText(.caption).lineLimit(1)
                .help(versionText + " · " + entry.sourceName)
                .frame(maxWidth: SamCatalogMetrics.placementWidth, alignment: .trailing)
            HStack(spacing: SamMetrics.actionSpacing) {
                if busyID == entry.id { ProgressView().controlSize(.small).accessibilityLabel("Updating \(entry.name)") }
                actions(entry)
            }.fixedSize()
        }
        .padding(SamMetrics.cardPadding)
        .samRowHover()
        .overlay(alignment: .bottom) { SamColor.lineSoft.frame(height: 1) }
        .contextMenu { actions(entry) }
    }

    @ViewBuilder private func actions(_ entry: MarketplaceEntry) -> some View {
        if entry.status == .available || entry.status == .updateAvailable {
            Button(entry.status == .available ? "Install" : "Update") { install(entry) }
                .buttonStyle(SamButtonStyle(.neutral)).disabled(busy)
        }
        if entry.receipt != nil {
            MainOpenToolButton(toolID: entry.id, toolName: entry.name).disabled(busy)
            Button("Uninstall") { uninstallTarget = entry }
                .buttonStyle(SamButtonStyle(.neutral)).disabled(busy)
        }
    }

    private func status(_ entry: MarketplaceEntry) -> String {
        switch entry.status {
        case .installed: entry.sourceAvailable ? "Installed" : "Source unavailable"
        case .updateAvailable: "Update available"
        case .incompatible: "Incompatible"
        case .available: "Available"
        }
    }

    private func version(_ entry: MarketplaceEntry) -> String {
        switch entry.status {
        case .updateAvailable: "Version \(entry.receipt?.version ?? "?") → \(entry.manifest?.version ?? "?")"
        case .incompatible: "Requires MacPowerToys \(entry.manifest?.minHostVersion ?? "?") and macOS \(entry.manifest?.minMacOSVersion ?? "?")"
        default: "Version \(entry.receipt?.version ?? entry.manifest?.version ?? "?")"
        }
    }

    private var removalTitle: String {
        if let source = removalTarget { return "Remove \(source.displayName)?" }
        return "Uninstall \(uninstallTarget?.name ?? "tool")?"
    }

    private var removalPresented: Binding<Bool> {
        Binding(get: { removalTarget != nil || uninstallTarget != nil }, set: {
            if !$0 { removalTarget = nil; uninstallTarget = nil }
        })
    }

    @ViewBuilder private var removalButtons: some View {
        if let source = removalTarget {
            Button("Remove source only") { run(id: source.id) { try await manager.removeSourceOnly(source.url) } }
            Button("Remove source and associated apps", role: .destructive) {
                run(id: source.id) {
                    let failed = try await manager.removeSourceAndApps(source.url)
                    if !failed.isEmpty { toolError = "Could not remove: " + failed.joined(separator: ", ") }
                }
            }
        } else if let entry = uninstallTarget, let receipt = entry.receipt {
            Button("Uninstall", role: .destructive) { run(id: entry.id) { try await manager.uninstall(receipt) } }
        }
        Button("Cancel", role: .cancel) {}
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
        let entries = manager.entries
        installed = entries.filter { $0.receipt != nil }
        available = entries.filter { $0.receipt == nil }
    }

    private static func describe(_ error: Error) -> String {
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

private struct MarketplaceToolIcon: View {
    let entry: MarketplaceEntry
    @State private var iconURL: URL?

    var body: some View {
        Group {
            if let iconURL {
                AsyncImage(url: iconURL) { image in image.resizable().scaledToFit() } placeholder: { placeholder }
            } else { placeholder }
        }
        .toolIconTile(size: SamCatalogMetrics.iconSize)
        .task(id: [entry.id, entry.sourceURL?.absoluteString, entry.manifest?.iconURL.absoluteString]) {
            guard let source = entry.sourceURL ?? entry.receipt?.sourceURL else { return }
            iconURL = await MarketplaceManager.shared.cachedIconURL(for: entry.id, source: source)
            if let manifest = entry.manifest, !Task.isCancelled {
                iconURL = await MarketplaceManager.shared.fetchIconIfNeeded(for: manifest, source: source)
            }
        }
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        Image(systemName: "shippingbox").samText(.sectionTitle)
            .frame(width: SamCatalogMetrics.iconSize, height: SamCatalogMetrics.iconSize)
            .background(SamColor.raised)
    }
}
