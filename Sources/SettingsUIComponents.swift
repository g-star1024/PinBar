import Cocoa

/// 设置中心共享 UI 组件库（v0.9.8 视觉重设计）。
/// 设计语言：白卡 + 轻阴影、无灰描边；accent 淡底选中行；渐变图标徽章；
/// 主按钮实心、次按钮灰底、危险按钮淡红底。深浅外观与主题色自适应。
/// 铁律：优先引用 DesignTokens（Radius/Typography/Spacing）与 ThemeManager.accent。

// MARK: - 预览工作区外观

extension NSScrollView {
    /// 预览使用覆盖式滚动条，且表格自身不能再绘制一圈 bezel。
    func applyPreviewWorkspaceListChrome() {
        borderType = .noBorder
        drawsBackground = false
        backgroundColor = .clear
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        verticalScroller?.controlSize = .small
        contentView.drawsBackground = false
    }
}

final class PBPreviewSearchCell: NSSearchFieldCell {
    private var controlBounds: NSRect {
        controlView?.bounds ?? .zero
    }

    override func searchButtonRect(forBounds rect: NSRect) -> NSRect {
        let bounds = controlBounds.isEmpty ? rect : controlBounds
        return NSRect(x: 8, y: bounds.midY - 6.5, width: 13, height: 13)
    }

    override func cancelButtonRect(forBounds rect: NSRect) -> NSRect {
        let bounds = controlBounds.isEmpty ? rect : controlBounds
        return NSRect(x: bounds.maxX - 23, y: bounds.midY - 6, width: 12, height: 12)
    }

    /// 所有文本路径都以控件完整 bounds 为基准，且计算是幂等的：AppKit 可能把
    /// 已经收缩过的 title/drawing rect 再次传入，不能在 y 上反复叠加偏移。
    private func alignedTextRect(_ result: NSRect, fallback rect: NSRect) -> NSRect {
        let bounds = controlBounds.isEmpty ? rect : controlBounds
        var adjusted = result
        let x = max(bounds.minX + 29, result.minX)
        adjusted.origin.x = x
        adjusted.size.width = max(0, bounds.maxX - x - 24)
        let textFont = font ?? .systemFont(ofSize: 11.5)
        let lineHeight = ceil(textFont.ascender - textFont.descender + textFont.leading + 2)
        adjusted.origin.y = bounds.minY + floor((bounds.height - lineHeight) / 2)
        adjusted.size.height = min(lineHeight, bounds.height)
        return adjusted
    }

    override func searchTextRect(forBounds rect: NSRect) -> NSRect {
        alignedTextRect(super.searchTextRect(forBounds: rect), fallback: rect)
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        alignedTextRect(super.titleRect(forBounds: rect), fallback: rect)
    }

    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        alignedTextRect(super.drawingRect(forBounds: rect), fallback: rect)
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        super.drawInterior(withFrame: cellFrame, in: controlView)
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView,
                      editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: searchTextRect(forBounds: rect), in: controlView,
                   editor: textObj, delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView,
                         editor textObj: NSText, delegate: Any?,
                         start selStart: Int, length selLength: Int) {
        super.select(withFrame: searchTextRect(forBounds: rect), in: controlView,
                     editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }
}

final class PBPreviewSearchField: NSSearchField {
    private var previewPlaceholder: String?

    override class var cellClass: AnyClass? {
        get { PBPreviewSearchCell.self }
        set { }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configurePreviewSearch()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configurePreviewSearch()
    }

    private func configurePreviewSearch() {
        previewPlaceholder = super.placeholderString
        if !(cell is PBPreviewSearchCell) {
            cell = PBPreviewSearchCell(textCell: "")
        }
        (cell as? NSSearchFieldCell)?.searchButtonCell?.image =
            NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        isBordered = false
        isBezeled = false
        drawsBackground = false
        focusRingType = .none
        cell?.focusRingType = .none
        font = .systemFont(ofSize: 11.5)
        applyPreviewPlaceholder()
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        updateAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result {
            layer?.borderColor = ThemeManager.accent.withDynamicAlphaComponent(0.55)
                .resolvedCGColor(for: effectiveAppearance)
        }
        return result
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result { updateAppearance() }
        return result
    }

    override var font: NSFont? {
        didSet { applyPreviewPlaceholder() }
    }

    override var placeholderString: String? {
        get { previewPlaceholder ?? super.placeholderString }
        set {
            // 设置 placeholderAttributedString 后，AppKit 可能把 placeholderString
            // 回填为空；字体刷新不能从这个已被清空的 super 值重建，否则占位文字消失。
            previewPlaceholder = newValue
            super.placeholderString = newValue
            applyPreviewPlaceholder()
        }
    }

    private func applyPreviewPlaceholder() {
        let text = previewPlaceholder ?? super.placeholderString ?? ""
        let paragraph = NSMutableParagraphStyle()
        // 左边距已由 PBPreviewSearchCell.searchTextRect 统一提供，不能再叠加首行缩进。
        paragraph.firstLineHeadIndent = 0
        paragraph.lineBreakMode = .byTruncatingTail
        placeholderAttributedString = NSAttributedString(string: text, attributes: [
            .font: font ?? .systemFont(ofSize: 11.5),
            .foregroundColor: NSColor.placeholderTextColor,
            .paragraphStyle: paragraph
        ])
    }

    private func updateAppearance() {
        layer?.backgroundColor = PBPreviewAppearance.surface.resolvedCGColor(for: effectiveAppearance)
        layer?.borderColor = PBPreviewAppearance.line.resolvedCGColor(for: effectiveAppearance)
    }
}

// MARK: - 外观变化时刷新静态 CGColor

/// CALayer 的 border/background 只能保存解析后的 CGColor。控件经常在加入窗口前创建，
/// 此时 effectiveAppearance 可能与最终窗口不同；跟随 view/window 重新解析，避免浅色
/// 窗口里残留创建时的深色底。
private final class PBAppearanceRefresh: NSObject {
    weak var view: NSView?
    var handler: ((NSView) -> Void)?
    private var windowObservation: NSKeyValueObservation?
    private var appearanceObservation: NSKeyValueObservation?
    private var windowAppearanceObservation: NSKeyValueObservation?
    private weak var observedWindow: NSWindow?

    init(view: NSView, handler: @escaping (NSView) -> Void) {
        self.view = view
        self.handler = handler
        super.init()
        windowObservation = view.observe(\.window, options: [.new]) { [weak self] _, _ in
            self?.schedule()
        }
        appearanceObservation = view.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            self?.schedule()
        }
        schedule()
    }

    func schedule() {
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    private func refresh() {
        guard let view else { return }
        if observedWindow !== view.window {
            observedWindow = view.window
            windowAppearanceObservation = view.window?.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                self?.schedule()
            }
        }
        handler?(view)
    }
}

private var pbAppearanceRefreshKey: UInt8 = 0

extension NSView {
    func pb_installAppearanceRefresh(_ handler: @escaping (NSView) -> Void) {
        if let existing = objc_getAssociatedObject(self, &pbAppearanceRefreshKey) as? PBAppearanceRefresh {
            existing.handler = handler
            existing.schedule()
            return
        }
        let refresh = PBAppearanceRefresh(view: self, handler: handler)
        objc_setAssociatedObject(self, &pbAppearanceRefreshKey, refresh, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
}

enum PBWorkspaceChrome {
    static func applyFormControl(_ view: NSView) {
        guard view is NSTextField || view is NSPopUpButton else { return }
        if let field = view as? NSTextField, !(field is NSSearchField) {
            PBTextFieldCellGeometry.install(on: field)
        }
        if let popup = view as? NSPopUpButton {
            popup.isBordered = false
            popup.cell?.isBordered = false
        }
        view.wantsLayer = true
        view.layer?.cornerRadius = 6
        view.layer?.cornerCurve = .continuous
        view.layer?.borderWidth = 1
        if let field = view as? NSTextField, !(field is NSSearchField) {
            field.isBezeled = false
            field.isBordered = false
            field.drawsBackground = false
            field.focusRingType = .none
            field.cell?.focusRingType = .none
            field.backgroundColor = PBPreviewAppearance.surface
        }
        view.pb_installAppearanceRefresh { refreshedView in
            refreshedView.layer?.borderColor = PBPreviewAppearance.line
                .resolvedCGColor(for: refreshedView.effectiveAppearance)
            refreshedView.layer?.backgroundColor = PBPreviewAppearance.surface
                .resolvedCGColor(for: refreshedView.effectiveAppearance)
        }
    }

    static func apply(to workspace: DynamicColorView) {
        workspace.dynamicBackgroundColor = PBPreviewAppearance.surface
        workspace.dynamicBorderColor = PBPreviewAppearance.line
        workspace.layer?.borderWidth = 1
        workspace.layer?.cornerRadius = 10
        workspace.layer?.cornerCurve = .continuous
        workspace.layer?.masksToBounds = true
    }

    static func applyMaster(to view: DynamicColorView) {
        view.dynamicBackgroundColor = PBPreviewAppearance.surfaceSubtle
    }

    static func applyDetail(to view: DynamicColorView) {
        view.dynamicBackgroundColor = PBPreviewAppearance.surface
    }

    static func makeSeparator() -> DynamicColorView {
        let view = DynamicColorView()
        view.dynamicBackgroundColor = PBPreviewAppearance.line
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }
}

// MARK: - 卡片容器

/// 设置分栏的 flipped 宿主视图：settings 窗口的内容宿主是 flipped 文档视图，
/// 分栏根视图必须同为 flipped，否则内部「top 锚定」在视觉上会上下镜像。
final class FlippedPaneView: NSView {
    override var isFlipped: Bool { true }
}

/// 分组卡片：浅色近白卡底、12pt 圆角与轻阴影；不再使用灰色描边。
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
        layer?.cornerRadius = Radius.settingsCard
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.06
        layer?.shadowRadius = 5
        layer?.shadowOffset = CGSize(width: 0, height: -1)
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

    /// 浅色下使用近白卡底，深色下使用微亮面板；层次由阴影而非灰边框建立。
    private func applyTheme() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        dynamicBackgroundColor = isDark
            ? NSColor.white.withAlphaComponent(0.075)
            : NSColor.white.withAlphaComponent(0.92)
        dynamicBorderColor = nil
        layer?.shadowOpacity = isDark ? 0.16 : 0.06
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

        iconTile.isHidden = true
        iconTile.translatesAutoresizingMaskIntoConstraints = false
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: Typography.settingsPageTitle, weight: .bold)
        titleLabel.textColor = .labelColor
        titleLabel.setContentHuggingPriority(.required, for: .vertical)
        titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        subtitleLabel.font = .systemFont(ofSize: 11.5)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.setContentHuggingPriority(.required, for: .vertical)
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 4
        textStack.distribution = .fill   // 明确填充分布：防止 gravityArea 在被拉高时顶部堆叠
        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(subtitleLabel)
        textStack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(textStack)

        NSLayoutConstraint.activate([
            textStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            textStack.topAnchor.constraint(equalTo: topAnchor, constant: 22),
            textStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -17),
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
            v.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        return v
    }

    func setAndRender(icon: String, title: String, subtitle: String) {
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

private var settingsButtonWidthKey: UInt8 = 0
private var settingsButtonHeightKey: UInt8 = 0

enum PBTextFieldCellGeometry {
    static func install(on field: NSTextField) {
        guard let old = field.cell as? NSTextFieldCell,
              !(old is PBVerticallyCenteredTextFieldCell),
              !(old is PBVerticallyCenteredSecureTextFieldCell) else { return }
        let cell: NSTextFieldCell
        if let oldSecure = old as? NSSecureTextFieldCell {
            let secure = PBVerticallyCenteredSecureTextFieldCell(textCell: field.stringValue)
            secure.echosBullets = oldSecure.echosBullets
            cell = secure
        } else {
            cell = PBVerticallyCenteredTextFieldCell(textCell: field.stringValue)
        }
        copySettings(from: old, to: cell, field: field)
        field.cell = cell
    }

    private static func copySettings(from old: NSTextFieldCell,
                                     to cell: NSTextFieldCell,
                                     field: NSTextField) {
        cell.font = old.font
        cell.textColor = old.textColor
        cell.backgroundColor = old.backgroundColor
        cell.alignment = old.alignment
        cell.isBordered = old.isBordered
        cell.isBezeled = old.isBezeled
        cell.bezelStyle = old.bezelStyle
        cell.drawsBackground = old.drawsBackground
        cell.focusRingType = old.focusRingType
        cell.isEditable = old.isEditable
        cell.isSelectable = old.isSelectable
        cell.isScrollable = old.isScrollable
        cell.wraps = old.wraps
        cell.lineBreakMode = old.lineBreakMode
        cell.truncatesLastVisibleLine = old.truncatesLastVisibleLine
        cell.usesSingleLineMode = old.usesSingleLineMode
        cell.controlSize = old.controlSize
        cell.formatter = old.formatter
        cell.baseWritingDirection = old.baseWritingDirection
        // AppKit 的 NSTextFieldCell 默认 wraps=true；居中计算若据此跳过，
        // 所有普通输入框都会退回系统顶部布局。install 只用于单行输入字段。
        cell.wraps = false
        cell.usesSingleLineMode = true
        cell.isScrollable = true
        cell.target = field.target
        cell.action = field.action
        cell.tag = old.tag
        if let placeholder = old.placeholderAttributedString {
            cell.placeholderAttributedString = placeholder
        } else {
            cell.placeholderString = old.placeholderString
        }
    }

    static func centeredRect(for rect: NSRect, font: NSFont?, wraps: Bool,
                             fallback: NSRect) -> NSRect {
        guard !wraps else { return fallback }
        let textFont = font ?? .systemFont(ofSize: NSFont.systemFontSize)
        let lineHeight = ceil(textFont.ascender - textFont.descender + textFont.leading + 2)
        var result = fallback
        result.origin.y = floor((rect.height - lineHeight) / 2)
        result.size.height = lineHeight
        return result
    }
}

/// 单行输入框在固定高度容器中默认从顶部绘制。统一让标题矩形垂直居中，
/// 并让开始编辑后的 field editor 使用同一个矩形，避免点击时文字跳动。
final class PBVerticallyCenteredTextFieldCell: NSTextFieldCell {
    override func titleRect(forBounds rect: NSRect) -> NSRect {
        PBTextFieldCellGeometry.centeredRect(
            for: rect, font: font, wraps: wraps,
            fallback: super.titleRect(forBounds: rect))
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        super.drawInterior(withFrame: titleRect(forBounds: cellFrame), in: controlView)
    }

    override func select(withFrame rect: NSRect,
                         in controlView: NSView,
                         editor textObj: NSText,
                         delegate: Any?,
                         start selStart: Int,
                         length selLength: Int) {
        super.select(withFrame: titleRect(forBounds: rect), in: controlView,
                     editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }
}

/// 安全输入必须继续使用 NSSecureTextFieldCell，不能替换成普通 NSTextFieldCell。
final class PBVerticallyCenteredSecureTextFieldCell: NSSecureTextFieldCell {
    override func titleRect(forBounds rect: NSRect) -> NSRect {
        PBTextFieldCellGeometry.centeredRect(
            for: rect, font: font, wraps: wraps,
            fallback: super.titleRect(forBounds: rect))
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        super.drawInterior(withFrame: titleRect(forBounds: cellFrame), in: controlView)
    }

    override func select(withFrame rect: NSRect,
                         in controlView: NSView,
                         editor textObj: NSText,
                         delegate: Any?,
                         start selStart: Int,
                         length selLength: Int) {
        super.select(withFrame: titleRect(forBounds: rect), in: controlView,
                     editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }
}

/// 图标与文字作为一个整体居中，避免 AppKit 默认把图标贴在按钮一侧、标题单独居中。
final class PBSettingsButtonCell: NSButtonCell {
    private var horizontalPadding: CGFloat { image == nil || title.isEmpty ? 14 : 14 }
    private let iconTextSpacing: CGFloat = 6

    private var titleWidth: CGFloat {
        // 不要读取 attributedTitle：它在部分 AppKit 版本会回调 titleRect(forBounds:)，形成递归。
        let attributes: [NSAttributedString.Key: Any] = [.font: font ?? .systemFont(ofSize: 11.5)]
        return ceil((title as NSString).size(withAttributes: attributes).width)
    }

    private var groupWidth: CGFloat {
        let imageWidth = image?.size.width ?? 0
        if titleWidth <= 0, imageWidth > 0 {
            return max(30, ceil(imageWidth + 12))
        }
        let spacing = imageWidth > 0 && titleWidth > 0 ? iconTextSpacing : 0
        return ceil(titleWidth + imageWidth + spacing + horizontalPadding * 2)
    }

    override var cellSize: NSSize {
        NSSize(width: groupWidth, height: 28)
    }

    override func cellSize(forBounds rect: NSRect) -> NSSize {
        cellSize
    }

    private func groupRects(for bounds: NSRect) -> (image: NSRect, title: NSRect) {
        let imageSize = image?.size ?? .zero
        let titleFont = font ?? .systemFont(ofSize: 11.5)
        let titleSize = NSSize(width: titleWidth,
                               height: ceil(titleFont.ascender - titleFont.descender + titleFont.leading))
        let spacing = imageSize.width > 0 && titleSize.width > 0 ? iconTextSpacing : 0
        let totalWidth = titleSize.width + imageSize.width + spacing
        let startX = floor(bounds.midX - totalWidth / 2)
        let imageFirst = imagePosition != .imageTrailing && imagePosition != .imageRight
        let imageX = imageFirst ? startX : startX + titleSize.width + spacing
        let titleX = imageFirst ? startX + imageSize.width + spacing : startX
        let imageRect = NSRect(x: imageX,
                               y: floor(bounds.midY - imageSize.height / 2),
                               width: imageSize.width,
                               height: imageSize.height)
        let titleRect = NSRect(x: titleX,
                               y: floor(bounds.midY - titleSize.height / 2),
                               width: titleSize.width,
                               height: titleSize.height)
        return (imageRect, titleRect)
    }

    override func imageRect(forBounds rect: NSRect) -> NSRect {
        guard image != nil else { return super.imageRect(forBounds: rect) }
        if imagePosition == .imageOnly || title.isEmpty {
            let size = image?.size ?? .zero
            return NSRect(x: floor(rect.midX - size.width / 2),
                          y: floor(rect.midY - size.height / 2),
                          width: size.width, height: size.height)
        }
        return groupRects(for: rect).image
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        guard !title.isEmpty else { return .zero }
        if image == nil || imagePosition == .imageOnly {
            var result = super.titleRect(forBounds: rect)
            result.origin.x = horizontalPadding
            result.size.width = max(0, rect.width - horizontalPadding * 2)
            return result
        }
        return groupRects(for: rect).title
    }
}
private var settingsButtonStateKey: UInt8 = 0

private enum SettingsButtonTone {
    case primary, subtle, danger
}

/// 统一管理胶囊按钮的主题、悬停与禁用态；状态对象通过 associated object 跟随按钮。
private final class SettingsButtonState: NSObject {
    weak var button: NSButton?
    var tone: SettingsButtonTone
    var font: NSFont
    var hovering = false
    private var themeTokens: [NSObjectProtocol] = []
    private var enabledObservation: NSKeyValueObservation?
    private var titleObservation: NSKeyValueObservation?
    private var frameObservation: NSKeyValueObservation?
    private var isRendering = false

    init(button: NSButton, tone: SettingsButtonTone, font: NSFont) {
        self.button = button
        self.tone = tone
        self.font = font
        super.init()

        let tracking = NSTrackingArea(
            rect: .zero,
            options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil)
        button.addTrackingArea(tracking)

        themeTokens.append(NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in self?.render() })
        button.pb_installAppearanceRefresh { [weak self] _ in self?.render() }
        enabledObservation = button.observe(\.isEnabled, options: [.new]) { [weak self] _, _ in
            self?.render()
        }
        titleObservation = button.observe(\.title, options: [.new]) { [weak self] _, _ in
            guard let self, let button = self.button else { return }
            button.applySettingsMetrics()
            self.render()
        }
        frameObservation = button.observe(\.frame, options: [.new]) { [weak button] _, _ in
            guard let button, button.bounds.height > 0 else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            button.layer?.cornerRadius = SettingsMetrics.buttonRadius
            CATransaction.commit()
        }
    }

    deinit {
        themeTokens.forEach { NotificationCenter.default.removeObserver($0) }
        enabledObservation?.invalidate()
        titleObservation?.invalidate()
        frameObservation?.invalidate()
    }

    @objc private func mouseEntered(with event: NSEvent) {
        hovering = true
        render()
    }

    @objc private func mouseExited(with event: NSEvent) {
        hovering = false
        render()
    }

    func render() {
        guard let button, !isRendering else { return }
        isRendering = true
        defer { isRendering = false }
        let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let enabled = button.isEnabled
        let emphasizedHover = hovering && enabled

        let background: NSColor
        let foreground: NSColor
        switch tone {
        case .primary:
            let accent = ThemeManager.accent
            background = emphasizedHover
                ? (accent.blended(withFraction: dark ? 0.16 : 0.10, of: .white) ?? accent)
                : accent
            foreground = dark ? NSColor(white: 0.09, alpha: 1) : .white
            button.layer?.shadowOpacity = 0
        case .subtle:
            background = emphasizedHover
                ? PBPreviewAppearance.surfaceSubtle
                : PBPreviewAppearance.surface
            foreground = PBPreviewAppearance.text2(for: button.effectiveAppearance)
            button.layer?.borderWidth = 1
            button.layer?.borderColor = PBPreviewAppearance.line
                .resolvedCGColor(for: button.effectiveAppearance)
            button.layer?.shadowOpacity = 0
        case .danger:
            background = NSColor.systemRed.withAlphaComponent(
                dark ? (emphasizedHover ? 0.22 : 0.16) : (emphasizedHover ? 0.16 : 0.10))
            foreground = .systemRed
            button.layer?.shadowOpacity = 0
        }

        let resolvedBackground = enabled ? background : background.withDynamicAlphaComponent(0.42)
        button.layer?.backgroundColor = resolvedBackground
            .resolvedCGColor(for: button.effectiveAppearance)
        let textColor = enabled ? foreground : foreground.withDynamicAlphaComponent(0.55)
        button.contentTintColor = textColor
        button.font = font
        if !button.title.isEmpty {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            button.attributedTitle = NSAttributedString(string: button.title, attributes: [
                .font: font,
                .foregroundColor: textColor,
                .paragraphStyle: paragraph
            ])
        }
    }
}

extension NSButton {
    /// AppKit 的无边框文字按钮几乎没有左右留白；按当前标题补 14pt/侧。
    /// 高度使用 750 优先级：AI 输入区等已有的 22/26/30pt 显式约束仍可覆盖。
    fileprivate func applySettingsMetrics() {
        translatesAutoresizingMaskIntoConstraints = false
        if !(cell is PBSettingsButtonCell) {
            let cell = PBSettingsButtonCell(textCell: title)
            cell.isBordered = false
            // 保留可见键盘焦点环；按钮自绘背景不等于不需要焦点指示。
            cell.focusRingType = .default
            cell.imagePosition = imagePosition
            cell.font = font
            cell.image = image
            cell.alternateImage = alternateImage
            cell.keyEquivalent = keyEquivalent
            cell.keyEquivalentModifierMask = keyEquivalentModifierMask
            cell.target = target
            cell.action = action
            cell.tag = tag
            self.cell = cell
        }
        if let cell = cell as? PBSettingsButtonCell {
            cell.imagePosition = imagePosition
            cell.font = font
        }

        if !title.isEmpty || image != nil {
            let width: NSLayoutConstraint
            if let existing = objc_getAssociatedObject(self, &settingsButtonWidthKey) as? NSLayoutConstraint {
                width = existing
            } else {
                width = widthAnchor.constraint(greaterThanOrEqualToConstant: 44)
                width.isActive = true
                objc_setAssociatedObject(self, &settingsButtonWidthKey, width,
                                         .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            }
            // 只设最小点击宽度；真正宽度由包含图文和内边距的 intrinsicContentSize 决定。
            // 不能按当前标题写死 >= 宽度，否则按钮改短标题后仍保留旧宽度。
            width.constant = imagePosition == .imageOnly ? 30 : 44
            setContentHuggingPriority(.required, for: .horizontal)
            setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        let height: NSLayoutConstraint
        if let existing = objc_getAssociatedObject(self, &settingsButtonHeightKey) as? NSLayoutConstraint {
            height = existing
        } else {
            height = heightAnchor.constraint(equalToConstant: SettingsMetrics.buttonHeight)
            height.priority = .defaultHigh
            height.isActive = true
            objc_setAssociatedObject(self, &settingsButtonHeightKey, height,
                                     .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        height.constant = SettingsMetrics.buttonHeight
    }

    fileprivate func installSettingsButtonStyle(tone: SettingsButtonTone, font: NSFont) {
        wantsLayer = true
        isBordered = false
        layer?.cornerRadius = SettingsMetrics.buttonRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0
        self.font = font
        applySettingsMetrics()

        if let state = objc_getAssociatedObject(self, &settingsButtonStateKey) as? SettingsButtonState {
            state.tone = tone
            state.font = font
            state.render()
        } else {
            let state = SettingsButtonState(button: self, tone: tone, font: font)
            objc_setAssociatedObject(self, &settingsButtonStateKey, state,
                                     .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            state.render()
        }
    }

    /// 主操作：accent 填充、白色文字与完整胶囊外形。
    func applyPrimaryStyle(font: NSFont? = nil) {
        installSettingsButtonStyle(
            tone: .primary,
            font: font ?? .systemFont(ofSize: 11.5, weight: .semibold))
    }

    /// 次级操作：浅灰／深灰底胶囊，无描边。
    func applySubtleStyle(font: NSFont? = nil) {
        installSettingsButtonStyle(
            tone: .subtle,
            font: font ?? .systemFont(ofSize: 11.5, weight: .semibold))
    }

    /// 危险操作：淡红底红字胶囊；禁用时自动降低视觉权重。
    func applyDangerStyle(font: NSFont? = nil) {
        installSettingsButtonStyle(
            tone: .danger,
            font: font ?? .systemFont(ofSize: 11.5, weight: .semibold))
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

// MARK: - 数据行 / 图标 / 徽章

/// 列表行底：普通态为浅灰，选中态为 accent 10% 淡底 + 细边。
/// 作为 NSTableCellView 的子视图铺满行内容区，避开系统 sourceList 选中蓝底。
final class SettingsRowBackground: DynamicColorView {
    var isRowSelected = false { didSet { applyTheme() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Radius.settingsRow
        layer?.cornerCurve = .continuous
        applyTheme()
        NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in self?.applyTheme() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 背景只负责绘制；点击穿透给 NSTableView，避免整行无法选中。
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    private func applyTheme() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if isRowSelected {
            dynamicBackgroundColor = ThemeManager.accent.withDynamicAlphaComponent(dark ? 0.15 : 0.10)
            dynamicBorderColor = ThemeManager.accent.withDynamicAlphaComponent(0.14)
        } else {
            dynamicBackgroundColor = .clear
            dynamicBorderColor = nil
        }
        layer?.borderWidth = isRowSelected ? 1 : 0
    }
}

/// 渐变首字符图标。颜色由稳定 key 决定，同一服务/脚本重复打开不跳色。
final class SettingsGradientIcon: NSView {
    private let label = NSTextField(labelWithString: "")
    private let gradient = CAGradientLayer()

    init(size: CGFloat = 34, cornerRadius: CGFloat = 9) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        gradient.startPoint = CGPoint(x: 0, y: 1)
        gradient.endPoint = CGPoint(x: 1, y: 0)
        gradient.frame = CGRect(x: 0, y: 0, width: size, height: size)
        layer?.insertSublayer(gradient, at: 0)

        label.font = .systemFont(ofSize: size > 30 ? 14 : 12, weight: .bold)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(title: String, key: String, symbol: String? = nil) {
        label.stringValue = SiteMonogram.letter(for: title)
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let attachment = NSTextAttachment()
            attachment.image = image.withSymbolConfiguration(
                .init(pointSize: bounds.width > 30 ? 15 : 12, weight: .semibold))
            let attributed = NSMutableAttributedString(attachment: attachment)
            attributed.addAttribute(.foregroundColor, value: NSColor.white,
                                     range: NSRange(location: 0, length: attributed.length))
            label.attributedStringValue = attributed
        }
        let base = SiteMonogram.color(for: key.isEmpty ? title : key)
        gradient.colors = [NSColor.clear.cgColor, NSColor.clear.cgColor]
        layer?.backgroundColor = base.withDynamicAlphaComponent(0.13).resolvedCGColor(for: effectiveAppearance)
        label.textColor = base.blended(withFraction: 0.18, of: .black) ?? base
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let configured = image.withSymbolConfiguration(
                .init(pointSize: bounds.width > 30 ? 15 : 12, weight: .medium))
            let attachment = NSTextAttachment()
            attachment.image = configured
            let attributed = NSMutableAttributedString(attachment: attachment)
            let foreground = base.blended(withFraction: 0.12, of: .black) ?? base
            attributed.addAttribute(.foregroundColor, value: foreground,
                                     range: NSRange(location: 0, length: attributed.length))
            label.attributedStringValue = attributed
        }
    }
}

/// 小徽章：accent 淡底或中性灰底。
final class SettingsBadge: NSTextField {
    enum Tone { case accent, neutral, warning }

    private var tone: Tone = .accent

    init(text: String, tone: Tone = .accent, compact: Bool = false) {
        super.init(frame: .zero)
        stringValue = text
        font = .systemFont(ofSize: compact ? 9.5 : 10, weight: .medium)
        alignment = .center
        isBezeled = false
        drawsBackground = false
        isEditable = false
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        heightAnchor.constraint(equalToConstant: compact ? 16 : 17).isActive = true
        widthAnchor.constraint(greaterThanOrEqualToConstant: compact ? 18 : 30).isActive = true
        apply(tone: tone)
        NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in self?.apply(tone: tone) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func apply(tone: Tone) {
        self.tone = tone
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        switch tone {
        case .accent:
            layer?.backgroundColor = ThemeManager.accent
                .withDynamicAlphaComponent(dark ? 0.20 : 0.10).resolvedCGColor(for: effectiveAppearance)
            textColor = ThemeManager.accent
        case .neutral:
            layer?.backgroundColor = NSColor.labelColor
                .withDynamicAlphaComponent(dark ? 0.12 : 0.06).resolvedCGColor(for: effectiveAppearance)
            textColor = .secondaryLabelColor
        case .warning:
            layer?.backgroundColor = NSColor.systemOrange
                .withDynamicAlphaComponent(dark ? 0.20 : 0.11).resolvedCGColor(for: effectiveAppearance)
            textColor = .systemOrange
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        apply(tone: tone)
    }
}

/// 输入卡底部灰底胶囊按钮。macOS 的 NSButton 没有 contentEdgeInsets，
/// 因此通过 intrinsicContentSize 增加左右内边距。
final class SettingsPillButton: NSButton {
    var horizontalPadding: CGFloat = 10 { didSet { invalidateIntrinsicContentSize() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        bezelStyle = .inline
        wantsLayer = true
        layer?.cornerRadius = Radius.settingsButton
        layer?.cornerCurve = .continuous
        font = Typography.caption()
        contentTintColor = .secondaryLabelColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var title: String {
        didSet { invalidateIntrinsicContentSize() }
    }

    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        size.width += horizontalPadding * 2
        size.height = max(size.height, 24)
        return size
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = NSColor.labelColor.withDynamicAlphaComponent(0.055)
            .resolvedCGColor(for: effectiveAppearance)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        layer?.backgroundColor = NSColor.labelColor.withDynamicAlphaComponent(0.055)
            .resolvedCGColor(for: effectiveAppearance)
    }
}

/// 灰底滑块分段控件：白色选中块 + accent 选中文字，用于 JS/CSS 与对话/Agent。
final class SettingsSegmentedControl: DynamicColorView {
    private let stack = NSStackView()
    private let selectionView = DynamicColorView()
    private var buttons: [NSButton] = []
    private var selectionConstraints: [NSLayoutConstraint] = []
    private(set) var selectedIndex: Int
    var onChange: ((Int) -> Void)?
    var isEnabled = true {
        didSet { buttons.forEach { $0.isEnabled = isEnabled } }
    }

    init(items: [String], selectedIndex: Int = 0, assistantMetrics: Bool = false) {
        self.selectedIndex = selectedIndex
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        dynamicBackgroundColor = NSColor.labelColor.withDynamicAlphaComponent(0.075)

        selectionView.layer?.cornerRadius = 6
        selectionView.layer?.cornerCurve = .continuous
        selectionView.layer?.shadowColor = NSColor.black.cgColor
        selectionView.layer?.shadowOpacity = 0.10
        selectionView.layer?.shadowRadius = 2
        selectionView.layer?.shadowOffset = CGSize(width: 0, height: -0.5)
        selectionView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(selectionView)

        stack.orientation = .horizontal
        stack.spacing = assistantMetrics ? 1 : 2
        // 助手分段按文字+18pt 水平内边距拥抱内容；设置页代码切换仍保持等宽。
        stack.distribution = assistantMetrics ? .gravityAreas : .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: assistantMetrics ? 3 : 3),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            heightAnchor.constraint(equalToConstant: assistantMetrics ? 32 : 30)
        ])

        for (index, title) in items.enumerated() {
            let button = NSButton(title: title, target: self, action: #selector(segmentClicked(_:)))
            button.isBordered = false
            button.bezelStyle = .inline
            button.tag = index
            button.font = .systemFont(ofSize: assistantMetrics ? 11 : Typography.caption + 0.5,
                                       weight: assistantMetrics ? .medium : .semibold)
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: assistantMetrics ? 58 : 64).isActive = true
            if assistantMetrics {
                button.heightAnchor.constraint(equalToConstant: 26).isActive = true
                button.setContentHuggingPriority(.required, for: .horizontal)
            }
            stack.addArrangedSubview(button)
            buttons.append(button)
        }
        select(index: selectedIndex, notify: false, animated: false)
        NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in self?.select(index: self?.selectedIndex ?? 0) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func segmentClicked(_ sender: NSButton) {
        select(index: sender.tag, notify: true, animated: true)
    }

    func select(index: Int, notify: Bool = false, animated: Bool = false) {
        guard buttons.indices.contains(index) else { return }
        selectedIndex = index
        for (i, button) in buttons.enumerated() {
            button.contentTintColor = i == index ? ThemeManager.accent : .secondaryLabelColor
            button.attributedTitle = NSAttributedString(
                string: button.title,
                attributes: [
                    .foregroundColor: i == index ? ThemeManager.accent : NSColor.secondaryLabelColor,
                    .font: button.font as Any
                ])
        }
        NSLayoutConstraint.deactivate(selectionConstraints)
        let selected = buttons[index]
        selectionConstraints = [
            selectionView.leadingAnchor.constraint(equalTo: selected.leadingAnchor),
            selectionView.trailingAnchor.constraint(equalTo: selected.trailingAnchor),
            selectionView.topAnchor.constraint(equalTo: selected.topAnchor),
            selectionView.bottomAnchor.constraint(equalTo: selected.bottomAnchor)
        ]
        NSLayoutConstraint.activate(selectionConstraints)
        selectionView.dynamicBackgroundColor = NSColor.white.withDynamicAlphaComponent(
            effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 0.20 : 0.97)
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.allowsImplicitAnimation = true
                layoutSubtreeIfNeeded()
            }
        }
        if notify { onChange?(index) }
    }
}

/// 行内状态色点。
final class SettingsStatusDot: NSView {
    enum State { case connected, warning, disabled }

    private var state: State = .disabled

    init(state: State) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 3.5
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 7).isActive = true
        heightAnchor.constraint(equalToConstant: 7).isActive = true
        update(state: state)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(state: State) {
        self.state = state
        let color: NSColor
        switch state {
        case .connected: color = .systemGreen
        case .warning: color = .systemOrange
        case .disabled: color = .systemGray
        }
        layer?.backgroundColor = color.resolvedCGColor(for: effectiveAppearance)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        update(state: state)
    }
}
