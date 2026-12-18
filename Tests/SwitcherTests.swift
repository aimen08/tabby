import AppKit

@main
struct SwitcherTests {
    @MainActor
    static func main() async {
        selection()
        layout()
        keys()
        windows()
        await previews()
        print("Switcher checks passed")
    }

    static func selection() {
        precondition(SwitcherSelection(count: 1, frontIsListed: true, reverse: false).index == 0)
        precondition(SwitcherSelection(count: 5, frontIsListed: false, reverse: false).index == 0)
        precondition(SwitcherSelection(count: 5, frontIsListed: true, reverse: true).index == 4)
        var selection = SwitcherSelection(count: 5, frontIsListed: true, reverse: false)
        precondition(selection.index == 1)
        selection.hover(4)
        precondition(selection.usingMouse)
        selection.move(by: 1, count: 5)
        precondition(selection.index == 0 && !selection.usingMouse)
        selection.move(by: -1, count: 5)
        precondition(selection.index == 4)
        selection.hover(2)
        selection.moveRow(by: 1, columns: 3, count: 5)
        precondition(selection.index == 4 && !selection.usingMouse)
        selection.moveRow(by: 1, columns: 3, count: 5)
        precondition(selection.index == 1)
        selection.moveRow(by: -1, columns: 3, count: 5)
        precondition(selection.index == 4)
        selection.removed(at: 2, remaining: 4)
        precondition(selection.index == 3)
        selection.removed(at: 3, remaining: 3)
        precondition(selection.index == 2)
        selection.hover(1)
        selection.removed(at: 1, remaining: 2)
        precondition(selection.index == 1)
    }

    static func layout() {
        for screen in [CGSize(width: 800, height: 600), CGSize(width: 1512, height: 940)] {
            for count in 1...150 {
                let grid = SwitcherLayout(count: count, screen: screen)
                precondition(grid.viewport.width + 2 * SwitcherLayout.padding <= screen.width * 0.9)
                precondition(grid.viewport.height + 2 * SwitcherLayout.padding <= screen.height * 0.85)
                precondition(grid.columns > 0 && grid.columns <= count)
                precondition(grid.tile.width >= 140 && grid.tile.height <= grid.viewport.height)
                let bounds = CGRect(origin: .zero, size: grid.content)
                for i in 0..<count {
                    precondition(bounds.contains(grid.frame(at: i)))
                    if i > 0 { precondition(!grid.frame(at: i).intersects(grid.frame(at: i - 1))) }
                }
                if count == 150 { precondition(grid.content.height > grid.viewport.height) }
            }
        }
    }

    static func keys() {
        var actions: [KeyTap.Action] = []
        let tap = KeyTap { actions.append($0); return $0 != .left }
        func swallowed(_ type: CGEventType, _ key: CGKeyCode, _ flags: CGEventFlags = []) -> Bool {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: type == .keyDown)!
            event.flags = flags
            return tap.process(type, event) == nil
        }

        precondition(!swallowed(.keyDown, 48, [.maskCommand, .maskAlternate]))
        precondition(!swallowed(.keyUp, 48, .maskAlternate))
        precondition(swallowed(.keyDown, 48, [.maskAlternate, .maskShift]))
        precondition(!swallowed(.flagsChanged, 58))
        precondition(swallowed(.keyUp, 48))
        precondition(!swallowed(.flagsChanged, 56))
        precondition(actions == [.previous, .modifierReleased])
        precondition(!swallowed(.keyDown, 123))
        precondition(!swallowed(.keyUp, 123))
        precondition(swallowed(.keyDown, 125))
        precondition(swallowed(.keyUp, 125))
        precondition(actions.last == .down)
        tap.isEnabled = false
        precondition(!swallowed(.keyDown, 48, .maskAlternate))
        precondition(actions.last == .down)
    }

    static func windows() {
        let app = NSRunningApplication.current
        func window(_ id: CGWindowID, _ title: String, visible: Bool = true) -> WindowList.Window {
            WindowList.Window(key: WindowKey(pid: app.processIdentifier, id: id), title: title, visible: visible)
        }
        let candidates = [window(7, "New Tab", visible: false), window(8, "New Tab"),
                          window(9, ""), window(10, "Old window", visible: false)]
        let tiles = WindowList.targets(for: app, windows: candidates, accessible: [7, 8])
        precondition(tiles.map(\.key.id) == [8, 7])
        precondition(tiles[0].label != tiles[1].label)
        precondition(tiles.allSatisfy { $0.app == app })
        let single = WindowList.targets(for: app, windows: candidates, accessible: [8])
        precondition(single.count == 1 && single[0].key.id == 8 && single[0].number == nil)
        let untitled = WindowList.targets(for: app, windows: [window(1, ""), window(2, "")])
        precondition(untitled.count == 2 && untitled[0].label != untitled[1].label)
        let fallback = WindowList.targets(for: app, windows: [])
        precondition(fallback.count == 1 && fallback[0].key.id == kCGNullWindowID)
    }

    @MainActor
    static func previews() async {
        var allowed = true
        let gate = CaptureGate()
        let previews = WindowPreviews(hasAccess: { allowed }) { keys in
            var jobs: [WindowKey: WindowPreviews.Request] = [:]
            for key in keys where key.id != 99 {
                jobs[key] = { await gate.capture(key.id) }
            }
            return jobs
        }
        // The selected window and the first one share a process. Their previews
        // must remain distinct even when one of the other processes exits.
        let keys = [1, 2, 3, 4, 5, 1, 7].enumerated().map { index, pid in
            WindowKey(pid: pid_t(pid), id: index == 6 ? 99 : CGWindowID(index + 1))
        }
        var received = Set<CGWindowID>()
        previews.refresh(keys, selected: 5) { key, image in
            precondition((key.id == 99) == (image == nil))
            precondition(received.insert(key.id).inserted)
        }
        await waitUntil { await gate.started.count >= 4 }
        let first = await gate.started
        precondition(first == [1, 2, 3, 6])
        previews.discard(2)
        await gate.release()
        await waitUntil { received.count == 6 }
        precondition(received == [1, 3, 4, 5, 6, 99])
        precondition(previews.cached(keys[1]) == nil && previews.cached(keys[0]) != nil)
        precondition(previews.cached(keys[5]) != nil && previews.cached(keys[5]) !== previews.cached(keys[0]))
        previews.discard(1)
        precondition(previews.cached(keys[5]) == nil && previews.cached(keys[0]) == nil)

        await gate.reset()
        previews.refresh([keys[0]], selected: 0) { _, _ in fatalError("Cancelled update") }
        await waitUntil { await gate.started.contains(1) }
        allowed = false
        previews.refresh([keys[0]], selected: 0) { _, _ in fatalError("Capture without permission") }
        await gate.release()
        await waitUntil { await gate.finished }
        precondition(previews.cached(keys[0]) == nil)
    }

    @MainActor
    static func waitUntil(_ condition: () async -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await condition()) {
            precondition(ContinuousClock.now < deadline, "Timed out waiting for previews")
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// Simulate screenshots which are already in flight and can't be cancelled by the caller.
private actor CaptureGate {
    var started = Set<CGWindowID>()
    var finished = false
    private var open = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func capture(_ id: CGWindowID) async -> NSImage {
        started.insert(id)
        if !open { await withCheckedContinuation { waiting.append($0) } }
        finished = true
        return NSImage(size: NSSize(width: 4, height: 4))
    }

    func release() {
        open = true
        waiting.forEach { $0.resume() }
        waiting.removeAll()
    }

    func reset() {
        started.removeAll()
        open = false
        finished = false
    }
}
