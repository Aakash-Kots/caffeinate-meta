import Testing
@testable import CaffeinateCore

@Suite("WakePolicy")
struct WakePolicyTests {
    let oneAgent = [WakeHold(id: "pid:1", agent: "claude", source: .process)]
    let plugged = PowerStatus(source: .ac, batteryPercent: 80)

    func battery(_ percent: Int?) -> PowerStatus {
        PowerStatus(source: .battery, batteryPercent: percent)
    }

    func decide(
        holds: [WakeHold]? = nil,
        power: PowerStatus? = nil,
        thermal: ThermalLevel = .nominal,
        settings: WakeSettings = WakeSettings(),
        paused: Bool = false
    ) -> WakeDecision {
        WakePolicy.decide(
            WakeInputs(holds: holds ?? oneAgent, power: power ?? plugged, thermal: thermal, paused: paused),
            settings: settings
        )
    }

    @Test func sleepsNormallyWhenNoAgentIsWorking() {
        let decision = decide(holds: [])
        #expect(!decision.preventIdleSleep)
        #expect(!decision.disableSystemSleep)
    }

    @Test func staysAwakeWhileAnAgentWorks() {
        let decision = decide()
        #expect(decision.preventIdleSleep)
        #expect(!decision.disableSystemSleep)
        #expect(decision.reason == "1 agent working (claude)")
    }

    @Test func staysAwakeOnBatteryAboveTheFloor() {
        #expect(decide(power: battery(11)).preventIdleSleep)
    }

    @Test func letsTheMacSleepAtTheBatteryFloor() {
        let decision = decide(power: battery(10))
        #expect(!decision.preventIdleSleep)
        #expect(decision.reason == "battery at 10%")
    }

    @Test func letsTheMacSleepWhenCriticallyHot() {
        #expect(!decide(thermal: .critical).preventIdleSleep)
    }

    @Test func neverDisablesSleepUnlessLidClosedModeIsOn() {
        #expect(!decide(power: battery(90)).disableSystemSleep)
    }

    @Test func lidClosedModeDisablesSleepWhenPluggedIn() {
        let decision = decide(settings: WakeSettings(lidClosedMode: true))
        #expect(decision.preventIdleSleep)
        #expect(decision.disableSystemSleep)
    }

    @Test(arguments: [
        (PowerStatus(source: .battery, batteryPercent: 26), true),
        (PowerStatus(source: .battery, batteryPercent: 25), false),
        (PowerStatus(source: .battery, batteryPercent: nil), false),
    ])
    func lidClosedModeOnBatteryNeedsChargeToSpare(power: PowerStatus, disables: Bool) {
        let decision = decide(power: power, settings: WakeSettings(lidClosedMode: true))
        #expect(decision.preventIdleSleep)
        #expect(decision.disableSystemSleep == disables)
    }

    @Test func lidClosedModePausesWhenHot() {
        let decision = decide(thermal: .serious, settings: WakeSettings(lidClosedMode: true))
        #expect(decision.preventIdleSleep)
        #expect(!decision.disableSystemSleep)
    }

    @Test func reasonListsEachAgentOnce() {
        let holds = [
            WakeHold(id: "pid:1", agent: "codex", source: .process),
            WakeHold(id: "pid:2", agent: "claude", source: .process),
            WakeHold(id: "lease:claude:abc", agent: "claude", source: .lease),
        ]
        #expect(decide(holds: holds).reason == "3 agents working (claude, codex)")
    }

    @Test func pausedSleepsNormallyAndSaysWhatItIsIgnoring() {
        let decision = decide(paused: true)
        #expect(!decision.preventIdleSleep)
        #expect(!decision.disableSystemSleep)
        #expect(decision.reason == "paused; 1 agent working (claude) would keep it awake")
    }

    @Test func pausedOverridesLidClosedMode() {
        let decision = decide(settings: WakeSettings(lidClosedMode: true), paused: true)
        #expect(!decision.preventIdleSleep)
        #expect(!decision.disableSystemSleep)
    }

    @Test func pausedWithNothingWorking() {
        #expect(decide(holds: [], paused: true).reason == "paused")
    }
}
