import AppKit
@preconcurrency import ScreenCaptureKit

/// Captures a thumbnail of each app's main window. Requires Screen Recording permission.
///
/// A preview is either captured now or absent: every refresh re-captures every app, hidden
/// and minimized windows included, and an app with nothing to capture gets no preview rather
/// than an old one.
@MainActor
final class WindowPreviews {
    /// List windows once and start individual captures as slots free up.
    typealias Request = @Sendable () async -> NSImage?
    typealias Requests = @Sendable (Set<pid_t>) async -> [pid_t: Request]
    private let hasAccess: () -> Bool
    private let requests: Requests

    init(hasAccess: @escaping () -> Bool = CGPreflightScreenCaptureAccess,
         requests: @escaping Requests = { await WindowPreviews.requestsForApps($0) }) {
        self.hasAccess = hasAccess
        self.requests = requests
    }

    /// The last refresh's images, shown only for the instant before fresh ones arrive.
    private var cache: [pid_t: NSImage] = [:]
    private var refreshTask: Task<Void, Never>?
    private var activePIDs = Set<pid_t>()

    /// A finished capture on its way back to the main thread. Older SDKs don't mark NSImage
    /// as Sendable; this one is never touched again by the task that made it.
    private struct Capture: @unchecked Sendable {
        let pid: pid_t
        let image: NSImage?
    }

    private static let simultaneousCaptures = 4
    private nonisolated static let maxPixelWidth: CGFloat = 640
    private nonisolated static let maxPixelHeight: CGFloat = 400
    /// Windows tried per app before settling for no preview.
    private nonisolated static let maxAttempts = 3

    func cached(_ pid: pid_t) -> NSImage? { cache[pid] }

    func cancel() {
        refreshTask?.cancel()
        refreshTask = nil
        activePIDs.removeAll()
    }

    func discard(_ pid: pid_t) {
        activePIDs.remove(pid)
        cache[pid] = nil
    }

    /// Refresh the selected app first, then fill in the grid in reading order.
    /// A screenshot already in flight can finish after cancellation. Never publish it.
    func refresh(_ pids: [pid_t], selected: Int, update: @escaping (pid_t, NSImage?) -> Void) {
        cancel()
        guard hasAccess(), pids.indices.contains(selected) else {
            cache.removeAll()
            return
        }
        var pids = pids
        pids.insert(pids.remove(at: selected), at: 0)
        activePIDs = Set(pids)
        cache = cache.filter { activePIDs.contains($0.key) }
        refreshTask = Task { @MainActor [weak self, requests, activePIDs] in
            guard !Task.isCancelled else { return }
            let captures = await requests(activePIDs)
            guard !Task.isCancelled else { return }
            await withTaskGroup(of: Capture.self) { group in
                var pending = pids.makeIterator()
                var inFlight = 0
                while !Task.isCancelled {
                    while inFlight < Self.simultaneousCaptures, let pid = pending.next() {
                        guard self?.activePIDs.contains(pid) == true else { continue }
                        guard let capture = captures[pid] else {
                            self?.cache[pid] = nil
                            update(pid, nil)
                            continue
                        }
                        group.addTask {
                            guard !Task.isCancelled else { return Capture(pid: pid, image: nil) }
                            return Capture(pid: pid, image: await capture())
                        }
                        inFlight += 1
                    }
                    guard let result = await group.next(), !Task.isCancelled else { return }
                    inFlight -= 1
                    guard let self, self.activePIDs.contains(result.pid) else { continue }
                    self.cache[result.pid] = result.image
                    update(result.pid, result.image)
                }
            }
        }
    }

    /// Rank the candidate windows once, but defer taking their screenshots.
    private nonisolated static func requestsForApps(_ pids: Set<pid_t>) async -> [pid_t: Request] {
        var depth: [CGWindowID: Int] = [:]
        for (index, window) in WindowList.onScreen().enumerated() { depth[window.id] = index }
        var byApp: [pid_t: [SCWindow]] = [:]
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            guard !Task.isCancelled else { return [:] }
            for window in content.windows where window.windowLayer == 0 && window.frame.width > 120 && window.frame.height > 80 {
                if let pid = window.owningApplication?.processID, pids.contains(pid) { byApp[pid, default: []].append(window) }
            }
        } catch {
            guard !Task.isCancelled else { return [:] }
            NSLog("Tabby: couldn't list windows for previews: \(error.localizedDescription)")
        }
        return byApp.mapValues { windows in
            func area(_ window: SCWindow) -> CGFloat { window.frame.width * window.frame.height }
            func isTitled(_ window: SCWindow) -> Bool { window.title?.isEmpty == false }
            let largestTitled = windows.filter(isTitled).map(area).max() ?? 0
            func rank(_ window: SCWindow) -> (Int, Int, CGFloat) {
                // An untitled window smaller than a titled one is a popup or a helper, not the
                // app's face, even when it happens to be in front.
                let incidental = !isTitled(window) && area(window) < largestTitled ? 1 : 0
                // The frontmost visible window, else the largest hidden or minimized one.
                if let depth = depth[window.windowID] { return (incidental, 0, CGFloat(depth)) }
                return (incidental, 1, -area(window))
            }
            let sorted = windows.sorted { rank($0) < rank($1) }
            return { await capture(firstOf: sorted) }
        }
    }

    /// The first of an app's windows that captures with something in it.
    private nonisolated static func capture(firstOf windows: [SCWindow]) async -> NSImage? {
        for window in windows.prefix(maxAttempts) {
            guard !Task.isCancelled else { return nil }
            let config = SCStreamConfiguration()
            let scale = min(2, maxPixelWidth / window.frame.width, maxPixelHeight / window.frame.height)
            config.width = max(1, Int(window.frame.width * scale))
            config.height = max(1, Int(window.frame.height * scale))
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            let filter = SCContentFilter(desktopIndependentWindow: window)
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
                  !Task.isCancelled, !isBlank(image) else { continue }
            return NSImage(cgImage: image, size: window.frame.size)
        }
        return nil
    }

    /// True for a capture that is mostly transparent. Apps keep invisible helper windows
    /// around, and those would otherwise stand in when the real window is closed.
    private nonisolated static func isBlank(_ image: CGImage) -> Bool {
        let side = 24
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let pixels = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        let alpha = stride(from: 3, to: side * side * 4, by: 4).reduce(0) { $0 + Int(pixels[$1]) }
        return alpha < side * side * 64
    }
}
