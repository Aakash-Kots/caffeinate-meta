import Foundation
import Testing
@testable import CaffeinateCore

@Suite("Wire protocol, hooks and config")
struct ProtocolTests {
    @Test func requestsUseAFlatJSONShape() throws {
        let json = #"{"command":"hold","id":"x","ttlSeconds":600}"#
        let request = try WireFormat.decoder().decode(Request.self, from: Data(json.utf8))
        #expect(request == Request(command: .hold, id: "x", ttlSeconds: 600))
    }

    @Test func claudeActivityEventsHoldAndStopReleases() {
        let hold = ClaudeHookMapping.request(event: "UserPromptSubmit", sessionID: "abc", ttl: 900)
        #expect(hold == .hold(id: "claude:abc", agent: "claude", reason: "Claude Code session", ttl: 900))
        #expect(ClaudeHookMapping.request(event: "Stop", sessionID: "abc", ttl: 900) == .release(id: "claude:abc"))
        #expect(ClaudeHookMapping.request(event: "Notification", sessionID: "abc", ttl: 900) == nil)
    }

    @Test(arguments: [
        ("90", 90.0), ("90s", 90), ("15m", 900), ("2h", 7200), ("1h30m", 5400),
    ])
    func parsesDurations(text: String, seconds: Double) {
        #expect(DurationParser.seconds(text) == seconds)
    }

    @Test(arguments: ["", "abc", "10x", "5m3"])
    func rejectsBadDurations(text: String) {
        #expect(DurationParser.seconds(text) == nil)
    }

    @Test func partialConfigFillsInDefaults() throws {
        let json = #"{"busyCPUPercent": 5, "wake": {"lidClosedMode": true}}"#
        let config = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
        #expect(config.busyCPUPercent == 5)
        #expect(config.idleGraceSeconds == 90)
        #expect(config.wake.lidClosedMode)
        #expect(config.wake.minimumBatteryPercent == 10)
    }

    @Test func pauseAndResumeRequests() throws {
        let pause = try WireFormat.decoder().decode(Request.self, from: Data(#"{"command":"pause","ttlSeconds":1800}"#.utf8))
        #expect(pause == .pause(ttl: 1800))
        let resume = try WireFormat.decoder().decode(Request.self, from: Data(#"{"command":"resume"}"#.utf8))
        #expect(resume == .resume)
    }

    @Test func unknownRequestFieldsAreIgnored() throws {
        let json = #"{"command":"hold","id":"x","ttlSeconds":60,"addedInSomeFutureVersion":true}"#
        let request = try WireFormat.decoder().decode(Request.self, from: Data(json.utf8))
        #expect(request.id == "x")
    }

    /// A 0.1 service's status has no pausedUntil or servicePID; a 0.2 client must still read it.
    @Test func statusFromAnOlderServiceDecodes() throws {
        let json = #"""
        {"agents":[],"assertionHeld":false,"decision":{"disableSystemSleep":false,"preventIdleSleep":false,"reason":"no agents working"},
         "holds":[],"leases":[],"lid":"open","power":{"batteryPercent":80,"source":"ac"},"thermal":0,"updatedAt":"2026-01-01T00:00:00Z"}
        """#
        let status = try WireFormat.decoder().decode(ServiceStatus.self, from: Data(json.utf8))
        #expect(status.pausedUntil == nil)
        #expect(status.servicePID == nil)
        #expect(status.decision.reason == "no agents working")
    }

    @Test func statusRoundTripsTheNewFields() throws {
        let status = ServiceStatus(
            decision: WakeDecision(preventIdleSleep: false, disableSystemSleep: false, reason: "paused"),
            assertionHeld: false, holds: [], agents: [], leases: [],
            power: PowerStatus(source: .ac, batteryPercent: 80), lid: .open, thermal: .nominal,
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
            pausedUntil: Date(timeIntervalSince1970: 1_800_003_600), servicePID: 1234
        )
        let data = try WireFormat.encoder().encode(status)
        #expect(try WireFormat.decoder().decode(ServiceStatus.self, from: data) == status)
    }

    @Test func configCanTurnOffBuiltInAgents() throws {
        let json = #"{"includeBuiltInAgents": false, "extraAgents": [{"id": "mine", "displayName": "Mine", "names": ["mine"]}]}"#
        let config = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
        #expect(config.catalog.agents.map(\.id) == ["mine"])
        #expect(Configuration().includeBuiltInAgents)
        #expect(Configuration().catalog.agents.contains { $0.id == "claude" })
    }

    @Test func socketRoundTrip() throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("cm-\(UUID().uuidString.prefix(8)).sock").path
        let server = SocketServer(path: path) { request in
            Response(ok: request.command == .status, error: request.id)
        }
        try server.start()
        defer { server.stop() }

        let response = try SocketClient.send(Request(command: .status, id: "ping"), to: path)
        #expect(response.ok)
        #expect(response.error == "ping")
    }
}
