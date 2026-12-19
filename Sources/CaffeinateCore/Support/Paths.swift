import Foundation

public enum Paths {
    /// `~/Library/Application Support/caffeinate-meta`, created with mode 0700 on first use.
    public static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("caffeinate-meta", isDirectory: true)
    }

    /// The service's Unix socket. Override with `CAFFEINATE_META_SOCKET` (handy for running a dev copy).
    public static var socket: String {
        if let override = ProcessInfo.processInfo.environment["CAFFEINATE_META_SOCKET"], !override.isEmpty {
            return override
        }
        return supportDirectory.appendingPathComponent("service.sock").path
    }

    /// Override with `CAFFEINATE_META_CONFIG`.
    public static var configFile: URL {
        if let override = ProcessInfo.processInfo.environment["CAFFEINATE_META_CONFIG"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/caffeinate-meta/config.json")
    }

    public static func ensureDirectory(forSocket socketPath: String) throws {
        let directory = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }
}
