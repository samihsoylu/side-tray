import Foundation

@main struct DiscoveryTests {
    static func main() {
        let policy = DiscoveryPolicy()
        precondition(!policy.observePinned([]))
        precondition(policy.observePinned(["one"]))
        policy.invalidate()
        precondition(!policy.observePinned(["one"]))
        precondition(policy.observePinned(["two","one"]))
        precondition(!policy.observePinned(["two"]))
        precondition(policy.observePinned(["one","two"]))
        var probes = 0
        func inside() -> Bool { probes += 1; return false }
        for _ in 0..<1000 {
            precondition(!DiscoveryPolicy.shouldInspectPress(visible: false, pending: false, inside: inside()))
        }
        precondition(probes == 0)
        precondition(DiscoveryPolicy.shouldInspectPress(visible: false, pending: true, inside: false))
        precondition(!DiscoveryPolicy.shouldInspectPress(visible: true, pending: false, inside: true))
        precondition(DiscoveryPolicy.shouldInspectPress(visible: true, pending: false, inside: false))
        let ticks = stride(from: 0, to: 60, by: 3).filter { policy.fallbackDue(now: Double($0)) }
        precondition(ticks == [0,30])
        precondition(policy.shouldProbe(1, bundle: "a", now: 0))
        policy.recordMiss(1, bundle: "a")
        precondition(!policy.shouldProbe(1, bundle: "a", now: 29))
        precondition(policy.shouldProbe(1, bundle: "b", now: 29))
        precondition(policy.shouldProbe(1, bundle: "a", now: 30))
        policy.recordMiss(1, bundle: "a")
        policy.invalidate()
        precondition(policy.shouldProbe(1, bundle: "a", now: 31))
        print("PASS: closed tray press fast path, two fallback scans/minute, invalidation and late extras")
    }
}
