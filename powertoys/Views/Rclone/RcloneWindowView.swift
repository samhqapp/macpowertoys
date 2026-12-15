//
//  RcloneWindowView.swift
//  powertoys
//

import SwiftUI
import SwiftData
import SamUI

enum RSyncContent: Hashable {
    case transfers
    case browse(RcloneRemote)
    case activity
    case devSync
}

struct RcloneWindowView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var manager = RcloneJobManager.shared
    @State private var content: RSyncContent = .transfers
    @State private var showAddRemote = false
    @AppStorage("rclone.lastContent") private var lastContent = "transfers"
    @AppStorage("rclone.lastFilter") private var lastFilter = JobFilter.all.rawValue
    @State private var windowOwner = UUID()
    @State private var pendingNewTransfer = false
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        @Bindable var manager = manager

        LinearToolWindow(canvas: .rclone, editorial: true) {
            RcloneSidebarView(content: $content, showAddRemote: $showAddRemote)
        } content: {
            LinearToolPane(page: $content, title: paneTitle) {
                paneActions
            } content: {
                contentArea
            }
        }
        .disabled(manager.isShuttingDown || manager.isPresentingNewTransfer || showAddRemote)
        .environment(manager)
        .buttonStyle(SamLinearButtonStyle(.soft))
        .background(WindowAccessor(identifier: "rclone"))
        .focusedSceneValue(\.appNewTransfer, manager.isPresentingNewTransfer || showAddRemote || manager.isShuttingDown || !manager.daemonIsHealthy ? nil : { manager.isPresentingNewTransfer = true })
        .focusedSceneValue(\.appOpenSettings, manager.isPresentingNewTransfer || showAddRemote || manager.isShuttingDown ? nil : { ToolActionRouter.shared.openMainPage(toolID: "rclone") })
        .sheet(isPresented: $manager.isPresentingNewTransfer) {
            NewTransferSheet()
                .environment(manager)
        }
        .sheet(isPresented: $showAddRemote) {
            AddRemoteSheet()
                .environment(manager)
        }
        .task {
            manager.modelContext = modelContext
            restoreUIState()
            if SettingsManager.shared.isToolEnabled("rclone") {
                await manager.windowDidOpen(owner: windowOwner)
            }
        }
        .onDisappear {
            pendingNewTransfer = false
            manager.windowDidClose(owner: windowOwner)
        }
        .onChange(of: manager.daemon.state) { presentPendingTransfer() }
        .onChange(of: appearsActive) { presentPendingTransfer() }
        .onChange(of: content) {
            switch content {
            case .transfers: lastContent = "transfers"
            case .activity: lastContent = "activity"
            case .devSync: lastContent = "devSync"
            case .browse: lastContent = "transfers"
            }
        }
        .onChange(of: manager.filter) {
            lastFilter = manager.filter.rawValue
        }
        .onOpenToolPage("rclone") { open(page: $0) }
    }

    private func restoreUIState() {
        if let filter = JobFilter(rawValue: lastFilter) {
            manager.filter = filter
        }
        switch lastContent {
        case "activity": content = .activity
        case "devSync": content = .devSync
        default: content = .transfers
        }
    }

    private func open(page: String) {
        pendingNewTransfer = page == "new-transfer"
        if let filter = JobFilter.allCases.first(where: { $0.rawValue == page }) {
            manager.filter = filter
            content = .transfers
            return
        }
        switch page {
        case "activity": content = .activity
        case "dev-sync": content = .devSync
        case "new-transfer": presentPendingTransfer()
        default:
            guard page.hasPrefix("remote/") else { return }
            let name = String(page.dropFirst("remote/".count))
            if let remote = manager.remotes.first(where: { $0.name == name }) {
                content = .browse(remote)
            }
        }
    }

    private func presentPendingTransfer() {
        guard pendingNewTransfer, appearsActive, NSApp.isActive else { return }
        if manager.daemonIsHealthy {
            manager.isPresentingNewTransfer = true
        } else if case .failed(let message) = manager.daemon.state {
            content = .transfers
            manager.errorBanner = message
        } else {
            return
        }
        pendingNewTransfer = false
    }

    private var paneTitle: String {
        switch content {
        case .transfers: RcloneTransferPresentation.title(for: manager.filter)
        case .browse(let remote): remote.displayName
        case .activity: "Activity"
        case .devSync: DevSyncPage.title(for: .shared)
        }
    }

    @ViewBuilder
    private var paneActions: some View {
        switch content {
        case .transfers:
            RcloneTransferActions()
        case .browse(let remote):
            LinearCaption(remote.typeLabel, monospaced: true)
        case .devSync where DevSyncManager.shared.selectedPair != nil && DevSyncManager.shared.isShowingPairSettings:
            Button("Done") { DevSyncManager.shared.isShowingPairSettings = false }
                .buttonStyle(SamLinearButtonStyle(.soft))
        default:
            EmptyView()
        }
        Button {
            manager.isPresentingNewTransfer = true
        } label: {
            Label("New Transfer", systemImage: "plus")
        }
        .buttonStyle(SamLinearButtonStyle(.soft))
        .keyboardShortcut("n")
        .disabled(!manager.daemonIsHealthy)
        .accessibilityIdentifier("rclone.new-transfer")
    }

    @ViewBuilder
    private var contentArea: some View {
        switch content {
        case .transfers:
            RcloneTransferListView()
        case .browse(let remote):
            RemoteBrowserView(remote: remote)
        case .activity:
            ActivityView()
        case .devSync:
            DevSyncPage()
        }
    }
}
