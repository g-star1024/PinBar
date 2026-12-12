import Cocoa

/// 设置中心共享 UI 组件库（v0.9.8 视觉重设计）。
/// 设计语言：在既有「精密玻璃」体系上做玻璃拟态精修——分层卡片 + 1px 透光描边
/// + accent 渐变图标 tile + 150-200ms 过渡。深浅外观与 8 套主题色全自适应。
/// 铁律：一律引用 DesignTokens（Radius/Typography/Spacing）与 ThemeManager.accent，
/// 禁止裸写字号/圆角/十六进制色。

// MARK: - 卡片容器

/// 设置分栏的 flipped 宿主视图：settings 窗口的内容宿主是 flipped 文档视图，
/// 分栏根视图必须同为 flipped，否则内部「top 锚定」在视觉上会上下镜像。
final class FlippedPaneView: NSView {
    override var isFlipped: Bool { true }
}

/// 分组卡片：圆角 + 半透明卡底 + 1px 透光描边，为设置页提供分层景深。
/// 内容由调用方自行布局（不托管子视图约束）。
final class SettingsCard: DynamicColorView {
    /// 内边距（非 nil 时常用 inset 布局参考）
    let insets: NSEdgeInsets

    init(insets: NSEdgeInsets = NSEdgeInsets(top: Spacing.l, left: Spacing.l,
                                             bottom: Spacing.l, right: Spacing.l)) {
        self.insets = insets
        super.init(frame: .zero)
        // 必须关闭 autoresizing 转换：否则 AppKit 自动生成的 frame 约束（0x0）
        // 会与调用方的锚定约束冲突，卡片被求解器固定在零尺寸。
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = Radius.card
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.masksToBounds = true
        applyTheme()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyTheme()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    /// 半透明卡底：浅色下白色卡片浮起，深色下微亮面板；描边为分隔色弱化，
    /// 在毛玻璃 sidebar 材质上形成「玻璃上叠玻璃」的层次。
    private func applyTheme() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        dynamicBackgroundColor = isDark
            ? NSColor.white.withAlphaComponent(0.06)
            : NSColor.white.withAlphaComponent(0.62)
        dynamicBorderColor = NSColor.separatorColor.withDynamicAlphaComponent(isDark ? 0.16 : 0.45)
    }
}

// MARK: - 页面标题头

/// 页头：accent 渐变图标 tile + 大标题 + 副标题说明。
/// 布局用封闭的 NSStackView（title/subtitle 垂直堆叠），避免裸约束链
/// 在 wrapping label 上出现高度歧义被求解器放大（曾把标题拉到 483pt 高）。
final class SettingsPageHeader: NSView {
    private let iconTile = NSView()
    private let iconView = NSImageView()
    private let textStack = NSStackView(views: [])
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(wrappingLabelWithString: "")

    init(icon: String, title: String, subtitle: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        iconTile.wantsLayer = true
        iconTile.layer?.cornerRadius = 9
        iconTile.layer?.cornerCurve = .continuous
        iconTile.translatesAutoresizingMaskIntoConstraints = false
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentTintColor = .white
        iconTile.addSubview(iconView)
        applyIconTileTheme()

        titleLabel.font = Typography.title()
        titleLabel.textColor = .labelColor
        titleLabel.setContentHuggingPriority(.required, for: .vertical)
        titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        subtitleLabel.font = Typography.body()
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.setContentHuggingPriority(.required, for: .vertical)
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.distribution = .fill   // 明确填充分布：防止 gravityArea 在被拉高时顶部堆叠
        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(subtitleLabel)
        textStack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconTile)
        addSubview(textStack)

        NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in self?.applyIconTileTheme() }

        NSLayoutConstraint.activate([
            iconTile.leadingAnchor.constraint(equalTo: leadingAnchor),
            iconTile.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            iconTile.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            iconTile.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconTile.widthAnchor.constraint(equalToConstant: 40),
            iconTile.heightAnchor.constraint(equalToConstant: 40),
            iconView.centerXAnchor.constraint(equalTo: iconTile.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconTile.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 20),
            iconView.heightAnchor.constraint(equalToConstant: 20),

            textStack.leadingAnchor.constraint(equalTo: iconTile.trailingAnchor, constant: Spacing.m),
            textStack.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            textStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor)
        ])
        setAndRender(icon: icon, title: title, subtitle: subtitle)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// 追加页头右侧元素（如主操作按钮），返回该视图供调用方约束。
    @discardableResult
    func addTrailingView(_ v: NSView) -> NSView {
        addSubview(v)
        v.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            v.trailingAnchor.constraint(equalTo: trailingAnchor),
            v.centerYAnchor.constraint(equalTo: iconTile.centerYAnchor)
        ])
        return v
    }

    private func applyIconTileTheme() {
        let accent = ThemeManager.accent.resolvedCGColor(for: effectiveAppearance)
        // accent → accent 亮化的对角渐变 tile，玻璃体系中的品牌层次点缀
        let gradient = CAGradientLayer()
        gradient.colors = [accent,
                           NSColor.white.withDynamicAlphaComponent(0.25).resolvedCGColor(for: effectiveAppearance)]
        gradient.startPoint = CGPoint(x: 0, y: 1)
        gradient.endPoint = CGPoint(x: 1, y: 0)
        iconTile.layer?.sublayers?.removeAll(where: { $0 is CAGradientLayer })
        iconTile.layer?.insertSublayer(gradient, at: 0)
        iconTile.layer?.backgroundColor = accent
        iconTile.layer?.shadowColor = accent
        iconTile.layer?.shadowOpacity = 0.28
        iconTile.layer?.shadowRadius = 6
        iconTile.layer?.shadowOffset = CGSize(width: 0, height: 2)
    }

    func setAndRender(icon: String, title: String, subtitle: String) {
        iconView.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold))
        titleLabel.stringValue = title
        subtitleLabel.stringValue = subtitle
    }
}

// MARK: - 空态视图

/// 通用空态：accent 淡底圆环图标 + 标题 + 说明 +（可选）行动按钮。
final class SettingsEmptyStateView: NSView {
    private let iconCircle = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    /// 弱引用真实内容栈（init 中建立），供 setActionButton 追加行动按钮。
    private weak var arrangedStackRef: NSStackView?
    var actionButton: NSButton?

    init(icon: String, title: String, message: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        iconCircle.wantsLayer = true
        iconCircle.layer?.cornerRadius = 30
        iconCircle.translatesAutoresizingMaskIntoConstraints = false
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconCircle.addSubview(iconView)
        applyIconTheme()

        titleLabel.font = Typography.subhead(.bold)
        titleLabel.textColor = .labelColor
        titleLabel.alignment = .center
        messageLabel.font = Typography.body()
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.alignment = .center

        let stack = NSStackView(views: [iconCircle, titleLabel, messageLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = Spacing.m
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setCustomSpacing(Spacing.l, after: iconCircle)
        stack.setCustomSpacing(Spacing.s, after: titleLabel)
        addSubview(stack)
        arrangedStackRef = stack

        NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in self?.applyIconTheme() }

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconCircle.widthAnchor.constraint(equalToConstant: 60),
            iconCircle.heightAnchor.constraint(equalToConstant: 60),
            iconView.widthAnchor.constraint(equalToConstant: 26),
            iconView.heightAnchor.constraint(equalToConstant: 26),
            messageLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 340)
        ])
        setAndRender(icon: icon, title: title, message: message)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func applyIconTheme() {
        let accent = ThemeManager.accent
        iconCircle.layer?.backgroundColor = accent.withDynamicAlphaComponent(0.12)
            .resolvedCGColor(for: effectiveAppearance)
        iconCircle.layer?.borderColor = accent.withDynamicAlphaComponent(0.22)
            .resolvedCGColor(for: effectiveAppearance)
        iconCircle.layer?.borderWidth = 1
        iconView.contentTintColor = accent
    }

    func setAndRender(icon: String, title: String, message: String) {
        iconView.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 24, weight: .medium))
        titleLabel.stringValue = title
        messageLabel.stringValue = message
    }

    /// 挂载行动按钮（如「新增」），显示在说明文字下方。
    func setActionButton(_ button: NSButton?) {
        if let previous = actionButton {
            previous.removeFromSuperview()
        }
        actionButton = button
        guard let button, let stack = arrangedStackRef else { return }
        button.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(button)
    }
}

// MARK: - 按钮样式

extension NSButton {
    /// 主操作按钮：accent 填充 + 圆角 + 白色文字（悬浮阴影提示可点性）
    func applyPrimaryStyle(font: NSFont? = nil) {
        wantsLayer = true
        isBordered = false
        layer?.cornerRadius = Radius.control + 1
        layer?.cornerCurve = .continuous
        // 不能以 window 为前置条件：按钮创建时通常尚未入窗，否则背景永远不生效
        setPrimaryTheme(font: font)
        NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in self?.setPrimaryTheme(font: font) }
        NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
        ) { [weak self] _ in self?.setPrimaryTheme(font: font) }
    }

    private func setPrimaryTheme(font: NSFont? = nil) {
        layer?.backgroundColor = ThemeManager.accent.resolvedCGColor(for: effectiveAppearance)
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.shadowColor = ThemeManager.accent.resolvedCGColor(for: effectiveAppearance)
        layer?.shadowOpacity = dark ? 0.0 : 0.25
        layer?.shadowRadius = 4
        layer?.shadowOffset = CGSize(width: 0, height: 1)
        (cell as? NSTextFieldCell)?.textColor = .white
        contentTintColor = .white
        self.font = font ?? NSFont.systemFont(ofSize: Typography.emphasized, weight: .semibold)
    }

    /// 次级按钮：无边框淡底 + 描边，与主按钮形成层级
    func applySubtleStyle(font: NSFont? = nil) {
        wantsLayer = true
        isBordered = false
        layer?.cornerRadius = Radius.control + 1
        layer?.cornerCurve = .continuous
        setSubtleTheme(font: font)
        NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in self?.setSubtleTheme(font: font) }
    }

    private func setSubtleTheme(font: NSFont? = nil) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.backgroundColor = (dark ? NSColor.white.withAlphaComponent(0.08)
                                       : NSColor.white.withAlphaComponent(0.55))
            .resolvedCGColor(for: effectiveAppearance)
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.withDynamicAlphaComponent(dark ? 0.18 : 0.5)
            .resolvedCGColor(for: effectiveAppearance)
        self.font = font ?? NSFont.systemFont(ofSize: Typography.emphasized, weight: .medium)
    }

    /// 危险操作按钮（删除等）：淡红底红字
    func applyDangerStyle(font: NSFont? = nil) {
        wantsLayer = true
        isBordered = false
        layer?.cornerRadius = Radius.control + 1
        layer?.cornerCurve = .continuous
        setDangerTheme(font: font)
        NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in self?.setDangerTheme(font: font) }
    }

    private func setDangerTheme(font: NSFont? = nil) {
        let red = NSColor.systemRed
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.backgroundColor = red.withDynamicAlphaComponent(dark ? 0.16 : 0.10)
            .resolvedCGColor(for: effectiveAppearance)
        layer?.borderWidth = 1
        layer?.borderColor = red.withDynamicAlphaComponent(0.30).resolvedCGColor(for: effectiveAppearance)
        (cell as? NSTextFieldCell)?.textColor = red
        contentTintColor = red
        self.font = font ?? NSFont.systemFont(ofSize: Typography.emphasized, weight: .medium)
    }
}

// MARK: - 分区标题

/// 卡片内小节标题：bold 小字 + 可选尾注
final class SettingsSectionLabel: NSView {
    let label = NSTextField(labelWithString: "")
    let noteLabel = NSTextField(labelWithString: "")

    init(title: String, note: String = "") {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        label.font = Typography.emphasized(.bold)
        label.textColor = .labelColor
        noteLabel.font = Typography.caption()
        noteLabel.textColor = .tertiaryLabelColor
        let stack = NSStackView(views: [label, noteLabel])
        stack.orientation = .horizontal
        stack.spacing = Spacing.s
        stack.alignment = .firstBaseline
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            bottomAnchor.constraint(equalTo: stack.bottomAnchor)
        ])
        label.stringValue = title
        noteLabel.stringValue = note
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
