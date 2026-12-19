import CaffeinateCore
import Foundation

// caffeinate-metad: the background service. Run it directly while developing,
// or let launchd keep it alive (`brew services start caffeinate-meta`).

func runService() -> Never {
    let configuration: Configuration
    do {
        configuration = try Configuration.load()
    } catch {
        Log.info("can't read \(Paths.configFile.path): \(error)")
        exit(78)  // EX_CONFIG
    }

    let service = Service(configuration: configuration, socketPath: Paths.socket)
    do {
        try service.start()
    } catch {
        Log.info("can't start: \(error)")
        exit(1)
    }

    // Release the assertion and remove the socket on SIGTERM (launchd) or SIGINT (Ctrl-C).
    // macOS would drop the assertion on exit anyway; this keeps the log and socket tidy.
    // Handlers run on their own queue: after dispatchMain() nothing runs on the main thread.
    let signalQueue = DispatchQueue(label: "caffeinate-meta.signals")
    let signalSources = [SIGTERM, SIGINT].map { signalNumber in
        signal(signalNumber, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: signalQueue)
        source.setEventHandler { @Sendable in
            service.stop()
            exit(0)
        }
        source.resume()
        return source
    }
    withExtendedLifetime(signalSources) {
        dispatchMain()
    }
}

runService()
