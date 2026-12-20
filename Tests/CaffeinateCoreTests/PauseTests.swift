import Foundation
import Testing
@testable import CaffeinateCore

@Suite("Pause")
struct PauseTests {
    let now = Date(timeIntervalSince1970: 1_000_000)

    @Test func notPausedByDefault() {
        var pause = Pause()
        #expect(pause.active(at: now) == nil)
    }

    @Test func pausesUntilTheEndThenClearsItself() {
        var pause = Pause()
        let end = pause.pause(for: 600, now: now)
        #expect(end == now.addingTimeInterval(600))

        let during = pause.active(at: now.addingTimeInterval(599))
        #expect(during == end)

        let after = pause.active(at: now.addingTimeInterval(600))
        #expect(after == nil)
        #expect(pause.until == nil)
    }

    @Test func resumeEndsItEarly() {
        var pause = Pause()
        pause.pause(for: 600, now: now)
        pause.resume()
        let active = pause.active(at: now)
        #expect(active == nil)
    }

    @Test func aLongPauseIsCappedAt24Hours() {
        var pause = Pause()
        let end = pause.pause(for: 7 * 24 * 3600, now: now)
        #expect(end == now.addingTimeInterval(Pause.maximumDuration))
    }

    @Test(arguments: [0.0, -5, 0.2])
    func aZeroOrNegativePauseStillLastsASecond(duration: Double) {
        var pause = Pause()
        let end = pause.pause(for: duration, now: now)
        #expect(end == now.addingTimeInterval(1))
    }

    @Test func pausingAgainReplacesTheEnd() {
        var pause = Pause()
        pause.pause(for: 3600, now: now)
        let end = pause.pause(for: 60, now: now)
        let active = pause.active(at: now.addingTimeInterval(30))
        #expect(active == end)
        #expect(end == now.addingTimeInterval(60))
    }
}
