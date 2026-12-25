import Foundation

/// Puts rclone on a Mac that has none, for RSync UI's Install button. The Pro build downloads the pinned release and checks
/// it (`ProPackage.installRclone`); Share Control then uses the same copy.
@Observable
@MainActor
final class RcloneInstaller {
    static let shared = RcloneInstaller()
    /// 0-1 while it downloads.
    private(set) var progress: Double?
    private(set) var failure: String?

    func install(_ download: (@escaping @Sendable (Double) -> Void) async throws -> Void = ProPackage.installRclone,
                 then restart: () async -> Void = { await RcloneJobManager.shared.restartDaemon() }) async {
        guard progress == nil else { return }
        progress = 0
        failure = nil
        do {
            try await download { value in Task { @MainActor in if self.progress != nil { self.progress = value } } }
            progress = nil
            await restart()
        } catch {
            progress = nil
            failure = error.localizedDescription
            LogManager.shared.warning("rclone was not installed: \(error.localizedDescription)", source: "RcloneInstaller")
        }
    }
}
