import AppKit
import CaffeinateCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: StatusController?
    private var selfTest: SelfTest?
    private let selfTestDirectory: URL?

    init(selfTestDirectory: URL?) {
        self.selfTestDirectory = selfTestDirectory
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if selfTestDirectory == nil, isAlreadyRunning() {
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

        let supervisor = ServiceSupervisor(daemonURL: Self.daemonURL(), logURL: Paths.serviceLog)
        let controller = StatusController(
            socketPath: Paths.socket,
            catalog: configuration.catalog,
            supervisor: supervisor,
            configurationError: configurationError
        )
        controller.start()
        self.controller = controller

        if let selfTestDirectory {
            let test = SelfTest(controller: controller, outputDirectory: selfTestDirectory)
            selfTest = test
            Task { await test.run() }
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
