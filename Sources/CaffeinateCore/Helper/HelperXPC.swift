import Foundation
import Security

/// The helper's XPC interface. Deliberately tiny: the only privileged thing it can
/// do is turn system sleep off for a limited time, or back on.
@objc(CaffeinateHelperProtocol)
public protocol CaffeinateHelperProtocol {
    /// Turns system sleep off for at most `leaseSeconds` (capped by `SleepGuard.maximumLease`),
    /// or back on. Replies whether it worked and, if not, why.
    func setSleepDisabled(_ disabled: Bool, leaseSeconds: Double, withReply reply: @escaping @Sendable (Bool, String?) -> Void)
    /// Whether the helper currently has system sleep off.
    func sleepState(withReply reply: @escaping @Sendable (Bool) -> Void)
}

/// Whatever actually turns system sleep off and on. The helper's real one runs
/// `pmset disablesleep` as root; tests use a fake that records calls.
public protocol SleepDisabling: AnyObject, Sendable {
    func setSleepDisabled(_ disabled: Bool) throws
}

/// The helper's XPC server: authenticates clients, applies `SleepGuard`'s decisions
/// to the power backend, and turns sleep back on whenever in doubt.
///
/// All state lives on `queue`; that's what makes `@unchecked Sendable` true.
public final class HelperServer: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "caffeinate-meta.helper")
    private let backend: any SleepDisabling
    private let clientRequirement: String?
    private let tickInterval: TimeInterval
    private let log: @Sendable (String) -> Void
    private var guardState = SleepGuard()
    /// What the backend was last set to; `nil` if unknown (a set failed).
    private var applied: Bool?
    private var nextClientID = 1
    private var timer: DispatchSourceTimer?

    /// - Parameter clientRequirement: code-signing requirement every client must meet.
    ///   `nil` or an invalid requirement means nobody is accepted.
    public init(
        backend: any SleepDisabling,
        clientRequirement: String?,
        tickInterval: TimeInterval = 5,
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.backend = backend
        self.clientRequirement = clientRequirement.flatMap { CodeIdentity.isValidRequirement($0) ? $0 : nil }
        self.tickInterval = tickInterval
        self.log = log
        super.init()
    }

    /// Turns sleep on (whatever a crash or reboot left behind) and starts the watchdog.
    public func start() {
        queue.sync {
            apply(SleepGuard.startupSleepDisabled, force: true)
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + tickInterval, repeating: tickInterval)
            timer.setEventHandler { [self] in
                let wanted = guardState.expire(now: Date())
                apply(wanted, force: false)
            }
            timer.resume()
            self.timer = timer
        }
    }

    /// Turns sleep back on and stops the watchdog. Call before exiting.
    public func shutdown() {
        queue.sync {
            timer?.cancel()
            timer = nil
            guardState = SleepGuard()
            apply(false, force: true)
        }
    }

    /// For tests and `--check`: what the helper last set.
    public var sleepDisabled: Bool {
        queue.sync { applied == true }
    }

    // MARK: - NSXPCListenerDelegate

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard let clientRequirement else {
            log("refused a connection: no client requirement (the helper needs a Developer ID signature)")
            return false
        }
        // The system checks the peer's code signature on every message and drops the
        // connection if it doesn't match. Nothing is exported until this is set.
        connection.setCodeSigningRequirement(clientRequirement)

        let id = queue.sync { () -> Int in
            defer { nextClientID += 1 }
            return nextClientID
        }
        connection.exportedInterface = NSXPCInterface(with: CaffeinateHelperProtocol.self)
        connection.exportedObject = HelperSession(id: id, server: self)
        connection.invalidationHandler = { [weak self] in self?.disconnected(id, why: "closed") }
        connection.interruptionHandler = { [weak self] in self?.disconnected(id, why: "interrupted") }
        connection.resume()
        return true
    }

    // MARK: - Requests (any thread → queue)

    fileprivate func request(client: Int, disable: Bool, lease: Double, reply: @escaping @Sendable (Bool, String?) -> Void) {
        queue.async { [self] in
            let wanted = guardState.request(client: client, disable: disable, lease: lease, now: Date())
            let error = apply(wanted, force: false)
            if disable, wanted, error == nil {
                reply(true, nil)
            } else if !disable {
                // Sleep on is the safe direction; report a failure but the lease is gone either way.
                reply(error == nil, error)
            } else {
                reply(false, error ?? "the lease was refused")
            }
        }
    }

    fileprivate func state(reply: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in reply(applied == true) }
    }

    private func disconnected(_ client: Int, why: String) {
        queue.async { [self] in
            let hadLease = guardState.leases[client] != nil
            let wanted = guardState.disconnect(client: client, now: Date())
            if hadLease { log("client \(client) \(why); its lease is gone") }
            apply(wanted, force: false)
        }
    }

    /// Sets the backend if it differs from what was applied. Returns an error message on failure.
    @discardableResult
    private func apply(_ disabled: Bool, force: Bool) -> String? {
        guard force || applied != disabled else { return nil }
        do {
            try backend.setSleepDisabled(disabled)
            if applied != disabled || force { log(disabled ? "system sleep off" : "system sleep on") }
            applied = disabled
            return nil
        } catch {
            // Unknown state: try again on the next tick.
            applied = nil
            log("couldn't turn system sleep \(disabled ? "off" : "on"): \(error)")
            return "\(error)"
        }
    }
}

/// One client's view of the server. Knows its client id, nothing else.
private final class HelperSession: NSObject, CaffeinateHelperProtocol, @unchecked Sendable {
    let id: Int
    let server: HelperServer

    init(id: Int, server: HelperServer) {
        self.id = id
        self.server = server
    }

    func setSleepDisabled(_ disabled: Bool, leaseSeconds: Double, withReply reply: @escaping @Sendable (Bool, String?) -> Void) {
        server.request(client: id, disable: disabled, lease: leaseSeconds, reply: reply)
    }

    func sleepState(withReply reply: @escaping @Sendable (Bool) -> Void) {
        server.state(reply: reply)
    }
}

/// The service's side of the connection. Reconnects after the helper restarts.
public final class HelperClient: @unchecked Sendable {
    public enum HelperError: Error, Equatable, CustomStringConvertible {
        case connection(String)
        case refused(String)

        public var description: String {
            switch self {
            case .connection(let why): "can't reach the lid-closed helper: \(why)"
            case .refused(let why): "the lid-closed helper refused: \(why)"
            }
        }
    }

    private let lock = NSLock()
    private let makeConnection: @Sendable () -> NSXPCConnection
    private var connection: NSXPCConnection?

    public init(makeConnection: @escaping @Sendable () -> NSXPCConnection) {
        self.makeConnection = makeConnection
    }

    /// The installed helper, which must be signed by `teamID` with the helper's identifier.
    public static func privileged(teamID: String) -> HelperClient? {
        guard let requirement = HelperRequirement.helper(teamID: teamID) else { return nil }
        return HelperClient {
            let connection = NSXPCConnection(machServiceName: HelperIdentity.helperLabel, options: .privileged)
            connection.setCodeSigningRequirement(requirement)
            return connection
        }
    }

    public func setSleepDisabled(_ disabled: Bool, lease: TimeInterval, completion: @escaping @Sendable (Result<Void, HelperError>) -> Void) {
        let once = Once(completion)
        let proxy = currentConnection().remoteObjectProxyWithErrorHandler { error in
            once.call(.failure(.connection(error.localizedDescription)))
        } as? CaffeinateHelperProtocol
        guard let proxy else {
            once.call(.failure(.connection("no proxy")))
            return
        }
        proxy.setSleepDisabled(disabled, leaseSeconds: lease) { ok, why in
            once.call(ok ? .success(()) : .failure(.refused(why ?? "no reason given")))
        }
    }

    public func sleepState(completion: @escaping @Sendable (Result<Bool, HelperError>) -> Void) {
        let once = Once(completion)
        let proxy = currentConnection().remoteObjectProxyWithErrorHandler { error in
            once.call(.failure(.connection(error.localizedDescription)))
        } as? CaffeinateHelperProtocol
        proxy?.sleepState { once.call(.success($0)) }
    }

    /// Closes the connection; the helper drops this client's lease when it notices.
    public func invalidate() {
        lock.lock()
        let old = connection
        connection = nil
        lock.unlock()
        old?.invalidate()
    }

    private func currentConnection() -> NSXPCConnection {
        lock.lock()
        defer { lock.unlock() }
        if let connection { return connection }
        let new = makeConnection()
        new.remoteObjectInterface = NSXPCInterface(with: CaffeinateHelperProtocol.self)
        new.invalidationHandler = { [weak self, weak new] in
            guard let self else { return }
            self.lock.lock()
            if self.connection === new { self.connection = nil }
            self.lock.unlock()
        }
        new.resume()
        connection = new
        return new
    }
}

/// Calls a completion at most once (XPC may call both the reply and the error handler's path).
private final class Once<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var body: ((Value) -> Void)?

    init(_ body: @escaping @Sendable (Value) -> Void) { self.body = body }

    func call(_ value: Value) {
        lock.lock()
        let body = self.body
        self.body = nil
        lock.unlock()
        body?(value)
    }
}

/// This process's code signature.
public enum CodeIdentity {
    /// The Developer ID team that signed this process, or `nil` (ad hoc, unsigned, Apple).
    public static func ownTeamID() -> String? {
        guard let info = ownSigningInformation() else { return nil }
        return info[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// This process's designated requirement as text, if it has one.
    public static func ownDesignatedRequirement() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess, let requirement else { return nil }
        var text: CFString?
        guard SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text else { return nil }
        return text as String
    }

    /// Whether `text` compiles as a code-signing requirement.
    public static func isValidRequirement(_ text: String) -> Bool {
        var requirement: SecRequirement?
        return SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess && requirement != nil
    }

    private static func ownSigningInformation() -> [String: Any]? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return info as? [String: Any]
    }
}
