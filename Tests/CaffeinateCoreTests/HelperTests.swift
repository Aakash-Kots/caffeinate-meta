import Foundation
import Testing
@testable import CaffeinateCore

@Suite("Lid-closed helper: SleepGuard decisions")
struct SleepGuardTests {
    let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)

    @Test func startsWithSleepOn() {
        #expect(SleepGuard.startupSleepDisabled == false)
        #expect(SleepGuard().sleepDisabled(at: t0) == false)
    }

    @Test func aLeaseTurnsSleepOffUntilItEnds() {
        var guardState = SleepGuard()
        let r1 = guardState.request(client: 1, disable: true, lease: 120, now: t0)
        #expect(r1)
        #expect(guardState.sleepDisabled(at: t0.addingTimeInterval(119)))
        #expect(!guardState.sleepDisabled(at: t0.addingTimeInterval(120)))
        let r2 = guardState.expire(now: t0.addingTimeInterval(121))
        #expect(!r2)
        #expect(guardState.leases.isEmpty)
    }

    @Test func leasesAreCappedSoAHungClientCannotKeepTheMacAwake() {
        var guardState = SleepGuard()
        guardState.request(client: 1, disable: true, lease: 365 * 24 * 3600, now: t0)
        #expect(guardState.nextExpiry == t0.addingTimeInterval(SleepGuard.maximumLease))
        #expect(!guardState.sleepDisabled(at: t0.addingTimeInterval(SleepGuard.maximumLease)))
    }

    @Test(arguments: [0.0, -5, .infinity, .nan])
    func nonsenseLeasesTurnSleepOn(lease: Double) {
        var guardState = SleepGuard()
        guardState.request(client: 1, disable: true, lease: 60, now: t0)
        let r3 = guardState.request(client: 1, disable: true, lease: lease, now: t0)
        #expect(!r3)
    }

    @Test func disconnectingDropsOnlyThatClientsLease() {
        var guardState = SleepGuard()
        guardState.request(client: 1, disable: true, lease: 60, now: t0)
        guardState.request(client: 2, disable: true, lease: 60, now: t0)
        let r4 = guardState.disconnect(client: 1, now: t0)
        #expect(r4)
        let r5 = guardState.disconnect(client: 2, now: t0)
        #expect(!r5)
    }

    @Test func askingForSleepOnEndsTheLease() {
        var guardState = SleepGuard()
        guardState.request(client: 1, disable: true, lease: 60, now: t0)
        let r6 = guardState.request(client: 1, disable: false, lease: 60, now: t0)
        #expect(!r6)
    }

    @Test func serviceRenewsWhileSleepShouldStayOff() {
        let t1 = t0.addingTimeInterval(HelperRenewal.interval)
        #expect(HelperRenewal.shouldSend(want: true, lastSent: nil, lastSentAt: nil, now: t0))
        #expect(!HelperRenewal.shouldSend(want: false, lastSent: nil, lastSentAt: nil, now: t0))
        #expect(!HelperRenewal.shouldSend(want: true, lastSent: true, lastSentAt: t0, now: t0.addingTimeInterval(5)))
        #expect(HelperRenewal.shouldSend(want: true, lastSent: true, lastSentAt: t0, now: t1))
        #expect(HelperRenewal.shouldSend(want: false, lastSent: true, lastSentAt: t0, now: t0))
        #expect(!HelperRenewal.shouldSend(want: false, lastSent: false, lastSentAt: t0, now: t1))
        #expect(HelperRenewal.lease > HelperRenewal.interval * 2)  // two missed renewals don't drop the lease
        #expect(HelperRenewal.lease <= SleepGuard.maximumLease)
    }

    @Test func readsSleepDisabledFromPmset() {
        let output = "System-wide power settings:\n SleepDisabled\t\t1\nCurrently in use:\n standby              1\n"
        #expect(PmsetOutput.sleepDisabled(in: output) == true)
        #expect(PmsetOutput.sleepDisabled(in: " SleepDisabled\t\t0\n") == false)
        #expect(PmsetOutput.sleepDisabled(in: "nothing here") == nil)
    }
}

@Suite("Lid-closed helper: identity and availability")
struct HelperIdentityTests {
    @Test func requirementsPinTeamChainAndIdentifiers() throws {
        let clients = try #require(HelperRequirement.clients(teamID: "ABCDE12345"))
        #expect(clients.contains(#"certificate leaf[subject.OU] = "ABCDE12345""#))
        #expect(clients.hasPrefix("anchor apple generic"))
        #expect(clients.contains(#"identifier "io.github.aakash-kots.caffeinate-meta""#))
        #expect(clients.contains(#"identifier "io.github.aakash-kots.caffeinate-meta.service""#))
        #expect(CodeIdentity.isValidRequirement(clients))
        let helper = try #require(HelperRequirement.helper(teamID: "ABCDE12345"))
        #expect(helper.contains(#"identifier "io.github.aakash-kots.caffeinate-meta.helper""#))
        #expect(CodeIdentity.isValidRequirement(helper))
    }

    @Test(arguments: [nil, "", "abcde12345", "ABCDE1234", "ABCDE123456", #"A" or 1=1"#, "ÀBCDE12345"])
    func refusesTeamIDsThatAreNotDeveloperIDs(teamID: String?) {
        #expect(!HelperIdentity.isValidTeamID(teamID))
        #expect(HelperRequirement.clients(teamID: teamID ?? "") == nil)
    }

    @Test func availabilityFollowsSigningAndApproval() {
        #expect(HelperAvailability.make(teamID: nil, bundled: true, status: .notRegistered) == .unsigned)
        #expect(HelperAvailability.make(teamID: nil, bundled: true, status: .enabled) == .unsigned)
        #expect(HelperAvailability.make(teamID: "ABCDE12345", bundled: false, status: .enabled) == .notBundled)
        #expect(HelperAvailability.make(teamID: "ABCDE12345", bundled: true, status: .notFound) == .notBundled)
        #expect(HelperAvailability.make(teamID: nil, bundled: true, status: .notFound) == .unsigned)
        #expect(HelperAvailability.make(teamID: "ABCDE12345", bundled: true, status: .notRegistered) == .notInstalled)
        #expect(HelperAvailability.make(teamID: "ABCDE12345", bundled: true, status: .requiresApproval) == .needsApproval)
        #expect(HelperAvailability.make(teamID: "ABCDE12345", bundled: true, status: .enabled) == .ready)
    }

    @Test func invalidRequirementsAreRejected() {
        #expect(!CodeIdentity.isValidRequirement("this is not a requirement"))
        #expect(CodeIdentity.isValidRequirement("anchor apple"))
    }
}

/// A power backend that only records what it was asked. Nothing here touches pmset.
final class RecordingPowerBackend: SleepDisabling, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [Bool] = []
    var failNext = false

    var calls: [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return _calls
    }

    var sleepDisabled: Bool { calls.last ?? false }

    func setSleepDisabled(_ disabled: Bool) throws {
        lock.lock()
        defer { lock.unlock() }
        if failNext {
            failNext = false
            throw CocoaError(.featureUnsupported)
        }
        _calls.append(disabled)
    }
}

/// The real XPC server and client, connected in-process through an anonymous
/// listener, with a fake power backend. Checks authentication, rollback on
/// disconnect and on lease expiry.
@Suite("Lid-closed helper: XPC server with a fake backend", .serialized)
struct HelperServerTests {
    private func connect(_ server: HelperServer) -> (NSXPCListener, HelperClient) {
        let listener = NSXPCListener.anonymous()
        listener.delegate = server
        listener.resume()
        let endpoint = listener.endpoint
        let client = HelperClient { NSXPCConnection(listenerEndpoint: endpoint) }
        return (listener, client)
    }

    private func set(_ client: HelperClient, _ disabled: Bool, lease: TimeInterval) async -> Result<Void, HelperClient.HelperError> {
        await withCheckedContinuation { continuation in
            client.setSleepDisabled(disabled, lease: lease) { continuation.resume(returning: $0) }
        }
    }

    private func waitUntil(_ timeout: TimeInterval = 3, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    @Test func startupTurnsSleepOnWhateverWasLeftBehind() {
        let backend = RecordingPowerBackend()
        let server = HelperServer(backend: backend, clientRequirement: "anchor apple")
        server.start()
        defer { server.shutdown() }
        #expect(backend.calls == [false])
    }

    @Test func refusesClientsThatDoNotMeetTheRequirement() async {
        let backend = RecordingPowerBackend()
        // Only a Developer ID build of the app could meet this; this test process can't.
        let server = HelperServer(backend: backend, clientRequirement: HelperRequirement.clients(teamID: "ABCDE12345"))
        server.start()
        defer { server.shutdown() }
        let (listener, client) = connect(server)
        defer { listener.invalidate(); client.invalidate() }

        let result = await set(client, true, lease: 60)
        guard case .failure(.connection) = result else {
            Issue.record("expected the connection to be refused, got \(result)")
            return
        }
        #expect(backend.calls == [false])  // only the startup reset
        #expect(!server.sleepDisabled)
    }

    @Test func refusesEveryoneWithoutARequirement() async {
        let backend = RecordingPowerBackend()
        let server = HelperServer(backend: backend, clientRequirement: nil)
        server.start()
        defer { server.shutdown() }
        let (listener, client) = connect(server)
        defer { listener.invalidate(); client.invalidate() }
        let result = await set(client, true, lease: 60)
        guard case .failure = result else {
            Issue.record("expected a refusal, got \(result)")
            return
        }
        #expect(backend.calls == [false])
    }

    /// A client that meets the requirement: this test process, by its own designated requirement.
    private func authenticatedServer(_ backend: RecordingPowerBackend, tick: TimeInterval = 5) throws -> HelperServer {
        let requirement = try #require(CodeIdentity.ownDesignatedRequirement(), "the test runner has no designated requirement")
        return HelperServer(backend: backend, clientRequirement: requirement, tickInterval: tick)
    }

    @Test func authenticatedClientTurnsSleepOffAndOn() async throws {
        let backend = RecordingPowerBackend()
        let server = try authenticatedServer(backend)
        server.start()
        defer { server.shutdown() }
        let (listener, client) = connect(server)
        defer { listener.invalidate(); client.invalidate() }

        #expect(try await set(client, true, lease: 60).get() == ())
        #expect(backend.calls == [false, true])
        #expect(server.sleepDisabled)
        #expect(try await set(client, true, lease: 60).get() == ())
        #expect(backend.calls == [false, true])  // renewing doesn't touch pmset again
        #expect(try await set(client, false, lease: 0).get() == ())
        #expect(backend.calls == [false, true, false])
    }

    @Test func clientDisconnectTurnsSleepBackOn() async throws {
        let backend = RecordingPowerBackend()
        let server = try authenticatedServer(backend)
        server.start()
        defer { server.shutdown() }
        let (listener, client) = connect(server)
        defer { listener.invalidate() }

        _ = try await set(client, true, lease: 600).get()
        #expect(backend.sleepDisabled)
        client.invalidate()  // what happens when the service exits or crashes
        #expect(await waitUntil { !backend.sleepDisabled })
        #expect(backend.calls == [false, true, false])
    }

    @Test func expiredLeaseTurnsSleepBackOn() async throws {
        let backend = RecordingPowerBackend()
        let server = try authenticatedServer(backend, tick: 0.05)
        server.start()
        defer { server.shutdown() }
        let (listener, client) = connect(server)
        defer { listener.invalidate(); client.invalidate() }

        _ = try await set(client, true, lease: 0.3).get()
        #expect(backend.sleepDisabled)
        // The client stays connected but stops renewing (a hung service).
        #expect(await waitUntil { !backend.sleepDisabled })
        #expect(backend.calls == [false, true, false])
    }

    @Test func aFailedResetIsRetriedByTheWatchdog() async throws {
        let backend = RecordingPowerBackend()
        let server = try authenticatedServer(backend, tick: 0.05)
        server.start()
        defer { server.shutdown() }
        let (listener, client) = connect(server)
        defer { listener.invalidate() }

        _ = try await set(client, true, lease: 600).get()
        backend.failNext = true  // the first attempt to turn sleep back on fails
        client.invalidate()
        #expect(await waitUntil { backend.calls == [false, true, false] })
    }

    @Test func shutdownTurnsSleepBackOn() async throws {
        let backend = RecordingPowerBackend()
        let server = try authenticatedServer(backend)
        server.start()
        let (listener, client) = connect(server)
        defer { listener.invalidate(); client.invalidate() }
        _ = try await set(client, true, lease: 600).get()
        server.shutdown()
        #expect(backend.calls == [false, true, false])
    }
}
