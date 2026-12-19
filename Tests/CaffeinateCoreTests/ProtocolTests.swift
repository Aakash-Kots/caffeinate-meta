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
