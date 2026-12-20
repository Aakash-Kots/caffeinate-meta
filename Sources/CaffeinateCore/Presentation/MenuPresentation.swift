import Foundation

/// What the menu-bar app knows about the service at one moment.
public enum ServiceConnection: Sendable, Equatable {
    /// The service answered with this status.
    case connected(ServiceStatus)
    /// The app is starting (or restarting) its own copy of the service.
    case starting
    /// Nobody answered on the socket, and the app can't start a service. The string says why.
    case unavailable(String)
}

/// Everything the menu bar shows, as plain values. Built by `MenuPresentation.make`,
/// a pure function, so every state of the menu is unit-testable without AppKit.
public struct MenuPresentation: Sendable, Equatable {
    public enum Icon: String, Sendable {
        /// Holding the assertion.
        case awake
        /// Running, Mac sleeps normally.
        case idle
        /// Paused by the user.
        case paused
        /// Service not reachable yet.
        case unavailable
    }

    public struct Row: Sendable, Equatable {
        public var id: String
        public var title: String

        public init(id: String, title: String) {
            self.id = id
            self.title = title
        }
    }

    public var icon: Icon
    /// SF Symbol for the status item.
    public var symbolName: String
    /// First line of the menu, e.g. "Keeping your Mac awake".
    public var headline: String
    /// Why, e.g. "2 agents working (claude, codex)".
    public var detail: String?
    /// "On battery, 45% · lid open · thermal nominal".
    public var environment: String?
    public var agents: [Row]
    /// Leases (hooks, CLI, menu bar). Each can be released from the menu.
    public var holds: [Row]

    /// Actions need a running service.
    public var actionsEnabled: Bool
    /// The menu bar's own "keep awake" hold is active.
    public var manualHoldActive: Bool
    public var manualHoldTitle: String
    public var isPaused: Bool
    public var pauseTitle: String
    /// Lid-closed mode, which needs the privileged helper.
    public var lidClosed: LidClosedPresentation
    public var lidClosedTitle: String { lidClosed.title }
    public var lidClosedNote: String { lidClosed.note }
    /// Tooltip for the status item.
    public var tooltip: String

    /// Lease id the menu bar uses for "Keep awake for 1 hour".
    public static let manualHoldID = "menu-bar"
    public static let manualHoldDuration: TimeInterval = 60 * 60

    public static func make(
        _ connection: ServiceConnection,
        now: Date,
        catalog: AgentCatalog = .builtIn,
        helper: HelperAvailability = .notBundled
    ) -> MenuPresentation {
        switch connection {
        case .starting:
            return unavailable(headline: "Starting the service…", detail: nil, helper: helper)
        case .unavailable(let why):
            return unavailable(headline: "Service not running", detail: why, helper: helper)
        case .connected(let status):
            return connected(status, now: now, catalog: catalog, helper: helper)
        }
    }

    private static func unavailable(headline: String, detail: String?, helper: HelperAvailability) -> MenuPresentation {
        MenuPresentation(
            icon: .unavailable,
            symbolName: "cup.and.saucer",
            headline: headline,
            detail: detail,
            environment: nil,
            agents: [],
            holds: [],
            actionsEnabled: false,
            manualHoldActive: false,
            manualHoldTitle: "Keep Awake for 1 Hour",
            isPaused: false,
            pauseTitle: "Pause for 1 Hour",
            lidClosed: .make(helper, systemSleepDisabled: nil),
            tooltip: "caffeinate-meta: \(headline.lowercased())"
        )
    }

    private static func connected(_ status: ServiceStatus, now: Date, catalog: AgentCatalog, helper: HelperAvailability) -> MenuPresentation {
        let pausedUntil = status.pausedUntil.flatMap { $0 > now ? $0 : nil }
        let icon: Icon
        let headline: String
        let symbol: String
        if let pausedUntil {
            icon = .paused
            symbol = "pause.circle"
            headline = "Paused · \(remaining(pausedUntil.timeIntervalSince(now))) left"
        } else if status.assertionHeld {
            icon = .awake
            symbol = "cup.and.saucer.fill"
            headline = "Keeping your Mac awake"
        } else {
            icon = .idle
            symbol = "cup.and.saucer"
            headline = "Sleeping normally"
        }

        let agents = status.agents.map { agent in
            let name = catalog.agents.first { $0.id == agent.agent }?.displayName ?? agent.agent
            let state = agent.isBusy ? "working" : "idle"
            let cpu = agent.cpuPercent.map { String(format: ", %.0f%% CPU", $0) } ?? ""
            return Row(id: "pid:\(agent.pid)", title: "\(name): \(state)\(cpu) (pid \(agent.pid))")
        }
        let holds = status.leases.map { lease in
            var title = lease.id == manualHoldID ? "Kept awake from the menu bar" : lease.id
            if lease.id != manualHoldID, let reason = lease.reason, !reason.isEmpty {
                title += " (\(reason))"
            }
            title += " · \(remaining(lease.expiresAt.timeIntervalSince(now))) left"
            return Row(id: lease.id, title: title)
        }

        let manual = status.leases.first { $0.id == manualHoldID }
        let manualTitle = manual.map { "Stop Keeping Awake (\(remaining($0.expiresAt.timeIntervalSince(now))) left)" }
            ?? "Keep Awake for 1 Hour"

        return MenuPresentation(
            icon: icon,
            symbolName: symbol,
            headline: headline,
            detail: status.decision.reason,
            environment: "\(status.power.summary.capitalizedFirst) · lid \(status.lid.summary) · thermal \(status.thermal)"
                + (status.powerSimulated == true ? " (simulated)" : ""),
            agents: agents,
            holds: holds,
            actionsEnabled: true,
            manualHoldActive: manual != nil,
            manualHoldTitle: manualTitle,
            isPaused: pausedUntil != nil,
            pauseTitle: pausedUntil == nil ? "Pause for 1 Hour" : "Resume",
            lidClosed: .make(helper, systemSleepDisabled: status.systemSleepDisabled),
            tooltip: "caffeinate-meta: \(headline.lowercased()) (\(status.decision.reason))"
        )
    }

    /// "1h 5m", "59m", "45s". Rounds up so "0s left" never shows while something is active.
    public static func remaining(_ seconds: TimeInterval) -> String {
        let total = max(Int(seconds.rounded(.up)), 0)
        if total < 60 { return "\(total)s" }
        let minutes = (total + 59) / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }
}

extension PowerStatus {
    /// "on battery, 45%", "plugged in, 80%", "plugged in".
    public var summary: String {
        let source = switch source {
        case .ac: "plugged in"
        case .battery: "on battery"
        case .unknown: "unknown power source"
        }
        return batteryPercent.map { "\(source), \($0)%" } ?? source
    }
}

extension LidPosition {
    public var summary: String {
        switch self {
        case .open: "open"
        case .closed: "closed"
        case .noLid: "none"
        }
    }
}

extension String {
    var capitalizedFirst: String {
        guard let first else { return self }
        return first.uppercased() + dropFirst()
    }
}
