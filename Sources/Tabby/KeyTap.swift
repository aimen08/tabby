import AppKit
import Carbon

/// Global keyboard tap for ⌥Tab. Requires Accessibility permission.
final class KeyTap {
    enum Action { case next, previous, left, right, up, down, confirm, cancel, modifierReleased }

    /// Return true to swallow the event.
    private let handler: (Action) -> Bool
    /// When false, every event passes through untouched.
    var isEnabled = true {
        didSet {
            if !isEnabled {
                swallowed.removeAll()
                awaitingRelease = false
            }
            if tap != nil { checkHealth() }
        }
    }
    private var awaitingRelease = false
    private var swallowed = Set<Int64>()
    private var tap: CFMachPort?
    private var watchdog: Timer?
    /// ⌥Tab / ⌥⇧Tab as system hotkeys, registered only while secure input is on.
    private var hotKeys: [EventHotKeyRef] = []
    private var hotKeyHandler: EventHandlerRef?

    private enum Key {
        static let tab: Int64 = 48, escape: Int64 = 53, enter: Int64 = 36
        static let left: Int64 = 123, right: Int64 = 124, down: Int64 = 125, up: Int64 = 126
    }

    init(handler: @escaping (Action) -> Bool) {
        self.handler = handler
    }

    func start() -> Bool {
        if tap != nil { return true }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, refcon in
                let keyTap = Unmanaged<KeyTap>.fromOpaque(refcon!).takeUnretainedValue()
                return keyTap.process(type, event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        self.tap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        installHotKeyHandler()
        checkHealth()
        watchdog = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.checkHealth() }
        return true
    }

    // MARK: - Secure input fallback

    /// A focused password field (on a webpage, in a login dialog, a terminal's secure
    /// keyboard entry...) turns on secure input, which hides every keystroke from event
    /// taps. System hotkeys still fire, so ⌥Tab is registered as one for as long as it
    /// lasts. It's only registered then because otherwise it would beat the tap to ⌥Tab.
    private func checkHealth() {
        if let tap, !CGEvent.tapIsEnabled(tap: tap) { reenable() }
        // Secure input can hide the release, or deliver it before the hotkey.
        if awaitingRelease, !NSEvent.modifierFlags.contains(.option) { optionReleased() }
        let secure = isEnabled && IsSecureEventInputEnabled()
        if secure, hotKeys.isEmpty {
            for (id, modifiers) in [(UInt32(1), optionKey), (UInt32(2), optionKey | shiftKey)] {
                var ref: EventHotKeyRef?
                let hotKeyID = EventHotKeyID(signature: OSType(0x5442_4259), id: id) // 'TBBY'
                if RegisterEventHotKey(UInt32(Key.tab), UInt32(modifiers), hotKeyID, GetApplicationEventTarget(), 0, &ref) == noErr,
                   let ref { hotKeys.append(ref) }
            }
        } else if !secure, !hotKeys.isEmpty {
            hotKeys.forEach { UnregisterEventHotKey($0) }
            hotKeys = []
        }
    }

    /// The system switches off a tap that answers slowly, and whatever was typed meanwhile
    /// never arrives. If that included ⌥ going up, the switcher would stay open with nothing
    /// held, so the release is reported here instead.
    private func reenable() {
        swallowed.removeAll()
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        if !NSEvent.modifierFlags.contains(.option) { optionReleased() }
    }

    private func optionReleased() {
        guard awaitingRelease else { return }
        awaitingRelease = false
        _ = handler(.modifierReleased)
    }

    private func installHotKeyHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            var hotKeyID = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID) == noErr,
                  hotKeyID.signature == 0x5442_4259, hotKeyID.id == 1 || hotKeyID.id == 2 else {
                return OSStatus(eventNotHandledErr)
            }
            let keyTap = Unmanaged<KeyTap>.fromOpaque(userData!).takeUnretainedValue()
            keyTap.hotKeyPressed(hotKeyID.id == 2 ? .previous : .next)
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &hotKeyHandler)
    }

    private func hotKeyPressed(_ action: Action) {
        if isEnabled, handler(action) { awaitingRelease = true }
    }

    func process(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            reenable()
            return pass
        case _ where !isEnabled:
            return pass
        case .flagsChanged:
            // Observe only: never swallow modifier changes.
            if !event.flags.contains(.maskAlternate) { optionReleased() }
            return pass
        case .keyUp:
            // Option may have gone up first. Match the actual keyDown we handled,
            // even after the session ended or the modifiers changed.
            let key = event.getIntegerValueField(.keyboardEventKeycode)
            return swallowed.remove(key) != nil ? nil : pass
        case .keyDown:
            let key = event.getIntegerValueField(.keyboardEventKeycode)
            let repeating = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if !repeating { swallowed.remove(key) }
            guard let action = action(for: event), handler(action) else {
                return swallowed.contains(key) ? nil : pass
            }
            if event.flags.contains(.maskAlternate) { awaitingRelease = true }
            swallowed.insert(key)
            return nil
        default:
            return pass
        }
    }

    private func isOptionTab(_ event: CGEvent) -> Bool {
        let flags = event.flags
        return event.getIntegerValueField(.keyboardEventKeycode) == Key.tab
            && flags.contains(.maskAlternate)
            && !flags.contains(.maskCommand) && !flags.contains(.maskControl)
    }

    private func action(for event: CGEvent) -> Action? {
        if isOptionTab(event) { return event.flags.contains(.maskShift) ? .previous : .next }
        switch event.getIntegerValueField(.keyboardEventKeycode) {
        case Key.escape: return .cancel
        case Key.enter: return .confirm
        case Key.left: return .left
        case Key.right: return .right
        case Key.up: return .up
        case Key.down: return .down
        default: return nil
        }
    }
}
