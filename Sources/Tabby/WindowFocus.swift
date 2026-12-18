import AppKit

/// Accessibility calls go to another process. Run them off the key tap's thread.
enum WindowFocus {
    // The public Accessibility API has no window number attribute. Resolve the
    // system bridge at runtime so a missing symbol can't prevent Tabby launching.
    private typealias GetWindowID = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let getID: GetWindowID? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: GetWindowID.self)
    }()

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        AXUIElementCopyAttributeValue(element, attribute as CFString, &result)
        return result
    }

    static func windowIDs(for pid: pid_t) -> Set<CGWindowID>? {
        guard let getID, !Task.isCancelled else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.075)
        guard let windows = value(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        var ids = Set<CGWindowID>()
        for window in windows {
            var id = kCGNullWindowID
            if getID(window, &id) == .success { ids.insert(id) }
        }
        return ids
    }

    static func find(_ target: WindowList.Window, in app: AXUIElement) -> AXUIElement? {
        guard let windows = value(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        if let getID {
            return windows.first {
                var id = kCGNullWindowID
                return getID($0, &id) == .success && id == target.key.id
            }
        }
        // A title can change and two windows can show the same page. Only use a
        // unique match when the ID bridge isn't available.
        guard !target.title.isEmpty else { return nil }
        let matches = windows.filter {
            guard let title = value($0, kAXTitleAttribute) as? String else { return false }
            // Chrome may append the browser name to its Accessibility title.
            return title == target.title || title == target.title + " - Google Chrome"
        }
        return matches.count == 1 ? matches[0] : nil
    }

    @MainActor
    static func activate(_ target: SwitchTarget) async -> Bool {
        guard !Task.isCancelled, !target.app.isTerminated, let window = target.window else { return false }
        if target.app.isHidden { target.app.unhide() }
        // Raising a window alone can leave a previously hidden app in the background.
        target.app.activate(options: [])
        return await raise(window)
    }

    private static func raise(_ target: WindowList.Window) async -> Bool {
        let app = AXUIElementCreateApplication(target.key.pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        guard let window = find(target, in: app), !Task.isCancelled else { return false }
        if value(window, kAXMinimizedAttribute) as? Bool == true {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        guard !Task.isCancelled else { return false }
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(app, kAXFocusedWindowAttribute as CFString, window)
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        return AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success
    }
}
