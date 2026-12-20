import Foundation
import Testing
@testable import CaffeinateCore

@Suite("Simulated power: can only make sleep more likely")
struct SimulatedPowerTests {
    let pluggedIn = PowerStatus(source: .ac, batteryPercent: 80)

    @Test func batteryAndLevelAreApplied() {
        let simulated = SimulatedPower(source: .battery, batteryPercent: 5).applied(to: pluggedIn, thermal: .nominal)
        #expect(simulated.power == PowerStatus(source: .battery, batteryPercent: 5))
        #expect(simulated.thermal == .nominal)
    }

    @Test func neverClaimsMoreChargeOrACOrACoolerMac() {
        let low = PowerStatus(source: .battery, batteryPercent: 8)
        let simulated = SimulatedPower(source: .ac, batteryPercent: 90, thermal: "nominal").applied(to: low, thermal: .serious)
        #expect(simulated.power == low)
        #expect(simulated.thermal == .serious)
    }

    @Test func outOfRangeAndUnknownValuesAreHarmless() {
        let simulated = SimulatedPower(batteryPercent: -20, thermal: "lava").applied(to: pluggedIn, thermal: .fair)
        #expect(simulated.power.batteryPercent == 0)
        #expect(simulated.power.source == .ac)
        #expect(simulated.thermal == .fair)
    }

    @Test func theWakePolicySeesTheSimulation() {
        let (power, thermal) = SimulatedPower(source: .battery, batteryPercent: 5).applied(to: pluggedIn, thermal: .nominal)
        let busy = [WakeHold(id: "pid:1", agent: "claude", source: .process)]
        let decision = WakePolicy.decide(WakeInputs(holds: busy, power: power, thermal: thermal), settings: WakeSettings())
        #expect(!decision.preventIdleSleep)
        #expect(decision.reason.contains("battery at 5%"))

        let hot = SimulatedPower(thermal: "critical").applied(to: pluggedIn, thermal: .nominal)
        let hotDecision = WakePolicy.decide(WakeInputs(holds: busy, power: hot.power, thermal: hot.thermal), settings: WakeSettings())
        #expect(!hotDecision.preventIdleSleep)
    }

    @Test func loadsFromAFileAndIgnoresAMissingOne() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("sim-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(SimulatedPower.load(from: file.path) == nil)
        try Data(#"{"source": "battery", "batteryPercent": 20, "thermal": "serious"}"#.utf8).write(to: file)
        #expect(SimulatedPower.load(from: file.path) == SimulatedPower(source: .battery, batteryPercent: 20, thermal: "serious"))
        try Data("not json".utf8).write(to: file)
        #expect(SimulatedPower.load(from: file.path) == nil)
    }
}

@Suite("Menu: lid-closed helper, login item, agent hooks")
struct SetupPresentationTests {
    @Test(arguments: [HelperAvailability.notBundled, .unsigned])
    func unavailableHelperIsDisabled(_ availability: HelperAvailability) {
        let lid = LidClosedPresentation.make(availability, systemSleepDisabled: nil)
        #expect(!lid.enabled)
        #expect(lid.action == .none)
        #expect(lid.title == "Keep Running with Lid Closed")
    }

    @Test func unsignedSaysWhatsMissing() {
        #expect(LidClosedPresentation.make(.unsigned, systemSleepDisabled: nil).note.contains("Developer ID"))
    }

    @Test func setupThenApprovalThenReady() {
        let install = LidClosedPresentation.make(.notInstalled, systemSleepDisabled: nil)
        #expect(install.enabled && install.action == .installHelper && install.title.hasSuffix("…"))
        let approve = LidClosedPresentation.make(.needsApproval, systemSleepDisabled: nil)
        #expect(approve.enabled && approve.action == .openLoginItemsSettings)
        #expect(approve.note.contains("Login Items"))
        let ready = LidClosedPresentation.make(.ready, systemSleepDisabled: false)
        #expect(!ready.enabled && !ready.checked && ready.note.contains("lidClosedMode"))
        let active = LidClosedPresentation.make(.ready, systemSleepDisabled: true)
        #expect(active.checked && active.action == .none)
    }

    @Test func menuCarriesTheHelperState() {
        let menu = MenuPresentation.make(.starting, now: Date(), helper: .notInstalled)
        #expect(menu.lidClosed.action == .installHelper)
        #expect(MenuPresentation.make(.starting, now: Date()).lidClosed.action == .none)
    }

    @Test func loginItem() {
        #expect(LoginItemPresentation.make(.unavailable) == nil)
        let off = LoginItemPresentation.make(.notRegistered)
        #expect(off?.checked == false && off?.clickUnregisters == false)
        let on = LoginItemPresentation.make(.enabled)
        #expect(on?.checked == true && on?.clickUnregisters == true)
        let pending = LoginItemPresentation.make(.requiresApproval)
        #expect(pending?.title.contains("System Settings") == true && pending?.clickUnregisters == true && pending?.note != nil)
    }

    private func status(_ state: HookInstallState, directory: Bool = true) -> Result<HookSetup.Status, HookSetupFailure> {
        .success(HookSetup.Status(agent: .codex, file: URL(fileURLWithPath: "/Users/me/.codex/hooks.json"), fileExists: true, agentDirectoryExists: directory, state: state))
    }

    @Test func hookRows() {
        let installed = HookMenuRow.make(agent: .codex, status: status(.installed(commands: ["x"])), home: "/Users/me")
        #expect(installed.checked && installed.action == .remove && installed.note.contains("~/.codex/hooks.json"))

        let missing = HookMenuRow.make(agent: .codex, status: status(.notInstalled), home: "/Users/me/")
        #expect(!missing.checked && missing.action == .install && missing.note == "Click to add hooks to ~/.codex/hooks.json")

        let notFound = HookMenuRow.make(agent: .codex, status: status(.notInstalled, directory: false), home: "/Users/me")
        #expect(notFound.note.contains("Codex not found"))

        let partial = HookMenuRow.make(agent: .codex, status: status(.partial(missing: ["Interrupt"], commands: ["x"])), home: nil)
        #expect(partial.action == .install && partial.note.contains("Interrupt") && partial.title.contains("incomplete"))

        let broken = HookMenuRow.make(agent: .gemini, status: .failure(HookSetupFailure("not plain JSON")), home: nil)
        #expect(!broken.enabled && broken.action == .none && broken.note == "not plain JSON")
    }

    @Test func abbreviation() {
        #expect(HookMenuRow.abbreviate("/Users/me/.claude/settings.json", home: "/Users/me") == "~/.claude/settings.json")
        #expect(HookMenuRow.abbreviate("/Users/meow/x", home: "/Users/me") == "/Users/meow/x")
        #expect(HookMenuRow.abbreviate("/x", home: "/") == "/x")
    }
}
