import ArgumentParser
import CaffeinateCore
import Foundation

struct Hook: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Entry point for agent hooks. Not meant to be run by hand; see `caffeinate-meta hooks`.",
        discussion: """
            Reads the hook's JSON payload on stdin and turns it into a hold or release.
            Always exits 0, prints nothing and gives up after 1 second: some agents add
            hook output to the model's context, and a hook must never block an agent.
            """,
        shouldDisplay: false,
        subcommands: [Claude.self, Codex.self, Gemini.self]
    )

    struct Claude: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Claude Code hooks: UserPromptSubmit, PostToolUse, Stop, SessionEnd."
        )
        @Option(help: "How long a hold lasts if no further hook renews it.")
        var ttl = "15m"

        func run() { runHook(.claude, ttl: ttl) }
    }

    struct Codex: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Codex hooks: UserPromptSubmit, PostToolUse, Stop, Interrupt, SessionEnd."
        )
        @Option(help: "How long a hold lasts if no further hook renews it.")
        var ttl = "15m"

        func run() { runHook(.codex, ttl: ttl) }
    }

    struct Gemini: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Gemini CLI hooks: BeforeAgent, AfterTool, AfterAgent, SessionEnd."
        )
        @Option(help: "How long a hold lasts if no further hook renews it.")
        var ttl = "15m"

        func run() { runHook(.gemini, ttl: ttl) }
    }
}

/// Reads one hook payload and forwards it. Never prints, never fails, never takes
/// more than a second, even if the agent leaves stdin open or the service hangs.
private func runHook(_ agent: HookAgent, ttl: String) {
    DispatchQueue.global().asyncAfter(deadline: .now() + 1) { exit(0) }
    let input = FileHandle.standardInput.readDataToEndOfFile()
    guard
        let payload = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
        let sessionID = payload["session_id"] as? String,
        let event = payload["hook_event_name"] as? String,
        let request = agent.request(event: event, sessionID: sessionID, ttl: DurationParser.seconds(ttl) ?? LeaseTable.defaultTTL)
    else { return }
    _ = try? SocketClient.send(request, to: Paths.socket, timeoutSeconds: 1)
}
