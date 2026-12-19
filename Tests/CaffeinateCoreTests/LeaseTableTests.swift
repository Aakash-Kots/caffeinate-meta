import Foundation
import Testing
@testable import CaffeinateCore

@Suite("LeaseTable")
struct LeaseTableTests {
    let start = Date(timeIntervalSince1970: 1_000_000)

    @Test func holdIsActiveUntilItExpires() {
        var table = LeaseTable()
        table.hold(id: "a", agent: "claude", reason: nil, ttl: 60, now: start)

        #expect(table.active(at: start.addingTimeInterval(59)).map(\.id) == ["a"])
        #expect(table.active(at: start.addingTimeInterval(60)).isEmpty)
    }

    @Test func pruneRemovesExpiredLeases() {
        var table = LeaseTable()
        table.hold(id: "short", agent: nil, reason: nil, ttl: 10, now: start)
        table.hold(id: "long", agent: nil, reason: nil, ttl: 100, now: start)

        let expired = table.prune(now: start.addingTimeInterval(50))
        #expect(expired.map(\.id) == ["short"])
        #expect(table.leases.keys.sorted() == ["long"])
    }

    @Test func renewingExtendsExpiryButKeepsTheStartTimeAndDetails() {
        var table = LeaseTable()
        table.hold(id: "a", agent: "claude", reason: "session", ttl: 60, now: start)
        let renewed = table.hold(id: "a", agent: nil, reason: nil, ttl: 60, now: start.addingTimeInterval(30))

        #expect(renewed.acquiredAt == start)
        #expect(renewed.expiresAt == start.addingTimeInterval(90))
        #expect(renewed.agent == "claude")
        #expect(renewed.reason == "session")
    }

    @Test func releaseRemovesTheLease() {
        var table = LeaseTable()
        table.hold(id: "a", agent: nil, reason: nil, ttl: 60, now: start)

        let first = table.release(id: "a")
        let second = table.release(id: "a")
        #expect(first)
        #expect(!second)
        #expect(table.active(at: start).isEmpty)
    }

    @Test func ttlIsClampedToTheMaximum() {
        var table = LeaseTable()
        let lease = table.hold(id: "a", agent: nil, reason: nil, ttl: 24 * 60 * 60, now: start)
        #expect(lease.expiresAt == start.addingTimeInterval(LeaseTable.maximumTTL))
    }
}
