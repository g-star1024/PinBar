import Cocoa

/// AI 助手专属视觉令牌与控件外观。
///
/// 中性色与设置中心预览保持一致，但所有状态类均为助手窗口私有，
/// 不修改设置页共享按钮、行背景或卡片，避免引入设置中心回归。
enum AIAssistantTheme {
    static let sidebarWidth: CGFloat = 218
    static let cardRadius: CGFloat = 10
    static let controlHeight: CGFloat = 29
    static let controlRadius: CGFloat = 7
    static let rowRadius: CGFloat = 7

    static var windowBackground: NSColor { PBPreviewAppearance.windowBackground }
    static var sidebarBackground: NSColor { PBPreviewAppearance.sidebarBackground }
    static var surface: NSColor { PBPreviewAppearance.surface }
    static var surfaceSubtle: NSColor { PBPreviewAppearance.surfaceSubtle }
    static var line: NSColor { PBPreviewAppearance.line }
    static var lineStrong: NSColor { PBPreviewAppearance.lineStrong }
    static var text: NSColor {
        NSColor(name: nil) { appearance in
            isDark(appearance)
                ? NSColor(srgbRed: 0xed / 255, green: 0xed / 255, blue: 0xf2 / 255, alpha: 1)
                : NSColor(srgbRed: 0x1d / 255, green: 0x1d / 255, blue: 0x22 / 255, alpha: 1)
        }
    }

    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    static func text2(for appearance: NSAppearance) -> NSColor {
        PBPreviewAppearance.text2(for: appearance)
    }

    static func text3(for appearance: NSAppearance) -> NSColor {
        PBPreviewAppearance.text3(for: appearance)
    }

    static var hover: NSColor {
        NSColor(name: nil) { appearance in
            isDark(appearance)
                ? NSColor.white.withAlphaComponent(0.055)
                : NSColor.black.withAlphaComponent(0.045)
        }
    }

    static func accentSoft(for appearance: NSAppearance) -> NSColor {
        NSColor(name: nil) { resolved in
            ThemeManager.accent.withAlphaComponent(isDark(resolved) ? 0.15 : 0.10)
        }
    }

    static func onAccent(for appearance: NSAppearance) -> NSColor {
        NSColor(name: nil) { resolved in
            isDark(resolved)
                ? NSColor(srgbRed: 0x17 / 255, green: 0x17 / 255, blue: 0x1c / 255, alpha: 1)
                : .white
        }
    }

    static func previewIcon(_ name: String, size: CGFloat = 14) -> NSImage? {
        PBPreviewIcon.image(name, size: size)
    }

    static func symbol(_ name: String, size: CGFloat = 13, weight: NSFont.Weight = .regular) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }
}

/// 助手窗口的纯色动态表面，替代材质侧栏和系统灰底。
final class AIAssistantSurface: DynamicColorView {
    init(background: NSColor?, border: NSColor? = nil, radius: CGFloat = 0) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        dynamicBackgroundColor = background
        dynamicBorderColor = border
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// 工作目录、Agent 轮次等卡片：10pt 圆角和低对比细边，不使用重阴影。
final class AIAssistantCard: DynamicColorView {
    init(subtle: Bool = false) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = AIAssistantTheme.cardRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.shadowOpacity = 0
        dynamicBackgroundColor = subtle ? AIAssistantTheme.surfaceSubtle : AIAssistantTheme.surface
        dynamicBorderColor = AIAssistantTheme.line
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// 会话行底：普通透明、悬停浅灰、选中 accent 淡底。
final class AIAssistantRowBackground: DynamicColorView {
    var isSelected = false { didSet { updateAppearance() } }
    var isHovered = false { didSet { updateAppearance() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = AIAssistantTheme.rowRadius
        layer?.cornerCurve = .continuous
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        if isSelected {
            dynamicBackgroundColor = AIAssistantTheme.accentSoft(for: effectiveAppearance)
            dynamicBorderColor = ThemeManager.accent.withDynamicAlphaComponent(0.14)
            layer?.borderWidth = 1
        } else if isHovered {
            dynamicBackgroundColor = AIAssistantTheme.hover
            dynamicBorderColor = nil
            layer?.borderWidth = 0
        } else {
            dynamicBackgroundColor = .clear
            dynamicBorderColor = nil
            layer?.borderWidth = 0
        }
    }
}

/// 空态图标底色：圆角方形 accent 淡底，而非旧的大圆环。
final class AIAssistantAccentBadge: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        updateAppearance()
        NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in self?.updateAppearance() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    func updateAppearance() {
        layer?.cornerRadius = 15
        layer?.backgroundColor = AIAssistantTheme.accentSoft(for: effectiveAppearance)
            .resolvedCGColor(for: effectiveAppearance)
        layer?.borderColor = ThemeManager.accent.withDynamicAlphaComponent(0.15)
            .resolvedCGColor(for: effectiveAppearance)
    }
}

/// 助手搜索框：白底、6pt 圆角、低对比边线；保留原生搜索菜单和焦点环。
final class AIAssistantSearchField: NSSearchField {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBezeled = false
        drawsBackground = false
        focusRingType = .exterior
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        font = .systemFont(ofSize: Typography.body)
        textColor = AIAssistantTheme.text
        (cell as? NSSearchFieldCell)?.searchButtonCell?.image =
            AIAssistantTheme.previewIcon("search", size: 12)
    }

    convenience init() { self.init(frame: .zero) }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateBorder()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    private func updateBorder() {
        layer?.backgroundColor = AIAssistantTheme.surface.resolvedCGColor(for: effectiveAppearance)
        layer?.borderColor = AIAssistantTheme.line.resolvedCGColor(for: effectiveAppearance)
    }
}

enum AIAssistantButtonTone {
    case primary
    case secondary
    case ghost
    case suggestion
}

private var assistantButtonStateKey: UInt8 = 0

/// 独立按钮状态：29pt 高、7pt 圆角；不禁用共享 NSButton 样式。
extension NSButton {
    func applyAssistantStyle(_ tone: AIAssistantButtonTone, font: NSFont? = nil) {
        let resolvedFont = font ?? .systemFont(ofSize: Typography.body, weight: .semibold)
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        bezelStyle = .inline
        wantsLayer = true
        layer?.cornerRadius = AIAssistantTheme.controlRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0

        if let state = objc_getAssociatedObject(self, &assistantButtonStateKey) as? AIAssistantButtonState {
            state.tone = tone
            state.font = resolvedFont
            state.updateMetrics()
            state.render()
        } else {
            let state = AIAssistantButtonState(button: self, tone: tone, font: resolvedFont)
            objc_setAssociatedObject(self, &assistantButtonStateKey, state,
                                      .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            state.render()
        }
    }

    func setAssistantControlHeight(_ height: CGFloat) {
        (objc_getAssociatedObject(self, &assistantButtonStateKey) as? AIAssistantButtonState)?
            .setControlHeight(height)
    }
}

private final class AIAssistantButtonState: NSObject {
    weak var button: NSButton?
    var tone: AIAssistantButtonTone
    var font: NSFont
    private var hovering = false
    private var enabledObservation: NSKeyValueObservation?
    private var titleObservation: NSKeyValueObservation?
    private var appearanceObservation: NSKeyValueObservation?
    private var themeToken: NSObjectProtocol?
    private var heightConstraint: NSLayoutConstraint?
    private var widthConstraint: NSLayoutConstraint?
    private var explicitHeight: CGFloat?

    init(button: NSButton, tone: AIAssistantButtonTone, font: NSFont) {
        self.button = button
        self.tone = tone
        self.font = font
        super.init()

        let tracking = NSTrackingArea(rect: .zero,
                                      options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways],
                                      owner: self, userInfo: nil)
        button.addTrackingArea(tracking)
        enabledObservation = button.observe(\.isEnabled, options: [.new]) { [weak self] _, _ in
            self?.render()
        }
        titleObservation = button.observe(\.title, options: [.new]) { [weak self] _, _ in
            self?.updateMetrics()
            self?.render()
        }
        appearanceObservation = button.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.render() }
        }
        themeToken = NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.updateMetrics()
            self?.render()
        }
        updateMetrics()
    }

    deinit {
        enabledObservation?.invalidate()
        titleObservation?.invalidate()
        appearanceObservation?.invalidate()
        if let themeToken { NotificationCenter.default.removeObserver(themeToken) }
    }

    // 本类是普通 NSObject 而非 NSResponder：Swift 默认会把 `mouseEntered(with:)`
    // 导出为 mouseEnteredWith:，而 NSTrackingArea 派发的是 mouseEntered:，
    // 不显式指定 ObjC 选择子会在鼠标悬停 AI 按钮时 unrecognized selector 崩溃。
    @objc(mouseEntered:)
    func mouseEntered(with event: NSEvent) {
        hovering = true
        render()
    }

    @objc(mouseExited:)
    func mouseExited(with event: NSEvent) {
        hovering = false
        render()
    }

    func setControlHeight(_ height: CGFloat) {
        explicitHeight = height
        updateMetrics()
    }

    func updateMetrics() {
        guard let button else { return }
        if explicitHeight != nil {
            // inline bezel 会把 30pt 对齐矩形外扩为 36pt，并让自定义背景铺满外扩区域。
            // 输入卡的图标按钮使用 regularSquare，保证 layer 背景与固定尺寸一致。
            button.bezelStyle = .regularSquare
        }
        if heightConstraint == nil {
            let constraint = button.heightAnchor.constraint(equalToConstant: AIAssistantTheme.controlHeight)
            constraint.priority = .defaultHigh
            constraint.isActive = true
            heightConstraint = constraint
        }
        heightConstraint?.constant = explicitHeight ?? AIAssistantTheme.controlHeight
        button.imageHugsTitle = true
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)

        if !button.title.isEmpty && button.imagePosition != .imageOnly {
            if widthConstraint == nil {
                let constraint = button.widthAnchor.constraint(greaterThanOrEqualToConstant: 0)
                constraint.priority = .defaultHigh
                constraint.isActive = true
                widthConstraint = constraint
            }
            let textWidth = button.title.size(withAttributes: [.font: font]).width
            widthConstraint?.constant = ceil(textWidth + (button.image == nil ? 24 : 34))
        }
    }

    func render() {
        guard let button else { return }
        let appearance = button.effectiveAppearance
        let dark = AIAssistantTheme.isDark(appearance)
        let enabled = button.isEnabled
        let hover = hovering && enabled

        let background: NSColor
        let foreground: NSColor
        let border: NSColor?
        switch tone {
        case .primary:
            background = hover
                ? (ThemeManager.accent.blended(withFraction: dark ? 0.16 : 0.10, of: .white)
                   ?? ThemeManager.accent)
                : ThemeManager.accent
            foreground = AIAssistantTheme.onAccent(for: appearance)
            border = nil
        case .secondary:
            background = hover ? AIAssistantTheme.surfaceSubtle : AIAssistantTheme.surface
            foreground = AIAssistantTheme.text2(for: appearance)
            border = AIAssistantTheme.line
        case .ghost:
            background = hover ? AIAssistantTheme.hover : .clear
            foreground = hover ? AIAssistantTheme.text : AIAssistantTheme.text3(for: appearance)
            border = nil
        case .suggestion:
            background = hover ? AIAssistantTheme.surface : AIAssistantTheme.surfaceSubtle
            foreground = AIAssistantTheme.text2(for: appearance)
            border = hover ? AIAssistantTheme.lineStrong : AIAssistantTheme.line
        }

        let resolvedBackground = enabled
            ? background
            : background.withDynamicAlphaComponent(tone == .ghost ? 0.55 : 0.42)
        button.layer?.backgroundColor = resolvedBackground.resolvedCGColor(for: appearance)
        button.layer?.borderColor = border?.resolvedCGColor(for: appearance)
        button.layer?.borderWidth = border == nil ? 0 : 1
        let resolvedForeground = enabled ? foreground : foreground.withDynamicAlphaComponent(0.5)
        button.contentTintColor = resolvedForeground
        button.font = font
        if !button.title.isEmpty {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byTruncatingTail
            button.attributedTitle = NSAttributedString(string: button.title, attributes: [
                .font: font,
                .foregroundColor: resolvedForeground,
                .paragraphStyle: paragraph
            ])
        }
    }
}
