import IOKit

public enum LidPosition: String, Sendable, Codable {
    case open
    case closed
    /// Desktop Macs, or the state couldn't be read.
    case noLid
}

/// Reads the clamshell state from `IOPMrootDomain` in the IORegistry.
///
/// Informational for now: `pmset disablesleep` has to be set *before* the lid
/// closes, so the policy doesn't wait for this to change.
public enum LidSensor {
    public static func read() -> LidPosition {
        let rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard rootDomain != 0 else { return .noLid }
        defer { IOObjectRelease(rootDomain) }

        guard let value = IORegistryEntryCreateCFProperty(rootDomain, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
        else { return .noLid }
        return (value as? Bool) == true ? .closed : .open
    }
}
