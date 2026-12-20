/// Something currently asking the Mac to stay awake.
public struct WakeHold: Sendable, Hashable, Codable {
    public enum Source: String, Sendable, Codable {
        /// A busy agent found by the process scanner.
        case process
        /// An explicit lease from a hook or the CLI.
        case lease
    }

    public var id: String
    public var agent: String
    public var source: Source
    public var detail: String?

    public init(id: String, agent: String, source: Source, detail: String? = nil) {
        self.id = id
        self.agent = agent
        self.source = source
        self.detail = detail
    }
}

public struct WakeSettings: Sendable, Equatable, Codable {
    /// On battery at or below this, stop keeping the Mac awake at all.
    public var minimumBatteryPercent: Int
    /// Keep running with the lid closed (`pmset disablesleep`). Needs the
    /// privileged helper, which arrives in stage 2. Off by default.
    public var lidClosedMode: Bool
    /// On battery at or below this, don't keep running with the lid closed.
    public var lidClosedMinimumBatteryPercent: Int

    public init(minimumBatteryPercent: Int = 10, lidClosedMode: Bool = false, lidClosedMinimumBatteryPercent: Int = 25) {
        self.minimumBatteryPercent = minimumBatteryPercent
        self.lidClosedMode = lidClosedMode
        self.lidClosedMinimumBatteryPercent = lidClosedMinimumBatteryPercent
    }

    public init(from decoder: any Decoder) throws {
        let defaults = WakeSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        minimumBatteryPercent = try c.decodeIfPresent(Int.self, forKey: .minimumBatteryPercent) ?? defaults.minimumBatteryPercent
        lidClosedMode = try c.decodeIfPresent(Bool.self, forKey: .lidClosedMode) ?? defaults.lidClosedMode
        lidClosedMinimumBatteryPercent = try c.decodeIfPresent(Int.self, forKey: .lidClosedMinimumBatteryPercent) ?? defaults.lidClosedMinimumBatteryPercent
    }
}

public struct WakeInputs: Sendable, Equatable {
    public var holds: [WakeHold]
    public var power: PowerStatus
    public var thermal: ThermalLevel
    /// The user paused the service. Already checked against the current time by the caller.
    public var paused: Bool

    public init(holds: [WakeHold], power: PowerStatus, thermal: ThermalLevel, paused: Bool = false) {
        self.holds = holds
        self.power = power
        self.thermal = thermal
        self.paused = paused
    }
}

public struct WakeDecision: Sendable, Equatable, Codable {
    /// Hold a `PreventUserIdleSystemSleep` assertion. Covers lid-open idle sleep.
    public var preventIdleSleep: Bool
    /// Turn system sleep off entirely so closing the lid doesn't sleep the Mac.
    public var disableSystemSleep: Bool
    public var reason: String

    public init(preventIdleSleep: Bool, disableSystemSleep: Bool, reason: String) {
        self.preventIdleSleep = preventIdleSleep
        self.disableSystemSleep = disableSystemSleep
        self.reason = reason
    }

    public static func sleep(_ reason: String) -> WakeDecision {
        WakeDecision(preventIdleSleep: false, disableSystemSleep: false, reason: reason)
    }
}

/// Every rule about when to keep the Mac awake lives here, as one pure function.
public enum WakePolicy {
    public static func decide(_ inputs: WakeInputs, settings: WakeSettings) -> WakeDecision {
        if inputs.paused {
            return .sleep(inputs.holds.isEmpty ? "paused" : "paused; \(describe(inputs.holds)) would keep it awake")
        }
        guard !inputs.holds.isEmpty else {
            return .sleep("no agents working")
        }
        if inputs.thermal == .critical {
            return .sleep("Mac is critically hot")
        }

        let onBattery = inputs.power.source == .battery
        if onBattery, let percent = inputs.power.batteryPercent, percent <= settings.minimumBatteryPercent {
            return .sleep("battery at \(percent)%")
        }

        let working = describe(inputs.holds)
        guard settings.lidClosedMode else {
            return WakeDecision(preventIdleSleep: true, disableSystemSleep: false, reason: working)
        }

        // Lid-closed mode keeps the Mac running in a bag. Only allow it when
        // it's cool and, on battery, when there's charge to spare. An unknown
        // battery level counts as "not enough".
        if inputs.thermal >= .serious {
            return WakeDecision(preventIdleSleep: true, disableSystemSleep: false, reason: "\(working); lid-closed mode paused: Mac is hot")
        }
        if onBattery {
            guard let percent = inputs.power.batteryPercent, percent > settings.lidClosedMinimumBatteryPercent else {
                let level = inputs.power.batteryPercent.map { "\($0)%" } ?? "unknown"
                return WakeDecision(preventIdleSleep: true, disableSystemSleep: false, reason: "\(working); lid-closed mode paused: battery \(level)")
            }
        }
        return WakeDecision(preventIdleSleep: true, disableSystemSleep: true, reason: working)
    }

    static func describe(_ holds: [WakeHold]) -> String {
        let agents = Set(holds.map(\.agent)).sorted()
        let noun = holds.count == 1 ? "agent" : "agents"
        return "\(holds.count) \(noun) working (\(agents.joined(separator: ", ")))"
    }
}
