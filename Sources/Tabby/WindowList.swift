import CoreGraphics

enum WindowList {
    /// Normal-level windows showing on the current Space, front to back.
    /// Works without Screen Recording permission.
    static func onScreen() -> [(id: CGWindowID, pid: pid_t)] {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.compactMap { window in
            guard window[kCGWindowLayer as String] as? Int == 0,
                  let id = window[kCGWindowNumber as String] as? CGWindowID,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t else { return nil }
            return (id, pid)
        }
    }
}
