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
