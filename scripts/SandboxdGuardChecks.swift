import Foundation

@main enum SandboxdGuardChecks {
    static func main() {
        let a = SandboxdPolicy.Target(pid: 10, started: 1), reused = SandboxdPolicy.Target(pid: 10, started: 2)
        func sample(_ threads: Int, _ target: SandboxdPolicy.Target) -> SandboxdPolicy.Sample { .init(target: target, threads: threads) }
        let clean = SandboxdPolicy.History()

        var policy = SandboxdPolicy()
        precondition(policy.decide(sample(39, a), uptime: 0, now: 0, history: clean) == .healthy)
        precondition(policy.decide(sample(40, a), uptime: 30, now: 30, history: clean) == .watching, "one check is not enough")
        precondition(policy.decide(sample(72, a), uptime: 60, now: 60, history: clean) == .restart)

        // A healthy check, an unreadable one, a long gap or a reused pid each start the count again.
        for breaker in [sample(1, a), nil] {
            policy = SandboxdPolicy()
            _ = policy.decide(sample(70, a), uptime: 0, now: 0, history: clean)
            _ = policy.decide(breaker, uptime: 30, now: 30, history: clean)
            precondition(policy.decide(sample(70, a), uptime: 60, now: 60, history: clean) == .watching)
        }
        policy = SandboxdPolicy()
        _ = policy.decide(sample(70, a), uptime: 0, now: 0, history: clean)
        precondition(policy.decide(sample(70, a), uptime: 76, now: 76, history: clean) == .watching)
        precondition(policy.decide(sample(70, reused), uptime: 106, now: 106, history: clean) == .watching)

        func stuck(at now: Double, _ history: SandboxdPolicy.History) -> SandboxdPolicy.Decision {
            var policy = SandboxdPolicy()
            _ = policy.decide(sample(70, a), uptime: 0, now: now - 30, history: history)
            return policy.decide(sample(70, a), uptime: 30, now: now, history: history)
        }
        precondition(stuck(at: 10_000, .init(attempts: [9_701])) == .limited, "299 s is inside the cooldown")
        precondition(stuck(at: 10_000, .init(attempts: [9_700])) == .restart)
        precondition(stuck(at: 10_000, .init(attempts: [6_401, 7_500, 9_000])) == .limited, "three in the last hour")
        precondition(stuck(at: 10_000, .init(attempts: [6_400, 7_500, 9_000])) == .restart, "the oldest is an hour old")
        precondition(stuck(at: 10_000, .init(attempts: [20_000])) == .limited, "a clock set back never unlocks a restart")
        precondition(stuck(at: 10_000, .init(suspended: true)) == .suspended)
        removal()
        print("sandboxd guard checks passed")
    }

    /// The helper's own removal, on names only: no file is touched and launchctl never runs.
    static func removal() {
        let plist = "/Library/LaunchDaemons/com.surajmandal.macpowertoys.helper.plist"
        let program = "/Library/PrivilegedHelperTools/com.surajmandal.macpowertoys.helper"
        func remove(_ errors: [String: Int32] = [:]) -> (steps: [String], answer: String) {
            var steps: [String] = []
            let answer = HelperRemoval.deleteFiles(unlink: { steps.append($0); return errors[$0] ?? 0 },
                                                   deleteState: { steps.append("state"); return "" })
            return (steps, answer)
        }
        precondition(remove() == ([plist, program, "state"], ""), "the state goes last")
        precondition(remove([plist: ENOENT]) == ([plist, program, "state"], ""), "a second try passes a file that is gone")
        precondition(remove([plist: EPERM]).steps == [plist], "nothing else goes while launchd can start the helper")
        let half = remove([program: EPERM])
        precondition(half.steps == [plist, program] && half.answer.hasPrefix(program), "the state stays with the program")

        for (busy, tries, waits) in [(0, 1, 0), (2, 3, 2), (9, 5, 5)] {
            var tried = 0, waited = 0, ended = 0
            HelperRemoval.leaveLaunchd(attempts: 5, bootout: { tried += 1; return tried > busy }, wait: { waited += 1 }, end: { ended += 1 })
            precondition((tried, waited, ended) == (tries, waits, 1), "busy \(busy) times")
        }
    }
}
