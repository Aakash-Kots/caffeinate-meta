import CaffeinateCore
import Foundation

// caffeinate-meta-helper: the privileged LaunchDaemon behind lid-closed mode.
//
// launchd starts it as root (at boot and on demand) once the user approves it in
// System Settings. It does exactly one privileged thing, `pmset disablesleep`, for
// authenticated clients only (the Developer ID-signed app and its service), and
// turns sleep back on at start, on disconnect, on lease expiry and at exit.
//
// It refuses to run at all from a debug build, as a normal user, or without a
// Developer ID signature. `--check` reports which of those apply and changes nothing.

func say(_ message: String) {
    FileHandle.standardError.write(Data("caffeinate-meta-helper: \(message)\n".utf8))
}

#if DEBUG
let isDebugBuild = true
#else
let isDebugBuild = false
#endif

let teamID = CodeIdentity.ownTeamID()
let isRoot = geteuid() == 0
let requirement = teamID.flatMap { HelperRequirement.clients(teamID: $0) }

if CommandLine.arguments.contains("--check") {
    let sleepDisabled = Pmset.sleepDisabled().map { $0 ? "1 (off)" : "0 (normal)" } ?? "unknown"
    print("""
        build:            \(isDebugBuild ? "debug (never changes pmset)" : "release")
        running as root:  \(isRoot ? "yes" : "no (launchd runs it as root once it's installed)")
        Developer ID:     \(teamID.map { "team \($0)" } ?? "none (ad hoc or unsigned; accepts no clients)")
        client rule:      \(requirement ?? "none")
        SleepDisabled:    \(sleepDisabled)
        would start:      \(!isDebugBuild && isRoot && requirement != nil ? "yes" : "no")
        """)
    exit(0)
}

if isDebugBuild {
    say("refusing to start: debug builds never change pmset settings. Build with `scripts/build-app.sh release` and sign it with a Developer ID.")
    exit(78)  // EX_CONFIG
}
guard isRoot else {
    say("refusing to start: it must run as root, started by launchd after you approve it in System Settings › General › Login Items.")
    exit(77)  // EX_NOPERM
}
guard let requirement else {
    say("refusing to start: it isn't signed with a Developer ID, so it can't check who's asking. See App/README.md.")
    exit(78)
}

let server = HelperServer(backend: PmsetBackend(), clientRequirement: requirement) { say($0) }
server.start()  // system sleep back on, whatever a crash or reboot left behind
let listener = NSXPCListener(machServiceName: HelperIdentity.helperLabel)
listener.delegate = server
listener.resume()
say("started; team \(teamID ?? "?"); system sleep on")

var signalSources: [DispatchSourceSignal] = []
for signalNumber in [SIGTERM, SIGINT, SIGHUP] {
    signal(signalNumber, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
    source.setEventHandler {
        listener.invalidate()
        server.shutdown()
        say("stopped; system sleep on")
        exit(0)
    }
    source.resume()
    signalSources.append(source)
}
dispatchMain()
