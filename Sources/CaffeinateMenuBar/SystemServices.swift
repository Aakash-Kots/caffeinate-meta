import AppKit
import CaffeinateCore
import ServiceManagement

// The two things the app registers with macOS, behind small protocols so the
// self-test can swap in file-backed fakes and never touch the user's real login
// items or launchd. The fakes are chosen only by environment variables that the
// e2e scripts set.

@MainActor
protocol LoginItemControlling {
    var state: LoginItemState { get }
    func register() throws
    func unregister() throws
}

@MainActor
protocol HelperDaemonControlling {
    /// The app's Developer ID team, `nil` when signed ad hoc.
    var teamID: String? { get }
    /// The helper and its launchd plist are inside this app.
    var bundled: Bool { get }
    var status: HelperDaemonStatus { get }
    func register() throws
    func openLoginItemsSettings()
}

extension HelperDaemonControlling {
    var availability: HelperAvailability {
        HelperAvailability.make(teamID: teamID, bundled: bundled, status: bundled ? status : .notFound)
    }
}

enum SystemServices {
    static let fakeLoginItemVariable = "CAFFEINATE_META_FAKE_LOGIN_ITEM"
    static let fakeHelperVariable = "CAFFEINATE_META_FAKE_HELPER"

    @MainActor static func loginItem() -> LoginItemControlling {
        if let path = ProcessInfo.processInfo.environment[fakeLoginItemVariable], !path.isEmpty {
            return FakeLoginItem(file: URL(fileURLWithPath: path))
        }
        return MainAppLoginItem()
    }

    @MainActor static func helperDaemon() -> HelperDaemonControlling {
        if let path = ProcessInfo.processInfo.environment[fakeHelperVariable], !path.isEmpty {
            return FakeHelperDaemon(file: URL(fileURLWithPath: path))
        }
        return BundledHelperDaemon()
    }
}

// MARK: - Real

@MainActor
struct MainAppLoginItem: LoginItemControlling {
    var state: LoginItemState {
        guard Bundle.main.bundleIdentifier != nil else { return .unavailable }
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered: return .notRegistered
        case .notFound: return .unavailable
        @unknown default: return .unavailable
        }
    }

    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
}

@MainActor
struct BundledHelperDaemon: HelperDaemonControlling {
    private var service: SMAppService { .daemon(plistName: HelperIdentity.helperPlistName) }

    var teamID: String? { CodeIdentity.ownTeamID() }

    var bundled: Bool {
        guard Bundle.main.bundleIdentifier != nil else { return false }
        let contents = Bundle.main.bundleURL.appendingPathComponent("Contents")
        let plist = contents.appendingPathComponent("Library/LaunchDaemons/\(HelperIdentity.helperPlistName)")
        let helper = contents.appendingPathComponent("MacOS/caffeinate-meta-helper")
        return FileManager.default.fileExists(atPath: plist.path) && FileManager.default.isExecutableFile(atPath: helper.path)
    }

    /// Read only: asking for the status registers nothing.
    var status: HelperDaemonStatus {
        switch service.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered: .notRegistered
        case .notFound: .notFound
        @unknown default: .notFound
        }
    }

    func register() throws { try service.register() }
    func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }
}

// MARK: - Fakes for the self-test

/// Login item state in a file: "enabled", "requiresApproval" or "notRegistered" (or no file).
@MainActor
struct FakeLoginItem: LoginItemControlling {
    let file: URL

    var state: LoginItemState {
        let text = (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return LoginItemState(rawValue: text) ?? .notRegistered
    }

    func register() throws { try write(.enabled) }
    func unregister() throws { try write(.notRegistered) }
    private func write(_ state: LoginItemState) throws {
        try Data((state.rawValue + "\n").utf8).write(to: file, options: .atomic)
    }
}

/// Helper registration in a JSON file: `{"teamID": "ABCDE12345", "status": "notRegistered"}`.
/// Registering moves it to `requiresApproval`, as macOS does for a new daemon;
/// "opening System Settings" stands in for the user approving it.
@MainActor
struct FakeHelperDaemon: HelperDaemonControlling {
    struct State: Codable {
        var teamID: String?
        var status: String
        var bundled: Bool?
    }

    let file: URL

    private var stored: State {
        (try? JSONDecoder().decode(State.self, from: Data(contentsOf: file))) ?? State(teamID: nil, status: "notFound", bundled: false)
    }

    var teamID: String? { stored.teamID }
    var bundled: Bool { stored.bundled ?? true }
    var status: HelperDaemonStatus { HelperDaemonStatus(rawValue: stored.status) ?? .notFound }

    func register() throws { try update(.requiresApproval) }
    func openLoginItemsSettings() { try? update(.enabled) }

    private func update(_ status: HelperDaemonStatus) throws {
        var state = stored
        state.status = status.rawValue
        try JSONEncoder().encode(state).write(to: file, options: .atomic)
    }
}
