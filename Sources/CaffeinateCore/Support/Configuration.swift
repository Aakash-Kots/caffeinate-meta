import Foundation

/// User settings, read from `~/.config/caffeinate-meta/config.json`.
/// Every key is optional; missing keys use the defaults below.
public struct Configuration: Sendable, Equatable, Codable {
    /// Extra agents to watch, or overrides for built-in ones with the same id.
    public var extraAgents: [AgentDefinition]
    public var scanIntervalSeconds: Double
    /// CPU use, as a percent of one core, that counts as "working".
    public var busyCPUPercent: Double
    /// How long an agent stays "working" after its last burst of CPU.
    public var idleGraceSeconds: Double
    public var wake: WakeSettings

    public init(
        extraAgents: [AgentDefinition] = [],
        scanIntervalSeconds: Double = 2,
        busyCPUPercent: Double = 1,
        idleGraceSeconds: Double = 90,
        wake: WakeSettings = WakeSettings()
    ) {
        self.extraAgents = extraAgents
        self.scanIntervalSeconds = scanIntervalSeconds
        self.busyCPUPercent = busyCPUPercent
        self.idleGraceSeconds = idleGraceSeconds
        self.wake = wake
    }

    public init(from decoder: any Decoder) throws {
        let defaults = Configuration()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        extraAgents = try c.decodeIfPresent([AgentDefinition].self, forKey: .extraAgents) ?? defaults.extraAgents
        scanIntervalSeconds = try c.decodeIfPresent(Double.self, forKey: .scanIntervalSeconds) ?? defaults.scanIntervalSeconds
        busyCPUPercent = try c.decodeIfPresent(Double.self, forKey: .busyCPUPercent) ?? defaults.busyCPUPercent
        idleGraceSeconds = try c.decodeIfPresent(Double.self, forKey: .idleGraceSeconds) ?? defaults.idleGraceSeconds
        wake = try c.decodeIfPresent(WakeSettings.self, forKey: .wake) ?? defaults.wake
    }

    public var catalog: AgentCatalog {
        AgentCatalog.builtIn.merging(extraAgents)
    }

    public var classifierSettings: BusyClassifier.Settings {
        BusyClassifier.Settings(busyCPUFraction: busyCPUPercent / 100, idleGrace: idleGraceSeconds)
    }

    /// Loads the config file. A missing file gives the defaults; a broken one is an error.
    public static func load(from url: URL = Paths.configFile) throws -> Configuration {
        guard FileManager.default.fileExists(atPath: url.path) else { return Configuration() }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(Configuration.self, from: data)
    }
}
