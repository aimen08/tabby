import AppKit
import ServiceManagement
import Sparkle

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let apps = RecentApps()
    private let panel = SwitcherPanel()
    private let previews = WindowPreviews()
    private var keyTap: KeyTap!
    private var statusItem: NSStatusItem!
    private let updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)

    // Current switching session: a snapshot of apps taken when ⌥Tab is first pressed.
    private final class Session {
        var targets: [SwitchTarget]
        var selection: SwitcherSelection

        init(apps: [NSRunningApplication], front: NSRunningApplication?, reverse: Bool) {
            targets = apps.map { SwitchTarget(app: $0) }
            selection = SwitcherSelection(count: apps.count, frontIsListed: apps.first == front, reverse: reverse)
        }
    }
    private var session: Session?
    private var focusTask: Task<Void, Never>?
    private var showTask: Task<Void, Never>?
    private var outsideClickMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setUpStatusItem()
        panel.onClick = { [weak self] index in
            self?.commit(index)
        }
        panel.onHover = { [weak self] index in
            guard let self, let session = self.session, session.targets.indices.contains(index) else { return }
            session.selection.hover(index)
            self.panel.select(index)
        }
        // A click anywhere else closes a switcher that was left open for the mouse.
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            if self?.session != nil { self?.end() }
        }
        panel.onQuit = { $0.terminate() }
        panel.onForceQuit = { $0.forceTerminate() }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                let pid = app.processIdentifier
                MainActor.assumeIsolated { self?.removeFromSession(pid) }
            }
        }
        keyTap = KeyTap { [weak self] action in self?.handle(action) ?? false }
        waitForAccessibility()
        // Without Screen Recording the switcher still works, showing app icons instead of previews.
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
    }

    // MARK: - Accessibility

    private func waitForAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if AXIsProcessTrustedWithOptions(options), keyTap.start() {
            NSLog("Tabby: key tap installed")
            return
        }
        NSLog("Tabby: waiting for Accessibility permission")
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, AXIsProcessTrusted(), self.keyTap.start() else { return }
                timer.invalidate()
                NSLog("Tabby: key tap installed")
            }
        }
    }

    // MARK: - Switching

    /// Returns true when the key event should be swallowed.
    private func handle(_ action: KeyTap.Action) -> Bool {
        guard let session else {
            guard action == .next || action == .previous else { return false }
            return begin(reverse: action == .previous)
        }

        let count = session.targets.count
        switch action {
        case .next, .previous, .left, .right:
            session.selection.move(by: action == .next || action == .right ? 1 : -1, count: count)
        case .up, .down:
            let columns = panel.columns(for: count)
            session.selection.moveRow(by: action == .down ? 1 : -1, columns: columns, count: count)
        case .confirm, .modifierReleased:
            if action == .modifierReleased, session.selection.usingMouse, panel.isVisible { return false }
            commit(session.selection.index)
            return action == .confirm
        case .cancel:
            end()
            return true
        }
        if panel.isVisible { panel.selectFromKeyboard(session.selection.index) }
        return true
    }

    private func begin(reverse: Bool) -> Bool {
        let front = NSWorkspace.shared.frontmostApplication
        let list = apps.ordered(front: front)
        guard !list.isEmpty else { return false }
        focusTask?.cancel()
        session = Session(apps: list, front: front, reverse: reverse)
        // Quick flips need neither a panel nor any screen capture work.
        showTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard let self, let session = self.session else { return }
            let targets = await WindowList.targets(for: session.targets.map(\.app))
            guard !Task.isCancelled, session === self.session else { return }
            // Navigation and app quits may have occurred during window discovery.
            let selectedApp = session.targets[session.selection.index].app
            let remaining = Set(session.targets.map { $0.key.pid })
            session.targets = targets.filter { remaining.contains($0.key.pid) }
            guard !session.targets.isEmpty else { return self.end() }
            let selected = session.targets.firstIndex { $0.app == selectedApp } ?? 0
            session.selection = SwitcherSelection(index: selected)
            self.previews.refresh(session.targets.map(\.key), selected: selected) { [weak self] key, image in
                self?.panel.setPreview(image, for: key)
            }
            self.panel.show(session.targets, selected: selected, previews: self.previews.cached)
        }
        return true
    }

    private func commit(_ index: Int) {
        guard let session, session.targets.indices.contains(index) else { return end() }
        let target = session.targets[index]
        end()
        guard !target.app.isTerminated else { return }
        if target.number != nil {
            focusTask = Task(priority: .userInitiated) { [weak self] in
                let raised = await WindowFocus.activate(target)
                guard !raised, !Task.isCancelled, !target.app.isTerminated else { return }
                self?.activate(target.app)
            }
        } else {
            activate(target.app)
        }
    }

    /// Drops an app that quit while the switcher is open, keeping the selection in place.
    private func removeFromSession(_ pid: pid_t) {
        previews.discard(pid)
        panel.discard(pid)
        guard let session else { return }
        let indices = session.targets.indices.filter { session.targets[$0].key.pid == pid }
        guard !indices.isEmpty else { return }
        for index in indices.reversed() {
            session.targets.remove(at: index)
            guard !session.targets.isEmpty else { return end() }
            session.selection.removed(at: index, remaining: session.targets.count)
        }
        if panel.isVisible {
            panel.show(session.targets, selected: session.selection.index, previews: previews.cached)
        }
    }

    private func end() {
        showTask?.cancel()
        showTask = nil
        previews.cancel()
        session = nil
        if panel.isVisible { panel.hide() }
    }

    private func activate(_ target: NSRunningApplication) {
        if target.isHidden { target.unhide() }
        // Windows on another Space, minimized, or none at all: plain activation would leave you
        // looking at the current desktop. Opening the app like a Dock click switches to its Space,
        // restores a minimized window, or opens one.
        let pid = target.processIdentifier
        if !WindowList.onScreen().contains(where: { $0.pid == pid }), let url = target.bundleURL {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: config)
            return
        }
        target.activate(options: [.activateAllWindows])
        // A background app's activation request can be ignored; Accessibility makes it stick.
        // Sent off the main thread: an app that isn't responding would otherwise freeze the
        // key tap, and every keystroke with it, until the request times out.
        DispatchQueue.global(qos: .userInteractive).async {
            let element = AXUIElementCreateApplication(pid)
            AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
    }

    // MARK: - Menu bar

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: "Tabby")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    /// Rebuilt each time it opens so the status is always current.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let accessibility = AXIsProcessTrusted()
        let screenRecording = CGPreflightScreenCaptureAccess()

        let status = !keyTap.isEnabled ? "Tabby is paused"
            : accessibility ? "Tabby is running — hold ⌥ and press Tab"
            : "Tabby needs Accessibility to work"
        menu.addItem(withTitle: status, action: nil, keyEquivalent: "").isEnabled = false

        let toggle = menu.addItem(withTitle: "Enabled", action: #selector(toggleEnabled), keyEquivalent: "")
        toggle.target = self
        toggle.state = keyTap.isEnabled ? .on : .off

        menu.addItem(.separator())
        addPermissionItem(to: menu, title: "Accessibility", granted: accessibility, pane: "Privacy_Accessibility")
        addPermissionItem(to: menu, title: "Screen Recording (previews)", granted: screenRecording, pane: "Privacy_ScreenCapture")

        menu.addItem(.separator())
        let login = menu.addItem(withTitle: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        let update = menu.addItem(withTitle: "Check for Updates…", action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: "")
        update.target = updater
        menu.addItem(withTitle: "About Tabby", action: #selector(showAbout), keyEquivalent: "").target = self

        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Tabby", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            NSLog("Tabby: launch at login failed: \(error)")
        }
    }

    @objc private func showAbout() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [.credits: NSAttributedString(string: "A minimal ⌥Tab app switcher.\ngithub.com/aimen08/tabby")])
    }

    private func addPermissionItem(to menu: NSMenu, title: String, granted: Bool, pane: String) {
        let item = menu.addItem(withTitle: granted ? "\(title): granted" : "Grant \(title)…",
                                action: granted ? nil : #selector(openPrivacySettings(_:)), keyEquivalent: "")
        item.target = self
        item.state = granted ? .on : .off
        item.isEnabled = !granted
        item.representedObject = pane
    }

    @objc private func toggleEnabled() {
        keyTap.isEnabled.toggle()
        if !keyTap.isEnabled { end() }
        statusItem.button?.appearsDisabled = !keyTap.isEnabled
    }

    @objc private func openPrivacySettings(_ sender: NSMenuItem) {
        guard let pane = sender.representedObject as? String,
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }
}
