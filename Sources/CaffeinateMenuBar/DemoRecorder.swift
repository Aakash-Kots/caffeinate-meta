import AppKit
import CaffeinateCore

/// Records a walkthrough of the real app as numbered PNG frames, for
/// `scripts/record-demo.sh` to turn into a video.
///
/// Each frame is captured from inside this process: the status item's own window
/// and, while the menu is open, the menu's own window (`NSPopupMenuWindow`), using
/// `cacheDisplay`. That needs no Screen Recording permission and can't include
/// anything outside this app: no desktop, no other windows, no notifications. The
/// menu bar and the menu's blurred material are drawn by the window server, so
/// they come out transparent; frames put them on a plain backdrop and say so.
///
/// Like the self-test, it refuses to run unless the socket and config are
/// overridden, so it only ever talks to a service it started itself.
@MainActor
final class DemoRecorder {
    private let controller: StatusController
    private let outputDirectory: URL
    private var frameTimer: Timer?
    private var frameCount = 0
    private var scene = ""
    private var action = ""
    private var pmsetLine = ""
    private var failures: [String] = []
    /// When each frame was captured, and what happened when, in seconds from the start.
    private var frameTimes: [Double] = []
    private var events: [String] = []
    private let start = Date()
    private static let size = NSSize(width: 1280, height: 720)
    private static let assertionName = "caffeinate-meta: coding agents are working"

    init(controller: StatusController, outputDirectory: URL) {
        self.controller = controller
        self.outputDirectory = outputDirectory
    }

    func run() async {
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let environment = ProcessInfo.processInfo.environment
        guard environment["CAFFEINATE_META_SOCKET"] != nil, environment["CAFFEINATE_META_CONFIG"] != nil else {
            finish(error: "set CAFFEINATE_META_SOCKET and CAFFEINATE_META_CONFIG; the recorder never uses the real service")
            return
        }
        guard await waitFor(15, { if case .connected = self.controller.connection { return true }; return false }) else {
            finish(error: "the service didn't start")
            return
        }

        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.captureFrame() }
        }
        RunLoop.main.add(timer, forMode: .common)
        frameTimer = timer

        await show("Idle: no agent is working", action: "Opening the menu", expectHeld: false)

        click(StatusController.ItemID.manualHold, "Clicked “Keep Awake for 1 Hour”")
        _ = await waitForStatus { $0.assertionHeld }
        await show("Keeping the Mac awake (manual hold)", action: "Opening the menu", expectHeld: true)

        click(StatusController.ItemID.pause, "Clicked “Pause for 1 Hour”")
        _ = await waitForStatus { $0.pausedUntil != nil && !$0.assertionHeld }
        await show("Paused: the hold is kept, but sleep is allowed", action: "Opening the menu", expectHeld: false)

        click(StatusController.ItemID.pause, "Clicked “Resume”")
        _ = await waitForStatus { $0.pausedUntil == nil && $0.assertionHeld }
        await show("Resumed: awake again", action: "Opening the menu", expectHeld: true)

        click(StatusController.ItemID.manualHold, "Clicked “Stop Keeping Awake”")
        _ = await waitForStatus { !$0.assertionHeld && $0.leases.isEmpty }
        await show("Released: sleeping normally", action: "Opening the menu", expectHeld: false)

        // An agent's hook, run exactly as Claude Code runs it: JSON on stdin.
        if let cli = StatusController.hookCLI() {
            let command = HookAgent.claude.hookCommand(cli: cli)
            action = "Claude Code hook: UserPromptSubmit"
            runHook(command, json: #"{"session_id":"demo","hook_event_name":"UserPromptSubmit"}"#)
            _ = await waitForStatus { $0.leases.contains { $0.id == "claude:demo" } && $0.assertionHeld }
            await show("A Claude Code turn started (hook)", action: "Opening the menu", expectHeld: true)
            action = "Claude Code hook: Stop"
            runHook(command, json: #"{"session_id":"demo","hook_event_name":"Stop"}"#)
            _ = await waitForStatus { !$0.assertionHeld && $0.leases.isEmpty }
            await show("The turn ended: hold released", action: "Opening the menu", expectHeld: false)
        } else {
            failures.append("no caffeinate-meta CLI next to the app")
        }

        // A working agent found by process scan (a stand-in that burns CPU).
        if let agentPath = environment["CAFFEINATE_META_DEMO_AGENT"] {
            let agent = Process()
            agent.executableURL = URL(fileURLWithPath: agentPath)
            agent.arguments = ["busy", "30"]
            if (try? agent.run()) != nil {
                action = "Started a busy stand-in agent"
                _ = await waitForStatus { status in status.assertionHeld && status.agents.contains { $0.isBusy } }
                await show("An agent is working (found by process scan)", action: "Opening the menu", expectHeld: true)
                agent.terminate()
                agent.waitUntilExit()
                action = "Stopped the stand-in agent"
                _ = await waitForStatus(timeout: 10) { !$0.assertionHeld && $0.agents.isEmpty }
                await show("Agent gone: sleeping normally", action: "Opening the menu", expectHeld: false)
            }
        }

        frameTimer?.invalidate()
        finish(error: nil)
    }

    // MARK: - Scenes

    /// Holds on the closed menu for a moment, then opens the real menu from the
    /// real status item and leaves it open for a few seconds.
    private func show(_ scene: String, action: String, expectHeld: Bool) async {
        self.scene = scene
        await controller.refresh()
        updatePmset()
        let held = pmsetLine.hasPrefix("held")
        if held != expectHeld { failures.append("\(scene): pmset says \(pmsetLine)") }
        await pause(1.2)
        self.action = action
        guard let button = controller.statusItem.button else { return }
        let menu = controller.menu
        RunLoop.main.schedule(after: 3.0) { menu.cancelTracking() }
        event("open: \(scene)")
        button.performClick(nil)  // tracks the menu until cancelTracking()
        event("performClick returned")
        self.action = ""
        await pause(0.4)
    }

    private func click(_ id: String, _ description: String) {
        controller.rebuildMenu()
        let menu = controller.menu
        guard let index = menu.items.firstIndex(where: { $0.identifier?.rawValue == id }) else {
            failures.append("no menu item \(id)")
            return
        }
        action = description
        event(description)
        menu.performActionForItem(at: index)
    }

    private func runHook(_ command: String, json: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return }
        input.fileHandleForWriting.write(Data(json.utf8))
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
    }

    private func pause(_ seconds: TimeInterval) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private func waitFor(_ timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            await pause(0.2)
        }
        return condition()
    }

    @discardableResult
    private func waitForStatus(timeout: TimeInterval = 5, _ condition: (ServiceStatus) -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            await controller.refresh()
            if case .connected(let status) = controller.connection, condition(status) { return true }
            await pause(0.2)
        }
        failures.append("timed out during: \(action)")
        return false
    }

    /// The service's assertion as `pmset -g assertions` lists it, trimmed to the
    /// process name, the assertion type and its name.
    private func updatePmset() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "assertions"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let pid = controller.supervisor.childPID ?? -1
        let line = output.split(separator: "\n").first {
            $0.contains("pid \(pid)(") && $0.contains("PreventUserIdleSystemSleep") && $0.contains(Self.assertionName)
        }
        if let line, let range = line.range(of: "pid ") {
            let trimmed = line[range.lowerBound...].replacingOccurrences(of: #"\[0x[0-9a-fA-F]+\] "#, with: "", options: .regularExpression)
            pmsetLine = "held: \(trimmed)"
        } else {
            pmsetLine = "none from the service (pid \(pid))"
        }
    }

    // MARK: - Frames

    private func captureFrame() {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(Self.size.width), pixelsHigh: Int(Self.size.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )
        guard let rep, let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        draw()
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        frameCount += 1
        let url = outputDirectory.appendingPathComponent(String(format: "frame-%05d.png", frameCount))
        try? png.write(to: url)
        frameTimes.append(Date().timeIntervalSince(start))
    }

    private func event(_ text: String) {
        events.append(String(format: "%.2f %@ (menu open: %@)", Date().timeIntervalSince(start), text, controller.isMenuOpen ? "yes" : "no"))
    }

    private func draw() {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let background = dark ? NSColor(white: 0.10, alpha: 1) : NSColor(white: 0.93, alpha: 1)
        let surface = dark ? NSColor(white: 0.20, alpha: 1) : NSColor(white: 0.99, alpha: 1)
        let text = dark ? NSColor.white : NSColor.black
        let dim = dark ? NSColor(white: 0.65, alpha: 1) : NSColor(white: 0.35, alpha: 1)
        background.setFill()
        NSRect(origin: .zero, size: Self.size).fill()

        // Right half: the app's own windows, captured.
        let barHeight: CGFloat = 44
        let barRect = NSRect(x: 660, y: Self.size.height - 24 - barHeight, width: 580, height: barHeight)
        surface.setFill()
        NSBezierPath(roundedRect: barRect, xRadius: 8, yRadius: 8).fill()
        var itemRight = barRect.maxX - 16
        if let window = controller.statusItem.button?.window, let image = capture(window) {
            let scale: CGFloat = 1.3
            let size = NSSize(width: window.frame.width * scale, height: window.frame.height * scale)
            let rect = NSRect(x: barRect.maxX - 16 - size.width, y: barRect.midY - size.height / 2, width: size.width, height: size.height)
            image.draw(in: rect)
            itemRight = rect.minX
        }
        label("status item →", at: NSPoint(x: itemRight - 110, y: barRect.midY - 8), size: 13, color: dim)

        if let window = openMenuWindow(), let image = capture(window) {
            let available = NSSize(width: 580, height: barRect.minY - 70)
            let scale = min(1.3, available.width / window.frame.width, available.height / window.frame.height)
            let size = NSSize(width: window.frame.width * scale, height: window.frame.height * scale)
            let rect = NSRect(x: barRect.maxX - size.width, y: barRect.minY - 10 - size.height, width: size.width, height: size.height)
            surface.setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: -4, dy: -4), xRadius: 12, yRadius: 12).fill()
            image.draw(in: rect)
        } else {
            label("(menu closed)", at: NSPoint(x: 1000, y: barRect.minY - 40), size: 14, color: dim)
        }

        // Left half: what's happening, and what the system says.
        label("caffeinate-meta", at: NSPoint(x: 40, y: 650), size: 30, color: text, bold: true)
        label(scene, at: NSPoint(x: 40, y: 590), size: 22, color: text, bold: true, width: 590)
        if !action.isEmpty { label("▸ \(action)", at: NSPoint(x: 40, y: 545), size: 18, color: NSColor.systemBlue, width: 590) }

        var y: CGFloat = 470
        if case .connected(let status) = controller.connection {
            label("Service says", at: NSPoint(x: 40, y: y), size: 14, color: dim, bold: true)
            y -= 26
            label("assertion held: \(status.assertionHeld ? "yes" : "no")", at: NSPoint(x: 40, y: y), size: 16, color: text, mono: true)
            y -= 24
            label("reason: \(status.decision.reason)", at: NSPoint(x: 40, y: y), size: 16, color: text, mono: true, width: 590)
            y -= 24
            label("holds: \(status.leases.map(\.id).joined(separator: ", ").ifEmpty("none"))", at: NSPoint(x: 40, y: y), size: 16, color: text, mono: true, width: 590)
            y -= 24
            let busy = status.agents.filter(\.isBusy).map(\.agent)
            label("working agents: \(busy.joined(separator: ", ").ifEmpty("none"))", at: NSPoint(x: 40, y: y), size: 16, color: text, mono: true, width: 590)
            y -= 44
        }
        label("pmset -g assertions (this service)", at: NSPoint(x: 40, y: y), size: 14, color: dim, bold: true)
        label(pmsetLine, at: NSPoint(x: 40, y: y - 72), size: 15,
              color: pmsetLine.hasPrefix("held") ? NSColor.systemGreen : text, mono: true, width: 590, height: 66)

        label("Frames captured in-process from the app's own status-item and menu windows (no screen recording). "
              + "Window-server parts (menu bar, menu blur) are replaced by plain panels. Isolated service; no user settings touched.",
              at: NSPoint(x: 40, y: 16), size: 12, color: dim, width: 1200, height: 36)
    }

    private func openMenuWindow() -> NSWindow? {
        guard controller.isMenuOpen else { return nil }
        let statusWindow = controller.statusItem.button?.window
        return NSApp.windows.first {
            $0 !== statusWindow && $0.isVisible && $0.level.rawValue >= NSWindow.Level.popUpMenu.rawValue && $0.frame.height > 40
        }
    }

    private func capture(_ window: NSWindow) -> NSImage? {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
    }

    private func label(_ string: String, at point: NSPoint, size: CGFloat, color: NSColor,
                       bold: Bool = false, mono: Bool = false, width: CGFloat = 600, height: CGFloat? = nil) {
        let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
            : (bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size))
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        NSAttributedString(string: string, attributes: attributes)
            .draw(in: NSRect(x: point.x, y: point.y, width: width, height: height ?? size * 1.6))
    }

    // MARK: - Done

    private func finish(error: String?) {
        if let error { failures.append(error) }
        let summary = ["frames": frameCount, "failures": failures, "frameTimes": frameTimes, "events": events] as [String: Any]
        if let data = try? JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: outputDirectory.appendingPathComponent("recording.json"))
        }
        FileHandle.standardError.write(Data("[record] \(frameCount) frames, \(failures.count) problems\n".utf8))
        NSApp.terminate(nil)
    }
}

private extension String {
    func ifEmpty(_ replacement: String) -> String { isEmpty ? replacement : self }
}
