import Foundation

/// One request to the service: a single line of JSON over the Unix socket.
///
/// Kept flat on purpose so any agent in any language can integrate:
///
///     echo '{"command":"hold","id":"my-agent:42","ttlSeconds":600}' | nc -U <socket>
///
/// Add fields; never rename or remove them. Hooks in the wild depend on this shape.
public struct Request: Sendable, Codable, Equatable {
    public enum Command: String, Sendable, Codable {
        case hold
        case release
        case status
        /// Let the Mac sleep normally for `ttlSeconds`, whatever is working. Added in 0.2.
        case pause
        /// End a pause early. Added in 0.2.
        case resume
    }

    public var command: Command
    public var id: String?
    public var agent: String?
    public var reason: String?
    public var ttlSeconds: Double?

    public init(command: Command, id: String? = nil, agent: String? = nil, reason: String? = nil, ttlSeconds: Double? = nil) {
        self.command = command
        self.id = id
        self.agent = agent
        self.reason = reason
        self.ttlSeconds = ttlSeconds
    }

    public static func hold(id: String, agent: String?, reason: String?, ttl: TimeInterval) -> Request {
        Request(command: .hold, id: id, agent: agent, reason: reason, ttlSeconds: ttl)
    }

    public static func release(id: String) -> Request {
        Request(command: .release, id: id)
    }

    public static let status = Request(command: .status)

    public static func pause(ttl: TimeInterval) -> Request {
        Request(command: .pause, ttlSeconds: ttl)
    }

    public static let resume = Request(command: .resume)
}

public struct Response: Sendable, Codable, Equatable {
    public var ok: Bool
    public var error: String?
    public var status: ServiceStatus?

    public init(ok: Bool, error: String? = nil, status: ServiceStatus? = nil) {
        self.ok = ok
        self.error = error
        self.status = status
    }

    public static func failure(_ message: String) -> Response {
        Response(ok: false, error: message)
    }
}

public struct ServiceStatus: Sendable, Codable, Equatable {
    public struct Agent: Sendable, Codable, Equatable {
        public var pid: Int32
        public var agent: String
        public var cpuPercent: Double?
        public var isBusy: Bool
        public var executablePath: String

        public init(pid: Int32, agent: String, cpuPercent: Double?, isBusy: Bool, executablePath: String) {
            self.pid = pid
            self.agent = agent
            self.cpuPercent = cpuPercent
            self.isBusy = isBusy
            self.executablePath = executablePath
        }
    }

    public var decision: WakeDecision
    public var assertionHeld: Bool
    public var holds: [WakeHold]
    public var agents: [Agent]
    public var leases: [Lease]
    public var power: PowerStatus
    public var lid: LidPosition
    public var thermal: ThermalLevel
    public var updatedAt: Date
    /// Set while the user has paused the service. Added in 0.2; older services omit it.
    public var pausedUntil: Date?
    /// The service's process id. Added in 0.2; older services omit it.
    public var servicePID: Int32?
    /// True when `power` and `thermal` include a test simulation (`CAFFEINATE_META_SIMULATE_POWER`). Added in 0.3.
    public var powerSimulated: Bool?
    /// True while the privileged helper has system sleep turned off for lid-closed mode. Added in 0.3.
    public var systemSleepDisabled: Bool?

    public init(
        decision: WakeDecision,
        assertionHeld: Bool,
        holds: [WakeHold],
        agents: [Agent],
        leases: [Lease],
        power: PowerStatus,
        lid: LidPosition,
        thermal: ThermalLevel,
        updatedAt: Date,
        pausedUntil: Date? = nil,
        servicePID: Int32? = nil,
        powerSimulated: Bool? = nil,
        systemSleepDisabled: Bool? = nil
    ) {
        self.decision = decision
        self.assertionHeld = assertionHeld
        self.holds = holds
        self.agents = agents
        self.leases = leases
        self.power = power
        self.lid = lid
        self.thermal = thermal
        self.updatedAt = updatedAt
        self.pausedUntil = pausedUntil
        self.servicePID = servicePID
        self.powerSimulated = powerSimulated
        self.systemSleepDisabled = systemSleepDisabled
    }
}

public enum WireFormat {
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
