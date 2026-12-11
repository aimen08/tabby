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
        for window in WindowList.onScreen() where !history.contains(window.pid) {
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

    func ordered() -> [NSRunningApplication] {
        // The activation notification can still be on its way when ⌥Tab arrives.
        if let front = NSWorkspace.shared.frontmostApplication { noteActive(front.processIdentifier) }
        let running = NSWorkspace.shared.runningApplications.filter(Self.isSwitchable)
        // Apps never active since Tabby started follow the rest, in launch order.
        func rank(_ index: Int) -> Int {
            history.firstIndex(of: running[index].processIdentifier) ?? history.count + index
        }
        return running.indices.sorted { rank($0) < rank($1) }.map { running[$0] }
    }

    private func noteActive(_ pid: pid_t) {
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
