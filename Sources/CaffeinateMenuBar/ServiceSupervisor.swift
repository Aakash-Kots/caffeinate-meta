import CaffeinateCore
import Foundation

/// Starts the bundled `caffeinate-metad` when nothing answers on the socket, and
/// restarts it with a backoff if it exits.
///
/// If another service is already answering (say, one from `brew services`), the
/// app just talks to that one and starts nothing.
///
/// The service it starts gets `CAFFEINATE_META_PARENT_PID`, so it exits when the
/// app does, including when the app crashes or is force-quit. On a normal quit
/// `stop()` also sends it SIGTERM and waits for it.
@MainActor
final class ServiceSupervisor {
    let daemonURL: URL?
    let logURL: URL
    /// Called after a restart delay ends, so the owner can check the socket again.
    var onRetryDue: (() -> Void)?

    private var process: Process?
    private var startedAt: Date?
    private var retryAt: Date?
    private var backoff = RestartBackoff()
    private var stopping = false
    private(set) var launchCount = 0
    private(set) var lastExit: String?
    private(set) var lastLaunchError: String?

    /// Added to the service's environment, e.g. `CAFFEINATE_META_HELPER=1`.
    var extraEnvironment: [String: String] = [:]

    init(daemonURL: URL?, logURL: URL) {
        self.daemonURL = daemonURL
        self.logURL = logURL
    }

    /// Process id of the service this app started, while it's running.
    var childPID: Int32? {
        guard let process, process.isRunning else { return nil }
        return process.processIdentifier
    }

    /// The socket didn't answer. Starts the service if it's ours to start.
    /// Returns `true` if a service of ours is starting or will be restarted shortly.
    func serviceUnreachable(now: Date = Date()) -> Bool {
        guard !stopping, daemonURL != nil else { return false }
        if childPID != nil { return true }  // still starting up
        // It died, and the poll got here before its termination handler: count the
        // exit now so a crash loop still backs off.
        if let process, !process.isRunning {
            exited(pid: process.processIdentifier, reason: Self.describeExit(process))
        }
        if let retryAt, now < retryAt { return true }
        launch(now: now)
        return childPID != nil || retryAt != nil
    }

    /// Stops the service this app started. Waits up to 2s for a clean exit, then kills it.
    func stop() {
        stopping = true
        guard let process, process.isRunning else { return }
        let pid = process.processIdentifier
        process.terminate()
        let deadline = Date().addingTimeInterval(2)
        while process.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            kill(pid, SIGKILL)
        }
    }

    private func launch(now: Date) {
        guard let daemonURL else { return }
        let process = Process()
        process.executableURL = daemonURL
        var environment = ProcessInfo.processInfo.environment
        environment[Paths.parentPIDVariable] = String(getpid())
        for (key, value) in extraEnvironment { environment[key] = value }
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let log = openLog()
        if let log {
            process.standardOutput = log
            process.standardError = log
        }
        // The child has its own copy of the descriptor once it's running (or failed to run).
        defer { try? log?.close() }
        process.terminationHandler = { [weak self] finished in
            let pid = finished.processIdentifier
            let reason = Self.describeExit(finished)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.exited(pid: pid, reason: reason) }
            }
        }

        do {
            try process.run()
            self.process = process
            startedAt = now
            retryAt = nil
            launchCount += 1
            lastLaunchError = nil
        } catch {
            lastLaunchError = "can't start \(daemonURL.path): \(error.localizedDescription)"
            scheduleRetry(after: backoff.delayAfterExit(startedAt: now, exitedAt: now))
        }
    }

    private func exited(pid: Int32, reason: String) {
        guard let process, process.processIdentifier == pid else { return }
        self.process = nil
        lastExit = "pid \(pid) exited with \(reason)"
        guard !stopping else { return }
        let now = Date()
        scheduleRetry(after: backoff.delayAfterExit(startedAt: startedAt ?? now, exitedAt: now))
    }

    nonisolated private static func describeExit(_ process: Process) -> String {
        let status = process.terminationStatus
        return process.terminationReason == .uncaughtSignal ? "signal \(status)" : "status \(status)"
    }

    private func scheduleRetry(after delay: TimeInterval) {
        retryAt = Date().addingTimeInterval(delay)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated { self?.onRetryDue?() }
        }
    }

    private func openLog() -> FileHandle? {
        let manager = FileManager.default
        try? manager.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !manager.fileExists(atPath: logURL.path) {
            manager.createFile(atPath: logURL.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: logURL) else { return nil }
        handle.seekToEndOfFile()
        return handle
    }
}
