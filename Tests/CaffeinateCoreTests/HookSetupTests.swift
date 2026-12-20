import Foundation
import Testing
@testable import CaffeinateCore

@Suite("Hook setup: editing agents' settings")
struct HookSetupTests {
    static let cli = "/opt/homebrew/bin/caffeinate-meta"

    // MARK: - Pure edits

    @Test(arguments: HookAgent.allCases)
    func installAddsEveryEventAndKeepsEverythingElse(agent: HookAgent) throws {
        let original: [String: Any] = [
            "model": "opus",
            "hooks": ["Stop": [["hooks": [["type": "command", "command": "say done"]]]]],
        ]
        let installed = try HookConfigEditor.installing(agent, command: agent.hookCommand(cli: Self.cli), into: original)
        #expect(installed["model"] as? String == "opus")
        #expect(try HookConfigEditor.state(of: agent, in: installed) == .installed(commands: ["\(Self.cli) hook \(agent.rawValue)"]))

        let hooks = try #require(installed["hooks"] as? [String: Any])
        for registration in agent.registrations {
            let groups = try #require(hooks[registration.event] as? [[String: Any]])
            let ours = try #require(groups.last)
            #expect(ours["matcher"] as? String == registration.matcher)
            let handler = try #require((ours["hooks"] as? [[String: Any]])?.first)
            #expect(handler["type"] as? String == "command")
            #expect(handler["timeout"] as? Int == registration.timeout)
        }
        // The user's own Stop hook is still there, ahead of ours.
        let stop = try #require(hooks["Stop"] as? [[String: Any]])
        #expect(((stop.first?["hooks"] as? [[String: Any]])?.first?["command"] as? String) == "say done")

        let removed = try HookConfigEditor.removing(agent, from: installed)
        #expect(NSDictionary(dictionary: removed).isEqual(to: original))
    }

    @Test(arguments: HookAgent.allCases)
    func installingTwiceGivesTheSameSettings(agent: HookAgent) throws {
        let command = agent.hookCommand(cli: Self.cli)
        let once = try HookConfigEditor.installing(agent, command: command, into: [:])
        let twice = try HookConfigEditor.installing(agent, command: command, into: once)
        #expect(NSDictionary(dictionary: once).isEqual(to: twice))
    }

    @Test func reinstallingWithANewPathReplacesTheOldEntries() throws {
        let old = try HookConfigEditor.installing(.claude, command: HookAgent.claude.hookCommand(cli: "/usr/local/bin/caffeinate-meta"), into: [:])
        let new = try HookConfigEditor.installing(.claude, command: HookAgent.claude.hookCommand(cli: Self.cli), into: old)
        #expect(try HookConfigEditor.state(of: .claude, in: new) == .installed(commands: ["\(Self.cli) hook claude"]))
        let groups = try #require((new["hooks"] as? [String: Any])?["Stop"] as? [Any])
        #expect(groups.count == 1)
    }

    @Test func removingOnlyTakesOurHandlerOutOfASharedGroup() throws {
        let settings: [String: Any] = ["hooks": ["Stop": [["hooks": [
            ["type": "command", "command": "say done"],
            ["type": "command", "command": "caffeinate-meta hook claude"],
        ]]]]]
        let removed = try HookConfigEditor.removing(.claude, from: settings)
        let handlers = (((removed["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]]) ?? []
        #expect(handlers.map { $0["command"] as? String } == ["say done"])
    }

    @Test func eachAgentOnlyTouchesItsOwnHooks() throws {
        let both = try HookConfigEditor.installing(.codex, command: "caffeinate-meta hook codex", into:
            try HookConfigEditor.installing(.claude, command: "caffeinate-meta hook claude", into: [:]))
        let withoutCodex = try HookConfigEditor.removing(.codex, from: both)
        #expect(try HookConfigEditor.state(of: .claude, in: withoutCodex).isInstalled)
        #expect(try HookConfigEditor.state(of: .codex, in: withoutCodex) == .notInstalled)
    }

    @Test func recognisesOurCommandsOnly() {
        #expect(HookConfigEditor.isOurs(["command": "caffeinate-meta hook claude"], agent: .claude))
        #expect(HookConfigEditor.isOurs(["command": "'/Applications/My Tools/caffeinate-meta' hook codex"], agent: .codex))
        #expect(!HookConfigEditor.isOurs(["command": "caffeinate-meta hook claude"], agent: .codex))
        #expect(!HookConfigEditor.isOurs(["command": "my-script hook claude"], agent: .claude))
        #expect(!HookConfigEditor.isOurs(["command": "caffeinate-meta hook claude && rm -rf x"], agent: .claude))
        #expect(!HookConfigEditor.isOurs("caffeinate-meta hook claude", agent: .claude))
    }

    @Test func reportsAPartialInstall() throws {
        let settings: [String: Any] = ["hooks": ["Stop": [["hooks": [["type": "command", "command": "caffeinate-meta hook claude"]]]]]]
        #expect(try HookConfigEditor.state(of: .claude, in: settings) == .partial(
            missing: ["UserPromptSubmit", "PostToolUse", "SessionEnd"],
            commands: ["caffeinate-meta hook claude"]
        ))
    }

    @Test func refusesShapesItDoesNotUnderstand() {
        #expect(throws: HookConfigEditor.EditError.hooksNotAnObject) {
            try HookConfigEditor.installing(.claude, command: "x", into: ["hooks": [1, 2]])
        }
        #expect(throws: HookConfigEditor.EditError.eventNotAnArray("Stop")) {
            try HookConfigEditor.installing(.claude, command: "x", into: ["hooks": ["Stop": "nope"]])
        }
    }

    @Test func geminiHandlersAreNamedForItsHooksCommand() throws {
        let settings = try HookConfigEditor.installing(.gemini, command: "caffeinate-meta hook gemini", into: [:])
        let handler = (((settings["hooks"] as? [String: Any])?["BeforeAgent"] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]])?.first
        #expect(handler?["name"] as? String == "caffeinate-meta")
        #expect(handler?["timeout"] as? Int == 5000)  // milliseconds in Gemini CLI
    }

    @Test func codexEndOfSessionTimeoutsStayWithinItsLimit() {
        for registration in HookAgent.codex.registrations where ["SessionEnd", "Interrupt"].contains(registration.event) {
            #expect(registration.timeout <= 3)
        }
    }

    // MARK: - Locations and commands

    @Test func settingsFilesFollowHomeAndAgentOverrides() {
        let env = ["HOME": "/tmp/home"]
        #expect(HookAgent.claude.configFile(environment: env).path == "/tmp/home/.claude/settings.json")
        #expect(HookAgent.codex.configFile(environment: env).path == "/tmp/home/.codex/hooks.json")
        #expect(HookAgent.gemini.configFile(environment: env).path == "/tmp/home/.gemini/settings.json")
        #expect(HookAgent.claude.configFile(environment: ["HOME": "/x", "CLAUDE_CONFIG_DIR": "/tmp/cc"]).path == "/tmp/cc/settings.json")
        #expect(HookAgent.codex.configFile(environment: ["HOME": "/x", "CODEX_HOME": "/tmp/cx"]).path == "/tmp/cx/hooks.json")
    }

    @Test func hookCommandsQuotePathsWithSpaces() {
        #expect(HookAgent.claude.hookCommand(cli: "/opt/homebrew/bin/caffeinate-meta") == "/opt/homebrew/bin/caffeinate-meta hook claude")
        #expect(HookAgent.codex.hookCommand(cli: "/Applications/My Apps/caffeinate-meta") == "'/Applications/My Apps/caffeinate-meta' hook codex")
        #expect(ShellQuote.quote("it's") == #"'it'\''s'"#)
    }

    @Test(arguments: HookAgent.allCases)
    func everyRegisteredEventMapsToARequest(agent: HookAgent) {
        for registration in agent.registrations {
            #expect(agent.request(event: registration.event, sessionID: "s1", ttl: 900) != nil, "\(agent) \(registration.event)")
        }
        #expect(agent.request(event: "UserPromptSubmit", sessionID: "", ttl: 900) == nil)
    }

    @Test func codexAndGeminiEventsHoldAndRelease() {
        #expect(CodexHookMapping.request(event: "UserPromptSubmit", sessionID: "t", ttl: 900) == .hold(id: "codex:t", agent: "codex", reason: "Codex session", ttl: 900))
        #expect(CodexHookMapping.request(event: "PostToolUse", sessionID: "t", ttl: 900)?.command == .hold)
        #expect(CodexHookMapping.request(event: "Stop", sessionID: "t", ttl: 900) == .release(id: "codex:t"))
        #expect(CodexHookMapping.request(event: "Interrupt", sessionID: "t", ttl: 900) == .release(id: "codex:t"))
        #expect(CodexHookMapping.request(event: "SessionStart", sessionID: "t", ttl: 900) == nil)
        #expect(GeminiHookMapping.request(event: "BeforeAgent", sessionID: "g", ttl: 900) == .hold(id: "gemini:g", agent: "gemini", reason: "Gemini CLI session", ttl: 900))
        #expect(GeminiHookMapping.request(event: "AfterAgent", sessionID: "g", ttl: 900) == .release(id: "gemini:g"))
        #expect(GeminiHookMapping.request(event: "AfterModel", sessionID: "g", ttl: 900) == nil)
    }

    // MARK: - Files, in a temporary home

    private func temporaryHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cm-hooks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func installAndRemoveRoundTripOnDisk() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let setup = HookSetup(agent: .claude, environment: ["HOME": home.path])
        try FileManager.default.createDirectory(at: setup.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = "{\n  \"model\": \"opus\",\n  \"permissions\": {\"allow\": [\"Bash(ls)\"]}\n}\n"
        try original.write(to: setup.file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: setup.file.path)

        let command = HookAgent.claude.hookCommand(cli: Self.cli)
        guard case .written(let backup?) = try setup.install(cli: Self.cli) else {
            Issue.record("expected a write with a backup")
            return
        }
        #expect(try String(contentsOf: backup, encoding: .utf8) == original)
        #expect(try setup.status().state.isInstalled)
        #expect(try setup.install(cli: Self.cli) == .unchanged)
        let mode = try FileManager.default.attributesOfItem(atPath: setup.file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)

        guard case .written(let secondBackup?) = try setup.uninstall() else {
            Issue.record("expected a write")
            return
        }
        #expect(secondBackup != backup)
        #expect(try String(contentsOf: backup, encoding: .utf8) == original)  // first backup kept
        #expect(try setup.uninstall() == .unchanged)
        let after = try JSONSerialization.jsonObject(with: Data(contentsOf: setup.file)) as? NSDictionary
        let before = try JSONSerialization.jsonObject(with: Data(original.utf8)) as? NSDictionary
        #expect(after == before)
    }

    @Test func createsTheFileWhenMissingAndRemoveLeavesNoHooks() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let setup = HookSetup(agent: .codex, environment: ["HOME": home.path])
        #expect(try setup.status() == HookSetup.Status(agent: .codex, file: setup.file, fileExists: false, agentDirectoryExists: false, state: .notInstalled))
        #expect(try setup.uninstall() == .unchanged)
        #expect(!FileManager.default.fileExists(atPath: setup.file.path))
        #expect(try setup.install(cli: "caffeinate-meta") == .written(backup: nil))
        #expect(try setup.status().state.isInstalled)
        _ = try setup.uninstall()
        let left = try JSONSerialization.jsonObject(with: Data(contentsOf: setup.file)) as? [String: Any]
        #expect(left?.isEmpty == true)
    }

    @Test func leavesFilesItCannotParseAlone() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let setup = HookSetup(agent: .gemini, environment: ["HOME": home.path])
        try FileManager.default.createDirectory(at: setup.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        for contents in ["{ // a comment\n}", "[1, 2]", "{\"hooks\": 3}"] {
            try contents.write(to: setup.file, atomically: true, encoding: .utf8)
            #expect(throws: HookSetup.SetupError.self) { try setup.install(cli: "caffeinate-meta") }
            #expect(try String(contentsOf: setup.file, encoding: .utf8) == contents)
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: setup.file.deletingLastPathComponent().path)
        #expect(files == ["settings.json"])  // no backups, no temporary files
    }

    @Test func followsASymlinkedSettingsFile() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let setup = HookSetup(agent: .claude, environment: ["HOME": home.path])
        let dotfiles = home.appendingPathComponent("dotfiles/claude-settings.json")
        try FileManager.default.createDirectory(at: dotfiles.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: setup.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "{}".write(to: dotfiles, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: setup.file, withDestinationURL: dotfiles)

        _ = try setup.install(cli: "caffeinate-meta")
        let link = try FileManager.default.destinationOfSymbolicLink(atPath: setup.file.path)
        #expect(link == dotfiles.path)
        #expect(try setup.status().state.isInstalled)
    }
}
