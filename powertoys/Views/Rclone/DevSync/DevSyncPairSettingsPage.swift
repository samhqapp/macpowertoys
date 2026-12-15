//
//  DevSyncPairSettingsPage.swift
//  powertoys
//

import SwiftUI
import SamUI

struct DevSyncRulesSection: View {
    @Binding var configuration: DevSyncConfiguration
    var title: String?

    @State private var isEditingPatterns = false
    @State private var isEditingSkipPatterns = false

    var body: some View {
        RSyncGroup(title: title) {
            SamLinearAppletRow("Skip caches, dependencies, build outputs, and tmp") {
                Button("Extra patterns…") { isEditingSkipPatterns = true }
                    .buttonStyle(SamLinearButtonStyle(.soft))
                    .popover(isPresented: $isEditingSkipPatterns, arrowEdge: .bottom) {
                        patternEditor(
                            "Extra skip patterns",
                            patterns: $configuration.policy.explicitExcludes,
                            help: "One glob per line. A trailing slash matches a folder anywhere. The built-in list already covers node_modules, caches, build outputs, and tmp."
                        ).samOpaquePopover()
                    }
                Toggle("Skip caches, dependencies, build outputs, and tmp", isOn: $configuration.policy.skipCommonCaches)
                    .labelsHidden().toggleStyle(SamLinearSwitchStyle())
            }
            .help("Git-tracked content inside a skipped folder still syncs.")
            SamLinearAppletRow("Back up ignored sensitive and local files") {
                Button("Edit patterns…") { isEditingPatterns = true }
                    .buttonStyle(SamLinearButtonStyle(.soft))
                    .popover(isPresented: $isEditingPatterns, arrowEdge: .bottom) {
                        patternEditor("Sensitive patterns", patterns: $configuration.policy.sensitivePatterns, help: "One glob per line.").samOpaquePopover()
                    }
                Toggle("Back up ignored sensitive and local files", isOn: $configuration.policy.includeIgnoredSensitiveFiles)
                    .labelsHidden().toggleStyle(SamLinearSwitchStyle())
            }
            RSyncSwitchRow("Include Git object store", isOn: $configuration.policy.includeGitMetadata)
            RSyncSwitchRow("Include Git LFS objects", isOn: $configuration.policy.includeGitLFSObjects)
            metadataRow(title: "Preserve extended attributes", selection: $configuration.metadata.xattrs)
            metadataRow(title: "Preserve permissions", selection: $configuration.metadata.permissions)
            metadataRow(title: "Preserve hard links", selection: $configuration.metadata.hardLinks)
        }
    }

    private func patternEditor(_ title: String, patterns: Binding<[String]>, help: String) -> some View {
        DevSyncPatternEditor(title: title, patterns: patterns, help: help).samFocusPolicy()
    }

    private func metadataRow(title: String, selection: Binding<DevMetadataOption>) -> some View {
        SamLinearAppletRow(title) {
            SamLinearSegmented(choices: [(DevMetadataOption.auto, "Auto"), (.on, "On"), (.off, "Off")],
                                   selection: selection, accessibilityLabel: title)
        }
    }
}

/// Keeps the typed text and saves once when the popover closes, so a half-typed glob such as `*` never applies.
private struct DevSyncPatternEditor: View {
    let title: String
    @Binding var patterns: [String]
    let help: String

    @State private var text = ""

    var body: some View {
        SamLinearAppletSection(title) {
            SamTextEditor(title, text: $text)
                .frame(width: SamLinearControlWidth.regular * 2, height: SamLinearSpace.page * 8)
                .padding(SamLinearMetrics.appletRowPadding)
                .help(help)
        }
        .padding(SamLinearMetrics.appletGutter)
        .onAppear { text = patterns.joined(separator: "\n") }
        .onDisappear {
            let parsed = RcloneDefaults.parsePatterns(text)
            if parsed != patterns { patterns = parsed }
        }
    }
}

struct DevSyncActivitySection: View {
    @Binding var configuration: DevSyncConfiguration
    var title: String?

    @State private var isShowingAdvanced = false

    var body: some View {
        RSyncGroup(title: title) {
            SamLinearAppletRow("Activity preset") {
                SamLinearSelect(choices: DevActivityPreset.allCases.map { ($0, $0.displayName) }, selection: Binding(
                    get: { configuration.activityPreset },
                    set: { preset in
                        configuration.activityPreset = preset
                        configuration.timing = preset.timing
                    }
                ), accessibilityLabel: "Activity preset", width: SamLinearControlWidth.wide)
            }
            SamLinearAppletRow("Advanced timing") {
                SamLinearIconButton(
                    systemImage: isShowingAdvanced ? "chevron.up" : "chevron.down",
                    help: isShowingAdvanced ? "Hide advanced timing" : "Show advanced timing",
                    size: SamLinearMetrics.appletRowAction
                ) { isShowingAdvanced.toggle() }
            }
            if isShowingAdvanced {
                StepperField(label: "Quiet period", value: $configuration.timing.quietPeriodSeconds, range: 0...600, format: .number, suffix: "s")
                StepperField(label: "Minimum project interval", value: $configuration.timing.minimumProjectIntervalSeconds, range: 0...3_600, format: .number, suffix: "s")
                StepperField(label: "Activity checkpoint", value: $configuration.timing.continuousCheckpointSeconds, range: 0...7_200, format: .number, suffix: "s")
                StepperField(label: "Large file quiet period", value: $configuration.timing.largeFileQuietSeconds, range: 0...3_600, format: .number, suffix: "s")
                StepperField(label: "Large file warning", value: largeFileWarningGigabytes, range: 1...512, format: .number, suffix: "GB")
            }
        }
    }

    private var largeFileWarningGigabytes: Binding<Int> {
        Binding(
            get: { max(1, Int(configuration.performance.largeFileWarningBytes / 1_073_741_824)) },
            set: { configuration.performance.largeFileWarningBytes = Int64($0) * 1_073_741_824 }
        )
    }
}

// MARK: - Page

struct DevSyncPairSettingsPage: View {
    let pair: DevSyncPair
    let manager: DevSyncManager

    @State private var configuration: DevSyncConfiguration?
    @State private var isConfirmingRemoval = false
    @State private var pendingConfiguration: DevSyncConfiguration?
    @State private var pendingDropCount = 0

    private var savedConfiguration: DevSyncConfiguration {
        manager.pairs.first { $0.id == pair.id }?.configuration ?? pair.configuration
    }

    private var isConfirmingDrop: Binding<Bool> {
        Binding(
            get: { pendingConfiguration != nil },
            set: { if !$0 { pendingConfiguration = nil } }
        )
    }

    var body: some View {
        SamLinearPaneBody {
            if let message = manager.errorBanner {
                SamLinearBanner(.error, title: message) {
                    Button("Dismiss") { manager.errorBanner = nil }
                }
            }
            if let configuration {
                let binding = Binding(
                    get: { configuration },
                    set: { newValue in
                        let policyChanged = newValue.policy != savedConfiguration.policy
                        self.configuration = newValue
                        Task {
                            if policyChanged {
                                let count = await manager.engine.mirrorDropCount(pairID: pair.id, policy: newValue.policy)
                                guard self.configuration == newValue else { return }
                                guard let count else {
                                    self.configuration = savedConfiguration
                                    manager.errorBanner = "Could not preview the new rules. Check the Mac folder and try again. The rules were not saved."
                                    return
                                }
                                if count > 0 {
                                    pendingDropCount = count
                                    pendingConfiguration = newValue
                                    return
                                }
                            }
                            await save(newValue)
                        }
                    }
                )
                modeCard
                DevSyncRulesSection(configuration: binding, title: "Rules")
                DevSyncActivitySection(configuration: binding, title: "Activity")
                DevSyncSafetySection(configuration: binding)
                DevSyncPowerSection(configuration: binding)
                Button("Remove Pair…", role: .destructive) { isConfirmingRemoval = true }
                    .buttonStyle(SamLinearButtonStyle(.destructive))
                    .help("Files stay on both drives. The safety store is kept.")
            }
        }
        .onAppear { configuration = pair.configuration }
        .confirmationDialog("Remove \"\(pair.displayName)\"?", isPresented: $isConfirmingRemoval) {
            Button("Remove pair", role: .destructive) {
                Task { await manager.removePair(pairID: pair.id, deleteSafetyStore: false) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removing the pair stops syncing. It keeps every file on both drives and keeps the safety store.")
        }
        .confirmationDialog("Move \(DevSyncFormat.count(pendingDropCount, singular: "file", plural: "files")) out of the mirror?", isPresented: isConfirmingDrop, presenting: pendingConfiguration) { pending in
            Button("Save") { Task { await save(pending) } }
            Button("Cancel", role: .cancel) { configuration = savedConfiguration }
        } message: { _ in
            Text("The new rules skip files that are already on the external drive. The next sync moves them to the Safety Store. The copies on this Mac stay.")
        }
    }

    private func save(_ newValue: DevSyncConfiguration) async {
        let saved = await manager.updateConfiguration(pairID: pair.id, configuration: newValue)
        if !saved, configuration == newValue { configuration = savedConfiguration }
    }

    private var modeCard: some View {
        SamLinearAppletSection("Mode") {
            SamLinearAppletRow(pair.mode.displayName, detail: pair.mode.summary) { EmptyView() }
            SamLinearAppletRow("Internal root") { LinearCaption(pair.internalRoot.path, monospaced: true) }
            SamLinearAppletRow("External root") { LinearCaption(pair.externalRoot.path, monospaced: true) }
        }
    }
}

private struct DevSyncSafetySection: View {
    @Binding var configuration: DevSyncConfiguration

    private var reserveGigabytes: Binding<Int> {
        Binding(
            get: { max(0, Int(configuration.safety.minimumFreeSpaceReserveBytes / 1_073_741_824)) },
            set: { configuration.safety.minimumFreeSpaceReserveBytes = Int64($0) * 1_073_741_824 }
        )
    }

    var body: some View {
        SamLinearAppletSection("Safety") {
            StepperField(label: "Keep overwritten files", value: $configuration.safety.retainOverwritesDays, range: 0...365, format: .number, suffix: "days")
            StepperField(label: "Keep deleted files", value: $configuration.safety.retainDeletesDays, range: 0...365, format: .number, suffix: "days")
            StepperField(label: "Keep resolved conflicts", value: $configuration.safety.retainResolvedConflictsDays, range: 0...365, format: .number, suffix: "days")
            StepperField(label: "Free space reserve", value: reserveGigabytes, range: 0...512, format: .number, suffix: "GB")
            RSyncSwitchRow("Protect destination changes", isOn: $configuration.safety.protectDestinationDrift)
            RSyncSwitchRow("Repair missing links automatically", isOn: $configuration.safety.autoRepairMissingLinks)
        }
    }
}

private struct DevSyncPowerSection: View {
    @Binding var configuration: DevSyncConfiguration

    var body: some View {
        SamLinearAppletSection("Power") {
            RSyncSwitchRow("Pause in Low Power Mode", isOn: $configuration.power.pauseOnLowPowerMode)
            RSyncSwitchRow("Large transfers require power", isOn: $configuration.power.largeTransfersRequirePower)
        }
    }
}
