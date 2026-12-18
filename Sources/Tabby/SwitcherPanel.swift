import AppKit

/// Floating, non-activating HUD showing a grid of window previews.
@MainActor
final class SwitcherPanel {
    var onClick: ((Int) -> Void)?
    var onHover: ((Int) -> Void)?
    var onQuit: ((NSRunningApplication) -> Void)?
    var onForceQuit: ((NSRunningApplication) -> Void)?

    private let panel: NSPanel
    private let background = NSVisualEffectView()
    private let scroll = NSScrollView()
    private let grid = GridView()
    private var items: [ItemView] = []
    private var byWindow: [WindowKey: ItemView] = [:]
    private var selected: ItemView?
    private var hovered: ItemView?
    private var layout: SwitcherLayout?
    /// Repositioning a tile under a stationary pointer must not take over keyboard selection.
    private var pointerAtSelection: NSPoint?

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true

        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 20
        background.layer?.masksToBounds = true
        scroll.drawsBackground = false
        scroll.verticalScrollElasticity = .none
        scroll.documentView = grid
        background.addSubview(scroll)
        panel.contentView = background
    }

    var isVisible: Bool { panel.isVisible }

    func columns(for count: Int) -> Int {
        if isVisible, let layout { return layout.columns }
        guard let screen = NSScreen.main else { return count }
        return SwitcherLayout(count: count, screen: screen.visibleFrame.size).columns
    }

    func show(_ targets: [SwitchTarget], selected: Int, previews: (WindowKey) -> NSImage?) {
        guard let screen = NSScreen.main, !targets.isEmpty else { return }
        let frame = screen.visibleFrame
        let layout = SwitcherLayout(count: targets.count, screen: frame.size)
        self.layout = layout
        let padding = SwitcherLayout.padding
        let size = NSSize(width: layout.viewport.width + padding * 2, height: layout.viewport.height + padding * 2)
        panel.setFrame(NSRect(x: floor(frame.midX - size.width / 2), y: floor(frame.midY - size.height / 2),
                              width: size.width, height: size.height), display: false)
        scroll.frame = NSRect(x: padding, y: padding, width: layout.viewport.width, height: layout.viewport.height)
        grid.frame.size = layout.content

        // The order changes on almost every opening, but most views can simply move.
        let keys = Set(targets.map(\.key))
        for key in byWindow.keys where !keys.contains(key) { remove(key) }
        items = targets.enumerated().map { index, target in
            let item = byWindow[target.key] ?? makeItem(target)
            item.index = index
            item.frame = layout.frame(at: index)
            item.setTitle(target.label)
            item.setPreview(previews(target.key))
            return item
        }
        if !isVisible { grid.scroll(.zero) }
        selectFromKeyboard(selected)
        panel.orderFrontRegardless()
    }

    private func makeItem(_ target: SwitchTarget) -> ItemView {
        let app = target.app
        let item = ItemView(app: app)
        item.onClick = { [weak self] in self?.onClick?($0.index) }
        item.onHover = { [weak self] item in
            guard let self, self.isVisible, self.hovered !== item,
                  NSEvent.mouseLocation != self.pointerAtSelection else { return }
            self.pointerAtSelection = nil
            self.hovered?.showControls(false)
            self.hovered = item
            item.showControls(true)
            self.onHover?(item.index)
        }
        item.onExit = { [weak self] item in
            guard let self, self.hovered === item else { return }
            item.showControls(false)
            self.hovered = nil
        }
        item.onQuit = { [weak self] in self?.onQuit?(app) }
        item.onForceQuit = { [weak self] in self?.onForceQuit?(app) }
        byWindow[target.key] = item
        grid.addSubview(item)
        return item
    }

    func discard(_ pid: pid_t) {
        for key in byWindow.keys where key.pid == pid { remove(key) }
    }

    private func remove(_ key: WindowKey) {
        guard let item = byWindow.removeValue(forKey: key) else { return }
        item.removeFromSuperview()
        items.removeAll { $0 === item }
        if selected === item { selected = nil }
        if hovered === item { hovered = nil }
    }

    func selectFromKeyboard(_ index: Int) {
        pointerAtSelection = NSEvent.mouseLocation
        hovered?.showControls(false)
        hovered = nil
        select(index)
        if let selected, grid.frame.height > scroll.contentSize.height {
            grid.scrollToVisible(selected.frame)
        }
    }

    func select(_ index: Int) {
        guard items.indices.contains(index), items[index] !== selected else { return }
        selected?.isSelected = false
        selected = items[index]
        selected?.isSelected = true
    }

    func setPreview(_ image: NSImage?, for key: WindowKey) {
        byWindow[key]?.setPreview(image)
    }

    func hide() {
        panel.orderOut(nil)
        hovered?.showControls(false)
        hovered = nil
    }
}

private final class GridView: NSView {
    override var isFlipped: Bool { true }
}

private final class ItemView: NSView {
    override var isFlipped: Bool { true }
    var index = 0
    var onClick: ((ItemView) -> Void)?
    var onHover: ((ItemView) -> Void)?
    var onExit: ((ItemView) -> Void)?
    var onQuit: (() -> Void)?
    var onForceQuit: (() -> Void)?
    var isSelected = false {
        didSet {
            needsDisplay = true
            setAccessibilitySelected(isSelected)
        }
    }

    private let icon: NSImage?
    private let thumbnail = NSImageView()
    private let smallIcon = NSImageView()
    private let label: NSTextField
    private let appName: String
    // Keyboard-only sessions never need the hover controls.
    private lazy var quit = TileButton(symbol: "xmark.circle.fill", tint: .secondaryLabelColor,
                                       help: "Quit \(appName) (all windows)")
    private lazy var forceQuit = TileButton(symbol: "power.circle.fill", tint: .systemRed,
                                            help: "Force Quit \(appName) (all windows)…")
    private lazy var warning = NSTextField(wrappingLabelWithString: "Unsaved changes will be lost.")
    private lazy var confirm = NSButton()
    private var showingControls = false

    init(app: NSRunningApplication) {
        let name = app.localizedName ?? "App"
        appName = name
        icon = app.icon
        label = NSTextField(labelWithString: name)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        setAccessibilityLabel(name)
        setAccessibilityRole(.button)
        setAccessibilityElement(true)

        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        smallIcon.image = icon
        smallIcon.imageScaling = .scaleProportionallyUpOrDown
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.textColor = .labelColor

        for view in [thumbnail, smallIcon, label] { addSubview(view) }
    }

    private func installControls() {
        quit.handler = { [weak self] in self?.onQuit?() }
        forceQuit.handler = { [weak self] in self?.askToForceQuit() }
        warning.alignment = .center
        warning.font = .systemFont(ofSize: 12)
        confirm.title = "Force Quit"
        confirm.controlSize = .small
        confirm.bezelStyle = .rounded
        confirm.hasDestructiveAction = true
        confirm.toolTip = "Force quit \(appName) and lose unsaved changes"
        confirm.setAccessibilityLabel(confirm.toolTip)
        confirm.target = self
        confirm.action = #selector(confirmForceQuit)
        for view in [quit, forceQuit, confirm, warning] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = isSelected ? NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor : nil
        layer?.borderWidth = isSelected ? 2 : 0
        layer?.borderColor = NSColor.controlAccentColor.cgColor
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        smallIcon.frame = NSRect(x: 9, y: 6, width: 18, height: 18)
        let trailing: CGFloat = showingControls && !quit.isHidden ? 54 : 9
        label.frame = NSRect(x: 33, y: 7, width: max(0, width - 33 - trailing), height: 17)
        label.toolTip = label.intrinsicContentSize.width > label.frame.width ? label.stringValue : nil
        thumbnail.frame = NSRect(x: 7, y: 28, width: width - 14, height: bounds.height - 35)
        guard showingControls else { return }
        quit.frame = NSRect(x: width - 50, y: 5, width: 20, height: 20)
        forceQuit.frame = NSRect(x: width - 27, y: 5, width: 20, height: 20)
        let center = floor(thumbnail.frame.midY)
        warning.frame = NSRect(x: 8, y: center - 31, width: width - 16, height: 32)
        confirm.frame = NSRect(x: floor(width / 2) - 48, y: center + 5, width: 96, height: 26)
    }

    func setTitle(_ title: String) {
        guard label.stringValue != title else { return }
        label.stringValue = title
        setAccessibilityLabel(title == appName ? appName : "\(appName), \(title)")
        needsLayout = true
    }

    func setPreview(_ image: NSImage?) {
        let next = image ?? icon
        if thumbnail.image !== next { thumbnail.image = next }
    }

    func showControls(_ visible: Bool) {
        showingControls = visible
        if quit.superview == nil { installControls() }
        quit.isHidden = !visible
        forceQuit.isHidden = !visible
        confirm.isHidden = true
        warning.isHidden = true
        thumbnail.isHidden = false
        needsLayout = true
    }

    private func askToForceQuit() {
        quit.isHidden = true
        forceQuit.isHidden = true
        // Keep confirmation away from the original button so a double click is safe.
        thumbnail.isHidden = true
        warning.isHidden = false
        confirm.isHidden = false
        needsLayout = true
    }

    @objc private func confirmForceQuit() {
        showControls(true)
        onForceQuit?()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is NSButton ? hit : self
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?(self)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        if thumbnail.isHidden { showControls(true) } else { onClick?(self) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onHover?(self) }
    override func mouseMoved(with event: NSEvent) { onHover?(self) }
    override func mouseExited(with event: NSEvent) { onExit?(self) }
}

/// Small round icon button that works in the non-activating panel.
private final class TileButton: NSButton {
    var handler: (() -> Void)?

    init(symbol: String, tint: NSColor, help: String) {
        super.init(frame: .zero)
        let config = NSImage.SymbolConfiguration(pointSize: 16, weight: .regular)
            .applying(.init(paletteColors: [.white, tint]))
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: help)?.withSymbolConfiguration(config)
        isBordered = false
        imagePosition = .imageOnly
        toolTip = help
        setAccessibilityLabel(help)
        target = self
        action = #selector(fire)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    @objc private func fire() { handler?() }
}
