import Foundation

nonisolated enum AppShutdownStep: String, CaseIterable {
    #if MPT_EXTRAS
    case fan = "Fan Auto restoration"
    #endif
    case colorPicker = "Saving Color Picker history and projects"
    case rsync = "Saving RSync UI and stopping its engine"
    case logs = "Saving logs"

    // Color Picker colors and RSync transfers are lost if quit continues. Fans are not left forced: the root
    // helper restores Auto when this app's connection ends (FanManualLease.clientEnded).
    var holdsUserState: Bool { self == .colorPicker || self == .rsync }
}

nonisolated enum QuitDecision: Equatable {
    case terminate, ask, cancel

    static func after(failed step: AppShutdownStep, systemQuit: Bool, appIsActive: Bool) -> QuitDecision {
        guard step.holdsUserState, !systemQuit else { return .terminate }
        return appIsActive ? .ask : .cancel
    }
}

nonisolated struct QuitRefusal: LocalizedError {
    let decision: QuitDecision
    let underlying: any Error

    var errorDescription: String? { underlying.localizedDescription }
}
