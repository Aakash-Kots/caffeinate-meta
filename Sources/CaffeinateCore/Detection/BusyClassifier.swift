import Foundation

/// Decides whether each agent is working or just open.
///
/// An agent that is waiting for input sits at ~0% CPU, even with MCP servers
/// attached. An agent that is streaming a response or running a tool uses CPU
/// in its process tree. We call an agent busy when its tree used at least
/// `busyCPUFraction` of a core since the last sample, and keep it busy for
/// `idleGrace` afterwards to cover quiet gaps such as waiting on the model.
///
/// Pure: no system calls. Feed it scans and timestamps.
public struct BusyClassifier: Sendable {
    public struct Settings: Sendable, Equatable {
        /// Fraction of one core, e.g. `0.01` for 1%.
        public var busyCPUFraction: Double
        public var idleGrace: TimeInterval

        public init(busyCPUFraction: Double = 0.01, idleGrace: TimeInterval = 90) {
            self.busyCPUFraction = busyCPUFraction
            self.idleGrace = idleGrace
        }
    }

    public struct Activity: Sendable, Hashable, Codable {
        public var process: AgentProcess
        /// CPU use since the previous sample as a fraction of one core.
        /// `nil` the first time a process is seen.
        public var cpuFraction: Double?
        public var lastActiveAt: Date?
        public var isBusy: Bool
    }

    private struct Sample: Sendable {
        var cpuNanoseconds: UInt64
        var at: Date
    }

    public var settings: Settings
    private var previous: [ProcessIdentity: Sample] = [:]
    private var lastActive: [ProcessIdentity: Date] = [:]

    public init(settings: Settings = Settings()) {
        self.settings = settings
    }

    public mutating func update(_ processes: [AgentProcess], at now: Date) -> [Activity] {
        var activities: [Activity] = []
        var seen = Set<ProcessIdentity>()

        for process in processes {
            let id = process.identity
            seen.insert(id)

            var cpuFraction: Double?
            if let before = previous[id] {
                let elapsed = now.timeIntervalSince(before.at)
                if elapsed > 0 {
                    // Can go backwards when a descendant exits before its parent
                    // reaps it; treat that as no activity rather than underflowing.
                    let delta = process.subtreeCPUNanoseconds >= before.cpuNanoseconds
                        ? process.subtreeCPUNanoseconds - before.cpuNanoseconds
                        : 0
                    cpuFraction = Double(delta) / 1_000_000_000 / elapsed
                }
            }
            previous[id] = Sample(cpuNanoseconds: process.subtreeCPUNanoseconds, at: now)

            if let cpuFraction, cpuFraction >= settings.busyCPUFraction {
                lastActive[id] = now
            }
            let activeAt = lastActive[id]
            let isBusy = activeAt.map { now.timeIntervalSince($0) <= settings.idleGrace } ?? false
            activities.append(Activity(process: process, cpuFraction: cpuFraction, lastActiveAt: activeAt, isBusy: isBusy))
        }

        previous = previous.filter { seen.contains($0.key) }
        lastActive = lastActive.filter { seen.contains($0.key) }
        return activities
    }
}
