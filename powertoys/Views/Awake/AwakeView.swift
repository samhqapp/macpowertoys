import SwiftUI
import SamUI

enum AwakeLayout {
    static let selectWidth: CGFloat = 140
    static let processFieldWidth: CGFloat = 100
}

enum SleepTimerPreset: Hashable, CaseIterable {
    case quarterHour, halfHour, oneHour, twoHours, custom

    var minutes: Int? {
        switch self {
        case .quarterHour: 15
        case .halfHour: 30
        case .oneHour: 60
        case .twoHours: 120
        case .custom: nil
        }
    }

    var title: String {
        switch self {
        case .quarterHour: "15 min"
        case .halfHour: "30 min"
        case .oneHour: "1 h"
        case .twoHours: "2 h"
        case .custom: "Custom"
        }
    }
}

struct SleepTimerCard: View {
    var service = SleepTimerService.shared
    @State private var awake = AwakeService.shared
    @State private var preset = SleepTimerPreset.halfHour
    @State private var customMinutes = 45

    private var minutes: Int { preset.minutes ?? customMinutes }

    var body: some View {
        VStack(alignment: .leading, spacing: SamLinearMetrics.appletCaptionBelow) {
            SamLinearAppletSection("Sleep timer") {
                if let deadline = service.deadline {
                    running(until: deadline)
                } else {
                    idle
                }
            }
            if service.deadline != nil {
                SamLinearBanner(awake.isActive ? .warning : .info,
                                    title: awake.isActive
                                        ? "Keep awake is on. The Mac still sleeps when the timer ends."
                                        : "Keep awake is off while the sleep timer runs.")
            }
        }
        .buttonStyle(SamLinearButtonStyle(.soft))
        .transformEnvironment(\.samLinearControlLook) { if $0 == nil { $0 = .quietRaised } }
    }

    @ViewBuilder
    private var idle: some View {
        SamLinearAppletRow("Sleep after", systemImage: "moon") {
            SamLinearSegmented(choices: SleepTimerPreset.allCases.map { ($0, $0.title) },
                                   selection: $preset, accessibilityLabel: "Sleep after", sizing: .fitted)
                .accessibilityIdentifier("awake.sleep-timer.preset")
        }
        if preset == .custom {
            SamLinearAppletRow("Custom time", systemImage: "clock") {
                SamStepperField("Minutes", value: $customMinutes,
                                    in: 1...SleepTimerService.maximumMinutes, step: 5, unit: "min")
            }
        }
        SamLinearAppletRow("Sleep the Mac",
                               detail: awake.isActive ? "Starting this turns keep awake off." : "The Mac sleeps when the time ends.",
                               systemImage: "powersleep") {
            Button("Start Timer") { service.start(minutes: minutes) }
                .accessibilityIdentifier("awake.sleep-timer.start")
        }
    }

    private func running(until deadline: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            SamLinearAppletRow(AwakeService.duration(service.remaining(at: context.date) ?? 0),
                                   detail: "Mac sleeps at \(deadline.formatted(date: .omitted, time: .shortened))",
                                   systemImage: "timer") {
                Button("Cancel") { service.cancel() }
                    .accessibilityIdentifier("awake.sleep-timer.cancel")
            }
        }
    }
}

private struct AwakeStatusRow: View {
    @State private var service = AwakeService.shared

    var body: some View {
        VStack(alignment: .leading, spacing: SamLinearMetrics.appletCaptionBelow) {
            SamLinearAppletSection("Status") {
                // shortcut: SamLinearAppletRow (SamUI 2.4.7) has a String label only; use it once it takes a status dot.
                HStack(spacing: SamLinearMetrics.appletRowGap) {
                    SamStatus(service.statusText, state: service.isActive ? .online : .offline, textRole: .row)
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Turn Off") { service.setMode(.passive) }
                        .disabled(service.configuration.mode == .passive)
                }
                .padding(.horizontal, SamLinearMetrics.appletRowPadding)
                .linearRowHeight()
            }
            if let error = service.assertionError { SamBanner(error, tone: .error) }
        }
        .buttonStyle(SamLinearButtonStyle(.soft))
    }
}

/// The whole Awake tool: the main window page hosts it, since Awake has no window.
struct AwakeSettingsView: View {
    @State private var service = AwakeService.shared
    @State private var hours = 0
    @State private var minutes = 30
    @State private var expiration = Date().addingTimeInterval(3600)
    @State private var processID = ""
    @State private var processError: String?
    @State private var presetToRemove: TimeInterval?
    @State private var presetMinutes = 30
    @State private var pendingMode: AwakeMode?
    @AppStorage("tool.awake.animatedMenuBarIcon") private var animatedIcon = true
    @AppStorage(AwakeMenuBarStyle.key) private var menuBarStyle = AwakeMenuBarStyle.eye

    private var duration: TimeInterval { TimeInterval(hours * 3600 + minutes * 60) }
    private var shownMode: AwakeMode { pendingMode ?? service.configuration.mode }

    var body: some View {
        VStack(alignment: .leading, spacing: SamLinearMetrics.appletSectionGap) {
            AwakeStatusRow()
            modes
            quickTimes
            SleepTimerCard()
            process
        }
        .buttonStyle(SamLinearButtonStyle(.soft))
        .transformEnvironment(\.samLinearControlLook) { if $0 == nil { $0 = .quietRaised } }
        .onAppear {
            let seconds = AwakeService.pickerSeconds(service.configuration.intervalSeconds)
            hours = min(168, seconds / 3600)
            minutes = (seconds / 60) % 60
            expiration = service.configuration.expiresAt ?? Date().addingTimeInterval(3600)
        }
        .onChange(of: service.configuration.mode) { _, _ in pendingMode = nil }
        .confirmationDialog("Remove this quick time?", isPresented: Binding(
            get: { presetToRemove != nil }, set: { if !$0 { presetToRemove = nil } }
        )) {
            Button("Remove", role: .destructive) {
                service.setPresets(service.configuration.presets.filter { $0 != presetToRemove })
                presetToRemove = nil
            }
        }
    }

    private var modes: some View {
        SamLinearAppletSection("Session") {
            SamLinearAppletRow("Keep awake", systemImage: "cup.and.saucer") {
                SamLinearSelect(choices: [(AwakeMode.passive, "Off"), (.indefinite, "Indefinitely"),
                                              (.timed, "For a duration"), (.until, "Until a time")],
                                    selection: Binding(get: { shownMode }, set: pickMode),
                                    accessibilityLabel: "Keep awake", width: AwakeLayout.selectWidth)
                    .accessibilityIdentifier("awake.mode")
            }
            SamLinearAppletRow("Keep display on", systemImage: "display") {
                Toggle("Keep Display On", isOn: Binding(
                    get: { service.configuration.keepDisplayOn }, set: service.setKeepDisplayOn
                )).toggleStyle(SamLinearSwitchStyle())
                .accessibilityIdentifier("awake.keep-display-on")
            }
            SamLinearAppletRow("Menu bar symbol", systemImage: "eye") {
                SamLinearSegmented(choices: AwakeMenuBarStyle.allCases.map { ($0, $0.title) },
                                       selection: $menuBarStyle, accessibilityLabel: "Menu bar symbol", sizing: .fitted)
                    .accessibilityIdentifier("awake.menu-bar-symbol")
            }
            SamLinearAppletRow("Animate menu bar icon", systemImage: "sparkles") {
                Toggle("Animate menu bar icon", isOn: $animatedIcon).toggleStyle(SamLinearSwitchStyle())
                    .accessibilityIdentifier("awake.animated-menu-bar-icon")
            }
            if shownMode == .timed || duration == 0 {
                SamLinearAppletRow("Duration", systemImage: "hourglass") {
                    HStack(spacing: SamLinearMetrics.appletActionGap) {
                        SamStepperField("Hours", value: $hours, in: 0...168, unit: "h")
                        SamStepperField("Minutes", value: $minutes, in: 0...59, step: 5, unit: "min")
                        Button("Start") { start(.timed) }.disabled(duration == 0)
                    }
                }
            }
            if shownMode == .until {
                SamLinearAppletRow("End time", systemImage: "calendar.badge.clock") {
                    HStack(spacing: SamLinearMetrics.appletActionGap) {
                        SamLinearDateField("End time", selection: $expiration, minimum: Date())
                        Button("Start") { start(.until) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var quickTimes: some View {
        SamLinearAppletSection("Quick times") {
            ScrollView(.horizontal) {
                HStack(spacing: SamLinearMetrics.appletActionGap) {
                    ForEach(service.configuration.presets, id: \.self) { seconds in
                        Button(quickTimeLabel(seconds)) { service.setMode(.timed, duration: seconds) }
                            .fixedSize()
                            .contextMenu { Button("Remove Preset", role: .destructive) { presetToRemove = seconds } }
                    }
                }
                .padding(.horizontal, SamLinearMetrics.appletRowPadding)
                .linearRowHeight()
            }
            .samScrollIndicators()
            SamLinearAppletRow("New preset", detail: "Save up to eight durations.", systemImage: "plus.circle") {
                HStack(spacing: SamLinearMetrics.appletActionGap) {
                    SamStepperField("Preset minutes", value: $presetMinutes, in: 1...10_080, unit: "min")
                    Button("Add") {
                        service.setPresets(service.configuration.presets + [TimeInterval(presetMinutes * 60)])
                    }
                    .disabled(service.configuration.presets.count >= 8
                              || service.configuration.presets.contains(TimeInterval(presetMinutes * 60)))
                }
            }
        }
    }

    private var process: some View {
        VStack(alignment: .leading, spacing: SamLinearMetrics.appletCaptionBelow) {
            SamLinearAppletSection("Attach to a process") {
                SamLinearAppletRow("Process ID", detail: processHelp, systemImage: "number") {
                    HStack(spacing: SamLinearMetrics.appletActionGap) {
                        SamLinearTextField("Process ID", text: $processID, onSubmit: attach)
                            .frame(width: AwakeLayout.processFieldWidth)
                        Button("Attach", action: attach).fixedSize()
                        if service.configuration.attachedProcessID != nil {
                            Button("Detach") { service.attach(to: nil) }.fixedSize()
                        }
                    }
                }
            }
            if let processError { SamBanner(processError, tone: .error) }
        }
    }

    private var processHelp: String {
        service.configuration.attachedProcessID.map { "Stops when PID \(String($0)) exits." }
            ?? "Stops when this process exits."
    }

    /// Duration and end time are hidden until their mode is picked, so those modes wait for Start.
    private func pickMode(_ mode: AwakeMode) {
        if mode == .timed || mode == .until {
            pendingMode = mode
        } else {
            pendingMode = nil
            service.setMode(mode)
        }
    }

    private func start(_ mode: AwakeMode) {
        pendingMode = nil
        if mode == .timed {
            service.setMode(.timed, duration: duration)
        } else {
            service.setMode(.until, until: expiration)
        }
    }

    private func quickTimeLabel(_ seconds: TimeInterval) -> String {
        AwakeService.presetLabel(seconds)
            .replacingOccurrences(of: "min", with: " min")
            .replacingOccurrences(of: "h", with: " h")
    }

    private func attach() {
        guard let id = Int32(processID.trimmingCharacters(in: .whitespaces)), id > 0 else {
            processError = "Enter a positive process ID."
            return
        }
        guard service.attach(to: id) else {
            processError = "Enter the ID of a running process."
            return
        }
        processError = nil
        if service.configuration.mode == .passive { service.setMode(.indefinite) }
    }
}
