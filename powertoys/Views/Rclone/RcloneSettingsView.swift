import Foundation
import SamUI
import SwiftUI

nonisolated enum RcloneBandwidthInput {
    static func error(for value: String) -> String? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.lowercased() != "off" else { return nil }
        let pattern = #"^[0-9]+(?:\.[0-9]+)?(?:[KMGTPE]i?)?(?:B)?$"#
        guard value.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil else {
            return "Use a rate such as 10M, 1.5GiB, or off."
        }
        return nil
    }
}

struct RcloneSettingsView: View {
    static func openBinarySettings() {
        ToolPages.select(ToolPages.page("binary", for: "rclone"), for: "rclone")
        ToolActionRouter.shared.openMainPage(toolID: "rclone")
    }

    @Environment(\.toolSettingsPage) private var page
    @State private var manager = RcloneJobManager.shared
    @AppStorage("tool.rclone.startAtLaunch") private var startAtLaunch = false
    @AppStorage("tool.rclone.animatedMenuBarIcon") private var animatedIcon = true
    @AppStorage(RcloneDefaults.ignorePatternsKey) private var ignorePatterns = RcloneDefaults.ignorePatterns
    @AppStorage(RcloneDefaults.transfersKey) private var transfers = RcloneDefaults.transfers
    @AppStorage(RcloneDefaults.checkersKey) private var checkers = RcloneDefaults.checkers
    @AppStorage(RcloneDefaults.bandwidthLimitKey) private var bandwidthLimit = RcloneDefaults.bandwidthLimit
    @AppStorage(RcloneDefaults.defaultOperationKey) private var defaultOperation = RcloneDefaults.defaultOperation
    @AppStorage(RcloneDefaults.maxRetriesKey) private var maxRetries = RcloneDefaults.maxRetries
    @AppStorage(RcloneDefaults.retryBackoffKey) private var retryBackoff = RcloneDefaults.retryBackoff
    @AppStorage(RcloneDefaults.lowLevelRetriesKey) private var lowLevelRetries = RcloneDefaults.lowLevelRetries
    @AppStorage(RcloneDefaults.maxConcurrentJobsKey) private var maxConcurrentJobs = RcloneDefaults.maxConcurrentJobs
    @AppStorage(RcloneDefaults.binaryPathKey) private var binaryPath = RcloneDefaults.binaryPath

    var body: some View {
        VStack(alignment: .leading, spacing: SamLinearMetrics.appletSectionGap) {
            if page == nil || page == "engine" { syncEngineSection }
            if page == nil || page == "limits" { transfersSection }
            if page == nil || page == "ignore" { ignorePatternsSection }
            if page == nil || page == "retries" { retriesSection }
            if page == nil || page == "binary" { binarySection }
        }
        .onChange(of: startAtLaunch) { _, enabled in
            Task { await RcloneJobManager.shared.backgroundPreferenceDidChange(enabled: enabled) }
        }
        .onChange(of: binaryPath) { if manager.rcloneIsMissing { Task { await manager.restartDaemon() } } }
    }

    @ViewBuilder private var syncEngineSection: some View {
        RSyncEngineBanner()
        SamLinearAppletSection("Sync engine") {
            SamLinearAppletRow("Status", detail: "Runs while a page needs it or a transfer is active.", systemImage: "bolt.horizontal") {
                Text(manager.engineSummary).linearText(color: SamLinearColor.appletSecondary)
                Button("Restart") { Task { await manager.restartDaemon() } }.buttonStyle(SamLinearButtonStyle(.push))
                    .disabled(!manager.isDaemonRunning || !manager.activeJobs.isEmpty)
            }
            SamLinearAppletRow("Start at launch", detail: "Ready after sign-in.", systemImage: "power") {
                Toggle("Start at launch", isOn: $startAtLaunch).labelsHidden().toggleStyle(SamLinearSwitchStyle())
            }
            SamLinearAppletRow("Animate menu bar icon", detail: "Briefly, when a transfer starts.", systemImage: "sparkles") {
                Toggle("Animate menu bar icon", isOn: $animatedIcon).labelsHidden().toggleStyle(SamLinearSwitchStyle())
            }
        }
    }

    private var transfersSection: some View {
        SamLinearAppletSection("Limits") {
            SamLinearAppletRow("Speed limit", detail: "Leave blank or enter off for no limit.", systemImage: "speedometer") {
                SamLinearTextField("10M, 1.5GiB, or off", text: $bandwidthLimit, error: RcloneBandwidthInput.error(for: bandwidthLimit))
                    .frame(width: SamLinearControlWidth.wide)
                    .accessibilityLabel("Speed limit")
            }
            SamLinearAppletRow("New transfers start as", systemImage: "arrow.left.arrow.right") {
                SamLinearSelect(
                    choices: RcloneOperation.allCases.map { ($0.rawValue, $0.displayName) },
                    selection: $defaultOperation,
                    accessibilityLabel: "New transfers start as",
                    width: SamLinearControlWidth.wide
                )
            }
            SamLinearAppletRow("Transfers at once", detail: "The others wait in the queue.", systemImage: "square.3.layers.3d") {
                SamStepperField("Transfers at once", value: $maxConcurrentJobs, in: 1...16)
            }
            SamLinearAppletRow("Files copied at once", detail: "In each transfer.", systemImage: "square.stack") {
                SamStepperField("Files copied at once", value: $transfers, in: 1...64)
            }
            SamLinearAppletRow("Files compared at once", detail: "In each transfer, to find what changed.", systemImage: "checkmark.circle") {
                SamStepperField("Files compared at once", value: $checkers, in: 1...128)
            }
        }
    }

    private var ignorePatternsSection: some View {
        SamLinearAppletSection("Ignore patterns") {
            SamTextEditor("Ignore patterns", text: $ignorePatterns)
                .frame(height: SamLinearSpace.section * 8)
                .help("One pattern per line, such as *.tmp. Matching files are skipped.")
                .padding(SamLinearMetrics.appletRowPadding)
        }
    }

    private var retriesSection: some View {
        SamLinearAppletSection("Retries") {
            SamLinearAppletRow("Max retries", systemImage: "arrow.counterclockwise") {
                SamStepperField("Max retries", value: $maxRetries, in: 0...20)
            }
            SamLinearAppletRow("Wait before a retry", detail: "The wait doubles after each failed try.", systemImage: "hourglass") {
                SamStepperField(
                    "Wait before a retry",
                    value: Binding(get: { Int(retryBackoff) }, set: { retryBackoff = Double($0) }),
                    in: 0...300,
                    unit: "s"
                )
            }
            SamLinearAppletRow("Request retries", detail: "Tries for one failed network request.", systemImage: "arrow.triangle.2.circlepath") {
                SamStepperField("Request retries", value: $lowLevelRetries, in: 1...50)
            }
        }
    }

    @ViewBuilder private var binarySection: some View {
        RSyncEngineBanner()
        SamLinearAppletSection("rclone location") {
            SamLinearAppletRow("Path to rclone", detail: "Leave blank to find it automatically.", systemImage: "terminal") {
                SamLinearTextField("Automatic", text: $binaryPath)
                    .frame(width: SamLinearControlWidth.wide)
                    .accessibilityLabel("Path to rclone")
            }
        }
    }
}

/// A whole-number setting row in a filled group: the label and the shared stepper field.
struct StepperField: View {
    let label: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var suffix: String?

    init(label: String, value: Binding<Int>, range: ClosedRange<Int>, format: IntegerFormatStyle<Int> = .number, suffix: String? = nil) {
        self.label = label; _value = value; self.range = range; self.suffix = suffix
    }

    /// Settings stored as `Double` (seconds) step in whole units.
    init(label: String, value: Binding<Double>, range: ClosedRange<Double>,
         format: FloatingPointFormatStyle<Double> = .number, suffix: String? = nil) {
        self.label = label
        _value = Binding(get: { Int(value.wrappedValue.rounded()) }, set: { value.wrappedValue = Double($0) })
        self.range = Int(range.lowerBound)...Int(range.upperBound)
        self.suffix = suffix
    }

    var body: some View {
        SamLinearAppletRow(label) {
            SamStepperField(label, value: $value, in: range, unit: suffix)
        }
    }
}
