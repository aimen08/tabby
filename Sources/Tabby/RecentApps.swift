import AppKit

/// Regular (Dock-visible) apps in most-recently-used order.
///
/// The list itself is read from the system every time it's asked for, so an app can't go
/// missing or linger because a notification was missed. History only decides the order.
final class RecentApps {
    /// Most recently active first. May hold apps that aren't switchable.
    private var history: [pid_t] = []

    init() {
        // Tabby can start long after everything else: how the windows are stacked is the best
        // record of what was used last.
        var seen = Set<pid_t>()
        for window in WindowList.onScreen() where seen.insert(window.pid).inserted {
            history.append(window.pid)
        }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            if let app = Self.app(in: note) { self?.noteActive(app.processIdentifier) }
        }
        // A quit app's pid can be handed to a new one, which mustn't inherit its place.
        center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            if let app = Self.app(in: note) { self?.history.removeAll { $0 == app.processIdentifier } }
        }
    }

    func ordered(front: NSRunningApplication?) -> [NSRunningApplication] {
        // The activation notification can still be on its way when ⌥Tab arrives.
        if let front { noteActive(front.processIdentifier) }
        // Walk history once, then append the unranked apps in their original order.
        var remaining: [pid_t: NSRunningApplication] = [:]
        var launchOrder: [pid_t] = []
        for app in NSWorkspace.shared.runningApplications where Self.isSwitchable(app) {
            let pid = app.processIdentifier
            guard pid > 0 else { continue }
            remaining[pid] = app
            launchOrder.append(pid)
        }
        return (history + launchOrder).compactMap { remaining.removeValue(forKey: $0) }
    }

    private func noteActive(_ pid: pid_t) {
        guard history.first != pid else { return }
        history.removeAll { $0 == pid }
        history.insert(pid, at: 0)
    }

    private static func isSwitchable(_ app: NSRunningApplication) -> Bool {
        app.activationPolicy == .regular && !app.isTerminated && app != NSRunningApplication.current
    }

    private static func app(in note: Notification) -> NSRunningApplication? {
        note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    }
}
