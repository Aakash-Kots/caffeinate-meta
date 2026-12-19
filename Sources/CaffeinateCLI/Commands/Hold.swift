import ArgumentParser
import CaffeinateCore

struct Hold: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Keep the Mac awake until released or the hold expires.",
        discussion: "Run it again with the same id to extend the hold."
    )

    @Argument(help: "A name for this hold, e.g. my-agent:session-42.")
    var id: String

    @Option(help: "How long the hold lasts unless renewed: 90s, 15m, 2h. At most 4h.")
    var ttl = "15m"

    @Option(help: "Which agent this is for. Shown in `status`.")
    var agent: String?

    @Option(help: "Why. Shown in `status`.")
    var reason: String?

    func run() throws {
        guard let seconds = DurationParser.seconds(ttl) else {
            throw ValidationError("can't read --ttl \(ttl); use something like 90s, 15m or 2h")
        }
        _ = try sendToService(.hold(id: id, agent: agent, reason: reason, ttl: seconds))
        print("Holding \(id) for \(ttl).")
    }
}

struct Release: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Release a hold created with `hold`.")

    @Argument(help: "The id passed to `hold`.")
    var id: String

    func run() throws {
        _ = try sendToService(.release(id: id))
        print("Released \(id).")
    }
}
