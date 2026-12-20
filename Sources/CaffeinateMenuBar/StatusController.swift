import AppKit
import CaffeinateCore

/// The status item and its menu. Polls the service every 2 seconds, turns the
/// answer into a `MenuPresentation` (pure, in CaffeinateCore) and renders it.
@MainActor
final class StatusController: NSObject, NSMenuDelegate {
    /// Menu item identifiers. The self-test finds items by these.
    enum ItemID {
        static let headline = "headline"
        static let detail = "detail"
        static let environment = "environment"
        static let manualHold = "manual-hold"
        static let pause = "pause"
        static let lidClosed = "lid-closed"
        static let loginItem = "login-item"
        static let hooks = "agent-hooks"
        static let notice = "notice"
        static func hook(_ agent: HookAgent) -> String { "hooks:\(agent.rawValue)" }
        static let copyStatus = "copy-status"
        static let quit = "quit"
        static func hold(_ id: String) -> String { "hold:\(id)" }
        static func release(_ id: String) -> String { "release:\(id)" }
    }

    let statusItem: NSStatusItem
    let menu = NSMenu()
    let socketPath: String
    let catalog: AgentCatalog
    let supervisor: ServiceSupervisor
    let configurationError: String?
    let loginItem: LoginItemControlling
    let helperDaemon: HelperDaemonControlling

    private(set) var connection: ServiceConnection = .starting
    private(set) var presentation: MenuPresentation
    private(set) var lastActionError: String?
    /// One-off message after a successful setup action, e.g. "run /hooks in Codex".
    private(set) var notice: String?
    private(set) var helperAvailability: HelperAvailability = .notBundled
    private(set) var hookRows: [HookMenuRow] = []
    private(set) var isMenuOpen = false
    /// Called once the menu is on screen. Used by the self-test to capture it.
    var onMenuOpened: ((NSMenu) -> Void)?

    private let socketQueue = DispatchQueue(label: "caffeinate-meta.menubar.socket")
    private var timer: Timer?

    init(
        socketPath: String,
        catalog: AgentCatalog,
        supervisor: ServiceSupervisor,
        configurationError: String?,
        loginItem: LoginItemControlling,
        helperDaemon: HelperDaemonControlling
    ) {
        self.socketPath = socketPath
        self.catalog = catalog
        self.supervisor = supervisor
        self.configurationError = configurationError
        self.loginItem = loginItem
        self.helperDaemon = helperDaemon
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.presentation = MenuPresentation.make(.starting, now: Date(), catalog: catalog)
        super.init()
    }

    func start() {
        statusItem.button?.setAccessibilityIdentifier("caffeinate-meta.status-item")
        menu.autoenablesItems = false
        menu.delegate = self
        statusItem.menu = menu
        refreshSetupState()
        supervisor.onRetryDue = { [weak self] in
            Task { await self?.refresh() }
        }
        render()
        Task { await refresh() }

        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.refresh() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        supervisor.stop()
    }

    // MARK: - Talking to the service

    /// Asks the service for its status and updates the menu.
    func refresh() async {
        _ = await send(.status)
    }

    /// Sends one request off the main thread and updates the menu from the answer.
    @discardableResult
    func send(_ request: Request) async -> Response? {
        let path = socketPath
        let result: Result<Response, any Error> = await withCheckedContinuation { continuation in
            socketQueue.async {
                continuation.resume(returning: Result { try SocketClient.send(request, to: path, timeoutSeconds: 2) })
            }
        }

        switch result {
        case .success(let response) where response.ok:
            if let status = response.status {
                connection = .connected(status)
            }
            if request.command != .status { lastActionError = nil }
            render()
            return response
        case .success(let response):
            lastActionError = response.error ?? "the service rejected the request"
            render()
            return response
        case .failure(let error):
            if let configurationError {
                connection = .unavailable(configurationError)
            } else if supervisor.serviceUnreachable() {
                connection = .starting
            } else if supervisor.daemonURL == nil {
                connection = .unavailable("Start it with `brew services start caffeinate-meta` (\(error))")
            } else {
                connection = .unavailable(supervisor.lastLaunchError ?? "\(error)")
            }
            render()
            return nil
        }
    }

    // MARK: - Rendering

    func render() {
        presentation = MenuPresentation.make(connection, now: Date(), catalog: catalog, helper: helperAvailability)
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: presentation.symbolName, accessibilityDescription: presentation.headline)
            image?.isTemplate = true
            button.image = image
            button.appearsDisabled = presentation.icon == .unavailable
            button.toolTip = presentation.tooltip
            button.setAccessibilityLabel("caffeinate-meta: \(presentation.headline)")
        }
        // Rebuilding while the menu is open would make it jump; it's rebuilt when it next opens.
        if !isMenuOpen { rebuildMenu() }
    }

    func rebuildMenu() {
        let p = presentation
        menu.removeAllItems()

        menu.addItem(info(p.headline, id: ItemID.headline, bold: true))
        if let detail = p.detail { menu.addItem(info(detail, id: ItemID.detail)) }
        if let environment = p.environment { menu.addItem(info(environment, id: ItemID.environment)) }
        if let error = lastActionError { menu.addItem(info("Last action failed: \(error)", id: "action-error")) }
        if let notice { menu.addItem(info(notice, id: ItemID.notice)) }

        if !p.agents.isEmpty {
            menu.addItem(.separator())
            menu.addItem(NSMenuItem.sectionHeader(title: "Agents"))
            for row in p.agents { menu.addItem(info(row.title, id: row.id)) }
        }
        if !p.holds.isEmpty {
            menu.addItem(.separator())
            menu.addItem(NSMenuItem.sectionHeader(title: "Holds"))
            for row in p.holds {
                let item = NSMenuItem(title: row.title, action: nil, keyEquivalent: "")
                item.identifier = NSUserInterfaceItemIdentifier(ItemID.hold(row.id))
                let submenu = NSMenu()
                submenu.autoenablesItems = false
                let release = NSMenuItem(title: "Release", action: #selector(releaseHold(_:)), keyEquivalent: "")
                release.target = self
                release.representedObject = row.id
                release.identifier = NSUserInterfaceItemIdentifier(ItemID.release(row.id))
                submenu.addItem(release)
                item.submenu = submenu
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())
        let manual = action(p.manualHoldTitle, id: ItemID.manualHold, selector: #selector(toggleManualHold))
        manual.isEnabled = p.actionsEnabled && !p.isPaused
        menu.addItem(manual)

        let pause = action(p.pauseTitle, id: ItemID.pause, selector: #selector(togglePause))
        pause.isEnabled = p.actionsEnabled
        menu.addItem(pause)

        let lid = action(p.lidClosed.title, id: ItemID.lidClosed, selector: #selector(lidClosedClicked))
        lid.isEnabled = p.lidClosed.enabled
        lid.state = p.lidClosed.checked ? .on : .off
        lid.toolTip = p.lidClosed.note
        if #available(macOS 14.4, *) { lid.subtitle = p.lidClosed.note }
        menu.addItem(lid)

        menu.addItem(.separator())
        let hooks = NSMenuItem(title: "Agent Hooks", action: nil, keyEquivalent: "")
        hooks.identifier = NSUserInterfaceItemIdentifier(ItemID.hooks)
        hooks.toolTip = "Let agents tell caffeinate-meta exactly when a turn starts and ends"
        let hooksMenu = NSMenu()
        hooksMenu.autoenablesItems = false
        for row in hookRows {
            let item = action(row.title, id: ItemID.hook(row.agent), selector: #selector(hookClicked(_:)))
            item.representedObject = row.agent.rawValue
            item.isEnabled = row.enabled
            item.state = row.checked ? .on : .off
            item.toolTip = row.note
            if #available(macOS 14.4, *) { item.subtitle = row.note }
            hooksMenu.addItem(item)
        }
        hooks.submenu = hooksMenu
        menu.addItem(hooks)
        if let login = LoginItemPresentation.make(loginItem.state) {
            let item = action(login.title, id: ItemID.loginItem, selector: #selector(toggleLoginItem))
            item.state = login.checked ? .on : .off
            item.toolTip = login.note
            menu.addItem(item)
        }
        let copy = action("Copy Status as JSON", id: ItemID.copyStatus, selector: #selector(copyStatus))
        copy.isEnabled = p.actionsEnabled
        menu.addItem(copy)
        let quit = action("Quit caffeinate-meta", id: ItemID.quit, selector: #selector(quit))
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }

    private func info(_ title: String, id: String, bold: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.identifier = NSUserInterfaceItemIdentifier(id)
        item.isEnabled = false
        if bold {
            item.attributedTitle = NSAttributedString(
                string: title,
                attributes: [.font: NSFont.menuFont(ofSize: 0).withWeight(.semibold)]
            )
        }
        return item
    }

    private func action(_ title: String, id: String, selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        item.identifier = NSUserInterfaceItemIdentifier(id)
        return item
    }

    // MARK: - NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        refreshSetupState()
        rebuildMenu()
        isMenuOpen = true
        if let onMenuOpened {
            // Let the menu draw before anyone looks at it. A run-loop timer in the
            // common modes fires while the menu tracks events; the main dispatch
            // queue doesn't if the menu was opened from a main-queue job.
            RunLoop.main.schedule(after: 0.4) { onMenuOpened(menu) }
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        isMenuOpen = false
        notice = nil
        rebuildMenu()
    }

    // MARK: - Actions

    @objc func toggleManualHold() {
        let request: Request = presentation.manualHoldActive
            ? .release(id: MenuPresentation.manualHoldID)
            : .hold(id: MenuPresentation.manualHoldID, agent: "manual", reason: "Kept awake from the menu bar", ttl: MenuPresentation.manualHoldDuration)
        Task { await send(request) }
    }

    @objc func togglePause() {
        let request: Request = presentation.isPaused ? .resume : .pause(ttl: Pause.defaultDuration)
        Task { await send(request) }
    }

    @objc func releaseHold(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        Task { await send(.release(id: id)) }
    }

    @objc func copyStatus() {
        guard case .connected(let status) = connection else { return }
        let encoder = WireFormat.encoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(status) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(decoding: data, as: UTF8.self), forType: .string)
    }

    @objc func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - Setup: login item, agent hooks, lid-closed helper

    /// Re-reads the helper's registration and the agents' settings files. Cheap; done
    /// when the menu opens and after each setup action, not on every poll.
    func refreshSetupState() {
        let availability = helperDaemon.availability
        if availability != helperAvailability {
            helperAvailability = availability
            presentation = MenuPresentation.make(connection, now: Date(), catalog: catalog, helper: availability)
        }
        let environment = ProcessInfo.processInfo.environment
        hookRows = HookAgent.allCases.map { agent in
            let status: Result<HookSetup.Status, HookSetupFailure>
            do {
                status = .success(try HookSetup(agent: agent, environment: environment).status())
            } catch {
                status = .failure(HookSetupFailure("\(error)"))
            }
            return HookMenuRow.make(agent: agent, status: status, home: environment["HOME"])
        }
    }

    /// The CLI the hooks run: the one next to this executable (inside the .app, or in `.build/<config>`).
    static func hookCLI() -> String? {
        guard let executable = Bundle.main.executableURL else { return nil }
        let cli = executable.deletingLastPathComponent().appendingPathComponent("caffeinate-meta")
        return FileManager.default.isExecutableFile(atPath: cli.path) ? cli.path : nil
    }

    @objc func hookClicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let agent = HookAgent(rawValue: raw),
              let row = hookRows.first(where: { $0.agent == agent }) else { return }
        let setup = HookSetup(agent: agent)
        do {
            switch row.action {
            case .install:
                guard let cli = Self.hookCLI() else {
                    throw HookSetupFailure("caffeinate-meta (the CLI) isn't next to the app, so there's nothing for hooks to run")
                }
                try setup.install(cli: cli)
                notice = "\(agent.displayName) hooks added. \(agent.afterInstallNote)"
            case .remove:
                try setup.uninstall()
                notice = "\(agent.displayName) hooks removed."
            case .none:
                return
            }
            lastActionError = nil
        } catch let failure as HookSetupFailure {
            lastActionError = failure.message
        } catch {
            lastActionError = "\(error)"
        }
        refreshSetupState()
        rebuildMenu()
    }

    @objc func lidClosedClicked() {
        switch presentation.lidClosed.action {
        case .installHelper:
            do {
                try helperDaemon.register()
                lastActionError = nil
                notice = "Helper added. Allow it in System Settings › General › Login Items."
            } catch {
                lastActionError = "Lid-closed helper: \(error.localizedDescription)"
            }
        case .openLoginItemsSettings:
            helperDaemon.openLoginItemsSettings()
        case .none:
            return
        }
        refreshSetupState()
        rebuildMenu()
    }

    @objc func toggleLoginItem() {
        guard let login = LoginItemPresentation.make(loginItem.state) else { return }
        do {
            if login.clickUnregisters {
                try loginItem.unregister()
            } else {
                try loginItem.register()
            }
            lastActionError = nil
        } catch {
            lastActionError = "Start at Login: \(error.localizedDescription)"
        }
        rebuildMenu()
    }
}

extension RunLoop {
    /// Runs `body` on the main thread after `delay`, including during menu tracking.
    @MainActor
    func schedule(after delay: TimeInterval, _ body: @escaping @MainActor () -> Void) {
        let timer = Timer(timeInterval: delay, repeats: false) { _ in
            MainActor.assumeIsolated { body() }
        }
        add(timer, forMode: .common)
    }
}

extension NSStatusBarButton {
    /// Clicks the button and tracks its menu, closing the menu after `delay` at the latest.
    /// Keeps cancelling until the click returns: a cancel that lands before the menu has
    /// started tracking (a slow machine) is ignored, and the click would never return.
    @MainActor
    func clickAndTrackMenu(_ menu: NSMenu, closingAfter delay: TimeInterval) {
        let cancel: @MainActor () -> Void = { menu.cancelTracking() }
        let watchdog = Timer(fire: Date().addingTimeInterval(delay), interval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { cancel() }
        }
        RunLoop.main.add(watchdog, forMode: .common)
        performClick(nil)  // tracks the menu until cancelTracking()
        watchdog.invalidate()
    }
}

extension NSFont {
    func withWeight(_ weight: NSFont.Weight) -> NSFont {
        let descriptor = fontDescriptor.addingAttributes([.traits: [NSFontDescriptor.TraitKey.weight: weight]])
        return NSFont(descriptor: descriptor, size: pointSize) ?? self
    }
}
