import Foundation

/// What the menu's lid-closed item does when clicked.
public enum LidClosedAction: String, Sendable, Equatable {
    /// Nothing: informational or unavailable.
    case none
    /// Register the bundled helper with launchd (`SMAppService.daemon(...).register()`).
    case installHelper
    /// Open System Settings › General › Login Items so the user can allow it.
    case openLoginItemsSettings
}

/// The lid-closed item, from what the app knows about its helper. Pure.
public struct LidClosedPresentation: Sendable, Equatable {
    public var title: String
    public var note: String
    public var enabled: Bool
    public var checked: Bool
    public var action: LidClosedAction

    /// - Parameter systemSleepDisabled: from the service's status; `nil` if unknown.
    public static func make(_ availability: HelperAvailability, systemSleepDisabled: Bool?) -> LidClosedPresentation {
        let title = "Keep Running with Lid Closed"
        switch availability {
        case .notBundled:
            return .init(title: title, note: "Needs caffeinate-meta.app and its privileged helper", enabled: false, checked: false, action: .none)
        case .unsigned:
            return .init(title: title, note: "Needs a Developer ID-signed build of the app and privileged helper; this copy is signed ad hoc", enabled: false, checked: false, action: .none)
        case .notInstalled:
            return .init(title: "Set Up Lid-Closed Mode…", note: "Installs a helper that turns system sleep off only while agents work", enabled: true, checked: false, action: .installHelper)
        case .needsApproval:
            return .init(title: "Allow Lid-Closed Helper…", note: "Turn on caffeinate-meta in System Settings › General › Login Items", enabled: true, checked: false, action: .openLoginItemsSettings)
        case .ready:
            if systemSleepDisabled == true {
                return .init(title: title, note: "System sleep is off while agents work; it comes back on by itself", enabled: false, checked: true, action: .none)
            }
            return .init(title: title, note: "Helper ready. Turn on with \"wake\": {\"lidClosedMode\": true} in config.json", enabled: false, checked: false, action: .none)
        }
    }
}

/// `SMAppService.mainApp.status`, as plain values.
public enum LoginItemState: String, Sendable, Equatable {
    case enabled
    case requiresApproval
    case notRegistered
    /// Not running from an app bundle, or macOS doesn't know the app.
    case unavailable
}

public struct LoginItemPresentation: Sendable, Equatable {
    public var title: String
    public var checked: Bool
    /// Clicking turns it off (`true`) or on (`false`).
    public var clickUnregisters: Bool
    public var note: String?

    /// `nil`: no item (not running from a bundle).
    public static func make(_ state: LoginItemState) -> LoginItemPresentation? {
        switch state {
        case .enabled:
            return .init(title: "Start at Login", checked: true, clickUnregisters: true, note: nil)
        case .requiresApproval:
            return .init(title: "Start at Login (allow in System Settings)", checked: false, clickUnregisters: true,
                         note: "Turn on caffeinate-meta in System Settings › General › Login Items, or click to cancel")
        case .notRegistered:
            return .init(title: "Start at Login", checked: false, clickUnregisters: false, note: nil)
        case .unavailable:
            return nil
        }
    }
}

/// One row of the Agent Hooks submenu. Pure: built from `HookSetup.Status` values.
public struct HookMenuRow: Sendable, Equatable {
    public enum Action: String, Sendable, Equatable {
        case install
        case remove
        case none
    }

    public var agent: HookAgent
    public var title: String
    public var checked: Bool
    public var enabled: Bool
    public var action: Action
    /// Where the hooks go, or why the row is disabled.
    public var note: String

    public static func make(agent: HookAgent, status: Result<HookSetup.Status, HookSetupFailure>, home: String?) -> HookMenuRow {
        switch status {
        case .failure(let failure):
            return .init(agent: agent, title: "\(agent.displayName): can't edit settings", checked: false, enabled: false, action: .none, note: failure.message)
        case .success(let status):
            let path = abbreviate(status.file.path, home: home)
            switch status.state {
            case .installed:
                return .init(agent: agent, title: agent.displayName, checked: true, enabled: true, action: .remove, note: "Hooks in \(path); click to remove")
            case .partial(let missing, _):
                return .init(agent: agent, title: "\(agent.displayName) (incomplete)", checked: false, enabled: true, action: .install,
                             note: "Missing \(missing.joined(separator: ", ")); click to repair")
            case .notInstalled:
                let note = status.agentDirectoryExists ? "Click to add hooks to \(path)" : "\(agent.displayName) not found (no \(abbreviate(status.file.deletingLastPathComponent().path, home: home))); click to add hooks anyway"
                return .init(agent: agent, title: agent.displayName, checked: false, enabled: true, action: .install, note: note)
            }
        }
    }

    static func abbreviate(_ path: String, home: String?) -> String {
        guard let home, !home.isEmpty, home != "/" else { return path }
        let prefix = home.hasSuffix("/") ? String(home.dropLast()) : home
        if path == prefix { return "~" }
        return path.hasPrefix(prefix + "/") ? "~" + path.dropFirst(prefix.count) : path
    }
}

/// Why a settings file couldn't be read, for the menu.
public struct HookSetupFailure: Error, Sendable, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
}
