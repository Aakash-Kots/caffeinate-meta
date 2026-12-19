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

    public init(
        decision: WakeDecision,
        assertionHeld: Bool,
        holds: [WakeHold],
        agents: [Agent],
        leases: [Lease],
        power: PowerStatus,
        lid: LidPosition,
        thermal: ThermalLevel,
        updatedAt: Date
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
