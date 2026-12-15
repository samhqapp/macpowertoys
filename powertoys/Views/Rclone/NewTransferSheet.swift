//
//  NewTransferSheet.swift
//  powertoys
//

import SwiftUI
import AppKit
import SamUI

struct NewTransferSheet: View {
    @Environment(RcloneJobManager.self) private var manager
    @Environment(\.dismiss) private var dismiss

    @State private var operation: RcloneOperation = .copy
    @State private var source = EndpointConfig()
    @State private var destination = EndpointConfig()
    @State private var extraExcludesText = ""
    @State private var didInitialize = false

    private var parsedExtraExcludes: [String] {
        extraExcludesText
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private var canStart: Bool {
        manager.daemonIsHealthy && source.isValid && destination.isValid && source.fs != destination.transferDestination(for: source)
            && !(source.isFile && operation == .sync) && !invalidSyncDestination
    }

    private var invalidSyncDestination: Bool {
        operation == .sync && !destination.allowsSyncDestination
    }

    private var operationDetail: String {
        if source.isFile && operation == .sync { return "Sync needs a source folder. Choose Copy or Move for a file." }
        if invalidSyncDestination { return "Choose a folder below the root of \(destination.remoteName). Enter its path without “..”." }
        return "The exact size is calculated by comparing both sides before files move."
    }

    var body: some View {
        SamLinearSheet("New Transfer", width: .medium, close: { dismiss() }) {
            ScrollView {
                VStack(alignment: .leading, spacing: SamLinearMetrics.appletSectionGap) {
                    operationSection
                    EndpointCard(title: "Source", config: $source, remotes: manager.remotes, chooseDirectoriesOnly: false)

                    EndpointCard(title: "Destination", config: $destination, remotes: manager.remotes, chooseDirectoriesOnly: true)
                    excludesSection
                }
            }
            .samScrollIndicators()
            .frame(height: SamLinearSpace.page * 17)
        } footer: {
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(SamLinearButtonStyle(.push))
            Button("Start Transfer") { start() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(SamLinearButtonStyle(.push))
                .disabled(!canStart)
        }
        .onAppear {
            guard !didInitialize else { return }
            operation = manager.settings.defaultOperation
            applyDefaultDestination()
            didInitialize = true
        }
        .onChange(of: manager.remotes.count) {
            guard destination.kind == .local, destination.localPath.isEmpty else { return }
            applyDefaultDestination()
        }
    }

    // MARK: Operation

    private var operationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SamLinearAppletGroup {
                SamLinearAppletRow("Operation", detail: operationDetail) {
                    SamLinearSelect(choices: RcloneOperation.allCases.map { ($0, $0.displayName) },
                                        selection: $operation, accessibilityLabel: "Operation",
                                        width: SamLinearControlWidth.wide)
                }
            }

            if operation.isDestructive {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .linearText(color: SamLinearColor.warning)
                    Text(operation == .sync
                         ? "Sync deletes files at the destination that no longer exist in the source."
                         : "Move removes files from the source after they are transferred.")
                        .linearText(SamLinearMetrics.control, color: SamLinearColor.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: SamLinearMetrics.appletGroupRadius)
                        .fill(SamLinearColor.warning.opacity(0.12))
                )
            }
        }
    }

    // MARK: Excludes

    private var excludesSection: some View {
        SamLinearAppletSection("Ignore patterns") {
            SamLinearAppletRow("Global patterns") {
                LinearCaption(
                    manager.settings.ignorePatterns.isEmpty ? "None configured" : manager.settings.ignorePatterns.joined(separator: ", "),
                    monospaced: !manager.settings.ignorePatterns.isEmpty
                )
            }
            SamLinearAppletRow("Additional excludes for this transfer", detail: "One glob per line. Used as an exclude rule for this transfer.") {
                EmptyView()
            }
            SamTextEditor("Additional ignore patterns", text: $extraExcludesText)
                .frame(height: 76)
                .padding(SamLinearMetrics.appletRowPadding)
        }
    }

    private func applyDefaultDestination() {
        guard let firstRemote = manager.remotes.first else { return }
        destination.kind = .remote
        if destination.remoteName.isEmpty {
            destination.remoteName = firstRemote.name
        }
    }

    private func start() {
        guard canStart else { return }
        manager.createTransfer(
            operation: operation,
            kind: source.isFile ? .file : .directory,
            sourceFs: source.fs,
            destinationFs: destination.transferDestination(for: source),
            sourceDisplay: source.display,
            destinationDisplay: destination.display,
            extraExcludes: parsedExtraExcludes
        )
        dismiss()
    }
}

// MARK: - Endpoint Config

struct EndpointConfig {
    var kind: EndpointKind = .local
    var localPath: String = ""
    var localIsFile = false
    var remoteName: String = ""
    var remotePath: String = ""

    var isFile: Bool { kind == .local && localIsFile }

    var allowsSyncDestination: Bool {
        guard kind == .remote else { return true }
        let components = remotePath.split(separator: "/").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return !components.contains("..") && components.contains { !$0.isEmpty && $0 != "." }
    }

    func transferDestination(for source: EndpointConfig) -> String {
        guard source.isFile else { return fs }
        let name = (source.localPath as NSString).lastPathComponent
        if kind == .local { return URL(fileURLWithPath: localPath).appendingPathComponent(name).path }
        return fs + (remotePath.isEmpty || remotePath.hasSuffix("/") ? "" : "/") + name
    }

    var fs: String {
        switch kind {
        case .local: return localPath
        case .remote: return "\(remoteName):\(remotePath)"
        }
    }

    var display: String {
        switch kind {
        case .local:
            let name = (localPath as NSString).lastPathComponent
            return name.isEmpty ? localPath : "\(name) (local)"
        case .remote:
            return remotePath.isEmpty ? "\(remoteName):" : "\(remoteName):\(remotePath)"
        }
    }

    var isValid: Bool {
        switch kind {
        case .local: return !localPath.trimmingCharacters(in: .whitespaces).isEmpty
        case .remote: return !remoteName.isEmpty
        }
    }
}

// MARK: - Endpoint Card

private struct EndpointCard: View {
    let title: String
    @Binding var config: EndpointConfig
    let remotes: [RcloneRemote]
    let chooseDirectoriesOnly: Bool

    var body: some View {
        SamLinearAppletSection(title) {
            SamLinearAppletRow("Location") {
                SamLinearSegmented(choices: [(EndpointKind.local, "Local"), (.remote, "Remote")],
                                       selection: $config.kind, accessibilityLabel: "\(title) location", sizing: .fitted)
            }
            switch config.kind {
            case .local:
                SamLinearAppletRow("Path") {
                    LinearCaption(config.localPath.isEmpty ? "No path selected" : config.localPath, monospaced: !config.localPath.isEmpty)
                    Button("Choose…") { chooseLocalPath() }
                        .buttonStyle(SamLinearButtonStyle(.soft))
                }
            case .remote:
                if remotes.isEmpty {
                    SamLinearAppletRow("Remote", value: "No remotes configured. Add one from the sidebar.")
                } else {
                    SamLinearAppletRow("Remote") {
                        SamLinearSelect(
                            choices: remotes.map { ($0.name, "\($0.name) · \($0.typeLabel)") },
                            selection: $config.remoteName,
                            accessibilityLabel: "Remote",
                            width: SamLinearControlWidth.wide
                        )
                    }
                    SamLinearAppletRow("Path within remote") {
                        SamLinearTextField("Optional", text: $config.remotePath)
                            .frame(width: SamLinearControlWidth.wide)
                    }
                }
            }
            SamLinearAppletRow("rclone path") {
                LinearCaption(config.fs.isEmpty ? "Not selected" : config.fs, monospaced: true)
            }
        }
    }

    private func chooseLocalPath() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = !chooseDirectoriesOnly
        panel.allowsMultipleSelection = false
        panel.prompt = "Select"
        if panel.runModal() == .OK, let url = panel.url {
            config.localPath = url.path
            config.localIsFile = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == false
        }
    }
}
