import AppKit
import ScreenCaptureKit

/// Captures a thumbnail of each app's main window. Requires Screen Recording permission.
///
/// A preview is either captured now or absent: every refresh re-captures every app, hidden
/// and minimized windows included, and an app with nothing to capture gets no preview rather
/// than an old one.
final class WindowPreviews {
    /// The last refresh's images, shown only for the instant before fresh ones arrive.
    private var cache: [pid_t: NSImage] = [:]
    /// Counts refreshes, so a slow capture from an earlier one can't overwrite a newer one.
    private var generation = 0

    /// A finished capture on its way back to the main thread. Older SDKs don't mark NSImage
    /// as Sendable; this one is never touched again by the task that made it.
    private struct Capture: @unchecked Sendable {
        let pid: pid_t
        let image: NSImage?
    }

    private static let maxPixelWidth: CGFloat = 640
    /// Windows tried per app before settling for no preview.
    private static let maxAttempts = 3

    func cached(_ pid: pid_t) -> NSImage? { cache[pid] }

    /// Captures fresh previews. `update` is called on the main thread once per app, with nil
    /// when the app has no window to show.
    func refresh(_ apps: [NSRunningApplication], update: @escaping (pid_t, NSImage?) -> Void) {
        guard CGPreflightScreenCaptureAccess() else { return }
        let pids = apps.map(\.processIdentifier)
        cache = cache.filter { pids.contains($0.key) }
        generation += 1
        let generation = generation
        Task { @MainActor [weak self] in
            let candidates = await Self.candidates()
            await withTaskGroup(of: Capture.self) { group in
                for pid in pids {
                    let windows = candidates[pid] ?? []
                    group.addTask { Capture(pid: pid, image: await Self.capture(firstOf: windows)) }
                }
                for await result in group {
                    guard let self, generation == self.generation else { return }
                    self.cache[result.pid] = result.image
                    update(result.pid, result.image)
                }
            }
        }
    }

    /// Each app's windows worth previewing, best first.
    private static func candidates() async -> [pid_t: [SCWindow]] {
        var depth: [CGWindowID: Int] = [:]
        for (index, window) in WindowList.onScreen().enumerated() { depth[window.id] = index }
        var byApp: [pid_t: [SCWindow]] = [:]
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            for window in content.windows where window.windowLayer == 0 && window.frame.width > 120 && window.frame.height > 80 {
                if let pid = window.owningApplication?.processID { byApp[pid, default: []].append(window) }
            }
        } catch {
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
            return windows.sorted { rank($0) < rank($1) }
        }
    }

    /// The first of an app's windows that captures with something in it.
    private static func capture(firstOf windows: [SCWindow]) async -> NSImage? {
        for window in windows.prefix(maxAttempts) {
            let config = SCStreamConfiguration()
            let scale = min(2, maxPixelWidth / window.frame.width)
            config.width = Int(window.frame.width * scale)
            config.height = Int(window.frame.height * scale)
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            let filter = SCContentFilter(desktopIndependentWindow: window)
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
                  !isBlank(image) else { continue }
            return NSImage(cgImage: image, size: window.frame.size)
        }
        return nil
    }

    /// True for a capture that is mostly transparent. Apps keep invisible helper windows
    /// around, and those would otherwise stand in when the real window is closed.
    private static func isBlank(_ image: CGImage) -> Bool {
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
