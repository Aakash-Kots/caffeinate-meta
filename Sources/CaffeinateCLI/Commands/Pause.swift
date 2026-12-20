import ArgumentParser
import CaffeinateCore
import Foundation

struct PauseCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "pause",
        abstract: "Let the Mac sleep normally for a while, even if agents are working.",
        discussion: "The pause ends on its own after the duration (at most 24h), or with `resume`."
    )

    @Argument(help: "How long: 30m, 1h, 2h30m. At most 24h.")
    var duration = "1h"

    func run() throws {
        guard let seconds = DurationParser.seconds(duration), seconds > 0 else {
            throw ValidationError("can't read \(duration); use something like 30m or 1h")
        }
        let status = try sendToService(.pause(ttl: seconds)).status
        let left = status?.pausedUntil.map { MenuPresentation.remaining($0.timeIntervalSinceNow) } ?? duration
        print("Paused for \(left). The Mac sleeps normally until then, or until `caffeinate-meta resume`.")
    }
}

struct Resume: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "End a pause started with `pause`.")

    func run() throws {
        let status = try sendToService(.resume).status
        let state = status?.assertionHeld == true ? "keeping the Mac awake" : "the Mac sleeps normally until an agent works"
        print("Resumed: \(state).")
    }
}
