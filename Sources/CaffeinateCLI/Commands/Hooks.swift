import ArgumentParser
import CaffeinateCore
import Foundation

extension HookAgent: ExpressibleByArgument {}

struct Hooks: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Connect Claude Code, Codex and Gemini CLI to the service through their hooks.",
        discussion: """
            Hooks tell the service exactly when an agent starts and stops working. They're
            optional: without them the process scan still works.

            `install` adds a `caffeinate-meta hook <agent>` entry to the agent's user settings
            (~/.claude/settings.json, ~/.codex/hooks.json, ~/.gemini/settings.json) and keeps
            everything else in the file. It backs the file up first, writes nothing if the
            hooks are already there, and refuses to touch a file that isn't plain JSON.
            `remove` takes out exactly what `install` added.
            """,
        subcommands: [HooksStatus.self, HooksInstall.self, HooksRemove.self],
        defaultSubcommand: HooksStatus.self
    )
}

struct HooksStatus: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "status", abstract: "Show which agents run caffeinate-meta's hooks.")

    @Argument(help: "Agents to show: claude, codex, gemini. Default: all.")
    var agents: [HookAgent] = []

    @Flag(help: "Print JSON.")
    var json = false

    func run() throws {
        var rows: [[String: Any]] = []
        for agent in agents.isEmpty ? HookAgent.allCases : agents {
            let setup = HookSetup(agent: agent)
            do {
                let status = try setup.status()
                rows.append(row(status))
                if !json { print(describe(status)) }
            } catch {
                rows.append(["agent": agent.rawValue, "file": setup.file.path, "state": "error", "error": "\(error)"])
                if !json { print("\(agent.displayName.padding(12)) \(tilde(setup.file.path)): \(error)") }
            }
        }
        if json {
            let data = try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            print(String(decoding: data, as: UTF8.self))
        }
    }

    private func row(_ status: HookSetup.Status) -> [String: Any] {
        var row: [String: Any] = [
            "agent": status.agent.rawValue,
            "file": status.file.path,
            "fileExists": status.fileExists,
            "agentDirectoryExists": status.agentDirectoryExists,
        ]
        switch status.state {
        case .installed(let commands):
            row["state"] = "installed"
            row["commands"] = commands
        case .partial(let missing, let commands):
            row["state"] = "partial"
            row["missing"] = missing
            row["commands"] = commands
        case .notInstalled:
            row["state"] = "not-installed"
        }
        return row
    }

    private func describe(_ status: HookSetup.Status) -> String {
        let name = status.agent.displayName.padding(12)
        let file = tilde(status.file.path)
        switch status.state {
        case .installed(let commands):
            return "\(name) installed in \(file) → \(commands.joined(separator: ", "))"
        case .partial(let missing, _):
            return "\(name) partly installed in \(file); missing \(missing.joined(separator: ", ")). Run `caffeinate-meta hooks install \(status.agent.rawValue)`."
        case .notInstalled where !status.agentDirectoryExists:
            return "\(name) not installed (no \(tilde(status.file.deletingLastPathComponent().path)); is \(status.agent.displayName) set up?)"
        case .notInstalled:
            return "\(name) not installed. Run `caffeinate-meta hooks install \(status.agent.rawValue)`."
        }
    }
}

struct HooksInstall: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "install",
        abstract: "Add caffeinate-meta's hooks to agents' user settings.",
        discussion: "With no agents named, installs for every agent whose settings folder exists."
    )

    @Argument(help: "Agents: claude, codex, gemini. Default: every agent that's set up on this Mac.")
    var agents: [HookAgent] = []

    @Option(help: "The caffeinate-meta executable hooks should run. Default: this one.")
    var command: String?

    func run() throws {
        let cli = command ?? CLIPath.current()
        guard cli.hasPrefix("/") else { fail("--command must be an absolute path, not \(cli).") }
        guard FileManager.default.isExecutableFile(atPath: cli) else { fail("\(cli) isn't an executable file.") }

        let chosen = agents.isEmpty
            ? HookAgent.allCases.filter { (try? HookSetup(agent: $0).status().agentDirectoryExists) == true }
            : agents
        if chosen.isEmpty {
            fail("No Claude Code, Codex or Gemini CLI settings found in your home folder. Name an agent to install anyway, e.g. `caffeinate-meta hooks install claude`.")
        }

        var failed = false
        for agent in chosen {
            let setup = HookSetup(agent: agent)
            do {
                switch try setup.install(cli: cli) {
                case .unchanged:
                    print("\(agent.displayName): already installed in \(tilde(setup.file.path)).")
                case .written(let backup):
                    let saved = backup.map { " (previous version saved as \(tilde($0.path)))" } ?? ""
                    print("\(agent.displayName): added hooks to \(tilde(setup.file.path))\(saved). \(agent.afterInstallNote)")
                }
            } catch {
                failed = true
                FileHandle.standardError.write(Data("\(agent.displayName): \(error)\n".utf8))
            }
        }
        if failed { throw ExitCode.failure }
    }
}

struct HooksRemove: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "remove",
        abstract: "Take caffeinate-meta's hooks out of agents' user settings.",
        aliases: ["uninstall"]
    )

    @Argument(help: "Agents: claude, codex, gemini. Default: all.")
    var agents: [HookAgent] = []

    func run() throws {
        var failed = false
        for agent in agents.isEmpty ? HookAgent.allCases : agents {
            let setup = HookSetup(agent: agent)
            do {
                switch try setup.uninstall() {
                case .unchanged:
                    print("\(agent.displayName): no caffeinate-meta hooks in \(tilde(setup.file.path)).")
                case .written(let backup):
                    let saved = backup.map { " (previous version saved as \(tilde($0.path)))" } ?? ""
                    print("\(agent.displayName): removed hooks from \(tilde(setup.file.path))\(saved).")
                }
            } catch {
                failed = true
                FileHandle.standardError.write(Data("\(agent.displayName): \(error)\n".utf8))
            }
        }
        if failed { throw ExitCode.failure }
    }
}

enum CLIPath {
    /// This executable's path as the user reached it, without resolving symlinks, so
    /// a Homebrew install records `/opt/homebrew/bin/caffeinate-meta` (stable across
    /// upgrades) rather than a versioned Cellar path.
    static func current() -> String {
        let invoked = CommandLine.arguments.first ?? ""
        if invoked.contains("/") {
            let url = URL(fileURLWithPath: invoked, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
            return url.standardizedFileURL.path
        }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for directory in path.split(separator: ":") {
            let candidate = "\(directory)/\(invoked)"
            if candidate.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return Bundle.main.executablePath ?? invoked
    }
}

/// `~/…` for paths under HOME, for shorter messages.
func tilde(_ path: String) -> String {
    let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
    guard !home.isEmpty, path == home || path.hasPrefix(home + "/") else { return path }
    return "~" + path.dropFirst(home.count)
}

private extension String {
    func padding(_ width: Int) -> String {
        count >= width ? self : self + String(repeating: " ", count: width - count)
    }
}
