#if MPT_EXTRAS
import Foundation

/// The two script languages a host can answer. Both scripts go in on stdin, so the login shell (fish, zsh, cmd or
/// PowerShell) never reads their syntax, and both print "@os <name>" first, which tells who answered.
nonisolated enum PortmanRemoteShell: Sendable {
    case posix, windows

    var command: [String] {
        switch self {
        case .posix: ["sh", "-s"]
        case .windows: ["powershell", "-NoProfile", "-NonInteractive", "-Command", "-"]
        }
    }

    /// PowerShell alone needs 5 s to start on a busy PC.
    var extraTime: TimeInterval { self == .windows ? 20 : 0 }

    /// Whether the script ran on its own system; nil when nothing in the output says so.
    private static func answered(_ result: SSHProcessResult) -> Bool? {
        guard let line = result.standardOutput.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("@os ") })
        else { return nil }
        // Git for Windows can put its own `sh` on the PATH, which has no Linux files to read.
        return !["MINGW", "MSYS", "CYGWIN", "Windows_NT"].contains { line.dropFirst(4).hasPrefix($0) }
    }

    /// Runs `attempt` in the shell that answered last time (`sh` at first), then in the other one when the host has
    /// no such shell. Status 255 is ssh's own error, so the host was never asked.
    static func run(startingWith known: Self = .posix, _ attempt: (Self) async throws -> SSHProcessResult)
        async throws -> (shell: Self, result: SSHProcessResult) {
        let first = try await attempt(known)
        if answered(first) ?? (first.status == 0 || first.status == 255) { return (known, first) }
        let other: Self = known == .posix ? .windows : .posix
        let second = try await attempt(other)
        return answered(second) == true ? (other, second) : (known, first)
    }
}
#endif
