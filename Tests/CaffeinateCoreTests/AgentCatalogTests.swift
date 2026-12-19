import Testing
@testable import CaffeinateCore

@Suite("AgentCatalog")
struct AgentCatalogTests {
    let catalog = AgentCatalog.builtIn

    @Test func matchesNativeBinariesByName() {
        let path = "/Users/me/Library/Application Support/com.conductor.app/agent-binaries/claude/2.1.341/claude"
        #expect(catalog.match(executablePath: path, arguments: [])?.id == "claude")
        #expect(catalog.match(executablePath: "/opt/homebrew/bin/codex", arguments: [])?.id == "codex")
    }

    @Test func ignoresHelpersThatOnlyShareAPrefix() {
        let path = "/somewhere/codex/0.177.1/codex-code-mode-host"
        #expect(catalog.match(executablePath: path, arguments: []) == nil)
    }

    @Test func matchesScriptsRunByAnInterpreter() {
        let match = catalog.match(
            executablePath: "/opt/homebrew/Cellar/node/24.0.0/bin/node",
            arguments: ["node", "--no-warnings", "/opt/homebrew/bin/gemini"]
        )
        #expect(match?.id == "gemini")
    }

    @Test func matchesVersionedPython() {
        let match = catalog.match(
            executablePath: "/opt/homebrew/bin/python3.12",
            arguments: ["python3.12", "/Users/me/.local/bin/aider"]
        )
        #expect(match?.id == "aider")
    }

    @Test func ignoresUnrelatedNodeProcesses() {
        let match = catalog.match(executablePath: "/usr/local/bin/node", arguments: ["node", "server.js"])
        #expect(match == nil)
    }

    @Test func extraAgentsAreAddedAndCanOverrideBuiltIns() {
        let merged = catalog.merging([
            AgentDefinition(id: "claude", displayName: "Claude (custom)", names: ["claude-dev"]),
            AgentDefinition(id: "goose", displayName: "Goose", names: ["goose"]),
        ])
        #expect(merged.match(executablePath: "/bin/goose", arguments: [])?.id == "goose")
        #expect(merged.match(executablePath: "/bin/claude-dev", arguments: [])?.id == "claude")
        #expect(merged.match(executablePath: "/bin/claude", arguments: []) == nil)
    }
}
