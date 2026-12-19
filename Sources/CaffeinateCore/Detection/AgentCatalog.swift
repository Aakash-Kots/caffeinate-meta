/// A coding agent we know how to recognise from its process.
public struct AgentDefinition: Sendable, Hashable, Codable {
    /// Stable identifier used in leases, logs and status output, e.g. `claude`.
    public var id: String
    public var displayName: String
    /// Basenames that identify the agent, either as the executable itself
    /// (`.../claude`) or as the script an interpreter runs (`node .../bin/gemini`).
    public var names: [String]

    public init(id: String, displayName: String, names: [String]) {
        self.id = id
        self.displayName = displayName
        self.names = names
    }
}

/// The list of agents to watch for, and the matching rules.
public struct AgentCatalog: Sendable {
    public var agents: [AgentDefinition]

    public init(agents: [AgentDefinition]) {
        self.agents = agents
    }

    public static let builtIn = AgentCatalog(agents: [
        AgentDefinition(id: "claude", displayName: "Claude Code", names: ["claude"]),
        AgentDefinition(id: "codex", displayName: "Codex", names: ["codex"]),
        AgentDefinition(id: "gemini", displayName: "Gemini CLI", names: ["gemini"]),
        AgentDefinition(id: "opencode", displayName: "opencode", names: ["opencode"]),
        AgentDefinition(id: "cursor-agent", displayName: "Cursor Agent", names: ["cursor-agent"]),
        AgentDefinition(id: "aider", displayName: "Aider", names: ["aider"]),
        AgentDefinition(id: "amp", displayName: "Amp", names: ["amp"]),
    ])

    /// Returns a catalog with `extra` added. An extra agent with the same id replaces the built-in one.
    public func merging(_ extra: [AgentDefinition]) -> AgentCatalog {
        let overridden = Set(extra.map(\.id))
        return AgentCatalog(agents: agents.filter { !overridden.contains($0.id) } + extra)
    }

    /// Whether an executable is a script interpreter, in which case the agent is
    /// identified by the script it runs (`argv[1]`) rather than the executable.
    public static func isInterpreter(_ executableName: String) -> Bool {
        let exact: Set<String> = ["node", "bun", "deno", "python", "ruby"]
        return exact.contains(executableName) || executableName.hasPrefix("python3")
    }

    /// Identifies the agent for a process.
    ///
    /// - Parameters:
    ///   - executablePath: Full path of the process image, from `proc_pidpath`.
    ///   - arguments: The process's argv. Only consulted for interpreters.
    public func match(executablePath: String, arguments: [String]) -> AgentDefinition? {
        let executable = basename(executablePath)
        if let agent = agent(named: executable) {
            return agent
        }
        guard Self.isInterpreter(executable) else { return nil }
        // argv[0] is the interpreter; the first argument that isn't a flag is the script.
        guard let script = arguments.dropFirst().first(where: { !$0.hasPrefix("-") }) else {
            return nil
        }
        return agent(named: basename(script))
    }

    private func agent(named name: String) -> AgentDefinition? {
        agents.first { $0.names.contains(name) }
    }
}

func basename(_ path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return path }
    return String(path[path.index(after: slash)...])
}
