import ArgumentParser
import CaffeinateCore
import Foundation

struct Status: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show whether the Mac is being kept awake, and why.")

    @Flag(help: "Print the raw status as JSON.")
    var json = false

    func run() throws {
        guard let status = try sendToService(.status).status else {
            throw ValidationError("the service returned no status")
        }
        if json {
            try printJSON(status)
            return
        }

        let state = if let until = status.pausedUntil {
            "Paused for \(MenuPresentation.remaining(until.timeIntervalSinceNow))"
        } else {
            status.assertionHeld ? "Keeping the Mac awake" : "Normal sleep"
        }
        print("\(state): \(status.decision.reason)")
        print("Power: \(describe(status.power)) · lid \(status.lid.rawValue) · thermal \(status.thermal)")

        if !status.agents.isEmpty {
            print("\nAgents")
            for agent in status.agents {
                let cpu = agent.cpuPercent.map { String(format: "%5.1f%%", $0) } ?? "    -"
                let state = agent.isBusy ? "working" : "idle"
                print("  \(agent.agent.padding(toLength: 13, withPad: " ", startingAt: 0)) pid \(agent.pid)  \(cpu)  \(state)")
            }
        }
        if !status.leases.isEmpty {
            print("\nHolds")
            for lease in status.leases {
                let remaining = Int(lease.expiresAt.timeIntervalSinceNow)
                print("  \(lease.id)  \(lease.reason ?? "")  expires in \(remaining / 60)m\(remaining % 60)s")
            }
        }
    }
}
