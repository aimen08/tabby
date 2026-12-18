import AppKit

/// The null window ID represents an app with no switchable window.
struct WindowKey: Hashable, Sendable {
    let pid: pid_t
    let id: CGWindowID
}

struct SwitchTarget {
    let app: NSRunningApplication
    let window: WindowList.Window?
    let number: Int?

    var label: String {
        let name = app.localizedName ?? "App"
        guard let number, let window else { return name }
        return "\(number) · \(window.title.isEmpty ? name : window.title)"
    }

    var key: WindowKey {
        window?.key ?? WindowKey(pid: app.processIdentifier, id: kCGNullWindowID)
    }

    init(app: NSRunningApplication, window: WindowList.Window? = nil, number: Int? = nil) {
        self.app = app
        self.window = window
        self.number = number
    }
}

enum WindowList {
    struct Window {
        let key: WindowKey
        let title: String
        let visible: Bool
    }

    /// Normal-level windows showing on the current Space, front to back.
    static func onScreen() -> [WindowKey] {
        info(.optionOnScreenOnly).compactMap(key)
    }

    private static func info(_ options: CGWindowListOption) -> [[String: Any]] {
        CGWindowListCopyWindowInfo([options, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    }

    private static func key(_ row: [String: Any]) -> WindowKey? {
        guard row[kCGWindowLayer as String] as? Int == 0,
              let id = row[kCGWindowNumber as String] as? CGWindowID, id != kCGNullWindowID,
              let pid = row[kCGWindowOwnerPID as String] as? pid_t else { return nil }
        return WindowKey(pid: pid, id: id)
    }

    /// One Window Server snapshot, including minimized windows and other Spaces.
    /// Avoid synchronous Accessibility calls into every app on the keyboard path.
    static func targets(for apps: [NSRunningApplication]) async -> [SwitchTarget] {
        let pids = Set(apps.map(\.processIdentifier))
        var byApp: [pid_t: [Window]] = [:]
        for row in info(.optionAll) {
            guard let key = key(row), pids.contains(key.pid),
                  (row[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.width > 120, frame.height > 80 else { continue }
            let title = (row[kCGWindowName as String] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let visible = row[kCGWindowIsOnscreen as String] as? Bool ?? false
            byApp[key.pid, default: []].append(Window(key: key, title: title, visible: visible))
        }
        // Chrome can retain a capturable background window after it stops
        // being selectable. Check ambiguous groups concurrently, off the key tap.
        let accessible = await withTaskGroup(of: (pid_t, Set<CGWindowID>?).self) { group in
            for (pid, windows) in byApp where windows.count > 1 && windows.contains(where: { !$0.visible || $0.title.isEmpty }) {
                group.addTask { (pid, WindowFocus.windowIDs(for: pid)) }
            }
            var ids: [pid_t: Set<CGWindowID>] = [:]
            for await (pid, result) in group { ids[pid] = result }
            return ids
        }
        return apps.flatMap { app in
            let pid = app.processIdentifier
            return targets(for: app, windows: byApp[pid] ?? [], accessible: accessible[pid])
        }
    }

    static func targets(for app: NSRunningApplication, windows: [Window],
                        accessible: Set<CGWindowID>? = nil) -> [SwitchTarget] {
        // Keep visible windows even when an app is slow to update Accessibility.
        // If the app doesn't expose its windows, fall back to Window Server data.
        var candidates = windows
        if let accessible, windows.contains(where: { accessible.contains($0.key.id) }) {
            candidates = windows.filter { $0.visible || accessible.contains($0.key.id) }
        }
        // Chrome's autocomplete and other helper panels are untitled. When
        // Screen Recording is off even real windows can have no title.
        if candidates.contains(where: { !$0.title.isEmpty }) {
            candidates.removeAll { $0.title.isEmpty && accessible?.contains($0.key.id) != true }
        }
        let ordered = candidates.filter(\.visible) + candidates.filter { !$0.visible }
        guard ordered.count > 1 else { return [SwitchTarget(app: app, window: ordered.first)] }
        return ordered.enumerated().map { index, window in
            SwitchTarget(app: app, window: window, number: index + 1)
        }
    }
}
