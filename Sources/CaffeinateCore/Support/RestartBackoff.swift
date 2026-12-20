import Foundation

/// When the menu-bar app should restart a service that exited. Pure: callers pass times.
///
/// A service that keeps crashing is restarted after 1s, 2s, 4s … up to `maximumDelay`,
/// so a broken install can't spin the CPU. One that ran for `healthyAfter` before
/// exiting starts again from the shortest delay.
public struct RestartBackoff: Sendable, Equatable {
    public var initialDelay: TimeInterval
    public var maximumDelay: TimeInterval
    public var healthyAfter: TimeInterval
    public private(set) var consecutiveFailures = 0

    public init(initialDelay: TimeInterval = 1, maximumDelay: TimeInterval = 30, healthyAfter: TimeInterval = 60) {
        self.initialDelay = initialDelay
        self.maximumDelay = maximumDelay
        self.healthyAfter = healthyAfter
    }

    /// Records that the service started at `startedAt` and exited at `exitedAt`,
    /// and returns how long to wait before starting it again.
    public mutating func delayAfterExit(startedAt: Date, exitedAt: Date) -> TimeInterval {
        if exitedAt.timeIntervalSince(startedAt) >= healthyAfter {
            consecutiveFailures = 0
        }
        consecutiveFailures += 1
        let exponent = Double(min(consecutiveFailures - 1, 30))
        return min(initialDelay * pow(2, exponent), maximumDelay)
    }

    /// The service answered: forget earlier failures.
    public mutating func reset() {
        consecutiveFailures = 0
    }
}
