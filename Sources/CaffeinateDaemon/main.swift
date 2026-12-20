import CaffeinateCore
import Foundation

// caffeinate-metad: the background service. Run it directly while developing,
// let launchd keep it alive (`brew services start caffeinate-meta`), or let the
// menu-bar app start it.

func runService() -> Never {
    let configuration: Configuration
    do {
        configuration = try Configuration.load()
    } catch {
        Log.info("can't read \(Paths.configFile.path): \(error)")
        exit(78)  // EX_CONFIG
    }

    // Started by the menu-bar app: exit with it. Checked before binding the
    // socket so an orphan never even starts.
    let parentPID = ProcessInfo.processInfo.environment[Paths.parentPIDVariable].flatMap { Int32($0) }
    if let parentPID, kill(parentPID, 0) != 0, errno == ESRCH {
        Log.info("the app that started this service (pid \(parentPID)) is gone; exiting")
        exit(0)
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
    var sources: [any DispatchSourceProtocol] = [SIGTERM, SIGINT].map { signalNumber in
        signal(signalNumber, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: signalQueue)
        source.setEventHandler { @Sendable in
            service.stop()
            exit(0)
        }
        source.resume()
        return source
    }

    if let parentPID {
        let source = DispatchSource.makeProcessSource(identifier: pid_t(parentPID), eventMask: .exit, queue: signalQueue)
        source.setEventHandler { @Sendable in
            Log.info("the app that started this service (pid \(parentPID)) exited; stopping")
            service.stop()
            exit(0)
        }
        source.resume()
        sources.append(source)
        // The parent may have exited between the check above and the source starting.
        if kill(parentPID, 0) != 0, errno == ESRCH {
            service.stop()
            exit(0)
        }
    }

    withExtendedLifetime(sources) {
        dispatchMain()
    }
}

runService()
