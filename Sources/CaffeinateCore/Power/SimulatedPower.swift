import Foundation

/// Pretend power conditions for testing the battery and heat rules on a Mac that's
/// plugged in and cool. Read by the service from the JSON file named in
/// `CAFFEINATE_META_SIMULATE_POWER`, e.g. `{"source": "battery", "batteryPercent": 5}`.
///
/// It can only make things *worse* than they really are: on battery (never "plugged
/// in"), a lower battery level (never higher), a hotter Mac (never cooler). So the
/// most it can ever do is let the Mac sleep sooner; it can't keep one awake.
public struct SimulatedPower: Sendable, Equatable, Codable {
    public static let environmentVariable = "CAFFEINATE_META_SIMULATE_POWER"

    public var source: PowerSourceKind?
    public var batteryPercent: Int?
    /// "nominal", "fair", "serious" or "critical".
    public var thermal: String?

    public init(source: PowerSourceKind? = nil, batteryPercent: Int? = nil, thermal: String? = nil) {
        self.source = source
        self.batteryPercent = batteryPercent
        self.thermal = thermal
    }

    /// The real readings, made stricter by this simulation.
    public func applied(to power: PowerStatus, thermal real: ThermalLevel) -> (power: PowerStatus, thermal: ThermalLevel) {
        var result = power
        if source == .battery { result.source = .battery }
        if let simulated = batteryPercent.map({ min(max($0, 0), 100) }) {
            result.batteryPercent = power.batteryPercent.map { min($0, simulated) } ?? simulated
        }
        let simulatedThermal = thermal.flatMap(ThermalLevel.init(name:)) ?? .nominal
        return (result, max(real, simulatedThermal))
    }

    /// Reads the file. `nil` if it's missing or unreadable: no simulation.
    public static func load(from path: String) -> SimulatedPower? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return try? JSONDecoder().decode(SimulatedPower.self, from: data)
    }
}

extension ThermalLevel {
    public init?(name: String) {
        switch name.lowercased() {
        case "nominal": self = .nominal
        case "fair": self = .fair
        case "serious": self = .serious
        case "critical": self = .critical
        default: return nil
        }
    }
}
