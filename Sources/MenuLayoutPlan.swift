import Foundation

/// Resolve preferences and AX slots against the same snapshot. A single native
/// switch can govern several buttons. Never infer ownership from ID prefixes.
struct MenuLayoutPlan {
    let changes: [String: Bool]
    let sharedVisible: Set<String>
    private let owners: [String: String]
    private let hidden: Set<String>

    init(states: [String: Bool], visible: Set<String>, known: Set<String>, aliases: [String: [String]]) {
        var owners = [String: String]()
        var changes = [String: Bool]()
        let candidates = known.union(visible).filter { !$0.hasPrefix("com.apple.") }
        for id in candidates {
            let keys = [id] + (aliases[id] ?? [])
            guard let owner = keys.first(where: { states[$0] != nil && !$0.hasPrefix("com.apple.") }) else { continue }
            owners[id] = owner
            changes[owner] = changes[owner] == true || visible.contains(id)
        }
        self.owners = owners
        self.changes = changes
        let shown = candidates.filter { changes[owners[$0] ?? $0] ?? visible.contains($0) }
        // The visibility write includes SideTray and any temporary reveal.
        // Only additional siblings belong in the permanent ordering policy.
        sharedVisible = shown.subtracting(visible)
        hidden = candidates.subtracting(shown)
    }

    enum Result: Equatable {
        case ready
        case local(Set<String>)
        case failed(Set<String>)

        var isLocal: Bool { if case .local = self { return true }; return false }
        var unhidden: Set<String> {
            switch self {
            case .ready: return []
            case .local(let ids), .failed(let ids): return ids
            }
        }
    }

    func verify(present: Set<String>, own: String) -> Result {
        let unexpected = hidden.intersection(present)
        guard present.contains(own) else { return .failed(unexpected) }
        guard !unexpected.isEmpty else { return .ready }
        let affected = Set(unexpected.map { owners[$0] ?? $0 })
        return affected.count == 1 ? .local(unexpected) : .failed(unexpected)
    }
}
