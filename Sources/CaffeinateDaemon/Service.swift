import CaffeinateCore
import Foundation

/// Wires the pieces together: scan → classify → leases → policy → assertion.
///
/// All state is confined to `queue`. The socket thread hops onto it with `queue.sync`.
final class Service: @unchecked Sendable {
    let queue = DispatchQueue(label: "caffeinate-meta.service")

    private let configuration: Configuration
    private let socketPath: String
    private var scanner: ProcessScanner
    private var classifier: BusyClassifier
    private var leases = LeaseTable()
    private var pause = Pause()
    private let assertion = SleepAssertion()
    private var activity: [BusyClassifier.Activity] = []
    private var lastDecision: WakeDecision?
    private var lastStatus: ServiceStatus?
    private var warnedAboutLidClosedMode = false
    /// Test-only stricter power readings (`CAFFEINATE_META_SIMULATE_POWER`); can only let the Mac sleep sooner.
    private let simulatedPowerFile: String?
    /// The lid-closed helper, when the app says it's installed and this build is signed to use it.
    private let helper: HelperClient?
    /// What the helper was last told (`nil`: nothing yet, or the last send failed) and when.
    private var helperSent: Bool?
    private var helperSentAt: Date?
    private var helperDisabled = false
    private var helperFailureLogged = false
    private var timer: DispatchSourceTimer?
    private var server: SocketServer?

    init(configuration: Configuration, socketPath: String) {
        self.configuration = configuration
        self.socketPath = socketPath
        self.scanner = ProcessScanner(catalog: configuration.catalog)
        self.classifier = BusyClassifier(settings: configuration.classifierSettings)
        let environment = ProcessInfo.processInfo.environment
        self.simulatedPowerFile = environment[SimulatedPower.environmentVariable].flatMap { $0.isEmpty ? nil : $0 }
        if environment[HelperIdentity.serviceEnvironmentVariable] == "1", let team = CodeIdentity.ownTeamID() {
            self.helper = HelperClient.privileged(teamID: team)
        } else {
            self.helper = nil
        }
    }

    func start() throws {
        if (try? SocketClient.send(.status, to: socketPath))?.ok == true {
            throw ServiceError.alreadyRunning(socketPath)
        }
        try Paths.ensureDirectory(forSocket: socketPath)

        let server = SocketServer(path: socketPath) { [self] request in
            queue.sync { handle(request) }
        }
        try server.start()
        self.server = server

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: max(configuration.scanIntervalSeconds, 0.5))
        timer.setEventHandler { [self] in scanAndEvaluate() }
        timer.resume()
        self.timer = timer

        let agents = configuration.catalog.agents.map(\.id).joined(separator: ", ")
        Log.info("started; watching \(agents); socket \(socketPath)")
        if let simulatedPowerFile {
            Log.info("simulating power conditions from \(simulatedPowerFile) (testing only; can only make sleep more likely)")
        }
        if helper != nil { Log.info("lid-closed helper available") }
    }

    func stop() {
        queue.sync {
            timer?.cancel()
            server?.stop()
            assertion.release()
            // Closing the connection is enough: the helper turns sleep back on when it drops.
            helper?.invalidate()
        }
        Log.info("stopped")
    }

    // MARK: - Evaluation (on queue)

    private func scanAndEvaluate() {
        let now = Date()
        activity = classifier.update(scanner.scan(), at: now)
        evaluate(at: now)
    }

    private func evaluate(at now: Date) {
        for lease in leases.prune(now: now) {
            Log.info("lease expired: \(lease.id)")
        }
        let wasPaused = pause.until != nil
        let pausedUntil = pause.active(at: now)
        if wasPaused, pausedUntil == nil {
            Log.info("pause ended")
        }

        let processHolds = activity.filter(\.isBusy).map { item in
            WakeHold(
                id: "pid:\(item.process.pid)",
                agent: item.process.agentID,
                source: .process,
                detail: item.cpuFraction.map { String(format: "%.0f%% CPU", $0 * 100) }
            )
        }
        let leaseHolds = leases.active(at: now).map { lease in
            WakeHold(id: "lease:\(lease.id)", agent: lease.agent ?? "manual", source: .lease, detail: lease.reason)
        }

        var power = PowerStatus.current()
        var thermal = ThermalLevel.current()
        var simulated = false
        if let simulatedPowerFile, let simulation = SimulatedPower.load(from: simulatedPowerFile) {
            (power, thermal) = simulation.applied(to: power, thermal: thermal)
            simulated = true
        }
        let inputs = WakeInputs(holds: processHolds + leaseHolds, power: power, thermal: thermal, paused: pausedUntil != nil)
        let decision = WakePolicy.decide(inputs, settings: configuration.wake)
        apply(decision)

        lastStatus = ServiceStatus(
            decision: decision,
            assertionHeld: assertion.isHeld,
            holds: inputs.holds,
            agents: activity.map {
                ServiceStatus.Agent(
                    pid: $0.process.pid,
                    agent: $0.process.agentID,
                    cpuPercent: $0.cpuFraction.map { $0 * 100 },
                    isBusy: $0.isBusy,
                    executablePath: $0.process.executablePath
                )
            },
            leases: leases.active(at: now),
            power: power,
            lid: LidSensor.read(),
            thermal: thermal,
            updatedAt: now,
            pausedUntil: pausedUntil,
            servicePID: getpid(),
            powerSimulated: simulated ? true : nil,
            systemSleepDisabled: helper == nil ? nil : helperDisabled
        )
    }

    private func apply(_ decision: WakeDecision) {
        if decision.preventIdleSleep {
            if !assertion.acquire() { Log.info("IOKit refused the sleep assertion") }
        } else {
            assertion.release()
        }

        if let helper {
            updateHelper(helper, want: decision.disableSystemSleep)
        } else if decision.disableSystemSleep, !warnedAboutLidClosedMode {
            Log.info("lid-closed mode is on but the privileged helper isn't installed (it needs the Developer ID-signed app); keeping the Mac awake with the lid open only")
            warnedAboutLidClosedMode = true
        }

        // Log when the Mac's sleep behaviour changes, not on every change in agent count.
        let changed = decision.preventIdleSleep != lastDecision?.preventIdleSleep
            || decision.disableSystemSleep != lastDecision?.disableSystemSleep
        if changed {
            let state = decision.preventIdleSleep ? "awake" : "normal sleep"
            Log.info("\(state): \(decision.reason)")
        }
        lastDecision = decision
    }

    /// Tells the helper what's wanted, renewing its lease while sleep should stay off.
    /// Any failure leaves sleep on: the helper's lease runs out on its own.
    private func updateHelper(_ helper: HelperClient, want: Bool) {
        let now = Date()
        guard HelperRenewal.shouldSend(want: want, lastSent: helperSent, lastSentAt: helperSentAt, now: now) else { return }
        helperSent = want
        helperSentAt = now
        helper.setSleepDisabled(want, lease: HelperRenewal.lease) { [self] result in
            queue.async { [self] in
                switch result {
                case .success:
                    if helperDisabled != want { Log.info(want ? "lid-closed mode: system sleep off" : "lid-closed mode: system sleep on") }
                    helperDisabled = want
                    helperFailureLogged = false
                case .failure(let error):
                    // Try again on the next scan. Turning sleep on failed? Keep asking.
                    helperSent = want ? nil : true
                    if want { helperDisabled = false }
                    if !helperFailureLogged { Log.info("\(error); keeping the Mac awake with the lid open only") }
                    helperFailureLogged = true
                }
            }
        }
    }

    // MARK: - Requests (on queue)

    private func handle(_ request: Request) -> Response {
        let now = Date()
        switch request.command {
        case .hold:
            guard let id = request.id, !id.isEmpty else { return .failure("hold needs an id") }
            leases.hold(
                id: id,
                agent: request.agent,
                reason: request.reason,
                ttl: request.ttlSeconds ?? LeaseTable.defaultTTL,
                now: now
            )
            evaluate(at: now)
            return Response(ok: true, status: lastStatus)

        case .release:
            guard let id = request.id, !id.isEmpty else { return .failure("release needs an id") }
            leases.release(id: id)
            evaluate(at: now)
            return Response(ok: true, status: lastStatus)

        case .status:
            if lastStatus == nil { evaluate(at: now) }
            return Response(ok: true, status: lastStatus)

        case .pause:
            let until = pause.pause(for: request.ttlSeconds ?? Pause.defaultDuration, now: now)
            Log.info("paused until \(until.formatted(.iso8601))")
            evaluate(at: now)
            return Response(ok: true, status: lastStatus)

        case .resume:
            if pause.until != nil { Log.info("resumed") }
            pause.resume()
            evaluate(at: now)
            return Response(ok: true, status: lastStatus)
        }
    }
}

enum ServiceError: Error, CustomStringConvertible {
    case alreadyRunning(String)

    var description: String {
        switch self {
        case .alreadyRunning(let path): "another caffeinate-metad is already listening on \(path)"
        }
    }
}
