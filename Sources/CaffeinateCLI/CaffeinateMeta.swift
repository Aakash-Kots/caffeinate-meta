import ArgumentParser
import CaffeinateCore
import Foundation

@main
struct CaffeinateMeta: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "caffeinate-meta",
        abstract: "Keep your Mac awake while any coding agent is working.",
        discussion: "The background service (caffeinate-metad) does the work. These commands talk to it.",
        version: "0.1.0",
        subcommands: [
            Status.self,
            Hold.self,
            Release.self,
            Scan.self,
            Hook.self,
            Doctor.self,
        ],
        defaultSubcommand: Status.self
    )
}

/// Sends a request to the running service, or explains how to start it.
func sendToService(_ request: Request) throws -> Response {
    let response: Response
    do {
        response = try SocketClient.send(request, to: Paths.socket)
    } catch {
        fail("""
            Can't reach the service at \(Paths.socket) (\(error)).
            Start it with `brew services start caffeinate-meta`, or run `caffeinate-metad` in another terminal.
            """)
    }
    guard response.ok else { fail(response.error ?? "The service rejected the request.") }
    return response
}

/// Prints to stderr and exits 1, without ArgumentParser's usage block (which
/// would suggest the command was typed wrong when it wasn't).
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func printJSON(_ value: some Encodable) throws {
    let encoder = WireFormat.encoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    print(String(decoding: try encoder.encode(value), as: UTF8.self))
}

func describe(_ power: PowerStatus) -> String {
    let source = switch power.source {
    case .ac: "plugged in"
    case .battery: "on battery"
    case .unknown: "unknown power source"
    }
    return power.batteryPercent.map { "\(source), \($0)%" } ?? source
}
