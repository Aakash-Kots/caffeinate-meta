import Foundation
import Testing
@testable import CaffeinateCore

@Suite("MenuPresentation")
struct MenuPresentationTests {
    let now = Date(timeIntervalSince1970: 1_000_000)

    func status(
        assertionHeld: Bool = false,
        reason: String = "no agents working",
        agents: [ServiceStatus.Agent] = [],
        leases: [Lease] = [],
        power: PowerStatus = PowerStatus(source: .battery, batteryPercent: 45),
        pausedUntil: Date? = nil
    ) -> ServiceStatus {
        ServiceStatus(
            decision: WakeDecision(preventIdleSleep: assertionHeld, disableSystemSleep: false, reason: reason),
            assertionHeld: assertionHeld,
            holds: [],
            agents: agents,
            leases: leases,
            power: power,
            lid: .open,
            thermal: .nominal,
            updatedAt: now,
            pausedUntil: pausedUntil,
            servicePID: 42
        )
    }

    func lease(_ id: String, reason: String? = nil, minutesLeft: Double) -> Lease {
        Lease(id: id, agent: nil, reason: reason, acquiredAt: now, expiresAt: now.addingTimeInterval(minutesLeft * 60))
    }

    func present(_ status: ServiceStatus) -> MenuPresentation {
        MenuPresentation.make(.connected(status), now: now)
    }

    @Test func idle() {
        let menu = present(status())
        #expect(menu.icon == .idle)
        #expect(menu.symbolName == "cup.and.saucer")
        #expect(menu.headline == "Sleeping normally")
        #expect(menu.detail == "no agents working")
        #expect(menu.environment == "On battery, 45% · lid open · thermal nominal")
        #expect(menu.actionsEnabled)
        #expect(!menu.manualHoldActive)
        #expect(menu.manualHoldTitle == "Keep Awake for 1 Hour")
        #expect(menu.pauseTitle == "Pause for 1 Hour")
        #expect(menu.tooltip == "caffeinate-meta: sleeping normally (no agents working)")
    }

    @Test func awakeWithAgentsUsesDisplayNames() {
        let agents = [
            ServiceStatus.Agent(pid: 10, agent: "claude", cpuPercent: 37.4, isBusy: true, executablePath: "/x/claude"),
            ServiceStatus.Agent(pid: 11, agent: "unknown-agent", cpuPercent: nil, isBusy: false, executablePath: "/x/y"),
        ]
        let menu = present(status(assertionHeld: true, reason: "1 agent working (claude)", agents: agents))
        #expect(menu.icon == .awake)
        #expect(menu.symbolName == "cup.and.saucer.fill")
        #expect(menu.headline == "Keeping your Mac awake")
        #expect(menu.agents.map(\.title) == [
            "Claude Code: working, 37% CPU (pid 10)",
            "unknown-agent: idle (pid 11)",
        ])
    }

    @Test func holdsShowReasonAndTimeLeft() {
        let menu = present(status(leases: [lease("ci-build", reason: "release build", minutesLeft: 90)]))
        #expect(menu.holds == [MenuPresentation.Row(id: "ci-build", title: "ci-build (release build) · 1h 30m left")])
    }

    @Test func theMenuBarsOwnHoldTurnsIntoStop() {
        let menu = present(status(assertionHeld: true, leases: [lease(MenuPresentation.manualHoldID, minutesLeft: 42)]))
        #expect(menu.manualHoldActive)
        #expect(menu.manualHoldTitle == "Stop Keeping Awake (42m left)")
        #expect(menu.holds.map(\.title) == ["Kept awake from the menu bar · 42m left"])
    }

    @Test func pausedWinsOverAwake() {
        let menu = present(status(assertionHeld: true, pausedUntil: now.addingTimeInterval(25 * 60)))
        #expect(menu.icon == .paused)
        #expect(menu.symbolName == "pause.circle")
        #expect(menu.headline == "Paused · 25m left")
        #expect(menu.isPaused)
        #expect(menu.pauseTitle == "Resume")
    }

    @Test func aPauseThatHasEndedIsIgnored() {
        let menu = present(status(pausedUntil: now.addingTimeInterval(-1)))
        #expect(!menu.isPaused)
        #expect(menu.icon == .idle)
    }

    @Test func startingAndUnavailableDisableActions() {
        let starting = MenuPresentation.make(.starting, now: now)
        #expect(starting.headline == "Starting the service…")
        #expect(!starting.actionsEnabled)
        #expect(starting.icon == .unavailable)

        let down = MenuPresentation.make(.unavailable("caffeinate-metad isn't installed"), now: now)
        #expect(down.headline == "Service not running")
        #expect(down.detail == "caffeinate-metad isn't installed")
        #expect(!down.actionsEnabled)
    }

    @Test func lidClosedModeSaysItNeedsTheHelper() {
        for menu in [present(status()), MenuPresentation.make(.starting, now: now)] {
            #expect(menu.lidClosedTitle == "Keep Running with Lid Closed")
            #expect(menu.lidClosedNote.contains("privileged helper"))
        }
    }

    @Test(arguments: [
        (0, "0s"), (0.2, "1s"), (45, "45s"), (59.5, "1m"), (60, "1m"), (61, "2m"),
        (3540, "59m"), (3599, "1h"), (3600, "1h"), (3660, "1h 1m"), (4 * 3600, "4h"), (-10, "0s"),
    ] as [(Double, String)])
    func remaining(seconds: Double, text: String) {
        #expect(MenuPresentation.remaining(seconds) == text)
    }

    @Test(arguments: [
        (PowerStatus(source: .ac, batteryPercent: 80), "plugged in, 80%"),
        (PowerStatus(source: .ac, batteryPercent: nil), "plugged in"),
        (PowerStatus(source: .battery, batteryPercent: 9), "on battery, 9%"),
    ])
    func powerSummary(power: PowerStatus, text: String) {
        #expect(power.summary == text)
    }
}
