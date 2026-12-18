import AppKit
@preconcurrency import ScreenCaptureKit

/// Each capture and cache entry belongs to one specific app window.
@MainActor
final class WindowPreviews {
    /// List windows once and start individual captures as slots free up.
    typealias Request = @Sendable () async -> NSImage?
    typealias Requests = @Sendable (Set<WindowKey>) async -> [WindowKey: Request]
    private let hasAccess: () -> Bool
    private let requests: Requests

    init(hasAccess: @escaping () -> Bool = CGPreflightScreenCaptureAccess,
         requests: @escaping Requests = { await WindowPreviews.requestsForWindows($0) }) {
        self.hasAccess = hasAccess
        self.requests = requests
    }

    /// The last refresh's images, shown only for the instant before fresh ones arrive.
    private var cache: [WindowKey: NSImage] = [:]
    private var refreshTask: Task<Void, Never>?
    private var activeKeys = Set<WindowKey>()

    /// A finished capture on its way back to the main thread. Older SDKs don't mark NSImage
    /// as Sendable; this one is never touched again by the task that made it.
    private struct Capture: @unchecked Sendable {
        let key: WindowKey
        let image: NSImage?
    }

    private static let simultaneousCaptures = 4
    private nonisolated static let maxPixelWidth: CGFloat = 640
    private nonisolated static let maxPixelHeight: CGFloat = 400

    func cached(_ key: WindowKey) -> NSImage? { cache[key] }

    func cancel() {
        refreshTask?.cancel()
        refreshTask = nil
        activeKeys.removeAll()
    }

    func discard(_ pid: pid_t) {
        activeKeys = activeKeys.filter { $0.pid != pid }
        cache = cache.filter { $0.key.pid != pid }
    }

    /// Start with the selection. Never publish screenshots from cancelled sessions.
    func refresh(_ keys: [WindowKey], selected: Int, update: @escaping (WindowKey, NSImage?) -> Void) {
        cancel()
        guard hasAccess(), keys.indices.contains(selected) else {
            cache.removeAll()
            return
        }
        var keys = keys
        keys.insert(keys.remove(at: selected), at: 0)
        keys.removeAll { $0.id == kCGNullWindowID }
        activeKeys = Set(keys)
        cache = cache.filter { activeKeys.contains($0.key) }
        guard !keys.isEmpty else { return }
        refreshTask = Task { @MainActor [weak self, requests, activeKeys] in
            guard !Task.isCancelled else { return }
            let captures = await requests(activeKeys)
            guard !Task.isCancelled else { return }
            await withTaskGroup(of: Capture.self) { group in
                var pending = keys.makeIterator()
                var inFlight = 0
                while !Task.isCancelled {
                    while inFlight < Self.simultaneousCaptures, let key = pending.next() {
                        guard self?.activeKeys.contains(key) == true else { continue }
                        guard let capture = captures[key] else {
                            self?.cache[key] = nil
                            update(key, nil)
                            continue
                        }
                        group.addTask {
                            guard !Task.isCancelled else { return Capture(key: key, image: nil) }
                            return Capture(key: key, image: await capture())
                        }
                        inFlight += 1
                    }
                    guard let result = await group.next(), !Task.isCancelled else { return }
                    inFlight -= 1
                    guard let self, self.activeKeys.contains(result.key) else { continue }
                    self.cache[result.key] = result.image
                    update(result.key, result.image)
                }
            }
        }
    }

    private nonisolated static func requestsForWindows(_ keys: Set<WindowKey>) async -> [WindowKey: Request] {
        var captures: [WindowKey: Request] = [:]
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            guard !Task.isCancelled else { return [:] }
            for window in content.windows {
                guard let pid = window.owningApplication?.processID else { continue }
                let key = WindowKey(pid: pid, id: window.windowID)
                guard keys.contains(key) else { continue }
                captures[key] = { await capture(window) }
            }
        } catch {
            guard !Task.isCancelled else { return [:] }
            NSLog("Tabby: couldn't list windows for previews: \(error.localizedDescription)")
        }
        return captures
    }

    private nonisolated static func capture(_ window: SCWindow) async -> NSImage? {
        guard !Task.isCancelled, window.frame.width > 0, window.frame.height > 0 else { return nil }
        let config = SCStreamConfiguration()
        let scale = min(2, maxPixelWidth / window.frame.width, maxPixelHeight / window.frame.height)
        config.width = max(1, Int(window.frame.width * scale))
        config.height = max(1, Int(window.frame.height * scale))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let filter = SCContentFilter(desktopIndependentWindow: window)
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
              !Task.isCancelled, !isBlank(image) else { return nil }
        return NSImage(cgImage: image, size: window.frame.size)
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
