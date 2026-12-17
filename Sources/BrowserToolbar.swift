import Cocoa

enum ToolbarAction {
    case back, forward, reload, addToCustom, home, pinToggle, close, detach, device, menu, script
}

/// 统一的几何线性图标：24×24 原始网格、1.5 描边、方形端点与斜接转角。
/// 工具栏和菜单都使用相同画布，避免 SF Symbol 各自的内在尺寸造成视觉不齐。
enum PinBarIcon: Equatable {
    case home, back, forward, reload, detach, reattach
    case desktop, mobile, tablet, kindle
    case pin, pinFilled, more, script, favorite, favoriteFilled

    static func image(_ icon: PinBarIcon, size: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            let stroke = NSBezierPath()
            let fill = NSBezierPath()
            stroke.lineWidth = 1.5
            stroke.lineCapStyle = .square
            stroke.lineJoinStyle = .miter
            stroke.miterLimit = 4

            switch icon {
            case .home:
                stroke.move(to: NSPoint(x: 4, y: 10.5))
                stroke.line(to: NSPoint(x: 12, y: 4))
                stroke.line(to: NSPoint(x: 20, y: 10.5))
                stroke.move(to: NSPoint(x: 6, y: 9.5))
                stroke.line(to: NSPoint(x: 6, y: 20))
                stroke.line(to: NSPoint(x: 18, y: 20))
                stroke.line(to: NSPoint(x: 18, y: 9.5))
                stroke.move(to: NSPoint(x: 10, y: 20))
                stroke.line(to: NSPoint(x: 10, y: 14))
                stroke.line(to: NSPoint(x: 14, y: 14))
                stroke.line(to: NSPoint(x: 14, y: 20))

            case .back:
                stroke.move(to: NSPoint(x: 15.2, y: 4.5))
                stroke.line(to: NSPoint(x: 7.8, y: 12))
                stroke.line(to: NSPoint(x: 15.2, y: 19.5))

            case .forward:
                stroke.move(to: NSPoint(x: 8.8, y: 4.5))
                stroke.line(to: NSPoint(x: 16.2, y: 12))
                stroke.line(to: NSPoint(x: 8.8, y: 19.5))

            case .reload:
                stroke.appendArc(withCenter: NSPoint(x: 12, y: 12), radius: 8,
                                 startAngle: -7, endAngle: 39, clockwise: true)
                stroke.move(to: NSPoint(x: 20, y: 4))
                stroke.line(to: NSPoint(x: 20, y: 11))
                stroke.line(to: NSPoint(x: 13, y: 11))

            case .favorite, .favoriteFilled:
                let star = NSBezierPath()
                star.move(to: NSPoint(x: 12, y: 3.5))
                star.line(to: NSPoint(x: 14.7, y: 9))
                star.line(to: NSPoint(x: 20.7, y: 9.8))
                star.line(to: NSPoint(x: 16.3, y: 14))
                star.line(to: NSPoint(x: 17.4, y: 20))
                star.line(to: NSPoint(x: 12, y: 17.1))
                star.line(to: NSPoint(x: 6.6, y: 20))
                star.line(to: NSPoint(x: 7.7, y: 14))
                star.line(to: NSPoint(x: 3.3, y: 9.8))
                star.line(to: NSPoint(x: 9.3, y: 9))
                star.close()
                if icon == .favoriteFilled {
                    fill.append(star)
                } else {
                    stroke.append(star)
                }

            case .detach:
                stroke.move(to: NSPoint(x: 9, y: 8))
                stroke.line(to: NSPoint(x: 9, y: 4))
                stroke.line(to: NSPoint(x: 20, y: 4))
                stroke.line(to: NSPoint(x: 20, y: 15))
                stroke.line(to: NSPoint(x: 16, y: 15))
                stroke.append(NSBezierPath(rect: NSRect(x: 4, y: 9, width: 11, height: 11)))

            case .reattach:
                stroke.move(to: NSPoint(x: 9.5, y: 4.5))
                stroke.line(to: NSPoint(x: 4.5, y: 4.5))
                stroke.line(to: NSPoint(x: 4.5, y: 9.5))
                stroke.move(to: NSPoint(x: 4.5, y: 4.5))
                stroke.line(to: NSPoint(x: 10.5, y: 10.5))
                stroke.move(to: NSPoint(x: 14.5, y: 19.5))
                stroke.line(to: NSPoint(x: 19.5, y: 19.5))
                stroke.line(to: NSPoint(x: 19.5, y: 14.5))
                stroke.move(to: NSPoint(x: 19.5, y: 19.5))
                stroke.line(to: NSPoint(x: 13.5, y: 13.5))

            case .desktop:
                stroke.append(Self.roundedRect(x: 3.5, y: 4.5, width: 17, height: 12.5, radius: 0.7))
                stroke.move(to: NSPoint(x: 12, y: 17))
                stroke.line(to: NSPoint(x: 12, y: 20.2))
                stroke.move(to: NSPoint(x: 8, y: 20.2))
                stroke.line(to: NSPoint(x: 16, y: 20.2))

            case .mobile:
                stroke.append(Self.roundedRect(x: 7, y: 2.8, width: 10, height: 18.4, radius: 1.1))
                stroke.move(to: NSPoint(x: 10.2, y: 5.8))
                stroke.line(to: NSPoint(x: 13.8, y: 5.8))

            case .tablet:
                stroke.append(Self.roundedRect(x: 5, y: 2.8, width: 14, height: 18.4, radius: 0.9))
                fill.appendOval(in: NSRect(x: 11.15, y: 17.45, width: 1.7, height: 1.7))

            case .kindle:
                stroke.append(Self.roundedRect(x: 4.5, y: 3.2, width: 15, height: 17.6, radius: 0.6))
                stroke.move(to: NSPoint(x: 8.2, y: 4.3))
                stroke.line(to: NSPoint(x: 8.2, y: 20.7))

            case .pin, .pinFilled:
                let body = NSBezierPath()
                body.move(to: NSPoint(x: 9, y: 4))
                body.line(to: NSPoint(x: 15, y: 4))
                body.line(to: NSPoint(x: 14, y: 10))
                body.line(to: NSPoint(x: 17, y: 13))
                body.line(to: NSPoint(x: 17, y: 15))
                body.line(to: NSPoint(x: 7, y: 15))
                body.line(to: NSPoint(x: 7, y: 13))
                body.line(to: NSPoint(x: 10, y: 10))
                body.close()
                if icon == .pinFilled {
                    fill.append(body)
                } else {
                    stroke.append(body)
                }
                stroke.move(to: NSPoint(x: 12, y: 15))
                stroke.line(to: NSPoint(x: 12, y: 20.5))

            case .more:
                fill.appendOval(in: NSRect(x: 3.5, y: 10.5, width: 3, height: 3))
                fill.appendOval(in: NSRect(x: 10.5, y: 10.5, width: 3, height: 3))
                fill.appendOval(in: NSRect(x: 17.5, y: 10.5, width: 3, height: 3))

            case .script:
                // 代码尖括号 </>：左尖括号、斜杠、右尖括号
                stroke.move(to: NSPoint(x: 8.5, y: 7.5))
                stroke.line(to: NSPoint(x: 4, y: 12))
                stroke.line(to: NSPoint(x: 8.5, y: 16.5))
                stroke.move(to: NSPoint(x: 15.5, y: 7.5))
                stroke.line(to: NSPoint(x: 20, y: 12))
                stroke.line(to: NSPoint(x: 15.5, y: 16.5))
                stroke.move(to: NSPoint(x: 13.6, y: 6.5))
                stroke.line(to: NSPoint(x: 10.4, y: 17.5))
            }

            let transform = NSAffineTransform()
            transform.translateX(by: 0, yBy: size)
            transform.scaleX(by: size / 24, yBy: -size / 24)
            transform.concat()

            NSColor.black.setFill()
            NSColor.black.setStroke()
            fill.fill()
            stroke.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func roundedRect(x: CGFloat, y: CGFloat, width: CGFloat,
                                    height: CGFloat, radius: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: height),
                     xRadius: radius, yRadius: radius)
    }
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
    var scriptAnchor: NSView { scriptButton }

    private var fullURL = ""
    private let urlField = NSTextField()
    private let urlContainer = NSView()
    private let flexibleSpacer = NSView()
    private var urlVisibleWidthConstraint: NSLayoutConstraint?
    private var spacerVisibleWidthConstraint: NSLayoutConstraint?
    private let homeButton = IconButton(icon: .home, tip: "toolbar.home")
    private let backButton = IconButton(icon: .back, tip: "toolbar.back")
    private let forwardButton = IconButton(icon: .forward, tip: "toolbar.forward")
    private let reloadButton = IconButton(icon: .reload, tip: "toolbar.reload")
    let addToCustomButton = IconButton(icon: .favorite, tip: "nav.add_to_custom")
    private let detachButton = IconButton(icon: .detach, tip: "toolbar.detach.tip")
    let scriptButton = IconButton(icon: .script, tip: "toolbar.script.tip")
    private let deviceButton = IconButton(icon: .desktop, tip: "toolbar.device")
    private let pinButton = IconButton(icon: .pin, tip: "toolbar.pin")
    let menuButton = IconButton(icon: .more, tip: "toolbar.menu")
    private let customBackgroundView = NSView()
    private let customScrimView = NSView()
    private let separatorView = NSView()
    private var palette = Palette.standard()
    private var customColor: NSColor?
    private var customImage: NSImage?
    private var customLightContent = false
    private var darkWebMode = false

    struct Palette {
        let normalForeground: NSColor
        let emphasizedForeground: NSColor
        let urlForeground: NSColor
        let separator: NSColor
        let hoverBackground: NSColor
        let accent: NSColor
        let accentBackground: NSColor

        static func standard() -> Palette {
            let accent = ThemeManager.accent
            return Palette(
                normalForeground: dynamicAlpha(.labelColor, alpha: 0.72),
                emphasizedForeground: .labelColor,
                urlForeground: .secondaryLabelColor,
                separator: dynamicAlpha(.separatorColor, alpha: 0.4),
                hoverBackground: dynamicAlpha(.labelColor, alpha: 0.06),
                accent: accent,
                accentBackground: dynamicAlpha(accent, alpha: 0.16)
            )
        }

        /// withAlphaComponent 会解析动态系统色；必须保留 provider，避免在错误的外观下固化成白色。
        private static func dynamicAlpha(_ color: NSColor, alpha: CGFloat) -> NSColor {
            color.withDynamicAlphaComponent(alpha)
        }

        static func custom(lightContent: Bool) -> Palette {
            let base: NSColor = lightContent ? .white : .black
            let themeAccent = ThemeManager.accent.usingColorSpace(.sRGB) ?? ThemeManager.accent
            let accent = themeAccent.blended(
                withFraction: lightContent ? 0.35 : 0.12,
                of: lightContent ? .white : .black
            ) ?? themeAccent
            return Palette(
                normalForeground: base.withAlphaComponent(0.76),
                emphasizedForeground: base,
                urlForeground: base.withAlphaComponent(0.64),
                separator: base.withAlphaComponent(0.18),
                hoverBackground: base.withAlphaComponent(lightContent ? 0.12 : 0.07),
                accent: accent,
                accentBackground: accent.withAlphaComponent(0.18)
            )
        }
    }

    // MARK: - Init

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // 注意：父类嵌套类型 NSVisualEffectView.Material 会遮蔽模块级类型，工具栏材质走 Glass.toolbar
        material = Glass.toolbar
        blendingMode = .withinWindow
        state = .active

        customBackgroundView.wantsLayer = true
        customBackgroundView.layer?.masksToBounds = true
        customBackgroundView.layer?.contentsGravity = .resizeAspectFill
        customBackgroundView.isHidden = true
        customBackgroundView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(customBackgroundView)
        customScrimView.wantsLayer = true
        customScrimView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.24).cgColor
        customScrimView.isHidden = true
        customScrimView.translatesAutoresizingMaskIntoConstraints = false
        customBackgroundView.addSubview(customScrimView)
        NSLayoutConstraint.activate([
            customBackgroundView.leadingAnchor.constraint(equalTo: leadingAnchor),
            customBackgroundView.trailingAnchor.constraint(equalTo: trailingAnchor),
            customBackgroundView.topAnchor.constraint(equalTo: topAnchor),
            customBackgroundView.bottomAnchor.constraint(equalTo: bottomAnchor),
            customScrimView.leadingAnchor.constraint(equalTo: customBackgroundView.leadingAnchor),
            customScrimView.trailingAnchor.constraint(equalTo: customBackgroundView.trailingAnchor),
            customScrimView.topAnchor.constraint(equalTo: customBackgroundView.topAnchor),
            customScrimView.bottomAnchor.constraint(equalTo: customBackgroundView.bottomAnchor)
        ])

        wire(homeButton) { [weak self] in self?.emit(.home) }
        wire(backButton) { [weak self] in self?.emit(.back) }
        wire(forwardButton) { [weak self] in self?.emit(.forward) }
        wire(reloadButton) { [weak self] in self?.emit(.reload) }
        wire(addToCustomButton) { [weak self] in self?.emit(.addToCustom) }
        wire(deviceButton) { [weak self] in self?.emit(.device) }
        wire(pinButton) { [weak self] in self?.emit(.pinToggle) }
        wire(menuButton) { [weak self] in self?.emit(.menu) }
        // Detach 双态按钮
        detachButton.onTap = { [weak self] in self?.emit(.detach) }
        wire(scriptButton) { [weak self] in self?.emit(.script) }

        urlField.isEditable = true
        urlField.isBordered = false
        urlField.isBezeled = false
        urlField.drawsBackground = false
        urlField.focusRingType = .none
        urlField.font = Typography.body()
        urlField.placeholderString = L("toolbar.url_placeholder")
        PBTextFieldCellGeometry.install(on: urlField)
        urlField.textColor = .secondaryLabelColor
        urlField.lineBreakMode = .byTruncatingTail
        urlField.delegate = self
        urlField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        urlField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        urlField.translatesAutoresizingMaskIntoConstraints = false
        urlContainer.translatesAutoresizingMaskIntoConstraints = false
        urlContainer.addSubview(urlField)
        urlVisibleWidthConstraint = urlContainer.widthAnchor.constraint(greaterThanOrEqualToConstant: 40)

        // 分隔线（对标交互原型：导航组与视图组之间）
        separatorView.wantsLayer = true
        separatorView.widthAnchor.constraint(equalToConstant: 1).isActive = true
        separatorView.heightAnchor.constraint(equalToConstant: 12).isActive = true

        flexibleSpacer.translatesAutoresizingMaskIntoConstraints = false
        flexibleSpacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        flexibleSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spacerVisibleWidthConstraint = flexibleSpacer.widthAnchor.constraint(equalToConstant: 0)

        let stack = NSStackView(views: [homeButton, urlContainer, backButton, forwardButton,
                                        reloadButton, separatorView, flexibleSpacer,
                                        addToCustomButton, scriptButton, detachButton,
                                        deviceButton, pinButton, menuButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.distribution = .fill
        stack.spacing = 5
        stack.setCustomSpacing(3, after: homeButton)
        stack.setCustomSpacing(3, after: urlContainer)
        [homeButton, backButton, forwardButton, reloadButton, addToCustomButton, scriptButton, detachButton,
         deviceButton, pinButton, menuButton].forEach {
            $0.setContentCompressionResistancePriority(.required, for: .horizontal)
            $0.setContentHuggingPriority(.required, for: .horizontal)
        }
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 0)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            urlField.leadingAnchor.constraint(equalTo: urlContainer.leadingAnchor),
            urlField.trailingAnchor.constraint(equalTo: urlContainer.trailingAnchor),
            urlField.centerYAnchor.constraint(equalTo: urlContainer.centerYAnchor),
            urlField.heightAnchor.constraint(equalToConstant: 14),
            urlVisibleWidthConstraint!,
            spacerVisibleWidthConstraint!,
            heightAnchor.constraint(equalToConstant: 27)
        ])
        refreshPalette()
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
        pinButton.setIcon(pinned ? .pinFilled : .pin)
        pinButton.setAccent(pinned)
    }

    private(set) var isFavoriteSaved = false

    func setFavoriteSaved(_ saved: Bool) {
        guard saved != isFavoriteSaved else { return }
        isFavoriteSaved = saved
        addToCustomButton.setIcon(saved ? .favoriteFilled : .favorite)
        addToCustomButton.setAccent(saved)
        let tip = L(saved ? "nav.favorite.saved" : "nav.add_to_custom")
        addToCustomButton.toolTip = tip
        addToCustomButton.setAccessibilityLabel(tip)
    }

    func setNavigation(backEnabled: Bool, forwardEnabled: Bool) {
        backButton.isEnabled = backEnabled
        forwardButton.isEnabled = forwardEnabled
    }

    /// 设备档位图标（桌面/手机/平板）
    func setDevice(_ icon: PinBarIcon) {
        deviceButton.setIcon(icon)
    }

    /// Detach / 收回 双态：图标与提示同步切换
    func setDetached(_ detached: Bool) {
        detachButton.setIcon(detached ? .reattach : .detach)
        detachButton.toolTip = L(detached ? "toolbar.reattach.tip" : "toolbar.detach.tip")
        detachButton.setAccessibilityLabel(detachButton.toolTip ?? "")
        detachButton.isEnabled = true
    }

    /// 隐藏地址栏（对标 MenubarX ⇧⌘B，工具栏紧凑模式）
    /// 只隐藏输入框本体，urlContainer 保留占位与原约束，
    /// 保证后退/前进/刷新的位置在两种状态下完全一致、不发生横向漂移。
    func setURLBarHidden(_ hidden: Bool) {
        if hidden, window?.firstResponder != nil {
            window?.makeFirstResponder(nil)
        }
        urlField.isHidden = hidden
        needsLayout = true
    }

    func focusAddressBar() {
        if urlField.isHidden {
            setURLBarHidden(false)
            Preferences.set(false, for: .hideURLBar)
        }
        window?.makeFirstResponder(urlField)
        urlField.currentEditor()?.selectAll(nil)
    }

    /// 菜单开启期间高亮（对标 subMenuButton 状态）
    func setMenuHighlight(_ on: Bool) {
        menuButton.setAccent(on)
    }

    /// 首页自定义背景与底栏连成一体；离开首页后恢复系统材质。
    func setHomeBackground(color: NSColor?, image: NSImage?, lightContent: Bool) {
        customColor = color
        customImage = image
        customLightContent = lightContent
        let hasCustomBackground = color != nil || image != nil
        customBackgroundView.isHidden = !hasCustomBackground
        customScrimView.isHidden = image == nil
        customBackgroundView.layer?.contents = image
        customBackgroundView.layer?.backgroundColor = (color ?? .clear).cgColor
        refreshPalette()
    }

    /// 网页深色模式只影响网页内容；底栏同步使用深色材质，避免浅色工具条割裂。
    func setDarkWebMode(_ enabled: Bool) {
        guard darkWebMode != enabled else { return }
        darkWebMode = enabled
        refreshPalette()
    }

    /// 主题或系统深浅色切换后，重新解析动态颜色。
    func applyTheme() {
        refreshPalette()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshPalette()
    }

    private func refreshPalette() {
        let hasCustomBackground = customColor != nil || customImage != nil
        let forceDarkChrome = darkWebMode && !hasCustomBackground
        if forceDarkChrome {
            if appearance?.name != .darkAqua {
                appearance = NSAppearance(named: .darkAqua)
            }
        } else if appearance != nil {
            appearance = nil
        }
        palette = hasCustomBackground
            ? .custom(lightContent: customLightContent)
            : .standard()
        urlField.textColor = isEditingURL ? palette.emphasizedForeground : palette.urlForeground
        urlField.currentEditor()?.textColor = urlField.textColor
        separatorView.layer?.backgroundColor = palette.separator.resolvedCGColor(
            for: separatorView.effectiveAppearance
        )
        [homeButton, backButton, forwardButton, reloadButton, addToCustomButton, scriptButton, detachButton,
         deviceButton, pinButton, menuButton].forEach { $0.setPalette(palette) }
    }
}

// MARK: - URL 点击编辑（对标 MenubarX ClickToSelectTextField）

extension BottomToolbar: NSTextFieldDelegate {

    func controlTextDidBeginEditing(_ obj: Notification) {
        urlField.textColor = palette.emphasizedForeground
        urlField.currentEditor()?.textColor = urlField.textColor
        urlField.currentEditor()?.selectAll(nil)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        urlField.textColor = palette.urlForeground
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

    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled }
    override var focusRingType: NSFocusRingType {
        get { .exterior }
        set { super.focusRingType = newValue }
    }

    override var isEnabled: Bool {
        didSet { updateStyle() }
    }

    private let imageView = NSImageView()
    private var trackingArea: NSTrackingArea?
    private var isAccent = false
    private var isHovered = false
    private var palette = BottomToolbar.Palette.standard()

    init(icon: PinBarIcon, tip: String) {
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = Radius.sheet
        layer?.backgroundColor = NSColor.clear.cgColor

        imageView.image = PinBarIcon.image(icon)
        imageView.contentTintColor = palette.normalForeground
        imageView.imageScaling = .scaleProportionallyDown
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 16),
            heightAnchor.constraint(equalToConstant: 16),
            imageView.widthAnchor.constraint(equalToConstant: 16),
            imageView.heightAnchor.constraint(equalToConstant: 16),
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        toolTip = L(tip)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(L(tip))
        setAccessibilityIdentifier("pinbar.toolbar.\(tip)")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setIcon(_ icon: PinBarIcon) {
        imageView.image = PinBarIcon.image(icon)
    }

    /// accent 高亮态（钉住 / 菜单开启）
    func setAccent(_ on: Bool) {
        isAccent = on
        updateStyle()
    }

    func setPalette(_ palette: BottomToolbar.Palette) {
        self.palette = palette
        updateStyle()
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
        guard !Self.isWindowDragging(event) else { return }
        isHovered = true
        updateStyle()
    }

    override func mouseExited(with event: NSEvent) {
        guard !Self.isWindowDragging(event) else { return }
        isHovered = false
        updateStyle()
    }

    /// 拖动窗口时 AppKit 会向 tracking 视图重发合成的 enter/exit，
    /// 此时鼠标相对按钮并未真正进出，忽略可避免 hover 背景动画与拖拽抢合成资源。
    private static func isWindowDragging(_ event: NSEvent) -> Bool {
        event.type == .leftMouseDragged || NSApp.currentEvent?.type == .leftMouseDragged
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        performPressFeedback()
        onTap?()
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled else { return }
        if event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 {
            performPressFeedback()
            onTap?()
        } else {
            super.keyDown(with: event)
        }
    }

    private func performPressFeedback() {
        performPressScaleFeedback()
    }

    private func animateLayer(duration: TimeInterval, _ change: @escaping () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(Motion.reduceMotion)
        CATransaction.setAnimationDuration(Motion.reduceMotion ? 0 : duration)
        change()
        CATransaction.commit()
    }

    private func updateStyle() {
        let target: NSColor
        let tint: NSColor
        if !isEnabled {
            target = .clear
            tint = palette.normalForeground.withAlphaComponent(0.32)
        } else if isAccent {
            target = palette.accentBackground
            tint = palette.accent
        } else if isHovered {
            target = palette.hoverBackground
            tint = palette.emphasizedForeground
        } else {
            target = .clear
            tint = palette.normalForeground
        }
        animateLayer(duration: Motion.fast) { [weak self] in
            guard let self else { return }
            self.layer?.backgroundColor = target.resolvedCGColor(for: self.effectiveAppearance)
        }
        imageView.contentTintColor = tint
    }
}
