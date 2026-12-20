import AppKit
import CaffeinateCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: StatusController?
    private var selfTest: SelfTest?
    private var recorder: DemoRecorder?
    private let selfTestDirectory: URL?
    private let recordDirectory: URL?

    init(selfTestDirectory: URL?, recordDirectory: URL? = nil) {
        self.selfTestDirectory = selfTestDirectory
        self.recordDirectory = recordDirectory
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if selfTestDirectory == nil, recordDirectory == nil, isAlreadyRunning() {
            // A second copy would add a second icon and fight over the service.
            NSApp.terminate(nil)
            return
        }

        var configurationError: String?
        let configuration: Configuration
        do {
            configuration = try Configuration.load()
        } catch {
            configuration = Configuration()
            configurationError = "Fix \(Paths.configFile.path): \(error)"
        }

        let helperDaemon = SystemServices.helperDaemon()
        let supervisor = ServiceSupervisor(daemonURL: Self.daemonURL(), logURL: Paths.serviceLog)
        // A signed app with the helper inside lets its service use it. The service
        // still checks its own signature, and the helper checks the service's.
        switch helperDaemon.availability {
        case .notInstalled, .needsApproval, .ready:
            supervisor.extraEnvironment[HelperIdentity.serviceEnvironmentVariable] = "1"
        case .notBundled, .unsigned:
            break
        }
        let controller = StatusController(
            socketPath: Paths.socket,
            catalog: configuration.catalog,
            supervisor: supervisor,
            configurationError: configurationError,
            loginItem: SystemServices.loginItem(),
            helperDaemon: helperDaemon
        )
        controller.start()
        self.controller = controller

        if let selfTestDirectory {
            let test = SelfTest(controller: controller, outputDirectory: selfTestDirectory)
            selfTest = test
            Task { await test.run() }
        } else if let recordDirectory {
            let recorder = DemoRecorder(controller: controller, outputDirectory: recordDirectory)
            self.recorder = recorder
            Task { await recorder.run() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.stop()
    }

    /// The bundled service: `CAFFEINATE_META_DAEMON` if set, else `caffeinate-metad`
    /// next to this executable (inside the .app, or in `.build/debug`).
    static func daemonURL() -> URL? {
        if let override = ProcessInfo.processInfo.environment["CAFFEINATE_META_DAEMON"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        guard let executable = Bundle.main.executableURL else { return nil }
        let sibling = executable.deletingLastPathComponent().appendingPathComponent("caffeinate-metad")
        return FileManager.default.isExecutableFile(atPath: sibling.path) ? sibling : nil
    }

    private func isAlreadyRunning() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .contains { $0.processIdentifier != getpid() }
    }
}
