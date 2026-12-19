import Foundation

/// An explicit request to stay awake, e.g. from an agent hook or `caffeinate-meta hold`.
/// Every lease expires, so a crashed agent can't keep the Mac awake forever.
public struct Lease: Sendable, Hashable, Codable {
    public var id: String
    public var agent: String?
    public var reason: String?
    public var acquiredAt: Date
    public var expiresAt: Date

    public init(id: String, agent: String?, reason: String?, acquiredAt: Date, expiresAt: Date) {
        self.id = id
        self.agent = agent
        self.reason = reason
        self.acquiredAt = acquiredAt
        self.expiresAt = expiresAt
    }
}

/// The set of live leases. Pure: callers pass the current time.
public struct LeaseTable: Sendable {
    /// No lease can last longer than this, whatever the caller asks for.
    public static let maximumTTL: TimeInterval = 4 * 60 * 60
    public static let defaultTTL: TimeInterval = 15 * 60

    public private(set) var leases: [String: Lease] = [:]

    public init() {}

    /// Creates a lease or extends an existing one with the same id.
    @discardableResult
    public mutating func hold(id: String, agent: String?, reason: String?, ttl: TimeInterval, now: Date) -> Lease {
        let clamped = min(max(ttl, 1), Self.maximumTTL)
        let lease = Lease(
            id: id,
            agent: agent ?? leases[id]?.agent,
            reason: reason ?? leases[id]?.reason,
            acquiredAt: leases[id]?.acquiredAt ?? now,
            expiresAt: now.addingTimeInterval(clamped)
        )
        leases[id] = lease
        return lease
    }

    /// Returns `true` if a lease was removed.
    @discardableResult
    public mutating func release(id: String) -> Bool {
        leases.removeValue(forKey: id) != nil
    }

    /// Drops expired leases and returns them.
    @discardableResult
    public mutating func prune(now: Date) -> [Lease] {
        let expired = leases.values.filter { $0.expiresAt <= now }
        for lease in expired { leases.removeValue(forKey: lease.id) }
        return expired.sorted { $0.id < $1.id }
    }

    public func active(at now: Date) -> [Lease] {
        leases.values.filter { $0.expiresAt > now }.sorted { $0.id < $1.id }
    }
}
