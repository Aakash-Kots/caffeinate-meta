import Foundation
import Testing
@testable import CaffeinateCore

@Suite("BusyClassifier")
struct BusyClassifierTests {
    let start = Date(timeIntervalSince1970: 1_000_000)
    let settings = BusyClassifier.Settings(busyCPUFraction: 0.03, idleGrace: 90)

    func agent(pid: Int32 = 42, cpuSeconds: Double) -> AgentProcess {
        AgentProcess(
            identity: ProcessIdentity(pid: pid, startSeconds: 1, startMicroseconds: 0),
            agentID: "claude",
            executablePath: "/usr/local/bin/claude",
            subtreeCPUNanoseconds: UInt64(cpuSeconds * 1_000_000_000),
            descendantCount: 0
        )
    }

    @Test func aNewProcessIsNotBusyUntilMeasured() {
        var classifier = BusyClassifier(settings: settings)
        let result = classifier.update([agent(cpuSeconds: 100)], at: start)

        #expect(result.first?.isBusy == false)
        #expect(result.first?.cpuFraction == nil)
    }

    @Test func cpuAboveTheThresholdIsBusy() {
        var classifier = BusyClassifier(settings: settings)
        _ = classifier.update([agent(cpuSeconds: 10)], at: start)
        // 0.5s of CPU over 2s = 25% of a core.
        let result = classifier.update([agent(cpuSeconds: 10.5)], at: start.addingTimeInterval(2))

        #expect(result.first?.isBusy == true)
        #expect(result.first?.cpuFraction == 0.25)
    }

    @Test func anOpenButIdleAgentIsNotBusy() {
        var classifier = BusyClassifier(settings: settings)
        _ = classifier.update([agent(cpuSeconds: 10)], at: start)
        // 0.02s over 2s = 1%, under the 3% threshold.
        let result = classifier.update([agent(cpuSeconds: 10.02)], at: start.addingTimeInterval(2))

        #expect(result.first?.isBusy == false)
    }

    @Test func staysBusyThroughTheGracePeriodThenGoesIdle() {
        var classifier = BusyClassifier(settings: settings)
        _ = classifier.update([agent(cpuSeconds: 10)], at: start)
        _ = classifier.update([agent(cpuSeconds: 11)], at: start.addingTimeInterval(2))

        let quiet = classifier.update([agent(cpuSeconds: 11)], at: start.addingTimeInterval(92))
        #expect(quiet.first?.isBusy == true)

        let later = classifier.update([agent(cpuSeconds: 11)], at: start.addingTimeInterval(93))
        #expect(later.first?.isBusy == false)
    }

    @Test func cpuGoingBackwardsCountsAsNoActivity() {
        var classifier = BusyClassifier(settings: settings)
        _ = classifier.update([agent(cpuSeconds: 10)], at: start)
        let result = classifier.update([agent(cpuSeconds: 5)], at: start.addingTimeInterval(2))

        #expect(result.first?.cpuFraction == 0)
        #expect(result.first?.isBusy == false)
    }

    @Test func aReusedPidIsTreatedAsANewProcess() {
        var classifier = BusyClassifier(settings: settings)
        _ = classifier.update([agent(cpuSeconds: 10)], at: start)
        _ = classifier.update([agent(cpuSeconds: 11)], at: start.addingTimeInterval(2))

        var reused = agent(cpuSeconds: 50)
        reused.identity.startSeconds = 999
        let result = classifier.update([reused], at: start.addingTimeInterval(4))

        #expect(result.first?.isBusy == false)
        #expect(result.first?.cpuFraction == nil)
    }
}
