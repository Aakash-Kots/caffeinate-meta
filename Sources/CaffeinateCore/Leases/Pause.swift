import Foundation

/// "Let the Mac sleep normally for a while, whatever is working", set from the
/// menu bar or `caffeinate-meta pause`. Pure: callers pass the current time.
///
/// A pause only ever makes the Mac sleep *more*, but it still ends on its own so
/// a forgotten pause can't silently disable the service for days.
public struct Pause: Sendable, Equatable {
    public static let maximumDuration: TimeInterval = 24 * 60 * 60
    public static let defaultDuration: TimeInterval = 60 * 60

    public private(set) var until: Date?

    public init(until: Date? = nil) {
        self.until = until
    }

    /// Starts or replaces the pause. Durations are clamped to 1s...24h.
    @discardableResult
    public mutating func pause(for duration: TimeInterval, now: Date) -> Date {
        let end = now.addingTimeInterval(min(max(duration, 1), Self.maximumDuration))
        until = end
        return end
    }

    public mutating func resume() {
        until = nil
    }

    /// The end of the pause if it's still in effect at `now`, clearing it once it has passed.
    public mutating func active(at now: Date) -> Date? {
        guard let until else { return nil }
        if until <= now {
            self.until = nil
            return nil
        }
        return until
    }
}
