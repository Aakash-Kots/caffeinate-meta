import Foundation

/// Reads and writes one agent's hook settings file. The decisions are in
/// `HookConfigEditor`; this only does the file work, carefully:
///
/// - refuses to touch a file that isn't plain JSON (comments, a syntax error, an
///   array at the top) instead of guessing, so nothing of the user's is ever lost;
/// - writes nothing when the file already says what it should (install and remove
///   are idempotent);
/// - copies the file to `<name>.caffeinate-meta-backup-<time>` before changing it;
/// - writes a temporary file and renames it over the original, so an agent reading
///   it never sees half a file; follows a symlinked file (dotfiles) to its target;
///   keeps the file's permissions.
public struct HookSetup: Sendable {
    public enum Change: Sendable, Equatable {
        case unchanged
        case written(backup: URL?)
    }

    public enum SetupError: Error, CustomStringConvertible {
        case unreadable(URL, String)
        case notPlainJSON(URL, String)
        case unsupportedShape(URL, HookConfigEditor.EditError)
        case writeFailed(URL, String)

        public var description: String {
            switch self {
            case .unreadable(let url, let why):
                "Can't read \(url.path): \(why)"
            case .notPlainJSON(let url, let why):
                "\(url.path) isn't plain JSON (\(why)), so it was left alone. Fix it, or add the hooks by hand from caffeinate-meta's Hooks folder."
            case .unsupportedShape(let url, let error):
                "\(url.path) was left alone because \(error). Add the hooks by hand from caffeinate-meta's Hooks folder."
            case .writeFailed(let url, let why):
                "Can't write \(url.path): \(why). Nothing was changed."
            }
        }
    }

    public struct Status: Sendable, Equatable {
        public var agent: HookAgent
        public var file: URL
        public var fileExists: Bool
        /// The agent's config directory exists, a good sign the agent is installed.
        public var agentDirectoryExists: Bool
        public var state: HookInstallState
    }

    public let agent: HookAgent
    public let file: URL

    public init(agent: HookAgent, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.agent = agent
        self.file = agent.configFile(environment: environment)
    }

    public init(agent: HookAgent, file: URL) {
        self.agent = agent
        self.file = file
    }

    public func status() throws -> Status {
        let (root, exists) = try read()
        let state: HookInstallState
        do {
            state = try HookConfigEditor.state(of: agent, in: root)
        } catch let error as HookConfigEditor.EditError {
            throw SetupError.unsupportedShape(file, error)
        }
        var isDirectory: ObjCBool = false
        let directoryExists = FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path, isDirectory: &isDirectory) && isDirectory.boolValue
        return Status(agent: agent, file: file, fileExists: exists, agentDirectoryExists: directoryExists, state: state)
    }

    /// Adds hooks that run `<cli> hook <agent>`. `cli` is the path to `caffeinate-meta`.
    @discardableResult
    public func install(cli: String, now: Date = Date()) throws -> Change {
        let command = agent.hookCommand(cli: cli)
        return try edit(now: now) { try HookConfigEditor.installing(agent, command: command, into: $0) }
    }

    @discardableResult
    public func uninstall(now: Date = Date()) throws -> Change {
        guard FileManager.default.fileExists(atPath: file.path) else { return .unchanged }
        return try edit(now: now) { try HookConfigEditor.removing(agent, from: $0) }
    }

    // MARK: - Files

    private func edit(now: Date, _ transform: ([String: Any]) throws -> [String: Any]) throws -> Change {
        let (root, exists) = try read()
        let updated: [String: Any]
        do {
            updated = try transform(root)
        } catch let error as HookConfigEditor.EditError {
            throw SetupError.unsupportedShape(file, error)
        }
        if exists, try Self.encode(updated) == (try Self.encode(root)) { return .unchanged }
        if !exists, updated.isEmpty { return .unchanged }

        let target = file.resolvingSymlinksInPath()
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            var backup: URL?
            var permissions: Any?
            if exists {
                permissions = try manager.attributesOfItem(atPath: target.path)[.posixPermissions]
                // Never overwrite an earlier backup: it may be the only copy of the
                // file from before caffeinate-meta touched it.
                let base = "\(target.lastPathComponent).caffeinate-meta-backup-\(Self.stamp(now))"
                var copy = target.deletingLastPathComponent().appendingPathComponent(base)
                var counter = 2
                while manager.fileExists(atPath: copy.path) {
                    copy = target.deletingLastPathComponent().appendingPathComponent("\(base)-\(counter)")
                    counter += 1
                }
                try manager.copyItem(at: target, to: copy)
                backup = copy
            }
            try Self.encode(updated).write(to: target, options: .atomic)
            if let permissions {
                try manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: target.path)
            }
            return .written(backup: backup)
        } catch {
            throw SetupError.writeFailed(target, error.localizedDescription)
        }
    }

    private func read() throws -> (root: [String: Any], exists: Bool) {
        guard FileManager.default.fileExists(atPath: file.path) else { return ([:], false) }
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch {
            throw SetupError.unreadable(file, error.localizedDescription)
        }
        if String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ([:], true)
        }
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw SetupError.notPlainJSON(file, "it doesn't parse as JSON")
        }
        guard let root = parsed as? [String: Any] else {
            throw SetupError.unsupportedShape(file, .topLevelNotAnObject)
        }
        return (root, true)
    }

    static func encode(_ root: [String: Any]) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        return data
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.string(from: date)
    }
}
