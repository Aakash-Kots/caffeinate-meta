import Foundation

/// Names shared by the app, the service and the privileged helper.
public enum HelperIdentity {
    public static let appIdentifier = "io.github.aakash-kots.caffeinate-meta"
    /// Code-signing identifier of `caffeinate-metad` inside the app.
    public static let serviceIdentifier = "io.github.aakash-kots.caffeinate-meta.service"
    /// launchd label, Mach service name and code-signing identifier of the helper.
    public static let helperLabel = "io.github.aakash-kots.caffeinate-meta.helper"
    /// The LaunchDaemon plist in `Contents/Library/LaunchDaemons`, for `SMAppService.daemon(plistName:)`.
    public static let helperPlistName = "\(helperLabel).plist"
    /// Set by the app on the service it starts, only once the helper is installed,
    /// approved and the app is signed with a Developer ID.
    public static let serviceEnvironmentVariable = "CAFFEINATE_META_HELPER"

    /// A Developer ID team id: ten upper-case letters or digits. Anything else is
    /// refused, so it can't change the meaning of a requirement it's put in.
    public static func isValidTeamID(_ text: String?) -> Bool {
        guard let text, text.count == 10 else { return false }
        return text.unicodeScalars.allSatisfy { CharacterSet.uppercaseLetters.contains($0) || ("0"..."9").contains(Character($0)) }
            && text.unicodeScalars.allSatisfy(\.isASCII)
    }
}

/// Code-signing requirements for each side of the helper's XPC connection.
///
/// Both pin the Apple-issued certificate chain *and* the team *and* the exact
/// identifiers. An ad hoc or self-signed build can't meet them, so without a
/// Developer ID signature the helper accepts nobody.
public enum HelperRequirement {
    /// What the helper demands of anyone connecting: the app or its service, signed by the same team.
    public static func clients(teamID: String) -> String? {
        guard HelperIdentity.isValidTeamID(teamID) else { return nil }
        return #"anchor apple generic and certificate leaf[subject.OU] = "\#(teamID)" and (identifier "\#(HelperIdentity.appIdentifier)" or identifier "\#(HelperIdentity.serviceIdentifier)")"#
    }

    /// What the service demands of the helper it connects to.
    public static func helper(teamID: String) -> String? {
        guard HelperIdentity.isValidTeamID(teamID) else { return nil }
        return #"anchor apple generic and certificate leaf[subject.OU] = "\#(teamID)" and identifier "\#(HelperIdentity.helperLabel)""#
    }
}

/// `SMAppService.daemon(…).status`, as a plain value.
public enum HelperDaemonStatus: String, Sendable, Equatable {
    case notRegistered
    case enabled
    case requiresApproval
    case notFound
}

/// Whether lid-closed mode can work in this copy of the app, and what the menu says about it.
public enum HelperAvailability: String, Sendable, Equatable {
    /// Not running from caffeinate-meta.app, or the app has no helper in it.
    case notBundled
    /// The app isn't signed with a Developer ID (e.g. the ad hoc local build).
    case unsigned
    /// Signed and bundled; the user can set it up.
    case notInstalled
    /// Registered; waiting for the user in System Settings › General › Login Items.
    case needsApproval
    /// Installed and approved: the service may use it.
    case ready

    public static func make(teamID: String?, bundled: Bool, status: HelperDaemonStatus) -> HelperAvailability {
        guard bundled else { return .notBundled }
        // Checked before the status: macOS can't find a daemon in an ad hoc app either.
        guard HelperIdentity.isValidTeamID(teamID) else { return .unsigned }
        guard status != .notFound else { return .notBundled }
        switch status {
        case .enabled: return .ready
        case .requiresApproval: return .needsApproval
        case .notRegistered, .notFound: return .notInstalled
        }
    }
}
