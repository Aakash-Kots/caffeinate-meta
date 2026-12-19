import Foundation
import IOKit.ps

public enum PowerSourceKind: String, Sendable, Codable {
    case ac
    case battery
    case unknown
}

public struct PowerStatus: Sendable, Equatable, Codable {
    public var source: PowerSourceKind
    /// `nil` on Macs without a battery, or when it can't be read.
    public var batteryPercent: Int?

    public init(source: PowerSourceKind, batteryPercent: Int?) {
        self.source = source
        self.batteryPercent = batteryPercent
    }

    /// Reads the current power source and internal battery level from IOKit.
    public static func current() -> PowerStatus {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return PowerStatus(source: .unknown, batteryPercent: nil)
        }

        let providing = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String?
        let source: PowerSourceKind = switch providing {
        case "AC Power": .ac
        case "Battery Power", "UPS Power": .battery
        default: .unknown
        }

        var percent: Int?
        let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] ?? []
        for powerSource in list {
            guard
                let description = IOPSGetPowerSourceDescription(blob, powerSource)?.takeUnretainedValue() as? [String: Any],
                description["Type"] as? String == "InternalBattery",
                let current = description["Current Capacity"] as? Int,
                let maximum = description["Max Capacity"] as? Int,
                maximum > 0
            else { continue }
            percent = current * 100 / maximum
        }
        return PowerStatus(source: source, batteryPercent: percent)
    }
}
