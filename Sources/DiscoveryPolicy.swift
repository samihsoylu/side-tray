import Foundation

/// Cache only negative discovery results. Never reuse positions, AX objects or
/// activation targets. Ordinary apps can acquire an extra well after launch.
final class DiscoveryPolicy {
    private var misses: [Int32: String] = [:]
    private var expires: TimeInterval = 0
    private var nextScan: TimeInterval = 0
    private var pinned = Set<String>()

    // A selected app can add its button long after launch. Recheck order once
    // on arrival, never on every scan of the same (possibly immovable) icon.
    @discardableResult
    func observePinned(_ present: Set<String>) -> Bool {
        defer { pinned = present }
        return !present.isSubset(of: pinned)
    }

    func invalidate() {
        misses.removeAll(keepingCapacity: true)
        expires = 0
        nextScan = 0
    }

    func shouldProbe(_ pid: Int32, bundle: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        if now >= expires {
            misses.removeAll(keepingCapacity: true)
            expires = now + 30
        }
        return misses[pid] != bundle
    }

    func recordMiss(_ pid: Int32, bundle: String) { misses[pid] = bundle }

    func fallbackDue(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard now >= nextScan else { return false }
        nextScan = now + 30
        return true
    }

    static func shouldInspectPress(visible: Bool, pending: Bool, inside: @autoclosure () -> Bool) -> Bool {
        pending || (visible && !inside())
    }
}
