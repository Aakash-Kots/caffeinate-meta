import AppKit
import CaffeinateCore
import ServiceManagement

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

    private(set) var connection: ServiceConnection = .starting
    private(set) var presentation: MenuPresentation
    private(set) var lastActionError: String?
    private(set) var isMenuOpen = false
    /// Called once the menu is on screen. Used by the self-test to capture it.
    var onMenuOpened: ((NSMenu) -> Void)?

    private let socketQueue = DispatchQueue(label: "caffeinate-meta.menubar.socket")
    private var timer: Timer?

    init(socketPath: String, catalog: AgentCatalog, supervisor: ServiceSupervisor, configurationError: String?) {
        self.socketPath = socketPath
        self.catalog = catalog
        self.supervisor = supervisor
        self.configurationError = configurationError
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.presentation = MenuPresentation.make(.starting, now: Date(), catalog: catalog)
        super.init()
    }

    func start() {
        statusItem.button?.setAccessibilityIdentifier("caffeinate-meta.status-item")
        menu.autoenablesItems = false
        menu.delegate = self
        statusItem.menu = menu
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
        presentation = MenuPresentation.make(connection, now: Date(), catalog: catalog)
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

        let lid = NSMenuItem(title: p.lidClosedTitle, action: nil, keyEquivalent: "")
        lid.identifier = NSUserInterfaceItemIdentifier(ItemID.lidClosed)
        lid.isEnabled = false
        lid.state = .off
        lid.toolTip = p.lidClosedNote
        if #available(macOS 14.4, *) { lid.subtitle = p.lidClosedNote }
        menu.addItem(lid)

        menu.addItem(.separator())
        if let loginTitle = loginItemTitle {
            let login = action(loginTitle.title, id: ItemID.loginItem, selector: #selector(toggleLoginItem))
            login.state = loginTitle.on ? .on : .off
            menu.addItem(login)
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

    // MARK: - Login item

    /// `nil` when the app isn't running from a bundle, where a login item makes no sense.
    private var loginItemTitle: (title: String, on: Bool)? {
        guard Bundle.main.bundleIdentifier != nil else { return nil }
        switch SMAppService.mainApp.status {
        case .enabled: return ("Start at Login", true)
        case .requiresApproval: return ("Start at Login (approve in System Settings)", false)
        default: return ("Start at Login", false)
        }
    }

    @objc func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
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

extension NSFont {
    func withWeight(_ weight: NSFont.Weight) -> NSFont {
        let descriptor = fontDescriptor.addingAttributes([.traits: [NSFontDescriptor.TraitKey.weight: weight]])
        return NSFont(descriptor: descriptor, size: pointSize) ?? self
    }
}
