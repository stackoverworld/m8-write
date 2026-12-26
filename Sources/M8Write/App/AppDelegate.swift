import AppKit
import M8WriteCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private(set) static weak var shared: AppDelegate?

    private var hotkeyIDs: [UInt32] = []
    private let doubleTap = DoubleTapMonitor()
    private var statusItem: NSStatusItem?
    private var statusIcon: StatusIcon?
    private var settingsWindow: NSWindow?
    private var welcomeWindow: NSWindow?
    private var aboutWindow: NSWindow?
    private var windows: [NSWindow] { [settingsWindow, welcomeWindow, aboutWindow].compactMap(\.self) }
    let navigation = SettingsNavigation()
    private lazy var pill = PillController()
    private lazy var panel = PanelController(openSettings: { [weak self] in self?.showSettings() })
    private var isCapturing = false
    /// Whether macOS has let a window's request to come forward through.
    private var hasActivated = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        NSApp.mainMenu = makeMainMenu()
        makeStatusItem()
        registerHotkeys()
        CommandStore.shared.onChange = { [weak self] in self?.registerHotkeys() }
        observeHotkeys()
        panel.onProblem = { [weak self] state, selection in self?.pill.flash(state, near: selection) }
        CLITool.removeTexts()
        Task { await CLITrace.removeLeftovers() }
        ModelCatalog.shared.refresh(ifOlderThan: 24 * 3600)
        Updater.shared.isBusy = { [weak self] in
            guard let self else { return false }
            return panel.isVisible || pill.isVisible || pill.isHoldingText || Activity.isWorking || !ModelDownloads.shared.progress.isEmpty
        }
        Updater.shared.hasWindow = { [weak self] in
            guard let self else { return false }
            return windows.contains(where: \.isVisible)
        }
        Updater.shared.start()
        #if DEBUG
        Showcase.runIfRequested()
        if Showcase.isQuiet { return }
        #endif
        if !Settings.shared.finishedOnboarding { showWelcome() }
    }

    func applicationDidBecomeActive(_ notification: Notification) { hasActivated = true }

    /// Ends running requests and lets the tools' saved conversations be removed first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        CLITool.stopAll()
        guard !CLITool.isIdle else { return .terminateNow }
        Task {
            for _ in 0..<50 where !CLITool.isIdle { try? await Task.sleep(for: .milliseconds(100)) }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { showSettings() }
        return true
    }

    // MARK: Shortcuts

    func suspendHotkeys() {
        hotkeyIDs.forEach(HotkeyCenter.shared.unregister)
        hotkeyIDs = []
        doubleTap.stop()
    }

    func registerHotkeys() {
        suspendHotkeys()
        HotkeyStatus.shared.taken = []
        if let hotkey = Settings.shared.paletteHotkey { register(hotkey) { [weak self] in self?.togglePalette() } }
        for command in CommandStore.shared.commands {
            guard let hotkey = command.hotkey else { continue }
            register(hotkey) { [weak self] in self?.run(command) }
        }
        if let key = Settings.shared.tapKey {
            doubleTap.start(key) { [weak self] in self?.fix() } held: { [weak self] in self?.togglePalette() }
        }
    }

    private func register(_ hotkey: Hotkey, action: @escaping () -> Void) {
        if let id = HotkeyCenter.shared.register(hotkey, action: action) { hotkeyIDs.append(id) } else { HotkeyStatus.shared.taken.insert(hotkey) }
    }

    private func observeHotkeys() {
        withObservationTracking { _ = (Settings.shared.paletteHotkey, Settings.shared.tapKey) } onChange: { [weak self] in
            Task { @MainActor in
                self?.registerHotkeys()
                self?.observeHotkeys()
            }
        }
    }

    // MARK: Actions

    @objc func togglePalette() {
        if panel.isVisible, panel.assistant.isPresented { return panel.hide() }
        capture { [weak self] in
            self?.warmUp()
            self?.panel.present($0)
        }
    }

    /// A double tap can happen by accident, so it interrupts nothing. Without a selection it only makes one, and the next double tap fixes it.
    private func fix() {
        guard let command = CommandStore.shared.commands.first(where: { $0.id == Command.fixID }), !panel.isVisible, !pill.isHoldingText, !Activity.isWorking else { return }
        Assistant.prepareFix()
        capture { [weak self] selection in
            guard let self else { return }
            guard !selection.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                Task { _ = await Selection.selectAll(from: selection) }
                return
            }
            // The person decides in the list, and until then the text goes nowhere.
            if selection.mayBeUnselected { return panel.present(selection) }
            run(command, on: selection)
        }
    }

    private func run(_ command: Command) {
        if panel.isVisible { panel.hide(animated: false) }
        if command.id == Command.fixID { Assistant.prepareFix() }
        capture { [weak self] selection in
            guard let self else { return }
            guard !selection.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return pill.flash(.failure("Select some text first"))
            }
            run(command, on: selection)
        }
    }

    private func run(_ command: Command, on selection: CapturedSelection) {
        switch command.delivery {
        case .replace: pill.run(command, on: selection)
        case .review: panel.present(selection, running: command)
        }
    }

    private func capture(then action: @escaping (CapturedSelection) -> Void) {
        guard !isCapturing, !panel.isReplacing else { return }
        // One job at a time: an earlier one must not paste into what the person is doing now.
        pill.cancel()
        guard Accessibility.isTrusted else { return showWelcome(atAccess: true) }
        isCapturing = true
        Task {
            defer { isCapturing = false }
            do { action(try await Selection.capture()) } catch { pill.flash(.failure(error.localizedDescription)) }
        }
    }

    /// Loads the local model while the person is still choosing a command.
    private func warmUp() {
        guard Settings.shared.engine == .local else { return }
        let model = LocalModel.named(Settings.shared.localModel)
        guard model.directory != nil else { return }
        Task { _ = try? await LocalModelRuntime.shared.container(for: model) }
    }

    // MARK: Windows

    @objc func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 840, height: 760),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.contentViewController = NSHostingController(rootView: SettingsView(navigation: navigation))
            window.setContentSize(CGSize(width: 840, height: 760))
            window.toolbarStyle = .unified
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        bringForward(settingsWindow)
    }

    func showSettings(_ pane: SettingsPane) {
        navigation.pane = pane
        showSettings()
    }

    @objc private func showHistory() { showSettings(.history) }

    private func showWelcome(atAccess: Bool = false) {
        if atAccess, Settings.shared.finishedOnboarding {
            Accessibility.request()
            return showSettings(.general)
        }
        if welcomeWindow == nil {
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: WelcomeView.size),
                styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            window.contentViewController = NSHostingController(rootView: WelcomeView { [weak self] in
                Settings.shared.finishedOnboarding = true
                self?.welcomeWindow?.close()
            })
            window.title = "Welcome to M8 Write"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            welcomeWindow = window
        }
        bringForward(welcomeWindow)
    }

    @objc private func showAbout() {
        if aboutWindow == nil {
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: AboutView.size),
                styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            window.contentViewController = NSHostingController(rootView: AboutView())
            window.title = "About M8 Write"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            aboutWindow = window
        }
        bringForward(aboutWindow)
    }

    /// M8 Write has no Dock icon, except while one of its windows is open, so the window can be found again.
    private func bringForward(_ window: NSWindow?) {
        guard let window else { return }
        NSApp.setActivationPolicy(.regular)
        window.collectionBehavior.insert(.moveToActiveSpace)
        if window.isMiniaturized { window.deminiaturize(nil) }
        // macOS may refuse to activate a menu bar app, above all right after the policy changes. The window still has to be on top.
        window.orderFrontRegardless()
        window.makeKey()
        let wasInFront = NSWorkspace.shared.frontmostApplication?.processIdentifier
        hasActivated = NSApp.isActive
        NSApp.activate(ignoringOtherApps: true)
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            // Whoever has gone to another app meanwhile stays there.
            guard window.isVisible, !hasActivated, NSWorkspace.shared.frontmostApplication?.processIdentifier == wasInFront else { return }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        let open = windows.contains { $0 !== closing && ($0.isVisible || $0.isMiniaturized) }
        if !open { NSApp.setActivationPolicy(.accessory) }
        if closing === welcomeWindow { welcomeWindow = nil }
        // Its icon would keep moving unseen.
        if closing === aboutWindow { aboutWindow = nil }
    }

    // MARK: Menus

    private func makeStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let icon = StatusIcon(button: item.button)
        Activity.onChange = { icon.setWorking($0) }
        statusIcon = icon
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: "About M8 Write", action: #selector(showAbout), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let open = menu.addItem(withTitle: "Open M8 Write", action: #selector(openFromMenu), keyEquivalent: "")
        open.target = self
        open.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        menu.addItem(.separator())
        for command in CommandStore.shared.enabled {
            let item = menu.addItem(withTitle: command.name, action: #selector(runFromMenu), keyEquivalent: "")
            item.target = self
            item.representedObject = command.id
            item.image = NSImage(systemSymbolName: command.icon, accessibilityDescription: nil)
            if let hotkey = command.hotkey { item.badge = NSMenuItemBadge(string: hotkey.label) }
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "History", action: #selector(showHistory), keyEquivalent: "").target = self
        let settings = menu.addItem(withTitle: "Settings…", action: #selector(showSettings as () -> Void), keyEquivalent: ",")
        settings.target = self
        if let version = Updater.shared.waitingVersion {
            menu.addItem(withTitle: "Restart to Update to \(version)", action: #selector(restartToUpdate), keyEquivalent: "").target = self
        } else if Updater.shared.isAvailable {
            menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit M8 Write", action: #selector(NSApplication.terminate), keyEquivalent: "q")
    }

    @objc private func checkForUpdates() { Updater.shared.check() }
    @objc private func restartToUpdate() { Updater.shared.restart() }

    @objc private func openFromMenu() { afterMenuCloses { $0.togglePalette() } }

    @objc private func runFromMenu(_ sender: NSMenuItem) {
        guard let command = CommandStore.shared.commands.first(where: { $0.id == sender.representedObject as? UUID }) else { return }
        afterMenuCloses { $0.run(command) }
    }

    /// The other app gets the keyboard back only after the menu has gone.
    private func afterMenuCloses(_ action: @escaping (AppDelegate) -> Void) {
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            action(self)
        }
    }

    /// Visible only while a window is open. Text fields get ⌘C, ⌘V and ⌘Z from here.
    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        let app = NSMenu()
        app.addItem(withTitle: "About M8 Write", action: #selector(showAbout), keyEquivalent: "").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Settings…", action: #selector(showSettings as () -> Void), keyEquivalent: ",").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Hide M8 Write", action: #selector(NSApplication.hide), keyEquivalent: "h")
        app.addItem(withTitle: "Quit M8 Write", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize), keyEquivalent: "m")
        for menu in [app, edit, window] {
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        return main
    }
}
