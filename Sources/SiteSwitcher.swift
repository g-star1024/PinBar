import Cocoa

/// 站点切换组件集：
/// - SiteMonogram：徽章工厂（真实 favicon 优先，字母徽章兜底 · 蓝图 W4）
/// - HomeGridView：首页站点网格（对标 MenubarX 主页图标墙）

// MARK: - 字母徽章

enum SiteMonogram {

    /// 品牌识别色板：属于内容数据（站点识别色），非主题色，不随深浅色变化（铁律 5.2 例外：数据色）
    static let palette: [NSColor] = [
        NSColor(srgbRed: 0.36, green: 0.30, blue: 0.92, alpha: 1),  // indigo
        NSColor(srgbRed: 0.06, green: 0.72, blue: 0.89, alpha: 1),  // cyan
        NSColor(srgbRed: 0.95, green: 0.45, blue: 0.30, alpha: 1),  // coral
        NSColor(srgbRed: 0.16, green: 0.66, blue: 0.42, alpha: 1),  // green
        NSColor(srgbRed: 0.90, green: 0.30, blue: 0.42, alpha: 1),  // rose
        NSColor(srgbRed: 0.55, green: 0.45, blue: 0.88, alpha: 1),  // violet
        NSColor(srgbRed: 0.95, green: 0.68, blue: 0.20, alpha: 1),  // amber
        NSColor(srgbRed: 0.22, green: 0.55, blue: 0.85, alpha: 1),  // blue
        NSColor(srgbRed: 0.42, green: 0.72, blue: 0.40, alpha: 1),  // sage
        NSColor(srgbRed: 0.62, green: 0.36, blue: 0.80, alpha: 1)   // purple
    ]

    static func color(for key: String) -> NSColor {
        var hash = 5381
        for byte in key.utf8 {
            hash = (hash &* 33 &+ Int(byte)) & 0x7FFFFFFF
        }
        return palette[hash % palette.count]
    }

    static func letter(for title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.first.map { String($0).uppercased() } ?? "?"
    }

    /// 生成圆形徽章：字母徽章打底，真实 favicon 加载后淡入覆盖（蓝图 W4）
    static func badge(title: String, key: String,
                      diameter: CGFloat, fontSize: CGFloat,
                      customIconData: Data? = nil) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = color(for: key).withAlphaComponent(0.92).cgColor
        container.layer?.cornerRadius = diameter / 2
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true

        let label = NSTextField(labelWithString: letter(for: title))
        label.font = .systemFont(ofSize: fontSize, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)

        let faviconView = NSImageView()
        faviconView.imageScaling = .scaleProportionallyUpOrDown
        faviconView.isHidden = true
        faviconView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(faviconView)

        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: diameter),
            container.heightAnchor.constraint(equalToConstant: diameter),
            label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            faviconView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            faviconView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            faviconView.topAnchor.constraint(equalTo: container.topAnchor),
            faviconView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        func show(_ image: NSImage, animated: Bool) {
            container.layer?.backgroundColor = NSColor.white.cgColor
            faviconView.image = image
            faviconView.isHidden = false
            guard animated else { return }
            faviconView.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.fast
                context.timingFunction = Motion.easeOut
                faviconView.animator().alphaValue = 1
            }
        }

        if let customIconData, let image = NSImage(data: customIconData) {
            show(image, animated: false)
        } else {
            FaviconCache.shared.load(for: key) { [weak container, weak faviconView] image in
                guard let image, container != nil, let faviconView else { return }
                show(image, animated: true)
            }
        }
        return container
    }
}

// MARK: - 点击闭包控件（hover 淡入 / press 缩放 · 蓝图 T6）
// 非约束：TabCell 继承并覆盖鼠标事件，因此类不能 final

class ClosureControl: NSControl {

    var onTap: (() -> Void)?
    /// hover 状态回调（用于徽章放大等联动动画）
    var onHoverChange: ((Bool) -> Void)?
    /// 是否绘制 hover 圆角底
    var hoverBackground = true
    /// 按压缩放比例
    var pressScale: CGFloat = 0.97

    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        if hoverBackground {
            animateLayer { [weak self] in
                self?.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            }
        }
        onHoverChange?(true)
        super.mouseEntered(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        if hoverBackground {
            animateLayer { [weak self] in
                self?.layer?.backgroundColor = NSColor.clear.cgColor
            }
        }
        onHoverChange?(false)
        super.mouseExited(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let scale = pressScale
        animateLayer { [weak self] in
            self?.layer?.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.fast) { [weak self] in
            self?.animateLayer { [weak self] in
                self?.layer?.setAffineTransform(.identity)
            }
        }
        super.mouseDown(with: event)
    }

    /// 点击在 mouseUp 触发（标准体验），子类可在拖拽时抑制
    override func mouseUp(with event: NSEvent) {
        onTap?()
        super.mouseUp(with: event)
    }

    private func animateLayer(_ change: @escaping () -> Void) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(Motion.fast)
        CATransaction.setAnimationTimingFunction(Motion.easeOut)
        change()
        CATransaction.commit()
    }
}

// MARK: - 首页站点网格（v0.3.0 重构：可滚动 + 分区 + 自定义置顶）

final class HomeGridView: NSVisualEffectView {

    /// 点击任意站点 tile（自定义 / 内置统一回传 URL）
    var onSelectURL: ((String) -> Void)?
    /// 点击「+ 添加」自定义 tile
    var onAddCustom: (() -> Void)?
    /// 自定义 tile 右键菜单（打开 / 钉菜单栏 / 编辑 / 删除）
    var tileMenuProvider: ((Bookmark) -> NSMenu?)?
    /// 内置 tile 右键菜单（打开 / 钉菜单栏 / 加入自定义）
    var builtinMenuProvider: ((NavSite) -> NSMenu?)?

    private let scroll = NSScrollView()
    private let column = NSStackView()
    private var gridColumnCount = 4
    private var pendingColumnCount: Int?
    private var expandedCategoryIDs = Set(Preferences.expandedNavCategories)
    private var categoryTiles: [String: [NSView]] = [:]
    private var categoryGrids: [String: NSStackView] = [:]
    private var categoryChevrons: [String: NSImageView] = [:]
    private var categoryToggleLabels: [String: NSTextField] = [:]
    private var categoryHeaders: [String: ClosureControl] = [:]
    private let backgroundView = NSView()
    private let backgroundShade = NSView()
    private var homeLabelColor = NSColor.secondaryLabelColor
    private var homeTertiaryColor = NSColor.tertiaryLabelColor
    private(set) var hasCustomBackground = false
    private(set) var customBackgroundColor: NSColor?
    private(set) var customBackgroundImage: NSImage?
    private(set) var usesLightContent = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Intel 稳定档降级纯色，去除 withinWindow 模糊（蓝图 §05）
        material = Perf.tier == .performance ? .underWindowBackground : .windowBackground
        blendingMode = .withinWindow
        state = .active

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.verticalScroller?.controlSize = .small
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)

        for background in [backgroundView, backgroundShade] {
            background.wantsLayer = true
            background.translatesAutoresizingMaskIntoConstraints = false
            background.isHidden = true
            addSubview(background, positioned: .below, relativeTo: scroll)
        }
        backgroundView.layer?.contentsGravity = .resizeAspectFill
        backgroundView.layer?.masksToBounds = true

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = container

        column.orientation = .vertical
        column.spacing = 12
        column.alignment = .leading
        column.detachesHiddenViews = true
        column.edgeInsets = NSEdgeInsets(top: 16, left: 14, bottom: 28, right: 14)
        column.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(column)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),

            backgroundView.topAnchor.constraint(equalTo: topAnchor),
            backgroundView.leadingAnchor.constraint(equalTo: leadingAnchor),
            backgroundView.trailingAnchor.constraint(equalTo: trailingAnchor),
            backgroundView.bottomAnchor.constraint(equalTo: bottomAnchor),
            backgroundShade.topAnchor.constraint(equalTo: topAnchor),
            backgroundShade.leadingAnchor.constraint(equalTo: leadingAnchor),
            backgroundShade.trailingAnchor.constraint(equalTo: trailingAnchor),
            backgroundShade.bottomAnchor.constraint(equalTo: bottomAnchor),

            column.topAnchor.constraint(equalTo: container.topAnchor),
            column.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            column.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            column.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        let columns = responsiveColumnCount(width: bounds.width)
        // 不能在 -layout 中增删 arrangedSubviews，否则会触发布局递归。
        guard columns != gridColumnCount, pendingColumnCount == nil else { return }
        pendingColumnCount = columns
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingColumnCount = nil
            let latestColumns = self.responsiveColumnCount(width: self.bounds.width)
            guard self.bounds.width > 0, latestColumns != self.gridColumnCount else { return }

            let oldDocumentHeight = self.scroll.documentView?.frame.height ?? 0
            let topOffset = max(
                0,
                oldDocumentHeight - self.scroll.contentView.bounds.origin.y
                    - self.scroll.contentView.bounds.height
            )
            self.configure()
            self.layoutSubtreeIfNeeded()
            let maxScrollY = max(
                0,
                (self.scroll.documentView?.frame.height ?? 0) - self.scroll.contentView.bounds.height
            )
            let targetY = max(0, maxScrollY - topOffset)
            self.scroll.contentView.scroll(to: NSPoint(x: 0, y: targetY))
            self.scroll.reflectScrolledClipView(self.scroll.contentView)
        }
    }

    private func responsiveColumnCount(width: CGFloat) -> Int {
        let contentWidth = max(0, width - column.edgeInsets.left - column.edgeInsets.right)
        let spacing: CGFloat = 8
        return max(4, Int(ceil((contentWidth + spacing) / (92 + spacing))))
    }

    private func applyBackground() {
        hasCustomBackground = false
        customBackgroundColor = nil
        customBackgroundImage = nil
        usesLightContent = false
        var hasImage = false

        switch Preferences.homeBackgroundMode {
        case "color":
            if let color = Self.color(hex: Preferences.homeBackgroundColorHex) {
                let rgb = color.usingColorSpace(.sRGB) ?? color
                let luminance = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
                backgroundView.layer?.backgroundColor = color.cgColor
                backgroundView.layer?.contents = nil
                hasCustomBackground = true
                customBackgroundColor = color
                usesLightContent = luminance < 0.52
            }
        case "image":
            if let path = Preferences.homeBackgroundImagePath, let image = NSImage(contentsOfFile: path) {
                backgroundView.layer?.backgroundColor = NSColor.black.cgColor
                backgroundView.layer?.contents = image
                hasCustomBackground = true
                customBackgroundImage = image
                usesLightContent = true
                hasImage = true
            }
        default:
            break
        }

        backgroundView.isHidden = !hasCustomBackground
        backgroundShade.isHidden = !hasImage
        backgroundShade.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.24).cgColor
        homeLabelColor = usesLightContent
            ? NSColor.white.withAlphaComponent(0.88)
            : (hasCustomBackground ? NSColor.black.withAlphaComponent(0.72) : .secondaryLabelColor)
        homeTertiaryColor = usesLightContent
            ? NSColor.white.withAlphaComponent(0.62)
            : (hasCustomBackground ? NSColor.black.withAlphaComponent(0.48) : .tertiaryLabelColor)
    }

    private static func color(hex: String) -> NSColor? {
        let value = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard value.count == 6, let rgb = UInt64(value, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                       green: CGFloat((rgb >> 8) & 0xFF) / 255,
                       blue: CGFloat(rgb & 0xFF) / 255,
                       alpha: 1)
    }

    /// 重建首页：自定义书签置顶，随后是各分类内置站点
    func configure() {
        let layoutWidth = bounds.width > 0 ? bounds.width
            : (superview?.bounds.width ?? Preferences.panelWidth)
        gridColumnCount = responsiveColumnCount(width: layoutWidth)
        applyBackground()
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        categoryTiles.removeAll()
        categoryGrids.removeAll()
        categoryChevrons.removeAll()
        categoryToggleLabels.removeAll()
        categoryHeaders.removeAll()
        addCustomSection()
        for cat in SiteNav.categories {
            addSection(cat)
        }
    }

    /// 非 flipped 文档视图的坐标原点在底部，重新进入首页时需要显式回到顶部。
    func scrollToTop() {
        layoutSubtreeIfNeeded()
        guard let documentView = scroll.documentView else { return }
        let topY = max(0, documentView.frame.maxY - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: topY))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    // MARK: - 分区

    private func addCustomSection() {
        addSectionHeader(id: "custom", title: L("nav.custom"), symbol: "star.fill")
        var tiles: [NSView] = BookmarkManager.shared.bookmarks.map { tile(for: $0) }
        tiles.append(addCustomTile())
        addGrid(with: tiles, categoryID: "custom")
    }

    private func addSection(_ cat: NavCategory) {
        addSectionHeader(id: cat.id, title: L(cat.titleKey), symbol: cat.symbol)
        let tiles = cat.sites.map { tile(for: $0) }
        addGrid(with: tiles, categoryID: cat.id)
    }

    private func addGrid(with tiles: [NSView], categoryID: String) {
        categoryTiles[categoryID] = tiles
        let grid = NSStackView()
        grid.orientation = .vertical
        grid.alignment = .leading
        grid.spacing = 10
        grid.translatesAutoresizingMaskIntoConstraints = false
        categoryGrids[categoryID] = grid
        column.addArrangedSubview(grid)
        grid.widthAnchor.constraint(
            equalTo: column.widthAnchor,
            constant: -(column.edgeInsets.left + column.edgeInsets.right)
        ).isActive = true
        reloadCategoryGrid(categoryID)
        updateCategoryDisclosure(categoryID)
    }

    private func addSectionHeader(id: String, title: String, symbol: String) {
        let header = ClosureControl()
        header.hoverBackground = true
        header.setAccessibilityRole(.button)
        header.setAccessibilityLabel(title)
        header.onTap = { [weak self] in self?.toggleCategory(id) }
        categoryHeaders[id] = header

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
            ?? NSImage(systemSymbolName: "circle", accessibilityDescription: nil)
        icon.contentTintColor = homeLabelColor

        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = homeLabelColor

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let toggleLabel = NSTextField(labelWithString: "")
        toggleLabel.font = .systemFont(ofSize: 10, weight: .medium)
        toggleLabel.textColor = homeTertiaryColor
        categoryToggleLabels[id] = toggleLabel

        let chevron = NSImageView()
        chevron.contentTintColor = homeTertiaryColor
        categoryChevrons[id] = chevron

        let row = NSStackView(views: [icon, label, spacer, toggleLabel, chevron])
        row.orientation = .horizontal
        row.spacing = 6
        row.alignment = .centerY
        row.detachesHiddenViews = true
        row.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 6),
            row.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -6),
            row.topAnchor.constraint(equalTo: header.topAnchor, constant: 3),
            row.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -3),
            icon.widthAnchor.constraint(equalToConstant: 14),
            icon.heightAnchor.constraint(equalToConstant: 14),
            chevron.widthAnchor.constraint(equalToConstant: 10),
            chevron.heightAnchor.constraint(equalToConstant: 10)
        ])

        column.addArrangedSubview(header)
        header.widthAnchor.constraint(
            equalTo: column.widthAnchor,
            constant: -(column.edgeInsets.left + column.edgeInsets.right)
        ).isActive = true
    }

    private func updateCategoryDisclosure(_ id: String) {
        guard let tiles = categoryTiles[id],
              let header = categoryHeaders[id],
              let toggleLabel = categoryToggleLabels[id],
              let chevron = categoryChevrons[id] else { return }

        let canExpand = HomeGridLayout.canExpand(total: tiles.count, columns: gridColumnCount)
        let expanded = expandedCategoryIDs.contains(id)
        toggleLabel.isHidden = !canExpand
        chevron.isHidden = !canExpand
        toggleLabel.stringValue = expanded
            ? LT("Home", "category.show_less")
            : LT("Home", "category.show_all")
        header.setAccessibilityRole(canExpand ? .button : .staticText)
        header.setAccessibilityValue(canExpand
            ? L(expanded ? "nav.collapse" : "nav.expand")
            : "")

        let symbol = expanded ? "chevron.up" : "chevron.down"
        chevron.image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: nil
        )?.withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
    }

    private func toggleCategory(_ id: String) {
        guard let tiles = categoryTiles[id],
              HomeGridLayout.canExpand(total: tiles.count, columns: gridColumnCount) else { return }

        let expanded = !expandedCategoryIDs.contains(id)
        if expanded {
            expandedCategoryIDs.insert(id)
        } else {
            expandedCategoryIDs.remove(id)
        }
        Preferences.expandedNavCategories = expandedCategoryIDs
        reloadCategoryGrid(id)
        updateCategoryDisclosure(id)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.allowsImplicitAnimation = true
            column.layoutSubtreeIfNeeded()
        }
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func reloadCategoryGrid(_ id: String) {
        guard let grid = categoryGrids[id], let tiles = categoryTiles[id] else { return }
        grid.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let expanded = expandedCategoryIDs.contains(id)
        let visibleCount = HomeGridLayout.visibleCount(
            total: tiles.count,
            columns: gridColumnCount,
            expanded: expanded
        )
        let visibleTiles = Array(tiles.prefix(visibleCount))
        guard !visibleTiles.isEmpty else { return }

        let columns = gridColumnCount
        stride(from: 0, to: visibleTiles.count, by: columns).forEach { offset in
            let end = min(offset + columns, visibleTiles.count)
            var rowViews = Array(visibleTiles[offset..<end])
            if rowViews.count < columns {
                rowViews.append(contentsOf: (rowViews.count..<columns).map { _ in NSView() })
            }

            let row = NSStackView(views: rowViews)
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.spacing = 8
            row.translatesAutoresizingMaskIntoConstraints = false
            grid.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true
        }
    }

    // MARK: - Tile 构造

    /// 通用 tile：徽章 + 标题。
    /// 响应式等宽列使所有分区对齐；
    /// hover 只保留徽章放大，不画灰色底（滚动时 tracking 残留灰块，观感像错位）
    private func makeTile(title: String, url: String, menu: NSMenu?,
                          customIconData: Data? = nil) -> ClosureControl {
        let cell = ClosureControl()
        cell.hoverBackground = false
        cell.toolTip = url

        let badge = SiteMonogram.badge(title: title, key: url, diameter: 44,
                                       fontSize: 17, customIconData: customIconData)
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 10.5)
        label.textColor = homeLabelColor
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1

        let col = NSStackView(views: [badge, label])
        col.orientation = .vertical
        col.spacing = 5
        col.alignment = .centerX
        col.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(col)

        NSLayoutConstraint.activate([
            cell.heightAnchor.constraint(equalToConstant: 74),
            col.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
            col.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])

        cell.onTap = { [weak self] in self?.onSelectURL?(url) }
        // 起始页微交互（蓝图 T6）：hover 徽章放大上浮
        cell.onHoverChange = { hovered in
            CATransaction.begin()
            CATransaction.setAnimationDuration(Motion.fast)
            CATransaction.setAnimationTimingFunction(Motion.easeOut)
            badge.layer?.setAffineTransform(hovered
                ? CGAffineTransform(scaleX: 1.06, y: 1.06).translatedBy(x: 0, y: -1)
                : .identity)
            CATransaction.commit()
        }
        cell.menu = menu
        return cell
    }

    private func tile(for bookmark: Bookmark) -> NSControl {
        makeTile(title: bookmark.title, url: bookmark.url,
                 menu: tileMenuProvider?(bookmark),
                 customIconData: bookmark.customIconData)
    }

    private func tile(for site: NavSite) -> NSControl {
        makeTile(title: site.title, url: site.url,
                 menu: builtinMenuProvider?(site))
    }

    /// 自定义区末尾的「+ 添加」tile（与站点 tile 同宽保证对齐）
    private func addCustomTile() -> NSControl {
        let cell = ClosureControl()
        cell.hoverBackground = false
        cell.toolTip = L("nav.add_hint")

        let iv = NSImageView()
        iv.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .light))
        iv.contentTintColor = homeTertiaryColor
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.widthAnchor.constraint(equalToConstant: 44).isActive = true
        iv.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let label = NSTextField(labelWithString: L("nav.add"))
        label.font = .systemFont(ofSize: 10.5)
        label.textColor = homeTertiaryColor
        label.alignment = .center

        let col = NSStackView(views: [iv, label])
        col.orientation = .vertical
        col.spacing = 5
        col.alignment = .centerX
        col.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(col)

        NSLayoutConstraint.activate([
            cell.heightAnchor.constraint(equalToConstant: 74),
            col.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
            col.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])

        cell.onTap = { [weak self] in self?.onAddCustom?() }
        return cell
    }
}
