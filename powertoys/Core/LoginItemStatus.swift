import Observation
import ServiceManagement

/// "Open at login" state for Settings and Mac Tweaks. `SMAppService.status` is a blocking call to smd
/// (65-250 ms measured on launch and when Mac Tweaks opened), so it never runs on the main actor.
@MainActor @Observable
final class LoginItemStatus {
    static let shared = LoginItemStatus()
    private(set) var status: SMAppService.Status = .notRegistered

    func refresh() async { status = await Self.read() }

    @concurrent nonisolated static func read() async -> SMAppService.Status { SMAppService.mainApp.status }
}
