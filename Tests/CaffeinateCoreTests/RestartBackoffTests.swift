import Foundation
import Testing
@testable import CaffeinateCore

@Suite("RestartBackoff")
struct RestartBackoffTests {
    let start = Date(timeIntervalSince1970: 1_000_000)

    /// Exits after `seconds` of running, returning the delay before the next start.
    func crash(_ backoff: inout RestartBackoff, after seconds: TimeInterval) -> TimeInterval {
        backoff.delayAfterExit(startedAt: start, exitedAt: start.addingTimeInterval(seconds))
    }

    @Test func crashLoopsBackOffExponentiallyUpToTheMaximum() {
        var backoff = RestartBackoff()
        let delays = (0..<8).map { _ in crash(&backoff, after: 0.5) }
        #expect(delays == [1, 2, 4, 8, 16, 30, 30, 30])
    }

    @Test func aServiceThatRanLongEnoughRestartsQuickly() {
        var backoff = RestartBackoff()
        _ = crash(&backoff, after: 1)
        _ = crash(&backoff, after: 1)
        _ = crash(&backoff, after: 1)
        #expect(crash(&backoff, after: 61) == 1)
        #expect(crash(&backoff, after: 1) == 2)
    }

    @Test func resetForgetsFailures() {
        var backoff = RestartBackoff()
        _ = crash(&backoff, after: 1)
        _ = crash(&backoff, after: 1)
        backoff.reset()
        #expect(backoff.consecutiveFailures == 0)
        #expect(crash(&backoff, after: 1) == 1)
    }

    @Test func neverOverflowsAfterManyFailures() {
        var backoff = RestartBackoff()
        for _ in 0..<500 { _ = crash(&backoff, after: 0) }
        #expect(crash(&backoff, after: 0) == 30)
    }
}
