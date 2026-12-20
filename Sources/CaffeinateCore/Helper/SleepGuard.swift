import Foundation

/// The privileged helper's only decision: should system sleep be off right now?
///
/// Sleep is off only while at least one connected, authenticated client holds an
/// unexpired lease. Everything else turns it back on:
///
/// - a lease ends after at most `maximumLease` unless the client renews it, so a
///   client that hangs can't keep the Mac awake (the watchdog);
/// - a client that disconnects or crashes loses its lease at once;
/// - the helper turns sleep on whenever it starts (`startupSleepDisabled`), so a
///   crash, a kill or a reboot can't leave it off.
///
/// Pure: takes the current time, returns the wanted state. No pmset, no XPC.
public struct SleepGuard: Sendable, Equatable {
    /// A client must renew within this time or lose its lease.
    public static let maximumLease: TimeInterval = 10 * 60
    /// What the helper sets when it starts, before any client can connect.
    public static let startupSleepDisabled = false

    /// Client id → when its lease ends.
    public private(set) var leases: [Int: Date] = [:]

    public init() {}

    /// Whether system sleep should be off at `now`.
    public func sleepDisabled(at now: Date) -> Bool {
        leases.values.contains { $0 > now }
    }

    /// A client asks for sleep off (with a lease) or on. Returns the wanted state.
    @discardableResult
    public mutating func request(client: Int, disable: Bool, lease: TimeInterval, now: Date) -> Bool {
        if disable, lease > 0, lease.isFinite {
            leases[client] = now.addingTimeInterval(min(lease, Self.maximumLease))
        } else {
            leases[client] = nil
        }
        return expire(now: now)
    }

    /// A client's connection ended, for whatever reason. Returns the wanted state.
    @discardableResult
    public mutating func disconnect(client: Int, now: Date) -> Bool {
        leases[client] = nil
        return expire(now: now)
    }

    /// Drops ended leases. Returns the wanted state.
    @discardableResult
    public mutating func expire(now: Date) -> Bool {
        leases = leases.filter { $0.value > now }
        return !leases.isEmpty
    }

    /// When the next lease ends, if any.
    public var nextExpiry: Date? { leases.values.min() }
}

/// When the service should talk to the helper: on every change, and while sleep is
/// off, often enough that its lease never runs out while it's still wanted.
public enum HelperRenewal {
    /// Lease the service asks for. Short, so a hung service lets the Mac sleep soon.
    public static let lease: TimeInterval = 2 * 60
    /// Renew this often while sleep should stay off.
    public static let interval: TimeInterval = 30

    /// `lastSent` is `nil` when nothing was sent yet, or the last send failed.
    public static func shouldSend(want: Bool, lastSent: Bool?, lastSentAt: Date?, now: Date) -> Bool {
        guard let lastSent, let lastSentAt else { return want }
        if lastSent != want { return true }
        return want && now.timeIntervalSince(lastSentAt) >= interval
    }
}

/// Reads `SleepDisabled` from `pmset -g` output.
public enum PmsetOutput {
    public static func sleepDisabled(in output: String) -> Bool? {
        for line in output.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if fields.count >= 2, fields[0] == "SleepDisabled" {
                return fields[1] == "1"
            }
        }
        return nil
    }
}
