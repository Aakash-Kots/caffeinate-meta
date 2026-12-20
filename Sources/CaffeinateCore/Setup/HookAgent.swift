import Foundation

/// An agent whose own hook system can tell the service when it starts and stops working.
///
/// Event names, file locations and timeout units come from each agent's official docs:
/// - Claude Code: https://code.claude.com/docs/en/hooks (timeout in seconds)
/// - Codex: https://developers.openai.com/codex/hooks (`hooks.json`, timeout in seconds;
///   `SessionEnd` and `Interrupt` allow at most 3)
/// - Gemini CLI: https://geminicli.com/docs/hooks/ (timeout in milliseconds)
public enum HookAgent: String, CaseIterable, Sendable, Codable {
    case claude
    case codex
    case gemini

    /// One hook to register: run our command on `event`.
    public struct Registration: Sendable, Equatable {
        public var event: String
        /// Tool-name matcher. `nil` leaves it out, which every agent treats as "all tools".
        public var matcher: String?
        /// In the agent's own unit (see `timeoutUnit`).
        public var timeout: Int

        public init(event: String, matcher: String? = nil, timeout: Int) {
            self.event = event
            self.matcher = matcher
            self.timeout = timeout
        }
    }

    public var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .gemini: "Gemini CLI"
        }
    }

    /// The hooks we add. Activity events hold (and renew) a lease for the session;
    /// end-of-turn and end-of-session events release it. Our hook gives up after 1s
    /// on its own, so these timeouts are only a backstop.
    public var registrations: [Registration] {
        switch self {
        case .claude:
            [
                Registration(event: "UserPromptSubmit", timeout: 5),
                Registration(event: "PostToolUse", matcher: "*", timeout: 5),
                Registration(event: "Stop", timeout: 5),
                Registration(event: "SessionEnd", timeout: 5),
            ]
        case .codex:
            [
                Registration(event: "UserPromptSubmit", timeout: 5),
                Registration(event: "PostToolUse", timeout: 5),
                Registration(event: "Stop", timeout: 5),
                Registration(event: "Interrupt", timeout: 3),
                Registration(event: "SessionEnd", timeout: 3),
            ]
        case .gemini:
            [
                Registration(event: "BeforeAgent", timeout: 5000),
                Registration(event: "AfterTool", timeout: 5000),
                Registration(event: "AfterAgent", timeout: 5000),
                Registration(event: "SessionEnd", timeout: 5000),
            ]
        }
    }

    /// The user-level file the agent reads hooks from.
    ///
    /// Uses `HOME` from `environment` (not the password database), so tests can point
    /// it at a temporary directory. `CLAUDE_CONFIG_DIR` and `CODEX_HOME` are honoured
    /// the same way the agents honour them.
    public func configFile(environment: [String: String]) -> URL {
        let home = URL(fileURLWithPath: environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory(), isDirectory: true)
        func override(_ name: String) -> URL? {
            guard let value = environment[name], !value.isEmpty else { return nil }
            return URL(fileURLWithPath: value, isDirectory: true)
        }
        switch self {
        case .claude:
            return (override("CLAUDE_CONFIG_DIR") ?? home.appendingPathComponent(".claude", isDirectory: true))
                .appendingPathComponent("settings.json")
        case .codex:
            return (override("CODEX_HOME") ?? home.appendingPathComponent(".codex", isDirectory: true))
                .appendingPathComponent("hooks.json")
        case .gemini:
            return home.appendingPathComponent(".gemini/settings.json")
        }
    }

    /// The command line a hook runs: `<cli> hook <agent>`, with the path quoted for the shell if needed.
    public func hookCommand(cli: String) -> String {
        "\(ShellQuote.quote(cli)) hook \(rawValue)"
    }

    /// What to tell the user after installing.
    public var afterInstallNote: String {
        switch self {
        case .claude:
            "Claude Code reads hooks when a session starts; restart open sessions to pick them up."
        case .codex:
            "Codex runs new hooks only after you trust them: open Codex and run /hooks to review them."
        case .gemini:
            "Gemini CLI reads hooks when it starts; restart it to pick them up. Manage them with /hooks."
        }
    }
}

public enum ShellQuote {
    /// Leaves plain paths alone and single-quotes anything else.
    public static func quote(_ text: String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-./+@%:,=")
        if !text.isEmpty, text.unicodeScalars.allSatisfy(safe.contains) { return text }
        return "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}
