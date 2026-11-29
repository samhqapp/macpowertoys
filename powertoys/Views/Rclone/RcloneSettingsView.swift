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
    @AppStorage("tool.rclone.startAtLaunch") private var startAtLaunch = false
    @AppStorage("app.showTray") private var showTray = true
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
            syncEngineSection
            transfersSection
            ignorePatternsSection
            retriesSection
            binarySection
        }
        .onChange(of: startAtLaunch) { _, enabled in
            Task { await RcloneJobManager.shared.backgroundPreferenceDidChange(enabled: enabled) }
        }
    }

    private var syncEngineSection: some View {
        SamLinearAppletSection("Sync engine") {
            SamLinearAppletRow("Start at launch", detail: "Ready after sign-in.", systemImage: "power") {
                Toggle("Start at launch", isOn: $startAtLaunch).labelsHidden().toggleStyle(SamLinearSwitchStyle())
            }
            SamLinearAppletRow("Show transfer status", detail: "In the MacPowerToys menu bar.", systemImage: "menubar.rectangle") {
                Toggle("Show transfer status", isOn: $showTray).labelsHidden().toggleStyle(SamLinearSwitchStyle())
            }
            SamLinearAppletRow("Animate menu bar icon", detail: "Briefly, when a transfer starts.", systemImage: "sparkles") {
                Toggle("Animate menu bar icon", isOn: $animatedIcon).labelsHidden().toggleStyle(SamLinearSwitchStyle())
            }
            SamLinearAppletRow("Retry interrupted transfers", value: "On", systemImage: "arrow.clockwise")
                .help("Always on; unfinished transfers resume.")
        }
    }

    private var transfersSection: some View {
        SamLinearAppletSection("Transfers") {
            SamLinearAppletRow("Parallel transfers", detail: "Files copied at the same time.", systemImage: "square.stack") {
                SamStepperField("Parallel transfers", value: $transfers, in: 1...64)
            }
            SamLinearAppletRow("Checkers", detail: "Remote checks at the same time.", systemImage: "checkmark.circle") {
                SamStepperField("Checkers", value: $checkers, in: 1...128)
            }
            SamLinearAppletRow("Bandwidth limit", detail: "Leave blank or enter off for no limit.", systemImage: "speedometer") {
                SamLinearTextField("10M, 1.5GiB, or off", text: $bandwidthLimit, error: RcloneBandwidthInput.error(for: bandwidthLimit))
                    .frame(width: SamLinearControlWidth.wide)
            }
            SamLinearAppletRow("Default operation", systemImage: "arrow.left.arrow.right") {
                SamLinearSelect(
                    choices: RcloneOperation.allCases.map { ($0.rawValue, $0.displayName) },
                    selection: $defaultOperation,
                    accessibilityLabel: "Default operation",
                    width: SamLinearControlWidth.wide
                )
            }
        }
    }

    private var ignorePatternsSection: some View {
        SamLinearAppletSection("Ignore patterns") {
            SamTextEditor("Ignore patterns", text: $ignorePatterns)
                .frame(height: SamLinearSpace.section * 8)
                .help("One glob per line. Used as an exclude rule.")
                .padding(SamLinearMetrics.appletRowPadding)
        }
    }

    private var retriesSection: some View {
        SamLinearAppletSection("Retries") {
            SamLinearAppletRow("Max retries", systemImage: "arrow.counterclockwise") {
                SamStepperField("Max retries", value: $maxRetries, in: 0...20)
            }
            SamLinearAppletRow("Retry backoff", detail: "The wait doubles after each failed try.", systemImage: "hourglass") {
                SamStepperField(
                    "Retry backoff",
                    value: Binding(get: { Int(retryBackoff) }, set: { retryBackoff = Double($0) }),
                    in: 0...300,
                    unit: "s"
                )
            }
            SamLinearAppletRow("Low-level retries", systemImage: "arrow.triangle.2.circlepath") {
                SamStepperField("Low-level retries", value: $lowLevelRetries, in: 1...50)
            }
            SamLinearAppletRow("Concurrent jobs", systemImage: "square.3.layers.3d") {
                SamStepperField("Concurrent jobs", value: $maxConcurrentJobs, in: 1...16)
            }
        }
    }

    private var binarySection: some View {
        SamLinearAppletSection("rclone binary") {
            SamLinearAppletRow("rclone binary path", detail: "Leave blank to use the detected binary.", systemImage: "terminal") {
                SamLinearTextField("Auto-detected", text: $binaryPath)
                    .frame(width: SamLinearControlWidth.wide)
                    .accessibilityLabel("rclone binary path")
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
