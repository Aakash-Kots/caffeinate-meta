import CaffeinateCore
import Foundation

/// Turns system sleep off and on with `pmset -a disablesleep`. The only code in the
/// project that changes a power setting, and it refuses unless it's running as root
/// in a release build, i.e. as the installed LaunchDaemon. Tests never use it.
final class PmsetBackend: SleepDisabling, @unchecked Sendable {
    enum RefusalError: Error, CustomStringConvertible {
        case debugBuild
        case notRoot
        case pmsetFailed(Int32)

        var description: String {
            switch self {
            case .debugBuild: "debug builds never change pmset settings"
            case .notRoot: "only root can change pmset settings"
            case .pmsetFailed(let status): "pmset exited with status \(status)"
            }
        }
    }

    func setSleepDisabled(_ disabled: Bool) throws {
        #if DEBUG
        throw RefusalError.debugBuild
        #else
        guard geteuid() == 0 else { throw RefusalError.notRoot }
        let status = try Pmset.run(["-a", "disablesleep", disabled ? "1" : "0"]).status
        guard status == 0 else { throw RefusalError.pmsetFailed(status) }
        #endif
    }
}

enum Pmset {
    /// Runs /usr/bin/pmset. Reading (`-g`) needs no privileges and changes nothing.
    static func run(_ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    static func sleepDisabled() -> Bool? {
        (try? run(["-g"])).flatMap { PmsetOutput.sleepDisabled(in: $0.output) }
    }
}
