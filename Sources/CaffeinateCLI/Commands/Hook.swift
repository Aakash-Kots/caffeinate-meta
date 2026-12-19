import ArgumentParser
import CaffeinateCore
import Foundation

struct Hook: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Entry point for agent hooks. Not meant to be run by hand.",
        discussion: """
            Reads the hook's JSON payload on stdin and turns it into a hold or release.
            Always exits 0 and prints nothing: some agents add hook output to the
            model's context, and a failing hook must never block an agent.
            """,
        subcommands: [Claude.self]
    )

    struct Claude: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Claude Code hooks: UserPromptSubmit, PostToolUse, Stop, SessionEnd."
        )

        @Option(help: "How long a hold lasts if no further hook renews it.")
        var ttl = "15m"

        func run() {
            let input = FileHandle.standardInput.readDataToEndOfFile()
            guard
                let payload = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
                let sessionID = payload["session_id"] as? String,
                let event = payload["hook_event_name"] as? String,
                let request = ClaudeHookMapping.request(event: event, sessionID: sessionID, ttl: DurationParser.seconds(ttl) ?? LeaseTable.defaultTTL)
            else { return }
            _ = try? SocketClient.send(request, to: Paths.socket, timeoutSeconds: 1)
        }
    }
}
