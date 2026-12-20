import AppKit
import CaffeinateCore

/// End-to-end test of the real app: the real status item and menu, the real
/// target/action wiring, the real service started by the supervisor, and the real
/// IOKit assertion as `pmset -g assertions` reports it.
///
/// Run by `scripts/e2e-app.sh`. Refuses to run unless the socket and config are
/// overridden, so it can never touch the user's own service or settings. The login
/// item and helper registration it clicks are file-backed fakes the script sets up;
/// it edits agent hook settings only when HOME is a temporary folder. It never
/// touches the clipboard.
@MainActor
final class SelfTest {
    struct Step: Codable {
        var name: String
        var passed: Bool
        var detail: String
        var menu: [String]
    }

    struct Report: Codable {
        var passed: Bool
        var steps: [Step]
        var appPID: Int32
        var servicePIDs: [Int32]
        var screenshots: [String]
    }

    private let controller: StatusController
    private let outputDirectory: URL
    private var steps: [Step] = []
    private var servicePIDs: [Int32] = []
    private var screenshots: [String] = []
    private static let assertionName = "caffeinate-meta: coding agents are working"

    init(controller: StatusController, outputDirectory: URL) {
        self.controller = controller
        self.outputDirectory = outputDirectory
    }

    func run() async {
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let environment = ProcessInfo.processInfo.environment
        guard environment["CAFFEINATE_META_SOCKET"] != nil, environment["CAFFEINATE_META_CONFIG"] != nil else {
            record("isolation", false, "set CAFFEINATE_META_SOCKET and CAFFEINATE_META_CONFIG; the self-test never uses the real service")
            finish()
            return
        }
        record("isolation", true, "socket \(controller.socketPath)")

        await scenario()
        finish()
    }

    private func scenario() async {
        // 1. The app starts its own service and shows the idle state.
        guard let first = await waitForStatus("service started by the app", timeout: 15, { _ in true }) else { return }
        let firstPID = first.servicePID ?? 0
        servicePIDs.append(firstPID)
        let isChild = controller.supervisor.childPID == firstPID
        record("service is the app's child", isChild, "service pid \(firstPID), child pid \(controller.supervisor.childPID.map(String.init) ?? "none")")
        await expect("idle menu", headline: "Sleeping normally", icon: .idle)
        expectAssertion(held: false, pid: firstPID, step: "no assertion while idle")
        await snapshot("1-idle")

        // 2. "Keep Awake for 1 Hour" takes the assertion.
        click(StatusController.ItemID.manualHold, step: "click Keep Awake for 1 Hour")
        _ = await waitForStatus("hold reaches the service", timeout: 5) { status in
            status.assertionHeld && status.leases.contains { $0.id == MenuPresentation.manualHoldID }
        }
        await expect("awake menu", headline: "Keeping your Mac awake", icon: .awake)
        expectMenuItem(StatusController.ItemID.manualHold, titlePrefix: "Stop Keeping Awake", step: "hold item turns into Stop")
        expectMenuItem(StatusController.ItemID.hold(MenuPresentation.manualHoldID), titlePrefix: "Kept awake from the menu bar", step: "hold listed under Holds")
        expectAssertion(held: true, pid: firstPID, step: "pmset shows the assertion")
        await snapshot("2-awake")

        // 3. Pause lets the Mac sleep even though the hold is still there.
        click(StatusController.ItemID.pause, step: "click Pause for 1 Hour")
        _ = await waitForStatus("pause reaches the service", timeout: 5) { $0.pausedUntil != nil && !$0.assertionHeld }
        await expect("paused menu", headlinePrefix: "Paused · ", icon: .paused)
        expectMenuItem(StatusController.ItemID.pause, titlePrefix: "Resume", step: "pause item turns into Resume")
        expectAssertion(held: false, pid: firstPID, step: "pmset: assertion released while paused")
        await snapshot("3-paused")

        // 4. Resume brings the hold back.
        click(StatusController.ItemID.pause, step: "click Resume")
        _ = await waitForStatus("resume reaches the service", timeout: 5) { $0.pausedUntil == nil && $0.assertionHeld }
        expectAssertion(held: true, pid: firstPID, step: "pmset: assertion back after resume")

        // 5. Release the hold from its submenu.
        clickSubmenuItem(
            parent: StatusController.ItemID.hold(MenuPresentation.manualHoldID),
            item: StatusController.ItemID.release(MenuPresentation.manualHoldID),
            step: "click Holds › Release"
        )
        _ = await waitForStatus("release reaches the service", timeout: 5) { !$0.assertionHeld && $0.leases.isEmpty }
        await expect("idle again", headline: "Sleeping normally", icon: .idle)
        expectAssertion(held: false, pid: firstPID, step: "pmset: assertion released")

        // 6. Setup items: lid-closed helper, agent hooks, login item. All against
        //    fakes or a temporary home folder; see setupScenario().
        await setupScenario()

        // 7. Recovery: the service crashes while holding; macOS drops its assertion
        //    and the app starts a new one.
        click(StatusController.ItemID.manualHold, step: "hold again before the crash")
        _ = await waitForStatus("held before the crash", timeout: 5) { $0.assertionHeld }
        expectAssertion(held: true, pid: firstPID, step: "pmset: assertion held before the crash")
        kill(firstPID, SIGKILL)
        let sawOutage = await waitFor("menu shows the outage", timeout: 5) {
            if case .connected = self.controller.connection { return false }
            return true
        }
        if sawOutage { await snapshot("4-restarting") }
        expectAssertion(held: false, pid: firstPID, step: "pmset: crashed service's assertion is gone")
        guard let second = await waitForStatus("service restarted", timeout: 15, { ($0.servicePID ?? 0) != firstPID }) else { return }
        let secondPID = second.servicePID ?? 0
        servicePIDs.append(secondPID)
        record(
            "restarted service is the app's child",
            controller.supervisor.childPID == secondPID && controller.supervisor.launchCount == 2,
            "new pid \(secondPID), launches \(controller.supervisor.launchCount), last exit: \(controller.supervisor.lastExit ?? "none")"
        )
        // Leases live in memory, so the hold doesn't survive a crash: fail-safe direction.
        record("hold did not survive the crash", second.leases.isEmpty && !second.assertionHeld, "leases \(second.leases.map(\.id))")
        await expect("idle after restart", headline: "Sleeping normally", icon: .idle)

        // 8. Leave a hold in place; the script checks that quitting releases it.
        click(StatusController.ItemID.manualHold, step: "hold before quitting")
        _ = await waitForStatus("held before quitting", timeout: 5) { $0.assertionHeld }
        expectAssertion(held: true, pid: secondPID, step: "pmset: assertion held before quitting")
    }

    // MARK: - Setup items

    private func setupScenario() async {
        let environment = ProcessInfo.processInfo.environment

        // The real helper: read only. An ad hoc build must never offer it.
        let real = BundledHelperDaemon()
        let realAvailability = real.availability
        record(
            "real helper: not offered without a Developer ID",
            real.teamID != nil || realAvailability == (real.bundled ? .unsigned : .notBundled),
            "bundled=\(real.bundled) team=\(real.teamID ?? "none") → \(realAvailability.rawValue)"
        )
        if case .connected(let status) = controller.connection {
            record("service runs without the helper", status.systemSleepDisabled == nil,
                   "systemSleepDisabled=\(status.systemSleepDisabled.map(String.init) ?? "nil") (an ad hoc service never connects to it)")
        }

        // Lid-closed item, against a fake helper registration when the script gives one.
        if environment[SystemServices.fakeHelperVariable] != nil {
            expectLid("lid item offers setup", title: "Set Up Lid-Closed Mode…", enabled: true)
            click(StatusController.ItemID.lidClosed, step: "click Set Up Lid-Closed Mode…")
            expectLid("lid item asks for approval", title: "Allow Lid-Closed Helper…", enabled: true)
            await snapshot("5-lid-approval")
            click(StatusController.ItemID.lidClosed, step: "click Allow Lid-Closed Helper… (fake approves)")
            expectLid("lid item shows the helper is ready", title: "Keep Running with Lid Closed", enabled: false, notePrefix: "Helper ready")
        } else {
            expectLid("lid item disabled", title: "Keep Running with Lid Closed", enabled: false)
        }

        await hooksScenario(environment)
        loginItemScenario(environment)
    }

    private func expectLid(_ step: String, title: String, enabled: Bool, notePrefix: String? = nil) {
        guard let lid = item(StatusController.ItemID.lidClosed) else {
            record(step, false, "item missing")
            return
        }
        let note = lid.toolTip ?? ""
        record(step, lid.title == title && lid.isEnabled == enabled && notePrefix.map(note.hasPrefix) != false,
               "\"\(lid.title)\" enabled=\(lid.isEnabled) · \(note)")
    }

    /// Installs and removes hooks through the menu, then runs the installed command
    /// the way Claude Code would. Only with a temporary HOME: never the user's settings.
    private func hooksScenario(_ environment: [String: String]) async {
        let home = environment["HOME"] ?? ""
        guard home.hasPrefix("/tmp/") || home.hasPrefix("/private/tmp/") || home.hasPrefix(NSTemporaryDirectory()) else {
            record("agent hooks (skipped)", true, "HOME \(home) isn't a temporary folder, so the menu's hook items weren't clicked")
            return
        }
        let claudeFile = HookAgent.claude.configFile(environment: environment)
        let before = try? Data(contentsOf: claudeFile)

        expectHookRow(.claude, checked: false, enabled: true, step: "hooks: Claude Code not set up yet")
        expectHookRow(.gemini, checked: false, enabled: false, step: "hooks: Gemini settings that aren't plain JSON are left alone")
        clickSubmenuItem(parent: StatusController.ItemID.hooks, item: StatusController.ItemID.hook(.claude), step: "click Agent Hooks › Claude Code")
        let installed = (try? HookSetup(agent: .claude, file: claudeFile).status().state.isInstalled) ?? false
        let text = (try? String(contentsOf: claudeFile, encoding: .utf8)) ?? ""
        record("hooks: written to \(claudeFile.lastPathComponent)", installed && text.contains("\"model\""), installed ? "installed; other settings kept" : text)
        expectHookRow(.claude, checked: true, enabled: true, step: "hooks: Claude Code checked")
        expectMenuItem(StatusController.ItemID.notice, titlePrefix: "Claude Code hooks added.", step: "hooks: menu says what happens next")
        await snapshot("6-hooks")

        // Run what was installed, as Claude Code would: a prompt, then the turn ending.
        let command = (try? HookSetup(agent: .claude, file: claudeFile).status()).flatMap { status -> String? in
            if case .installed(let commands) = status.state { return commands.first }
            return nil
        }
        if let command {
            let start = runHook(command, json: #"{"session_id":"self-test","hook_event_name":"UserPromptSubmit"}"#)
            record("hook: UserPromptSubmit is silent and exits 0", start.status == 0 && start.stdout.isEmpty, "exit \(start.status), stdout \(start.stdout.count) bytes")
            _ = await waitForStatus("hook: lease claude:self-test held", timeout: 5) { status in
                status.assertionHeld && status.leases.contains { $0.id == "claude:self-test" }
            }
            let stop = runHook(command, json: #"{"session_id":"self-test","hook_event_name":"Stop"}"#)
            record("hook: Stop is silent and exits 0", stop.status == 0 && stop.stdout.isEmpty, "exit \(stop.status), stdout \(stop.stdout.count) bytes")
            _ = await waitForStatus("hook: lease released when the turn ends", timeout: 5) { !$0.assertionHeld && $0.leases.isEmpty }
        } else {
            record("hook: installed command found", false, "no command in \(claudeFile.path)")
        }

        clickSubmenuItem(parent: StatusController.ItemID.hooks, item: StatusController.ItemID.hook(.claude), step: "click Agent Hooks › Claude Code again")
        // Same settings as before; the formatting may differ (sorted keys), and the
        // original bytes are in the backup made by the first change.
        let after = try? Data(contentsOf: claudeFile)
        func parsed(_ data: Data?) -> NSDictionary? {
            data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
        }
        let backups = (try? FileManager.default.contentsOfDirectory(atPath: claudeFile.deletingLastPathComponent().path))?
            .filter { $0.hasPrefix(claudeFile.lastPathComponent + ".caffeinate-meta-backup-") }.sorted() ?? []
        let firstBackup = backups.first.flatMap { try? Data(contentsOf: claudeFile.deletingLastPathComponent().appendingPathComponent($0)) }
        record("hooks: removing restores the same settings", parsed(before) != nil && parsed(after) == parsed(before),
               String(decoding: after ?? Data(), as: UTF8.self).replacingOccurrences(of: "\n", with: " "))
        record("hooks: the first backup is the original, byte for byte", firstBackup == before, "\(backups.count) backups: \(backups.joined(separator: ", "))")
        expectHookRow(.claude, checked: false, enabled: true, step: "hooks: Claude Code unchecked")
    }

    private func expectHookRow(_ agent: HookAgent, checked: Bool, enabled: Bool, step: String) {
        controller.refreshSetupState()
        guard let row = item(StatusController.ItemID.hooks)?.submenu?.items.first(where: { $0.identifier?.rawValue == StatusController.ItemID.hook(agent) }) else {
            record(step, false, "no row for \(agent.rawValue)")
            return
        }
        record(step, (row.state == .on) == checked && row.isEnabled == enabled,
               "\"\(row.title)\" checked=\(row.state == .on) enabled=\(row.isEnabled) · \(row.toolTip ?? "")")
    }

    private func runHook(_ command: String, json: String) -> (status: Int32, stdout: Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return (-1, Data()) }
        input.fileHandleForWriting.write(Data(json.utf8))
        try? input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, data)
    }

    /// Start at Login, against a fake: the real login item is only read, before and after.
    private func loginItemScenario(_ environment: [String: String]) {
        guard let path = environment[SystemServices.fakeLoginItemVariable] else {
            record("login item (skipped)", true, "no fake login item; the real one is never clicked")
            return
        }
        let realBefore = MainAppLoginItem().state
        expectLogin("login item off", title: "Start at Login", on: false)
        click(StatusController.ItemID.loginItem, step: "click Start at Login")
        expectLogin("login item on", title: "Start at Login", on: true)
        click(StatusController.ItemID.loginItem, step: "click Start at Login again")
        expectLogin("login item off again", title: "Start at Login", on: false)
        try? Data("requiresApproval\n".utf8).write(to: URL(fileURLWithPath: path))
        expectLogin("login item waiting for approval", title: "Start at Login (allow in System Settings)", on: false)
        click(StatusController.ItemID.loginItem, step: "click to cancel the pending login item")
        expectLogin("login item cancelled", title: "Start at Login", on: false)
        let realAfter = MainAppLoginItem().state
        record("the real login item was not touched", realBefore == realAfter, "SMAppService.mainApp: \(realBefore.rawValue) before, \(realAfter.rawValue) after")
    }

    private func expectLogin(_ step: String, title: String, on: Bool) {
        let login = item(StatusController.ItemID.loginItem)
        record(step, login?.title == title && (login?.state == .on) == on, "\"\(login?.title ?? "(missing)")\" on=\(login?.state == .on)")
    }

    // MARK: - Steps

    private func record(_ name: String, _ passed: Bool, _ detail: String) {
        controller.rebuildMenu()
        let titles = controller.menu.items.map { $0.isSeparatorItem ? "---" : $0.title }
        steps.append(Step(name: name, passed: passed, detail: detail, menu: titles))
        FileHandle.standardError.write(Data("[self-test] \(passed ? "PASS" : "FAIL") \(name): \(detail)\n".utf8))
    }

    private func waitFor(_ name: String, timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            await controller.refresh()
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return condition()
    }

    private func waitForStatus(_ name: String, timeout: TimeInterval, _ condition: (ServiceStatus) -> Bool) async -> ServiceStatus? {
        var found: ServiceStatus?
        let ok = await waitFor(name, timeout: timeout) {
            if case .connected(let status) = controller.connection, condition(status) {
                found = status
                return true
            }
            return false
        }
        record(name, ok, found.map { "assertionHeld=\($0.assertionHeld) pid=\($0.servicePID ?? 0) reason=\($0.decision.reason)" } ?? "timed out after \(Int(timeout))s; connection \(controller.connection)")
        return found
    }

    private func expect(_ name: String, headline: String? = nil, headlinePrefix: String? = nil, icon: MenuPresentation.Icon) async {
        let p = controller.presentation
        let headlineOK = headline.map { p.headline == $0 } ?? headlinePrefix.map { p.headline.hasPrefix($0) } ?? true
        let menuHeadline = item(StatusController.ItemID.headline)?.title ?? ""
        let symbol = controller.statusItem.button?.image?.accessibilityDescription ?? ""
        record(
            name,
            headlineOK && p.icon == icon && menuHeadline == p.headline && symbol == p.headline,
            "headline \"\(p.headline)\", icon \(p.icon.rawValue) (\(p.symbolName)), menu \"\(menuHeadline)\""
        )
    }

    private func item(_ id: String) -> NSMenuItem? {
        controller.rebuildMenu()
        return controller.menu.items.first { $0.identifier?.rawValue == id }
    }

    private func expectMenuItem(_ id: String, titlePrefix: String, step: String) {
        let title = item(id)?.title ?? "(missing)"
        record(step, title.hasPrefix(titlePrefix), "\"\(title)\"")
    }

    /// Invokes a menu item the way a click does: through the menu, to its target and action.
    private func click(_ id: String, step: String) {
        controller.rebuildMenu()
        let menu = controller.menu
        guard let index = menu.items.firstIndex(where: { $0.identifier?.rawValue == id }) else {
            record(step, false, "no menu item \(id)")
            return
        }
        let item = menu.items[index]
        guard item.isEnabled else {
            record(step, false, "\"\(item.title)\" is disabled")
            return
        }
        menu.performActionForItem(at: index)
        record(step, true, "\"\(item.title)\"")
    }

    private func clickSubmenuItem(parent: String, item id: String, step: String) {
        guard let submenu = item(parent)?.submenu,
              let index = submenu.items.firstIndex(where: { $0.identifier?.rawValue == id })
        else {
            record(step, false, "no submenu item \(id) under \(parent)")
            return
        }
        submenu.performActionForItem(at: index)
        record(step, true, "\"\(submenu.items[index].title)\"")
    }

    // MARK: - pmset

    private func expectAssertion(held: Bool, pid: Int32, step: String) {
        let output = Self.pmsetAssertions()
        let ours = output.split(separator: "\n").filter {
            $0.contains("pid \(pid)(") && $0.contains("PreventUserIdleSystemSleep") && $0.contains(Self.assertionName)
        }
        record(step, ours.isEmpty != held, ours.first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "no assertion from pid \(pid)")
    }

    private static func pmsetAssertions() -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "assertions"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Screenshots

    /// Opens the real menu from the real status item and checks it came up on
    /// screen, then saves two images:
    ///
    /// - `<name>-status-item.png`: the image the status item is showing (its
    ///   template SF Symbol), tinted white on a dark menu-bar background.
    /// - `<name>-menu.png`: the live `NSMenu`'s items drawn by `MenuRenderer`.
    ///
    /// Neither is a screen capture. The window server composites the menu bar and
    /// menus, so reading their pixels needs Screen Recording permission, which a
    /// test run shouldn't ask for. These are drawings of the same image, items,
    /// titles and enabled states the user sees.
    private func snapshot(_ name: String) async {
        guard let button = controller.statusItem.button else { return }
        await controller.refresh()
        if let image = button.image {
            save(MenuRenderer.statusItemPNG(image: image, size: button.bounds.size), as: "\(name)-status-item.png")
        }

        var opened: [String] = []
        func menuWindows() -> [String] {
            NSApp.windows
                .filter { $0.isVisible && $0 !== button.window && $0.level.rawValue >= NSWindow.Level.popUpMenu.rawValue }
                .map { "\(Int($0.frame.width))×\(Int($0.frame.height))pt at y=\(Int($0.frame.minY))" }
        }
        // The menu window can take a moment to come up on a slow machine (CI VMs):
        // look again every 0.2s for up to 3s before giving up.
        func look(_ menu: NSMenu, attempt: Int) {
            opened = menuWindows()
            if opened.isEmpty, attempt < 15 {
                RunLoop.main.schedule(after: 0.2) { look(menu, attempt: attempt + 1) }
            } else {
                menu.cancelTracking()
            }
        }
        controller.onMenuOpened = { menu in look(menu, attempt: 0) }
        // Someone using the Mac can dismiss the menu before it's seen (a click or key
        // elsewhere ends menu tracking), so open it a second time if needed.
        var attempts = 0
        while opened.isEmpty, attempts < 2 {
            attempts += 1
            // Closes the menu itself if the checks above never run, so the test can't hang.
            let menu = controller.menu
            RunLoop.main.schedule(after: 5) { menu.cancelTracking() }
            button.performClick(nil)  // tracks the menu until cancelTracking()
        }
        controller.onMenuOpened = nil

        controller.rebuildMenu()
        if let png = MenuRenderer.menuPNG(controller.menu, caption: "Drawn from the live NSMenu (\(name))") {
            save(png, as: "\(name)-menu.png")
        }
        record("menu opens from the status item (\(name))", !opened.isEmpty,
               opened.isEmpty ? "no menu window appeared in \(attempts) tries" : "menu window on screen: \(opened.joined(separator: ", "))" + (attempts > 1 ? " (second try)" : ""))
    }

    private func save(_ png: Data?, as filename: String) {
        guard let png else { return }
        let url = outputDirectory.appendingPathComponent(filename)
        if (try? png.write(to: url)) != nil { screenshots.append(filename) }
    }

    // MARK: - Report

    private func finish() {
        let report = Report(
            passed: !steps.isEmpty && steps.allSatisfy(\.passed),
            steps: steps,
            appPID: getpid(),
            servicePIDs: servicePIDs,
            screenshots: screenshots
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(report) {
            try? data.write(to: outputDirectory.appendingPathComponent("report.json"))
        }
        FileHandle.standardError.write(Data("[self-test] \(report.passed ? "PASSED" : "FAILED"): \(steps.filter(\.passed).count)/\(steps.count) steps\n".utf8))
        // Quit through the normal path so applicationWillTerminate stops the service.
        // CAFFEINATE_META_SELF_TEST_STAY keeps the app running for the script's quit test.
        if ProcessInfo.processInfo.environment["CAFFEINATE_META_SELF_TEST_STAY"] == nil {
            NSApp.terminate(nil)
        }
    }
}
