import Foundation

/// Whether an agent's settings already run our hook.
public enum HookInstallState: Sendable, Equatable {
    /// Every event we need runs our hook. `commands` is what it runs (normally one).
    case installed(commands: [String])
    /// Some events run our hook and some don't, e.g. after an agent update renamed one.
    case partial(missing: [String], commands: [String])
    case notInstalled

    public var isInstalled: Bool {
        if case .installed = self { return true }
        return false
    }
}

/// Adds and removes our hooks in an agent's settings, as pure edits of parsed JSON.
///
/// All three agents use the same shape:
///
///     { "hooks": { "<Event>": [ { "matcher": "…", "hooks": [ { "type": "command", "command": "…", "timeout": 5 } ] } ] } }
///
/// Our entries are recognised by their command: it mentions `caffeinate-meta` and ends
/// in ` hook <agent>`. Everything else in the file is left exactly as it was, so
/// removing our hooks undoes adding them.
public enum HookConfigEditor {
    public enum EditError: Error, Equatable, CustomStringConvertible {
        case topLevelNotAnObject
        case hooksNotAnObject
        case eventNotAnArray(String)

        public var description: String {
            switch self {
            case .topLevelNotAnObject: "the file isn't a JSON object"
            case .hooksNotAnObject: "its \"hooks\" key isn't a JSON object"
            case .eventNotAnArray(let event): "its \"hooks.\(event)\" key isn't a JSON array"
            }
        }
    }

    public static func state(of agent: HookAgent, in root: [String: Any]) throws -> HookInstallState {
        let hooks = try hooksObject(root)
        var commands: [String] = []
        var missing: [String] = []
        for registration in agent.registrations {
            let found = try handlers(in: hooks, event: registration.event).filter { isOurs($0, agent: agent) }
            if found.isEmpty { missing.append(registration.event) }
            for handler in found {
                if let command = handler["command"] as? String, !commands.contains(command) { commands.append(command) }
            }
        }
        if missing.count == agent.registrations.count { return .notInstalled }
        return missing.isEmpty ? .installed(commands: commands) : .partial(missing: missing, commands: commands)
    }

    /// Our hooks for `agent`, running `command`, replacing any we added before.
    public static func installing(_ agent: HookAgent, command: String, into root: [String: Any]) throws -> [String: Any] {
        var result = try removing(agent, from: root)
        var hooks = try hooksObject(result)
        for registration in agent.registrations {
            if let existing = hooks[registration.event], !(existing is [Any]) {
                throw EditError.eventNotAnArray(registration.event)
            }
            var groups = hooks[registration.event] as? [Any] ?? []
            var handler: [String: Any] = ["type": "command", "command": command, "timeout": registration.timeout]
            if agent == .gemini { handler["name"] = "caffeinate-meta" }
            var group: [String: Any] = ["hooks": [handler]]
            if let matcher = registration.matcher { group["matcher"] = matcher }
            groups.append(group)
            hooks[registration.event] = groups
        }
        result["hooks"] = hooks
        return result
    }

    /// The settings without our hooks for `agent`. Groups and events that only held
    /// our hooks go too; nothing else changes.
    public static func removing(_ agent: HookAgent, from root: [String: Any]) throws -> [String: Any] {
        guard root["hooks"] != nil else { return root }
        var hooks = try hooksObject(root)
        var changed = false
        for (event, value) in hooks {
            guard let groups = value as? [Any] else { continue }
            var kept: [Any] = []
            for group in groups {
                guard var object = group as? [String: Any], let handlers = object["hooks"] as? [Any] else {
                    kept.append(group)
                    continue
                }
                let others = handlers.filter { !isOurs($0, agent: agent) }
                if others.count == handlers.count {
                    kept.append(group)
                } else if !others.isEmpty {
                    object["hooks"] = others
                    kept.append(object)
                }
            }
            if kept.count != groups.count || !zip(kept, groups).allSatisfy({ same($0, $1) }) {
                changed = true
                hooks[event] = kept.isEmpty ? nil : kept
            }
        }
        guard changed else { return root }
        var result = root
        result["hooks"] = hooks.isEmpty ? nil : hooks
        return result
    }

    /// True for a hook handler that runs `caffeinate-meta hook <agent>`.
    public static func isOurs(_ handler: Any, agent: HookAgent) -> Bool {
        guard let object = handler as? [String: Any], let command = object["command"] as? String else { return false }
        let trimmed = command.trimmingCharacters(in: .whitespaces)
        return trimmed.contains("caffeinate-meta") && trimmed.hasSuffix(" hook \(agent.rawValue)")
    }

    // MARK: - Helpers

    private static func hooksObject(_ root: [String: Any]) throws -> [String: Any] {
        guard let value = root["hooks"] else { return [:] }
        guard let hooks = value as? [String: Any] else { throw EditError.hooksNotAnObject }
        return hooks
    }

    private static func handlers(in hooks: [String: Any], event: String) throws -> [[String: Any]] {
        guard let value = hooks[event] else { return [] }
        guard let groups = value as? [Any] else { throw EditError.eventNotAnArray(event) }
        return groups.flatMap { group -> [[String: Any]] in
            ((group as? [String: Any])?["hooks"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        }
    }

    private static func same(_ a: Any, _ b: Any) -> Bool {
        (a as AnyObject).isEqual(b as AnyObject)
    }
}
