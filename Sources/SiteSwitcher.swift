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

    static func letter(for title: String, url: String? = nil) -> String {
        let forbidden = CharacterSet.whitespacesAndNewlines
            .union(.controlCharacters)
            .union(.punctuationCharacters)
            .union(.symbols)
        if let character = title.unicodeScalars.first(where: { !forbidden.contains($0) }) {
            return String(character).uppercased()
        }
        if let host = URL(string: url ?? "")?.host,
           let character = host.unicodeScalars.first(where: { !forbidden.contains($0) }) {
            return String(character).uppercased()
        }
        return "?"
    }

    /// 生成徽章：字母徽章打底，真实 favicon 加载后淡入覆盖（蓝图 W4）。
    /// cornerRadius 非 nil 时渲染圆角方形（首页 tile），nil 维持圆形（标签页等旧调用）。
    static func badge(title: String, key: String,
                      diameter: CGFloat, fontSize: CGFloat,
                      customIconData: Data? = nil,
                      cornerRadius: CGFloat? = nil) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = color(for: key).withAlphaComponent(0.92).cgColor
        container.layer?.cornerRadius = cornerRadius ?? diameter / 2
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true

        let label = NSTextField(labelWithString: letter(for: title, url: key))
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
            // 减弱动态效果：favicon 直接显示，跳过淡入。
            guard animated, !Motion.reduceMotion else { return }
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
    /// hover 圆角底颜色覆盖（默认 quaternaryLabel，首页 tile 用更低浓度）
    var hoverColor: NSColor?
    /// 按压缩放比例
    var pressScale: CGFloat = 0.97

    private var tracking: NSTrackingArea?
    private(set) var isHovered = false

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
        layer?.cornerRadius = Radius.control
        layer?.backgroundColor = NSColor.clear.cgColor
        // 键盘可达：自定义 NSControl 默认不进 Tab 焦点环，显式打开，
        // VoiceOver/全键盘用户可通过 Tab + 空格触发与鼠标点击相同的动作。
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 键盘激活：空格/回车触发点击；焦点环由系统按键盘焦点偏好自动绘制。
    override func keyDown(with event: NSEvent) {
        if event.specialKey == .carriageReturn
            || event.charactersIgnoringModifiers == " " {
            onTap?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil, isHovered {
            clearHover(animated: false)
        }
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
        // 拖动窗口期间的合成 enter/exit 不触发新的 hover，避免背景动画与拖拽抢合成资源。
        guard event.type != .leftMouseDragged,
              NSApp.currentEvent?.type != .leftMouseDragged else { return }
        isHovered = true
        if hoverBackground {
            let color = hoverColor ?? .quaternaryLabelColor
            animateLayer { [weak self] in
                self?.layer?.backgroundColor = color.cgColor
            }
        }
        onHoverChange?(true)
        super.mouseEntered(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        clearHover(animated: true)
        super.mouseExited(with: event)
    }

    /// 滚动、重排或移除视图时也可主动恢复，避免缺失 mouseExited 留下灰底和放大状态。
    func clearHover(animated: Bool) {
        guard isHovered || hoverBackground else {
            onHoverChange?(false)
            return
        }
        isHovered = false
        let reset: () -> Void = { [weak self] in
            self?.layer?.backgroundColor = NSColor.clear.cgColor
        }
        if animated {
            animateLayer(reset)
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            reset()
            CATransaction.commit()
        }
        onHoverChange?(false)
    }

    override func mouseDown(with event: NSEvent) {
        let scale = pressScale
        // 系统「减弱动态效果」：跳过按压缩放，仅保留点击语义。
        if Motion.reduceMotion {
            super.mouseDown(with: event)
            return
        }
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
        // 减弱动态效果：直接应用终态，关闭隐式补间。
        if Motion.reduceMotion {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            change()
            CATransaction.commit()
            return
        }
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
    /// 首页搜索栏回车（宿主复用 load(_:) 完整链路）
    var onSearchSubmit: ((String) -> Void)?
    /// 搜索栏齿轮：打开设置窗
    var onOpenSettings: (() -> Void)?

    let searchBar = HomeSearchBar()
    private let scroll = NSScrollView()
    private let column = FlippedDocumentView()
    /// flipped 文档视图：原点在左上角，分类展开时内容向下增长，保持上方分类位置不动。
    private let documentContainer = FlippedDocumentView()
    private var gridColumnCount = 4
    private var pendingColumnCount: Int?
    private var expandedCategoryIDs = Set(Preferences.expandedNavCategories)
    private var categoryTiles: [String: [NSView]] = [:]
    private var customTilesByBookmarkID: [UUID: NSView] = [:]
    private var customBookmarksByID: [UUID: Bookmark] = [:]
    private var customAddTile: NSView?
    private var categorySiteCounts: [String: Int] = [:]
    private var categorySiteProviders: [String: (Int, Int) -> [NSView]] = [:]
    private var activeCategoryIDs: Set<String> = []
    private var categoryGrids: [String: FlippedDocumentView] = [:]
    private var categoryGridWidths: [String: CGFloat] = [:]
    /// 分类裁剪容器：展开/收起只动画容器高度（masksToBounds 裁剪溢出行），
    /// 行本身不做 alpha 淡出，从机制上消除淡出行与新布局内容的叠影「阴影」。
    private var categoryClipViews: [String: NSView] = [:]
    private var categoryHeights: [String: CGFloat] = [:]
    private var categoryAnimations: [String: CategoryHeightAnimation] = [:]
    /// tile 单元格固定高度（badge 44 + 标题 + 间距），行高与裁剪高度计算的单一来源。
    private static let tileRowHeight: CGFloat = 74
    private static let columnInsets = NSEdgeInsets(top: 4, left: Spacing.l - 2,
                                                   bottom: 28, right: Spacing.l - 2)
    private let categorySpacing: CGFloat = 12
    private let categoryHeaderHeight: CGFloat = 28
    private var categoryOrder: [String] = []
    private var categoryChevrons: [String: NSImageView] = [:]
    private var categoryToggleLabels: [String: NSTextField] = [:]
    private var categoryHeaders: [String: ClosureControl] = [:]
    private let hoveredControls = NSHashTable<ClosureControl>.weakObjects()
    private let backgroundView = NSView()
    private let backgroundShade = NSView()
    /// 模糊外扩约束（高斯边缘漏底补偿），随 blur 半径动态调常量
    private var backgroundOverflow: [NSLayoutConstraint] = []
    private var backgroundObserver: NSObjectProtocol?
    private var scrollObserver: NSObjectProtocol?
    /// 上次背景渲染尺寸，壁纸模式下尺寸变化时按新尺寸重渲
    private var lastBackgroundSize: NSSize = .zero
    /// 网格脏标记：书签增删等数据变化时置位，回首页只在脏时重建网格，
    /// 替代旧方案「每次 showHomeGrid 全量销毁重建上百个 tile」的主线程重活。
    private var gridNeedsRebuild = true
    /// 批量构建期挂起逐分区的同步布局求解：addGrid 每次都会触发
    /// applyCategoryVisibility 里的 column.layoutSubtreeIfNeeded()，对已累积的
    /// 全部视图做一次约束求解——17 个分区下来是 O(n²)（291 tile 实测 5.2s）。
    /// 构建期间只更新高度常量，结束时统一求解一次。
    private var isBulkBuilding = false

    /// 背景渲染缓存：源图与预模糊位图只算一次（首次构建/预热期完成），
    /// 回首页零磁盘 IO、零实时 Core Image 滤镜。旧方案每次 applyBackground
    /// 都读盘解码 + 重渲壁纸 + 重挂 CIGaussianBlur layer 滤镜（常走软件渲染
    /// 路径），是「点首页图标卡顿」的主要元凶。
    private enum BackgroundImageCache {
        static let lock = NSLock()
        private static var fileImages: [String: NSImage] = [:]
        private static var wallpapers: [String: NSImage] = [:]
        private static var blurred: [String: NSImage] = [:]

        static func fileImage(atPath path: String) -> NSImage? {
            lock.lock()
            defer { lock.unlock() }
            if let hit = fileImages[path] { return hit }
            guard let image = NSImage(contentsOfFile: path) else { return nil }
            fileImages[path] = image
            return image
        }

        /// 壁纸渲染委托给调用方（render 闭包），同 ID 仅保留最新尺寸，防止拖拽调宽时缓存膨胀。
        static func wallpaper(id: String, size: NSSize, render: () -> NSImage?) -> NSImage? {
            let key = "\(id)|\(Int(size.width))x\(Int(size.height))"
            lock.lock()
            defer { lock.unlock() }
            if let hit = wallpapers[key] { return hit }
            lock.unlock()
            guard let image = render() else { return nil }
            lock.lock()
            for stale in wallpapers.keys where stale.hasPrefix("\(id)|") {
                wallpapers.removeValue(forKey: stale)
            }
            for stale in blurred.keys where stale.hasPrefix("wp|\(id)|") {
                blurred.removeValue(forKey: stale)
            }
            wallpapers[key] = image
            return image
        }

        static func cachedBlurred(sourceKey: String, radius: CGFloat) -> NSImage? {
            lock.lock()
            defer { lock.unlock() }
            return blurred["\(sourceKey)|\(Int(radius))"]
        }

        static func storeBlurred(sourceKey: String, radius: CGFloat, image: NSImage) {
            lock.lock()
            defer { lock.unlock() }
            blurred["\(sourceKey)|\(Int(radius))"] = image
        }

        /// 把高斯模糊一次性烘进位图：clampedToExtent 消除边缘透明 fringe，
        /// 再裁回原 extent。替代实时 layer.filters（每帧离屏重绘）。
        static func renderBlurred(source: NSImage, radius: CGFloat) -> NSImage? {
            guard let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            let original = CIImage(cgImage: cg)
            guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
            filter.setValue(original.clampedToExtent(), forKey: kCIInputImageKey)
            filter.setValue(radius, forKey: kCIInputRadiusKey)
            guard let output = filter.outputImage?.cropped(to: original.extent) else { return nil }
            let context = CIContext(options: nil)
            guard let rendered = context.createCGImage(output, from: output.extent) else { return nil }
            return NSImage(cgImage: rendered, size: source.size)
        }
    }
    /// 背景画廊覆盖层（兄弟视图，按需出现，同一时刻最多一个）
    private var backgroundCard: HomeBackgroundCard?
    private var homeLabelColor = NSColor.secondaryLabelColor
    private var homeTertiaryColor = NSColor.tertiaryLabelColor
    private(set) var hasCustomBackground = false
    private(set) var customBackgroundColor: NSColor?
    private(set) var customBackgroundImage: NSImage?
    private(set) var usesLightContent = false
    /// 当前背景源图的缓存键（file|路径 / wp|壁纸ID|宽x高），预模糊位图按此键存取。
    private var backgroundSourceKey: String?

    /// Popover 箭头同色所需的不透明代表色：纯色模式直接取该色；
    /// 图片/壁纸模式取图片顶部平均色（箭头位于面板顶端）。无自定义背景返回 nil。
    var arrowColor: NSColor? {
        guard hasCustomBackground else { return nil }
        if let customBackgroundColor { return customBackgroundColor.usingColorSpace(.sRGB) ?? customBackgroundColor }
        if let customBackgroundImage { return customBackgroundImage.topAverageColor }
        return nil
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Intel 稳定档降级纯色，去除 withinWindow 模糊（蓝图 §05）
        material = Glass.homeOverlay
        blendingMode = .withinWindow
        state = .active

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.verticalScroller?.controlSize = .small
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        scroll.contentView.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scroll.contentView,
            queue: .main
        ) { [weak self] _ in
            self?.clearHoveredControls()
            self?.ensureVisibleCategoryTiles()
        }

        searchBar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(searchBar, positioned: .above, relativeTo: scroll)
        searchBar.onSearchSubmit = { [weak self] in self?.onSearchSubmit?($0) }
        searchBar.onOpenSettings = { [weak self] in self?.onOpenSettings?() }
        // 背景画廊由 HomeGridView 自身以兄弟覆盖层承载，无需宿主参与
        searchBar.onOpenBackground = { [weak self] in self?.toggleBackgroundCard() }

        for background in [backgroundView, backgroundShade] {
            background.wantsLayer = true
            background.translatesAutoresizingMaskIntoConstraints = false
            background.isHidden = true
            addSubview(background, positioned: .below, relativeTo: scroll)
        }
        backgroundView.layer?.contentsGravity = .resizeAspectFill
        backgroundView.layer?.masksToBounds = true
        // 背景偏好改动（设置窗/首页卡片任一入口）实时刷新，无需重建网格
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: .pinbarHomeBackgroundChanged, object: nil, queue: .main
        ) { [weak self] _ in self?.applyBackground() }

        documentContainer.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = documentContainer

        column.translatesAutoresizingMaskIntoConstraints = true
        documentContainer.addSubview(column)

        NSLayoutConstraint.activate([
            searchBar.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.l),
            searchBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.l),
            searchBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.l),
            searchBar.heightAnchor.constraint(equalToConstant: Metrics.homeSearchHeight),

            scroll.topAnchor.constraint(equalTo: searchBar.bottomAnchor, constant: Spacing.m),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),

            backgroundShade.topAnchor.constraint(equalTo: topAnchor),
            backgroundShade.leadingAnchor.constraint(equalTo: leadingAnchor),
            backgroundShade.trailingAnchor.constraint(equalTo: trailingAnchor),
            backgroundShade.bottomAnchor.constraint(equalTo: bottomAnchor),

        ])

        // 背景层四边外扩约束：模糊半径变化时只改常量，避免反复重建约束。
        // 初始常量 0；applyBackground 按 max(4, radius*0.8) 更新。
        backgroundOverflow = [
            backgroundView.topAnchor.constraint(equalTo: topAnchor, constant: 0),
            backgroundView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 0),
            backgroundView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: 0),
            backgroundView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: 0)
        ]
        NSLayoutConstraint.activate(backgroundOverflow)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        // 壁纸按容器尺寸渲染，拖拽改面板尺寸后重渲，避免拉伸模糊
        if Preferences.homeBackgroundMode == "wallpaper",
           lastBackgroundSize != bounds.size {
            lastBackgroundSize = bounds.size
            applyBackground()
        }
        let columns = responsiveColumnCount(width: bounds.width)
        let viewportWidth = scroll.contentView.bounds.width
        if viewportWidth > 0, column.frame.width != viewportWidth {
            layoutCategories()
        }
        for id in categoryOrder where categoryGridWidths[id] != categoryClipViews[id]?.bounds.width {
            layoutCategoryTiles(id)
        }
        ensureVisibleCategoryTiles()
        // 不能在 -layout 中增删 arrangedSubviews，否则会触发布局递归。
        guard columns != gridColumnCount, pendingColumnCount == nil else { return }
        pendingColumnCount = columns
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingColumnCount = nil
            let latestColumns = self.responsiveColumnCount(width: self.bounds.width)
            guard self.bounds.width > 0, latestColumns != self.gridColumnCount else { return }

            let oldTopOffset = self.scroll.contentView.bounds.origin.y
            self.configure()
            self.layoutSubtreeIfNeeded()
            let maxScrollY = max(
                0,
                (self.scroll.documentView?.frame.height ?? 0) - self.scroll.contentView.bounds.height
            )
            let targetY = min(maxScrollY, oldTopOffset)
            self.scroll.contentView.scroll(to: NSPoint(x: 0, y: targetY))
            self.scroll.reflectScrolledClipView(self.scroll.contentView)
        }
    }

    private func responsiveColumnCount(width: CGFloat) -> Int {
        let contentWidth = max(0, width - Self.columnInsets.left - Self.columnInsets.right)
        let spacing: CGFloat = 8
        return max(4, Int(ceil((contentWidth + spacing) / (92 + spacing))))
    }

    private func applyBackground() {
        hasCustomBackground = false
        customBackgroundColor = nil
        customBackgroundImage = nil
        usesLightContent = false
        backgroundSourceKey = nil
        var hasShade = false

        // 先清空背景层内容与滤镜，再按模式重建；壁纸渲染失败等异常静默回退 system
        backgroundView.layer?.contents = nil
        backgroundView.layer?.backgroundColor = NSColor.clear.cgColor

        switch Preferences.homeBackgroundMode {
        case "color":
            if let color = Self.color(hex: Preferences.homeBackgroundColorHex) {
                let rgb = color.usingColorSpace(.sRGB) ?? color
                let luminance = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
                backgroundView.layer?.backgroundColor = color.cgColor
                hasCustomBackground = true
                customBackgroundColor = color
                usesLightContent = luminance < 0.52
            }
        case "image":
            if let path = Preferences.homeBackgroundImagePath,
               let image = BackgroundImageCache.fileImage(atPath: path) {
                backgroundView.layer?.backgroundColor = NSColor.black.cgColor
                backgroundView.layer?.contents = image
                hasCustomBackground = true
                customBackgroundImage = image
                backgroundSourceKey = "file|\(path)"
                usesLightContent = true
                hasShade = true
            }
        case "wallpaper":
            guard let id = Preferences.homeWallpaperID,
                  let wallpaper = HomeWallpaper(rawValue: id) else { break }
            let size = bounds.width > 0 ? bounds.size : NSSize(width: 420, height: 540)
            if let image = BackgroundImageCache.wallpaper(id: id, size: size,
                                                          render: { wallpaper.render(size: size) }) {
                backgroundView.layer?.backgroundColor = NSColor.black.cgColor
                backgroundView.layer?.contents = image
                hasCustomBackground = true
                customBackgroundImage = image
                backgroundSourceKey = "wp|\(id)|\(Int(size.width))x\(Int(size.height))"
                usesLightContent = true
                hasShade = true
            }
        default:
            break
        }

        backgroundView.isHidden = !hasCustomBackground
        backgroundShade.isHidden = !hasShade
        // 遮罩随背景透明度联动，避免低透明度下黑罩过深
        let opacity = Preferences.homeBackgroundOpacity
        backgroundShade.layer?.backgroundColor = NSColor.black
            .withAlphaComponent(0.24 * opacity).cgColor
        applyBackgroundEffect(hasCustomBackground: hasCustomBackground, opacity: opacity)

        homeLabelColor = usesLightContent
            ? NSColor.white.withAlphaComponent(0.88)
            : (hasCustomBackground ? NSColor.black.withAlphaComponent(0.72) : .secondaryLabelColor)
        homeTertiaryColor = usesLightContent
            ? NSColor.white.withAlphaComponent(0.62)
            : (hasCustomBackground ? NSColor.black.withAlphaComponent(0.48) : .tertiaryLabelColor)
        // 壁纸/图片浅色文字模式下，搜索栏输入框与图标同步转浅色
        searchBar.applyContentStyle(lightContent: usesLightContent)
    }

    /// 背景层不透明度与模糊：只作用 backgroundView.layer，网格兄弟层不受影响。
    /// 模糊不再用实时 CIGaussianBlur layer 滤镜（每帧离屏重绘、常走软件渲染，
    /// 是回首页卡顿主因之一），改为把高斯一次性烘进位图并缓存——首次构建/
    /// 预热期算一次，之后回首页零滤镜成本；壁纸/半径变化时键随参数更新重算。
    private func applyBackgroundEffect(hasCustomBackground: Bool, opacity: Double) {
        guard let layer = backgroundView.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = Float(opacity)
        layer.filters = nil   // 实时滤镜彻底移除，避免空转离屏渲染

        var radius = CGFloat(Preferences.homeBackgroundBlur)
        if Perf.tier == .standard { radius = min(radius, 20) }   // Intel 稳定档压上限
        if hasCustomBackground, radius > 0.5, let source = customBackgroundImage,
           let sourceKey = backgroundSourceKey {
            if let blurred = BackgroundImageCache.cachedBlurred(sourceKey: sourceKey, radius: radius) {
                layer.contents = blurred
            } else if let baked = BackgroundImageCache.renderBlurred(source: source, radius: radius) {
                // 首次烘焙在主线程同步执行（约几十毫秒），且发生在预热期/首次构建，
                // 用户不可见；此后命中缓存不再重算。
                BackgroundImageCache.storeBlurred(sourceKey: sourceKey, radius: radius, image: baked)
                layer.contents = baked
            }
        }

        // 高斯会向边缘外扩散透明，外扩约束补偿漏底；无背景时归零
        let overflow = hasCustomBackground ? max(4, radius * 0.8) : 0
        backgroundOverflow[0].constant = -overflow   // top
        backgroundOverflow[1].constant = -overflow   // leading
        backgroundOverflow[2].constant = overflow    // trailing
        backgroundOverflow[3].constant = overflow    // bottom
        CATransaction.commit()
    }

    static func color(hex: String) -> NSColor? {
        let value = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard value.count == 6, let rgb = UInt64(value, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                       green: CGFloat((rgb >> 8) & 0xFF) / 255,
                       blue: CGFloat(rgb & 0xFF) / 255,
                       alpha: 1)
    }

    /// 重建首页（背景 + 全量网格）：书签增删、列数变化等数据变化时调用。
    /// 回首页入口请用 refreshIfNeeded()，避免无变化时的全量重建。
    func configure() {
        let layoutWidth = bounds.width > 0 ? bounds.width
            : (superview?.bounds.width ?? Preferences.panelWidth)
        gridColumnCount = responsiveColumnCount(width: layoutWidth)
        applyBackground()
        rebuildGrid()
        gridNeedsRebuild = false
    }

    /// 回首页入口：背景走缓存近乎零成本，网格只在脏标记时重建。
    func refreshIfNeeded() {
        applyBackground()
        guard gridNeedsRebuild else { return }
        gridNeedsRebuild = false
        let layoutWidth = bounds.width > 0 ? bounds.width
            : (superview?.bounds.width ?? Preferences.panelWidth)
        gridColumnCount = responsiveColumnCount(width: layoutWidth)
        rebuildGrid()
    }

    /// 网格数据已失效（书签增删等），下次 refreshIfNeeded/configure 时重建。
    func markGridDirty() {
        gridNeedsRebuild = true
    }

    /// 书签只影响置顶的自定义分区；内置站点及其他分类无需销毁重建。
    func refreshCustomBookmarks(force: Bool = false) {
        guard force || !gridNeedsRebuild else { return }
        let bookmarks = BookmarkManager.shared.bookmarks
        var tiles: [NSView] = []
        tiles.reserveCapacity(bookmarks.count + 1)
        var previousIDs = Set(customTilesByBookmarkID.keys)
        for bookmark in bookmarks {
            if let tile = customTilesByBookmarkID[bookmark.id],
               customBookmarksByID[bookmark.id] == bookmark {
                tile.menu = tileMenuProvider?(bookmark)
                tiles.append(tile)
            } else {
                customTilesByBookmarkID[bookmark.id]?.removeFromSuperview()
                let tile = self.tile(for: bookmark)
                customTilesByBookmarkID[bookmark.id] = tile
                tiles.append(tile)
            }
            customBookmarksByID[bookmark.id] = bookmark
            previousIDs.remove(bookmark.id)
        }
        for id in previousIDs {
            customTilesByBookmarkID.removeValue(forKey: id)?.removeFromSuperview()
            customBookmarksByID.removeValue(forKey: id)
        }
        if customAddTile == nil { customAddTile = addCustomTile() }
        tiles.append(customAddTile!)
        categoryTiles["custom"] = tiles
        categorySiteCounts["custom"] = tiles.count
        activeCategoryIDs.insert("custom")
        reloadCategoryGrid("custom")
    }

    /// 全量重建网格骨架（不含背景）：自定义书签置顶，随后是各分类内置站点。
    private func rebuildGrid() {
        isBulkBuilding = true
        defer { isBulkBuilding = false }
        for animation in categoryAnimations.values {
            animation.onUpdate = nil
            animation.onFinish = nil
            animation.stop()
        }
        categoryAnimations.removeAll()
        categoryOrder.removeAll()
        column.subviews.forEach { $0.removeFromSuperview() }
        categoryTiles.removeAll()
        customTilesByBookmarkID.removeAll()
        customBookmarksByID.removeAll()
        customAddTile = nil
        categorySiteCounts.removeAll()
        categorySiteProviders.removeAll()
        activeCategoryIDs.removeAll()
        categoryGrids.removeAll()
        categoryGridWidths.removeAll()
        categoryClipViews.removeAll()
        categoryHeights.removeAll()
        categoryChevrons.removeAll()
        categoryToggleLabels.removeAll()
        categoryHeaders.removeAll()
        addCustomSection()
        for cat in SiteNav.categories {
            addSection(cat)
        }
        layoutCategories()
        for id in categoryOrder where activeCategoryIDs.contains(id) { layoutCategoryTiles(id) }
        ensureVisibleCategoryTiles()
    }

    /// flipped 文档视图的坐标原点在顶部，重新进入首页时显式回到顶部（y = 0）。
    func scrollToTop() {
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// 快捷键聚焦首页搜索框（默认不自动抢焦，规避 popover 激活时序问题）
    func focusSearchBar() {
        searchBar.focusSearch()
    }

    /// 打开背景画廊卡片；已打开则关闭（按钮切换语义）
    func toggleBackgroundCard() {
        if let backgroundCard {
            backgroundCard.removeFromSuperview()
            self.backgroundCard = nil
        } else {
            backgroundCard = HomeBackgroundCard.present(in: self)
        }
    }

    // MARK: - 分区

    private func addCustomSection() {
        addSectionHeader(id: "custom", title: L("nav.custom"), symbol: "star.fill")
        categorySiteCounts["custom"] = BookmarkManager.shared.bookmarks.count + 1
        categorySiteProviders["custom"] = { _, _ in [] }
        addGrid(categoryID: "custom")
        refreshCustomBookmarks(force: true)
    }

    private func addSection(_ cat: NavCategory) {
        addSectionHeader(id: cat.id, title: L(cat.titleKey), symbol: cat.symbol)
        categorySiteCounts[cat.id] = cat.sites.count
        categorySiteProviders[cat.id] = { [weak self] offset, count in
            guard let self else { return [] }
            return cat.sites[offset..<min(offset + count, cat.sites.count)].map {
                self.tile(for: $0, categoryID: cat.id)
            }
        }
        addGrid(categoryID: cat.id)
    }

    private func addGrid(categoryID: String) {
        let total = categorySiteCounts[categoryID] ?? 0
        categoryTiles[categoryID] = []
        if categoryID == "custom" || expandedCategoryIDs.contains(categoryID) {
            activeCategoryIDs.insert(categoryID)
            ensureCategoryTiles(categoryID, count: total)
        }
        let grid = FlippedDocumentView()
        grid.translatesAutoresizingMaskIntoConstraints = true
        categoryGrids[categoryID] = grid

        // 裁剪容器与文档统一使用顶部原点，收起时始终显示每个分类的前两行。
        let clip = FlippedDocumentView()
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        clip.setAccessibilityIdentifier("pinbar.home.categoryClip.\(categoryID)")
        clip.translatesAutoresizingMaskIntoConstraints = true
        clip.addSubview(grid)
        categoryClipViews[categoryID] = clip
        categoryOrder.append(categoryID)
        column.addSubview(clip)
        categoryHeights[categoryID] = 0

        buildCategoryRows(categoryID)
        updateCategoryDisclosure(categoryID)
        applyCategoryVisibility(categoryID, animated: false)
    }

    private func clearHoveredControls() {
        guard hoveredControls.count > 0 else { return }
        let controls = hoveredControls.allObjects
        hoveredControls.removeAllObjects()
        for control in controls {
            control.clearHover(animated: false)
        }
    }

    /// 只物化视口前后一屏内的折叠分类，避免首屏为所有分类创建站点。
    private func ensureVisibleCategoryTiles() {
        guard !categoryOrder.isEmpty, scroll.contentView.bounds.height > 0 else { return }
        let viewport = scroll.contentView.bounds.insetBy(dx: 0, dy: -scroll.contentView.bounds.height)
        for id in categoryOrder where id != "custom" && !activeCategoryIDs.contains(id) {
            guard let clip = categoryClipViews[id] else { continue }
            let frame = clip.frame
            let expanded = expandedCategoryIDs.contains(id)
            if frame.maxY < viewport.minY || frame.minY > viewport.maxY { continue }
            activeCategoryIDs.insert(id)
            let total = categorySiteCounts[id] ?? 0
            ensureCategoryTiles(id, count: expanded ? total : min(total, gridColumnCount * 2))
            buildCategoryRows(id)
            layoutCategoryTiles(id)
        }
    }

    private func ensureCategoryTiles(_ id: String, count requested: Int) {
        guard let provider = categorySiteProviders[id] else { return }
        let total = categorySiteCounts[id] ?? 0
        let target = min(total, max(categoryTiles[id]?.count ?? 0, requested))
        let existing = categoryTiles[id]?.count ?? 0
        guard target > existing else { return }
        categoryTiles[id, default: []].append(contentsOf: provider(existing, target - existing))
    }

    /// tile 直接按行列摆放；只有 tile 内部仍使用约束。
    private func buildCategoryRows(_ id: String) {
        guard let grid = categoryGrids[id], let tiles = categoryTiles[id] else { return }
        clearHoveredControls()
        grid.subviews.forEach { $0.removeFromSuperview() }
        for tile in tiles {
            tile.translatesAutoresizingMaskIntoConstraints = true
            grid.addSubview(tile)
        }
    }

    private func layoutCategoryTiles(_ id: String) {
        guard let grid = categoryGrids[id],
              let width = categoryClipViews[id]?.bounds.width,
              width > 0,
              let tiles = categoryTiles[id] else { return }
        categoryGridWidths[id] = width
        let columns = gridColumnCount
        let gap = Spacing.s
        let tileWidth = max(0, (width - CGFloat(columns - 1) * gap) / CGFloat(columns))
        for (index, tile) in tiles.enumerated() {
            let row = index / columns
            let column = index % columns
            tile.frame = NSRect(x: CGFloat(column) * (tileWidth + gap),
                                 y: CGFloat(row) * (Self.tileRowHeight + Spacing.m),
                                 width: tileWidth,
                                 height: Self.tileRowHeight)
        }
        let rows = tiles.isEmpty ? 0 : Int(ceil(Double(tiles.count) / Double(columns)))
        grid.frame = NSRect(x: 0, y: 0, width: width,
                            height: CGFloat(rows) * Self.tileRowHeight
                                + CGFloat(max(0, rows - 1)) * Spacing.m)
    }

    /// 依据当前折叠态设置分类裁剪容器高度；animated 时对高度做 spring 补间。
    /// 行保持完整渲染，溢出部分由容器 masksToBounds 裁剪——不做 alpha 淡出，
    /// 因此淡出行与新布局内容不会在中间帧叠影（旧方案「阴影」的根因）。
    private func applyCategoryVisibility(_ id: String, animated: Bool) {
        guard let grid = categoryGrids[id] else { return }
        let total = categorySiteCounts[id] ?? categoryTiles[id]?.count ?? 0
        let expanded = expandedCategoryIDs.contains(id)
        let visibleCount = HomeGridLayout.visibleCount(
            total: total, columns: gridColumnCount, expanded: expanded)
        let visibleRows = total == 0 ? 0
            : Int(ceil(Double(visibleCount) / Double(max(1, gridColumnCount))))
        let rowHeight = Self.tileRowHeight
        let spacing = Spacing.m
        let targetHeight = visibleRows > 0
            ? CGFloat(visibleRows) * rowHeight + CGFloat(visibleRows - 1) * spacing
            : 0
        let oldHeight = categoryClipViews[id]?.frame.height
            ?? categoryHeights[id] ?? targetHeight
        layoutCategoryTiles(id)

        guard animated, !Motion.reduceMotion, !isBulkBuilding else {
            categoryHeights[id] = targetHeight
            if !isBulkBuilding { layoutCategories() }
            return
        }

        if let previous = categoryAnimations.removeValue(forKey: id) {
            previous.onUpdate = nil
            previous.onFinish = nil
            previous.stop()
        }
        let animation = CategoryHeightAnimation(from: oldHeight, to: targetHeight)
        animation.onUpdate = { [weak self] height in
            guard let self else { return }
            self.categoryHeights[id] = height
            self.layoutCategories()
        }
        animation.onFinish = { [weak self, weak animation] in
            guard let self, let animation, self.categoryAnimations[id] === animation else { return }
            self.categoryAnimations.removeValue(forKey: id)
            self.categoryHeights[id] = targetHeight
            self.layoutCategories()
        }
        categoryAnimations[id] = animation
        animation.start()
    }

    private func addSectionHeader(id: String, title: String, symbol: String) {
        let header = ClosureControl()
        // 标题最终由 layoutCategories 手动布局；先给非零初始尺寸，避免内部约束
        // 与零 frame 自动尺寸约束在首次激活时冲突。
        header.frame = NSRect(x: 0, y: 0,
                              width: max(column.bounds.width, 320),
                              height: categoryHeaderHeight)
        // 分类标题不画 hover 背景条，避免看起来像错位的分段控件。
        header.hoverBackground = false
        header.setAccessibilityRole(.button)
        header.setAccessibilityIdentifier("pinbar.home.category.\(id)")
        header.setAccessibilityLabel(title)
        header.onTap = { [weak self] in self?.toggleCategory(id) }
        categoryHeaders[id] = header

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
            ?? NSImage(systemSymbolName: "circle", accessibilityDescription: nil)
        icon.contentTintColor = homeLabelColor

        let label = NSTextField(labelWithString: title)
        label.font = Typography.caption(.semibold)
        label.textColor = homeLabelColor

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let toggleLabel = NSTextField(labelWithString: "")
        toggleLabel.font = Typography.mini(.medium)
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

        header.translatesAutoresizingMaskIntoConstraints = true
        column.addSubview(header)
    }

    /// 手动顺序布局分类，避免单个分区高度变化触发整列 Auto Layout 求解。
    private func layoutCategories() {
        let width = scroll.contentView.bounds.width > 0
            ? scroll.contentView.bounds.width : column.bounds.width
        let contentWidth = max(0, width - Self.columnInsets.left - Self.columnInsets.right)
        // 首帧尚未进入窗口时宽度为 0；不要用零宽度覆盖初始 frame 并触发
        // 标题内部约束冲突，真正布局会在 scroll view 获得宽度后再次执行。
        guard contentWidth > 0 else { return }
        var y = Self.columnInsets.top
        for id in categoryOrder {
            guard let header = categoryHeaders[id], let clip = categoryClipViews[id] else { continue }
            header.frame = NSRect(x: Self.columnInsets.left, y: y,
                                  width: contentWidth, height: categoryHeaderHeight)
            y += categoryHeaderHeight + 4
            let height = categoryHeights[id] ?? 0
            clip.frame = NSRect(x: Self.columnInsets.left, y: y,
                                width: contentWidth, height: height)
            y += height + categorySpacing
        }
        y += Self.columnInsets.bottom - categorySpacing
        column.frame = NSRect(x: 0, y: 0, width: scroll.contentView.bounds.width,
                              height: max(0, y))
        if let document = scroll.documentView {
            document.frame = NSRect(x: 0, y: 0, width: scroll.contentView.bounds.width,
                                    height: max(y, scroll.contentView.bounds.height))
        }
    }

    private func updateCategoryDisclosure(_ id: String) {
        let total = categorySiteCounts[id] ?? categoryTiles[id]?.count ?? 0
        guard let header = categoryHeaders[id],
              let toggleLabel = categoryToggleLabels[id],
              let chevron = categoryChevrons[id] else { return }

        let canExpand = HomeGridLayout.canExpand(total: total, columns: gridColumnCount)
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
        let total = categorySiteCounts[id] ?? categoryTiles[id]?.count ?? 0
        guard HomeGridLayout.canExpand(total: total, columns: gridColumnCount) else { return }

        let willExpand = !expandedCategoryIDs.contains(id)
        if willExpand {
            activeCategoryIDs.insert(id)
            ensureCategoryTiles(id, count: total)
            buildCategoryRows(id)
            layoutCategoryTiles(id)
        }
        let clipView = scroll.contentView
        let oldOffset = clipView.bounds.origin.y

        if willExpand {
            expandedCategoryIDs.insert(id)
        } else {
            expandedCategoryIDs.remove(id)
        }
        Preferences.expandedNavCategories = expandedCategoryIDs
        updateCategoryDisclosure(id)
        applyCategoryVisibility(id, animated: true)

        // 展开时保持视口内已有内容不跳位：动画后把滚动偏移补回原来的视觉位置
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if willExpand {
                clipView.scroll(to: NSPoint(x: 0, y: oldOffset))
            }
            self.scroll.reflectScrolledClipView(clipView)
        }
    }

    /// 数据或列数变化后重建该分类的行缓存，并立即套用当前折叠态（无动画）。
    private func reloadCategoryGrid(_ id: String) {
        buildCategoryRows(id)
        applyCategoryVisibility(id, animated: false)
    }

    // MARK: - Tile 构造

    /// 通用 tile：徽章 + 标题。
    /// 响应式等宽列使所有分区对齐；
    /// hover 只保留轻微徽章放大，不画整块灰底或投影；滚动时主动清理交互状态。
    private func makeTile(title: String, url: String, menu: NSMenu?,
                          customIconData: Data? = nil) -> ClosureControl {
        makeTile(title: title, url: url, menu: menu, customIconData: customIconData,
                 identifier: "pinbar.home.tile.builtin")
    }

    private func makeTile(title: String, url: String, menu: NSMenu?,
                          customIconData: Data? = nil, identifier: String) -> ClosureControl {
        let cell = ClosureControl()
        // tile 的最终 frame 由网格手动计算；初始零尺寸会让标题宽度和高度约束
        // 与自动生成的零尺寸约束冲突。
        cell.frame = NSRect(x: 0, y: 0, width: 88, height: Self.tileRowHeight)
        cell.hoverBackground = false
        cell.layer?.cornerRadius = Radius.control
        let displayTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackTitle = URL(string: url)?.host ?? url
        let accessibleTitle = displayTitle.isEmpty ? fallbackTitle : displayTitle
        cell.toolTip = displayTitle.isEmpty ? url : "\(displayTitle)\n\(url)"
        cell.setAccessibilityIdentifier(identifier)
        cell.setAccessibilityLabel(accessibleTitle)
        cell.setAccessibilityValue(url)

        // 首页 tile 用圆角方形徽章（continuous），favicon 同曲率裁切
        let badge = SiteMonogram.badge(title: title, key: url, diameter: 44,
                                       fontSize: 17, customIconData: customIconData,
                                       cornerRadius: Radius.tile)
        let label = NSTextField(labelWithString: accessibleTitle)
        label.font = Typography.micro()
        label.textColor = homeLabelColor
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        // 允许标签在窄列（面板最小宽 320 时列宽约 67）内压缩，配合尾部截断，
        // 而不是按 intrinsic 宽度溢出到邻列被裁切
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let col = NSStackView(views: [badge, label])
        col.orientation = .vertical
        col.spacing = Spacing.xs
        col.alignment = .centerX
        col.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(col)

        NSLayoutConstraint.activate([
            cell.heightAnchor.constraint(equalToConstant: Self.tileRowHeight),
            col.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
            col.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            // 标题不超出 tile 宽度：常态上限 84，窄列下随 cell 压缩截断，防止长站名压邻列
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 84),
            label.widthAnchor.constraint(
                lessThanOrEqualTo: cell.widthAnchor, multiplier: 1, constant: -4)
        ])

        cell.onTap = { [weak self] in self?.onSelectURL?(url) }
        // 仅保留轻微放大反馈；不绘制 logo 投影，滚动/重排时统一复位。
        cell.onHoverChange = { [weak self, weak cell] hovered in
            guard let self, let cell else { return }
            if hovered {
                self.hoveredControls.add(cell)
            } else {
                self.hoveredControls.remove(cell)
            }
            let transform = hovered && !Motion.reduceMotion
                ? CGAffineTransform(scaleX: 1.06, y: 1.06).translatedBy(x: 0, y: -1)
                : .identity
            CATransaction.begin()
            CATransaction.setDisableActions(Motion.reduceMotion)
            CATransaction.setAnimationDuration(Motion.fast)
            CATransaction.setAnimationTimingFunction(Motion.easeOut)
            badge.layer?.setAffineTransform(transform)
            badge.layer?.shadowOpacity = 0
            CATransaction.commit()
        }
        cell.menu = menu
        return cell
    }

    private func tile(for bookmark: Bookmark) -> NSControl {
        makeTile(title: bookmark.title, url: bookmark.url,
                 menu: tileMenuProvider?(bookmark),
                 customIconData: bookmark.customIconData,
                 identifier: "pinbar.home.bookmark.\(bookmark.id.uuidString)")
    }

    private func tile(for site: NavSite, categoryID: String) -> NSControl {
        makeTile(title: site.title, url: site.url,
                 menu: builtinMenuProvider?(site),
                 identifier: "pinbar.home.tile.\(categoryID)")
    }

    /// 自定义区末尾的「+ 添加」tile（与站点 tile 同宽保证对齐）
    private func addCustomTile() -> NSControl {
        let cell = ClosureControl()
        cell.frame = NSRect(x: 0, y: 0, width: 88, height: Self.tileRowHeight)
        cell.hoverBackground = false
        cell.toolTip = L("nav.add_hint")
        cell.setAccessibilityIdentifier("pinbar.home.add-custom")
        cell.setAccessibilityLabel(L("a11y.add_custom_tile"))

        // 虚线圆角描边容器：与站点 tile 徽章同尺寸，视觉上是“可添加的空位”
        let iv = DashedAddView()
        iv.strokeColor = homeTertiaryColor.withAlphaComponent(0.55)
        iv.contentTintColor = homeTertiaryColor
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.widthAnchor.constraint(equalToConstant: 44).isActive = true
        iv.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let label = NSTextField(labelWithString: L("nav.add"))
        label.font = Typography.micro()
        label.textColor = homeTertiaryColor
        label.alignment = .center

        let col = NSStackView(views: [iv, label])
        col.orientation = .vertical
        col.spacing = Spacing.xs
        col.alignment = .centerX
        col.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(col)

        NSLayoutConstraint.activate([
            cell.heightAnchor.constraint(equalToConstant: Self.tileRowHeight),
            col.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
            col.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])

        cell.onTap = { [weak self] in self?.onAddCustom?() }
        return cell
    }
}

/// 首页滚动文档容器：flipped 坐标（原点在左上），保证分类展开时内容向下增长。
private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

private final class CategoryHeightAnimation: NSAnimation, NSAnimationDelegate {
    let fromHeight: CGFloat
    let toHeight: CGFloat
    var onUpdate: ((CGFloat) -> Void)?
    var onFinish: (() -> Void)?
    private var didFinish = false

    init(from: CGFloat, to: CGFloat) {
        fromHeight = from
        toHeight = to
        super.init(duration: Motion.base, animationCurve: .easeInOut)
        animationBlockingMode = .nonblocking
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var currentProgress: NSAnimation.Progress {
        didSet {
            let height = fromHeight + (toHeight - fromHeight) * CGFloat(currentProgress)
            onUpdate?(height)
        }
    }

    func animationDidEnd(_ animation: NSAnimation) { finishOnce() }

    func animationDidStop(_ animation: NSAnimation) { finishOnce() }

    private func finishOnce() {
        guard !didFinish else { return }
        didFinish = true
        onFinish?()
    }
}

/// 「+ 添加」tile 的虚线圆角占位视图：布局完成后按实际 bounds 生成虚线路径。
final class DashedAddView: NSView {
    var strokeColor: NSColor = .tertiaryLabelColor {
        didSet { dashedLayer.strokeColor = strokeColor.cgColor }
    }
    var contentTintColor: NSColor = .tertiaryLabelColor {
        didSet { plusView.contentTintColor = contentTintColor }
    }
    private let dashedLayer = CAShapeLayer()
    private let plusView = NSImageView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Radius.tile
        layer?.cornerCurve = .continuous
        dashedLayer.lineWidth = 1.5
        dashedLayer.lineDashPattern = [4, 3]
        dashedLayer.fillColor = NSColor.clear.cgColor
        dashedLayer.strokeColor = strokeColor.cgColor
        layer?.addSublayer(dashedLayer)

        plusView.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .light))
        plusView.contentTintColor = contentTintColor
        plusView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(plusView)
        NSLayoutConstraint.activate([
            plusView.centerXAnchor.constraint(equalTo: centerXAnchor),
            plusView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        dashedLayer.path = CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1),
                                  cornerWidth: Radius.tile, cornerHeight: Radius.tile,
                                  transform: nil)
    }
}
