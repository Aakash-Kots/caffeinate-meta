import Foundation

/// Turns agent hook events into service requests.
public enum ClaudeHookMapping {
    /// Claude Code hook events: activity events hold (and renew) a lease for the
    /// session; `Stop` and `SessionEnd` release it. Anything else is ignored.
    public static func request(event: String, sessionID: String, ttl: TimeInterval) -> Request? {
        let id = "claude:\(sessionID)"
        switch event {
        case "UserPromptSubmit", "PreToolUse", "PostToolUse", "SubagentStop":
            return .hold(id: id, agent: "claude", reason: "Claude Code session", ttl: ttl)
        case "Stop", "SessionEnd":
            return .release(id: id)
        default:
            return nil
        }
    }
}

/// Codex hook events (https://developers.openai.com/codex/hooks): a prompt or a tool
/// call holds the session's lease; the end of a turn, an interrupt or the end of
/// the session releases it.
public enum CodexHookMapping {
    public static func request(event: String, sessionID: String, ttl: TimeInterval) -> Request? {
        let id = "codex:\(sessionID)"
        switch event {
        case "UserPromptSubmit", "PreToolUse", "PostToolUse":
            return .hold(id: id, agent: "codex", reason: "Codex session", ttl: ttl)
        case "Stop", "Interrupt", "SessionEnd":
            return .release(id: id)
        default:
            return nil
        }
    }
}

/// Gemini CLI hook events (https://geminicli.com/docs/hooks/): `BeforeAgent` (a prompt
/// was submitted) and tool events hold; `AfterAgent` (the turn's final answer) and
/// `SessionEnd` release.
public enum GeminiHookMapping {
    public static func request(event: String, sessionID: String, ttl: TimeInterval) -> Request? {
        let id = "gemini:\(sessionID)"
        switch event {
        case "BeforeAgent", "BeforeTool", "AfterTool":
            return .hold(id: id, agent: "gemini", reason: "Gemini CLI session", ttl: ttl)
        case "AfterAgent", "SessionEnd":
            return .release(id: id)
        default:
            return nil
        }
    }
}

extension HookAgent {
    /// The service request for one hook event, or `nil` to ignore it.
    public func request(event: String, sessionID: String, ttl: TimeInterval) -> Request? {
        guard !sessionID.isEmpty else { return nil }
        switch self {
        case .claude: return ClaudeHookMapping.request(event: event, sessionID: sessionID, ttl: ttl)
        case .codex: return CodexHookMapping.request(event: event, sessionID: sessionID, ttl: ttl)
        case .gemini: return GeminiHookMapping.request(event: event, sessionID: sessionID, ttl: ttl)
        }
    }
}
