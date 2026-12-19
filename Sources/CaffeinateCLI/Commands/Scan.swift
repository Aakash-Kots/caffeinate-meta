import ArgumentParser
import CaffeinateCore
import Foundation

struct Scan: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Look for running agents and measure them, without the service.",
        discussion: "Useful for checking detection and tuning busyCPUPercent. Doesn't change any power settings."
    )

    @Option(help: "Seconds between the two samples used to measure CPU.")
    var interval: Double = 2

    func run() throws {
        let configuration = try Configuration.load()
        var scanner = ProcessScanner(catalog: configuration.catalog)
        var classifier = BusyClassifier(settings: configuration.classifierSettings)

        _ = classifier.update(scanner.scan(), at: Date())
        Thread.sleep(forTimeInterval: max(interval, 0.2))
        let results = classifier.update(scanner.scan(), at: Date())

        guard !results.isEmpty else {
            print("No agents running. Watching for: \(configuration.catalog.agents.map(\.id).joined(separator: ", "))")
            return
        }
        let threshold = String(format: "%.1f", configuration.busyCPUPercent)
        print("Over \(interval)s (working = at least \(threshold)% CPU across the agent and its child processes):\n")
        for item in results {
            let cpu = item.cpuFraction.map { String(format: "%5.1f%%", $0 * 100) } ?? "    -"
            let state = item.isBusy ? "working" : "idle"
            let agent = item.process.agentID.padding(toLength: 13, withPad: " ", startingAt: 0)
            print("  \(agent) pid \(item.process.pid)  \(cpu)  \(state.padding(toLength: 8, withPad: " ", startingAt: 0)) \(item.process.descendantCount) child processes")
            print("    \(item.process.executablePath)")
        }
    }
}
