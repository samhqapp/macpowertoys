import Foundation
import XCTest
@testable import MPTLogic

final class PortmanServerProps: XCTestCase {
    private static let sections = ["@stat", "@mem", "@df", "@uptime", "@load", "@net", "@cpu", "@memsize", "@vm", "@boot"]

    private func number(_ g: inout Gen) -> String {
        g.pick(["0", "1", "-1", "1,5", "3.25", "nan", "inf", "-0", "x", "", "18446744073709551615", "18446744073709551616",
                "4294967295", "\(g.int(0...Int.max))", "\(g.double(-1e6...1e6))", "99%", "100%", "-5%"])
    }

    /// A line that looks like real `/proc`, `df`, `vm_stat`, `top`, or `netstat` output, with junk numbers in it.
    private func line(_ g: inout Gen) -> String {
        let a = number(&g), b = number(&g), c = number(&g), d = number(&g), e = number(&g)
        return g.pick([
            "cpu  \(a) \(b) \(c) \(d) \(e) 0 0 0",
            "MemTotal: \(a) kB", "MemAvailable: \(b) kB", "MemFree: \(c) kB", "Cached: \(d) kB",
            "/dev/disk3s1 \(a) \(b) \(c) \(d)% /",
            "\(a) \(b)", "{ \(a) \(b) \(c) }", "\(a) \(b) \(c) 1/2 3",
            "eth0: \(a) 0 0 0 0 0 0 0 \(b) 0 0 0", "lo: \(a) 0 0 0 0 0 0 0 \(b)",
            "en0 1500 <Link#4> aa:bb \(a) 0 \(b) \(c) 0 \(d) 0",
            "CPU usage: \(a)% user, \(b)% sys, \(c)% idle",
            "Mach Virtual Memory Statistics: (page size of \(a) bytes)", "Pages wired down: \(a).",
            "Anonymous pages: \(b).", "Pages purgeable: \(c).", "Pages occupied by compressor: \(d).", "Pages active: \(e).",
            "{ sec = \(a), usec = 0 } Thu", g.pick(Self.sections), "@end", "@os " + g.pick(["Linux", "Darwin", "", "BSD"]),
        ])
    }

    /// 51e6b679 and the hidden rule "server output never crashes the parser": junk SSH output either throws a known
    /// failure or gives readings that make sense (used never above total, CPU 0 to 100, no negative load or uptime).
    func testParseNeverCrashesAndStaysSane() {
        forAll("server metrics parse stays sane") { g in
            var lines = (0..<g.int(0...40)).map { _ in line(&g) }
            if g.int(0...3) != 0 { lines.insert("@os " + g.pick(["Linux", "Darwin"]), at: 0) }
            let output = lines.joined(separator: "\n")
            guard let counters = try? PortmanServerProtocol.parse(output) else { return nil }
            let ok = (counters.memoryUsed ?? 0) <= (counters.memoryTotal ?? .max)
                && (counters.diskUsed ?? 0) <= (counters.diskTotal ?? .max)
                && (counters.cpuIdle ?? 0) <= (counters.cpuTotal ?? .max)
                && (counters.cpuPercent.map { (0...100).contains($0) } ?? true)
                && (counters.load?.allSatisfy { $0 >= 0 && $0.isFinite } ?? true)
                && (counters.uptime.map { $0 >= 0 && $0.isFinite } ?? true)
            return ok ? nil : "\(output)\n=> \(counters)"
        }
    }

    /// Hidden rule: two runs never make a negative rate or a CPU above 100%, whatever the counters do (reboot, wrap).
    func testSampleStaysInRange() {
        func counters(_ g: inout Gen) -> PortmanServerCounters {
            var c = PortmanServerCounters(os: g.pick([.linux, .macOS]))
            c.cpuTotal = g.bool() ? UInt64(g.int(0...Int.max)) : nil
            c.cpuIdle = c.cpuTotal.map { UInt64(g.int(0...Int($0 / 2))) }
            c.uptime = g.bool() ? g.double(0...1e7) : nil
            c.received = g.bool() ? UInt64(g.int(0...Int(UInt32.max) * 2)) : nil
            c.sent = g.bool() ? UInt64(g.int(0...Int.max)) : nil
            return c
        }
        forAll("server sample in range") { g in
            let old = counters(&g), new = counters(&g)
            let start = Date(timeIntervalSinceReferenceDate: 0)
            let sample = PortmanServerProtocol.sample(previous: (old, start), current: new,
                                                      at: start.addingTimeInterval(g.double(-5...60)))
            let ok = (sample.cpuPercent.map { (0...100).contains($0) } ?? true)
                && (sample.receiveRate.map { $0 >= 0 && $0.isFinite } ?? true)
                && (sample.sendRate.map { $0 >= 0 && $0.isFinite } ?? true)
            return ok ? nil : "\(old) -> \(new): \(sample)"
        }
    }

    /// A counter that wraps at 2^32 counts the wrapped bytes once; a 64-bit counter that drops gives no point.
    func testCounterDelta() {
        forAll("counter delta") { g in
            let old = UInt64(g.int(0...Int(UInt32.max))), step = UInt64(g.int(0...Int(UInt32.max)))
            let new = (old + step) % (UInt64(UInt32.max) + 1)
            let delta = PortmanServerProtocol.counterDelta(old, new, rebooted: false)
            let big = PortmanServerProtocol.counterDelta(UInt64(UInt32.max) + 1 + old, old, rebooted: false)
            return delta == step && big == nil && PortmanServerProtocol.counterDelta(old, new, rebooted: true) == nil
                ? nil : "\(old) + \(step): \(String(describing: delta)) big \(String(describing: big))"
        }
    }
}
