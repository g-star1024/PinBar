import Cocoa

enum ToolbarAction {
    case back, forward, reload, home, pinToggle, close, detach, device, menu
}

/// MenubarX 式常驻底部工具栏（1:1 复刻截图结构）：
/// [🏠主页] [URL 左对齐可点击编辑] …… [‹][›][⟳][⧉摘下][📱设备][📌钉住*][⋯菜单]
/// *钉住为 PinBar 自有扩展。图标按钮为自绘 hover/press 态（无系统 bezel）。
final class BottomToolbar: NSVisualEffectView {

    var onAction: ((ToolbarAction) -> Void)?
    var onURLSubmit: ((String) -> Void)?

    private(set) var isPinned = false
    var isEditingURL: Bool { urlField.currentEditor() != nil }
    var deviceAnchor: NSView { deviceButton }
    var menuAnchor: NSView { menuButton }

    private var fullURL = ""
    private var stackTrailingConstraint: NSLayoutConstraint!
    private let urlField = NSTextField()
    private let homeButton = IconButton(symbol: "house", tip: "toolbar.home")
    private let backButton = IconButton(symbol: "chevron.left", tip: "toolbar.back")
    private let forwardButton = IconButton(symbol: "chevron.right", tip: "toolbar.forward")
    private let reloadButton = IconButton(symbol: "arrow.clockwise", tip: "toolbar.reload")
    private let detachButton = IconButton(symbol: "macwindow.on.rectangle", tip: "toolbar.detach.tip")
    private let deviceButton = IconButton(symbol: "iphone", fallback: "desktopcomputer", tip: "toolbar.device")
    private let pinButton = IconButton(symbol: "pin", tip: "toolbar.pin")
    private let menuButton = IconButton(symbol: "ellipsis", tip: "toolbar.menu")

    // MARK: - Init

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // 注意：父类嵌套类型 NSVisualEffectView.Material 会遮蔽模块级类型，工具栏材质走 Glass.toolbar
        material = Glass.toolbar
        blendingMode = .withinWindow
        state = .active

        wire(homeButton) { [weak self] in self?.emit(.home) }
        wire(backButton) { [weak self] in self?.emit(.back) }
        wire(forwardButton) { [weak self] in self?.emit(.forward) }
        wire(reloadButton) { [weak self] in self?.emit(.reload) }
        wire(deviceButton) { [weak self] in self?.emit(.device) }
        wire(pinButton) { [weak self] in self?.emit(.pinToggle) }
        wire(menuButton) { [weak self] in self?.emit(.menu) }
        // Detach 双态按钮
        detachButton.onTap = { [weak self] in self?.emit(.detach) }

        urlField.isEditable = true
        urlField.isBordered = false
        urlField.isBezeled = false
        urlField.drawsBackground = false
        urlField.focusRingType = .none
        urlField.font = .systemFont(ofSize: 12)
        urlField.textColor = .secondaryLabelColor
        urlField.lineBreakMode = .byTruncatingTail
        urlField.delegate = self
        urlField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        urlField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        urlField.widthAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true

        // 分隔线（对标交互原型：导航组与视图组之间）
        let separator = NSView()
        separator.wantsLayer = true
        separator.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.4).cgColor
        separator.widthAnchor.constraint(equalToConstant: 1).isActive = true
        separator.heightAnchor.constraint(equalToConstant: 14).isActive = true

        let stack = NSStackView(views: [homeButton, urlField, backButton, forwardButton,
                                        reloadButton, separator, detachButton, deviceButton,
                                        pinButton, menuButton])
        stack.orientation = .horizontal
        stack.distribution = .fill
        stack.spacing = 1
        [homeButton, backButton, forwardButton, reloadButton, detachButton,
         deviceButton, pinButton, menuButton].forEach {
            $0.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 2)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        stackTrailingConstraint = stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stackTrailingConstraint,
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 1),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -1),
            heightAnchor.constraint(equalToConstant: 26)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func wire(_ button: IconButton, _ handler: @escaping () -> Void) {
        button.onTap = handler
    }

    private func emit(_ action: ToolbarAction) {
        onAction?(action)
    }

    // MARK: - 状态

    func syncURL(_ full: String) {
        fullURL = full
        if !isEditingURL {
            urlField.stringValue = full
        }
    }

    func setPinned(_ pinned: Bool) {
        isPinned = pinned
        pinButton.setSymbol(pinned ? "pin.fill" : "pin")
        pinButton.setAccent(pinned)
    }

    /// 设备档位图标（桌面/手机/平板）
    func setDeviceSymbol(_ symbol: String) {
        deviceButton.setSymbol(symbol)
    }

    /// Detach / 收回 双态：图标与提示同步切换
    func setDetached(_ detached: Bool) {
        stackTrailingConstraint.constant = detached ? 0 : -20
        detachButton.setSymbol(detached
            ? "arrow.down.right.and.arrow.up.left"
            : "macwindow.on.rectangle")
        detachButton.toolTip = L(detached ? "toolbar.reattach.tip" : "toolbar.detach.tip")
        detachButton.isEnabled = true
    }

    /// 隐藏地址栏（对标 MenubarX ⇧⌘B，工具栏紧凑模式）
    func setURLBarHidden(_ hidden: Bool) {
        urlField.isHidden = hidden
    }

    /// 菜单开启期间高亮（对标 subMenuButton 状态）
    func setMenuHighlight(_ on: Bool) {
        menuButton.setAccent(on)
    }

    /// 主题切换：刷新所有图标按钮的 accent 色
    func applyTheme() {
        [homeButton, backButton, forwardButton, reloadButton, detachButton,
         deviceButton, pinButton, menuButton].forEach { $0.applyTheme() }
    }
}

// MARK: - URL 点击编辑（对标 MenubarX ClickToSelectTextField）

extension BottomToolbar: NSTextFieldDelegate {

    func controlTextDidBeginEditing(_ obj: Notification) {
        urlField.textColor = .textColor
        urlField.currentEditor()?.selectAll(nil)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        urlField.textColor = .secondaryLabelColor
        urlField.stringValue = fullURL
    }

    func control(_ control: NSControl, textView: NSTextView,
                 doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(insertNewline(_:)) {
            let input = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !input.isEmpty {
                onURLSubmit?(input)
            }
            textView.window?.makeFirstResponder(nil)
            return true
        }
        if commandSelector == #selector(cancelOperation(_:)) {
            textView.window?.makeFirstResponder(nil)
            return true
        }
        return false
    }
}

// MARK: - 自绘图标按钮（hover 淡入 / press 缩放 / accent 高亮）

final class IconButton: NSControl {

    var onTap: (() -> Void)?

    private let imageView = NSImageView()
    private var trackingArea: NSTrackingArea?
    private let fallbackName: String?
    private var isAccent = false

    init(symbol: String, fallback: String? = nil, tip: String) {
        fallbackName = fallback
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = NSColor.clear.cgColor

        imageView.image = resolveImage(symbol) ?? resolveImage(fallback ?? "circle")
        imageView.contentTintColor = .secondaryLabelColor
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 22),
            heightAnchor.constraint(equalToConstant: 22),
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        toolTip = L(tip)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(L(tip))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func resolveImage(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
    }

    func setSymbol(_ name: String) {
        imageView.image = resolveImage(name) ?? resolveImage(fallbackName ?? name)
    }

    /// accent 高亮态（钉住 / 菜单开启）
    func setAccent(_ on: Bool) {
        isAccent = on
        updateStyle(hovered: layer?.backgroundColor != NSColor.clear.cgColor)
    }

    /// 主题切换后重绘当前态
    func applyTheme() {
        updateStyle(hovered: layer?.backgroundColor != NSColor.clear.cgColor)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        updateStyle(hovered: true)
    }

    override func mouseExited(with event: NSEvent) {
        updateStyle(hovered: false)
    }

    override func mouseDown(with event: NSEvent) {
        // press 反馈：0.92 缩放回弹（Motion.fast）
        animateLayer(duration: Motion.fast) { [weak self] in
            self?.layer?.setAffineTransform(CGAffineTransform(scaleX: 0.92, y: 0.92))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.fast) {
            self.animateLayer(duration: Motion.fast) {
                self.layer?.setAffineTransform(.identity)
            }
        }
        onTap?()
        super.mouseDown(with: event)
    }

    private func animateLayer(duration: TimeInterval, _ change: @escaping () -> Void) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        change()
        CATransaction.commit()
    }

    private func updateStyle(hovered: Bool) {
        let target: NSColor
        let tint: NSColor
        if isAccent {
            target = ThemeManager.accent.withAlphaComponent(0.16)
            tint = ThemeManager.accent
        } else if hovered {
            target = NSColor.labelColor.withAlphaComponent(0.06)
            tint = .labelColor
        } else {
            target = .clear
            tint = .secondaryLabelColor
        }
        animateLayer(duration: Motion.fast) { [weak self] in
            self?.layer?.backgroundColor = target.cgColor
        }
        imageView.contentTintColor = tint
    }
}
