import AppKit

/// Floating, non-activating HUD showing a grid of window previews.
final class SwitcherPanel {
    var onClick: ((Int) -> Void)?
    var onHover: ((Int) -> Void)?
    var onQuit: ((NSRunningApplication) -> Void)?
    var onForceQuit: ((NSRunningApplication) -> Void)?

    private let panel: NSPanel
    private let background = NSVisualEffectView()
    private let grid = NSStackView()
    private var items: [ItemView] = []
    /// Where the pointer was when the panel opened. A tile that merely appears under a
    /// still pointer gets a mouse-entered event too; that must not count as hovering.
    private var pointerAtOpen: NSPoint?

    private let padding: CGFloat = 16
    private let spacing: CGFloat = 8

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false

        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 20
        background.layer?.masksToBounds = true

        grid.orientation = .vertical
        grid.alignment = .leading
        grid.spacing = spacing
        grid.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: padding),
            grid.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -padding),
            grid.topAnchor.constraint(equalTo: background.topAnchor, constant: padding),
            grid.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -padding),
        ])
        panel.contentView = background
    }

    var isVisible: Bool { panel.isVisible }

    func show(_ apps: [NSRunningApplication], selected: Int, previews: (pid_t) -> NSImage?) {
        guard let screen = NSScreen.main, !apps.isEmpty else { return }
        grid.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let (width, columns) = layout(count: apps.count, in: screen.visibleFrame.size)
        items = apps.enumerated().map { index, app in
            let item = ItemView(app: app, width: width, preview: previews(app.processIdentifier))
            item.onClick = { [weak self] in self?.onClick?(index) }
            item.onHover = { [weak self] in
                guard let self, NSEvent.mouseLocation != self.pointerAtOpen else { return }
                self.onHover?(index)
            }
            item.onQuit = { [weak self] in self?.onQuit?(app) }
            item.onForceQuit = { [weak self] in self?.onForceQuit?(app) }
            return item
        }
        for start in stride(from: 0, to: items.count, by: columns) {
            let row = NSStackView(views: Array(items[start..<min(start + columns, items.count)]))
            row.spacing = spacing
            grid.addArrangedSubview(row)
        }
        select(selected)
        if !panel.isVisible { pointerAtOpen = NSEvent.mouseLocation }

        let size = background.fittingSize
        let frame = screen.visibleFrame
        panel.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                              width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
    }

    func select(_ index: Int) {
        for (i, item) in items.enumerated() { item.isSelected = i == index }
    }

    /// Nil shows the app's icon instead.
    func setPreview(_ image: NSImage?, for pid: pid_t) {
        items.first { $0.pid == pid }?.preview = image
    }

    func hide() {
        panel.orderOut(nil)
    }

    /// Largest tile width (and matching column count) that fits every app on screen.
    private func layout(count: Int, in screen: NSSize) -> (width: CGFloat, columns: Int) {
        let maxWidth = screen.width * 0.9 - padding * 2
        let maxHeight = screen.height * 0.85 - padding * 2
        var width: CGFloat = 240
        while true {
            let columns = max(1, min(count, Int((maxWidth + spacing) / (width + spacing))))
            let rows = (count + columns - 1) / columns
            let height = CGFloat(rows) * (ItemView.height(forWidth: width) + spacing) - spacing
            if height <= maxHeight || width <= 80 { return (width, columns) }
            width -= 10
        }
    }
}

private final class ItemView: NSView {
    static let titleHeight: CGFloat = 22
    static func height(forWidth width: CGFloat) -> CGFloat { width * 0.625 + titleHeight + 12 }

    let pid: pid_t
    var onClick: (() -> Void)?
    var onHover: (() -> Void)?
    var onQuit: (() -> Void)?
    var onForceQuit: (() -> Void)?
    var isSelected = false {
        didSet {
            layer?.backgroundColor = isSelected ? NSColor.white.withAlphaComponent(0.18).cgColor : nil
            label.textColor = isSelected ? .labelColor : .secondaryLabelColor
        }
    }
    var preview: NSImage? {
        didSet { thumbnail.image = preview ?? icon }
    }

    private let icon: NSImage?
    private let thumbnail = NSImageView()
    private let label: NSTextField
    private let buttons = NSStackView()

    init(app: NSRunningApplication, width: CGFloat, preview: NSImage?) {
        pid = app.processIdentifier
        icon = app.icon
        label = NSTextField(labelWithString: app.localizedName ?? "")
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        setAccessibilityLabel(app.localizedName)

        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.image = preview ?? icon
        let smallIcon = NSImageView(image: app.icon ?? NSImage())
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.textColor = .secondaryLabelColor
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // Shown on hover: quit politely (the app may ask to save) or kill it outright.
        buttons.orientation = .horizontal
        buttons.spacing = 4
        buttons.isHidden = true
        buttons.addArrangedSubview(TileButton(symbol: "xmark.circle.fill", tint: NSColor(white: 0.45, alpha: 1),
                                              help: "Quit \(app.localizedName ?? "app")") { [weak self] in self?.onQuit?() })
        buttons.addArrangedSubview(TileButton(symbol: "power.circle.fill", tint: .systemRed,
                                              help: "Force Quit \(app.localizedName ?? "app")") { [weak self] in self?.onForceQuit?() })

        for view in [thumbnail, smallIcon, label, buttons] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            heightAnchor.constraint(equalToConstant: Self.height(forWidth: width)),
            smallIcon.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            smallIcon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            smallIcon.widthAnchor.constraint(equalToConstant: 18),
            smallIcon.heightAnchor.constraint(equalToConstant: 18),
            label.centerYAnchor.constraint(equalTo: smallIcon.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: smallIcon.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -4),
            buttons.centerYAnchor.constraint(equalTo: smallIcon.centerYAnchor),
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            thumbnail.topAnchor.constraint(equalTo: topAnchor, constant: Self.titleHeight + 4),
            thumbnail.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            thumbnail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            thumbnail.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The whole tile is one click target, except the quit buttons. Otherwise the preview
    /// image takes the click and, in a background panel, drops it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit.isDescendant(of: buttons) ? hit : self
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        buttons.isHidden = false
        onHover?()
    }
    override func mouseExited(with event: NSEvent) { buttons.isHidden = true }

    /// Covers the tile that was already under the pointer: it selects once the mouse moves.
    override func mouseMoved(with event: NSEvent) { onHover?() }
}

/// Small round icon button that works in the non-activating panel.
private final class TileButton: NSButton {
    private let handler: () -> Void

    init(symbol: String, tint: NSColor, help: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        // A filled SF Symbol circle: white glyph on the tint colour.
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
            .applying(.init(paletteColors: [.white, tint]))
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: help)?.withSymbolConfiguration(config)
        isBordered = false
        imagePosition = .imageOnly
        toolTip = help
        setAccessibilityLabel(help)
        target = self
        action = #selector(fire)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 18), heightAnchor.constraint(equalToConstant: 18)])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func fire() { handler() }
}
