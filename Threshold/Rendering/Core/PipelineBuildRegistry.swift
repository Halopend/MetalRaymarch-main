import Foundation

/// Actor-owned build identities. Invalidated work retains its capacity slot
/// until the compiler returns; repeated invalidation cannot flood the compiler.
struct PipelineBuildRegistry {
    struct Ticket: Hashable, Sendable {
        let key: String
        fileprivate let id = UUID()
    }
    enum Completion { case accepted, invalidated, unknown }
    private var pending: [String: Ticket] = [:]
    private var invalidated: Set<Ticket> = []

    var count: Int { pending.count }
    func contains(_ key: String) -> Bool { pending[key] != nil }

    mutating func begin(_ key: String) -> Ticket {
        precondition(pending[key] == nil)
        let ticket = Ticket(key: key)
        pending[key] = ticket
        return ticket
    }

    mutating func complete(_ ticket: Ticket) -> Completion {
        guard pending[ticket.key] == ticket else { return .unknown }
        pending.removeValue(forKey: ticket.key)
        return invalidated.remove(ticket) == nil ? .accepted : .invalidated
    }

    mutating func invalidate(prefix: String = "") {
        invalidated.formUnion(pending.values.filter { $0.key.hasPrefix(prefix) })
    }
}
