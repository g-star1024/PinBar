import Cocoa

// MARK: - 搜索引擎元数据（首页胶囊栏与设置窗共用的单一事实源）

/// 四个内置快捷搜索引擎。rawValue 即偏好键 `pinbar.quickSearchEngine` 的存储值，
/// 历史版本直接存字符串，故 rawValue 不可改名。
enum SearchEngine: String, CaseIterable {
    case google
    case bing
    case duckduckgo
    case baidu

    /// 搜索结果页 URL 模板（拼接百分号编码后的查询词）
    var template: String {
        switch self {
        case .google: return "https://www.google.com/search?q="
        case .bing: return "https://www.bing.com/search?q="
        case .duckduckgo: return "https://duckduckgo.com/?q="
        case .baidu: return "https://www.baidu.com/s?wd="
        }
    }

    /// 设置窗下拉项标题（沿用历史文案，含中文「百度」）
    var displayName: String {
        switch self {
        case .google: return "Google"
        case .bing: return "Bing"
        case .duckduckgo: return "DuckDuckGo"
        case .baidu: return "百度"
        }
    }

    /// 首页圆形引擎徽章上的首字母
    var monogram: String {
        switch self {
        case .google: return "G"
        case .bing: return "B"
        case .duckduckgo: return "D"
        case .baidu: return "百"
        }
    }

    /// 引擎品牌色（数据色，不随深浅色变化，同 SiteMonogram.palette 语义）
    var brandColor: NSColor {
        switch self {
        case .google: return NSColor(srgbRed: 0.26, green: 0.52, blue: 0.96, alpha: 1)
        case .bing: return NSColor(srgbRed: 0.05, green: 0.53, blue: 0.84, alpha: 1)
        case .duckduckgo: return NSColor(srgbRed: 0.93, green: 0.45, blue: 0.22, alpha: 1)
        case .baidu: return NSColor(srgbRed: 0.16, green: 0.36, blue: 0.82, alpha: 1)
        }
    }

    /// 读取当前偏好引擎；存储值缺失或非法时回退 Google（与历史 default 分支一致）
    static var current: SearchEngine {
        SearchEngine(rawValue: Preferences.string(.quickSearchEngine) ?? "") ?? .google
    }
}

// MARK: - 起始页顶部胶囊搜索栏（对标 MenubarX 首页搜索条，纯原生实现）

/// 胶囊形搜索/地址栏：圆形引擎徽章 + 无边框输入框 + 壁纸入口 + 设置齿轮。
/// 回车只回传文本，由宿主复用既有 load(_:) 链路，组件自身不发请求。
final class HomeSearchBar: NSView, NSTextFieldDelegate {

    /// 回车提交搜索词或 URL
    var onSearchSubmit: ((String) -> Void)?
    /// 点击齿轮：打开设置窗外观页
    var onOpenSettings: (() -> Void)?
    /// 点击壁纸按钮：打开首页背景画廊卡片
    var onOpenBackground: (() -> Void)?

    private let engineButton = NSButton()
    private let textField = NSTextField()
    private let wallpaperButton = NSButton()
    private let settingsButton = NSButton()
    private var engineBadge: NSView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // 用普通 NSView 承载半透明实色卡片，半透明下父级 HomeGridView 毛玻璃透出，
        // 形成磨砂胶囊观感，同时规避嵌套 NSVisualEffectView 在自定义壁纸上对比不足。
        wantsLayer = true
        // 胶囊圆角取栏高一半。切勿用 Radius.badge(999)：配合 .continuous 时超大圆角会令
        // CoreAnimation 连续路径退化，导致整个 layer（背景与子内容）都不绘制。
        layer?.cornerRadius = Metrics.homeSearchHeight / 2
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.masksToBounds = true
        buildSubviews()
        // 初始为浅色内容模式之外的常规卡片外观，applyContentStyle 会按壁纸深浅再校正
        applyCardChrome(lightContent: false)
        refreshEngineIcon()
        NotificationCenter.default.addObserver(
            self, selector: #selector(engineChanged),
            name: .pinbarSearchEngineChanged, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildSubviews() {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = Spacing.s
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 0, left: Spacing.s, bottom: 0, right: Spacing.s)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        configureEngineButton()
        configureTextField()
        configureIconButton(wallpaperButton, symbol: "photo",
                            action: #selector(backgroundClicked),
                            a11yKey: "home.a11y.background_button")
        configureIconButton(settingsButton, symbol: "gearshape",
                            action: #selector(settingsClicked),
                            a11yKey: "home.a11y.settings_button")

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(engineButton)
        row.addArrangedSubview(textField)
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(wallpaperButton)
        row.addArrangedSubview(settingsButton)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: Metrics.homeSearchHeight),
            engineButton.widthAnchor.constraint(equalToConstant: 22),
            engineButton.heightAnchor.constraint(equalToConstant: 22)
        ])
    }

    private func configureEngineButton() {
        // NSButton() 默认标题为本地化的「按钮」，会与自绘圆形徽章叠字，必须清空。
        engineButton.title = ""
        engineButton.imagePosition = .noImage
        engineButton.isBordered = false
        engineButton.translatesAutoresizingMaskIntoConstraints = false
        engineButton.target = self
        engineButton.action = #selector(engineClicked)
        engineButton.setAccessibilityRole(.popUpButton)
    }

    private func configureTextField() {
        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = Typography.body()
        textField.textColor = .labelColor
        textField.placeholderString = LT("Home", "home.search.placeholder")
        PBTextFieldCellGeometry.install(on: textField)
        textField.delegate = self
        textField.translatesAutoresizingMaskIntoConstraints = false
        textField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    private func configureIconButton(_ button: NSButton, symbol: String,
                                     action: Selector, a11yKey: String) {
        // 清空 NSButton 默认标题（中文系统为「按钮」），仅保留 SF Symbol 图标。
        button.title = ""
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: LT("Home", a11yKey))?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        button.contentTintColor = .secondaryLabelColor
        button.isBordered = false
        button.bezelStyle = .inline
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 28).isActive = true
        button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setAccessibilityLabel(LT("Home", a11yKey))
    }

    // MARK: 引擎徽章与菜单

    /// 用当前引擎品牌色重绘圆形首字母徽章（零远程图标）
    func refreshEngineIcon() {
        engineBadge?.removeFromSuperview()
        let engine = SearchEngine.current
        let badge = NSView()
        badge.wantsLayer = true
        badge.layer?.backgroundColor = engine.brandColor.cgColor
        badge.layer?.cornerRadius = 11
        badge.layer?.cornerCurve = .continuous
        badge.translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: engine.monogram)
        label.font = .systemFont(ofSize: 11, weight: .bold)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: badge.centerYAnchor)
        ])
        engineButton.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: engineButton.leadingAnchor),
            badge.trailingAnchor.constraint(equalTo: engineButton.trailingAnchor),
            badge.topAnchor.constraint(equalTo: engineButton.topAnchor),
            badge.bottomAnchor.constraint(equalTo: engineButton.bottomAnchor)
        ])
        engineBadge = badge
        engineButton.setAccessibilityLabel(engine.displayName)
    }

    @objc private func engineChanged() { refreshEngineIcon() }

    @objc private func engineClicked() {
        let menu = NSMenu()
        for engine in SearchEngine.allCases {
            let item = NSMenuItem(title: engine.displayName,
                                  action: #selector(enginePicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = engine.rawValue
            item.state = engine == SearchEngine.current ? .on : .off
            menu.addItem(item)
        }
        guard let event = NSApp.currentEvent else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: engineButton)
    }

    @objc private func enginePicked(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String else { return }
        Preferences.set(raw, for: .quickSearchEngine)
        NotificationCenter.default.post(name: .pinbarSearchEngineChanged, object: nil)
    }

    // MARK: 按钮与输入

    @objc private func backgroundClicked() { onOpenBackground?() }

    @objc private func settingsClicked() { onOpenSettings?() }

    func control(_ control: NSControl, textView: NSTextView,
                 doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            submit()
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            window?.makeFirstResponder(nil)
            return true
        }
        return false
    }

    private func submit() {
        let text = textField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        onSearchSubmit?(text)
        textField.stringValue = ""
        window?.makeFirstResponder(nil)
    }

    /// 外部快捷键聚焦搜索框；LSUIElement 下默认不自动抢焦。
    func focusSearch() {
        window?.makeFirstResponder(textField)
    }

    /// 壁纸浅/深文字模式：调整输入框与图标色调（材质背景本身不变）
    func applyContentStyle(lightContent: Bool) {
        applyCardChrome(lightContent: lightContent)
        textField.textColor = lightContent ? NSColor.white.withAlphaComponent(0.92) : .labelColor
        let tint: NSColor = lightContent
            ? NSColor.white.withAlphaComponent(0.72)
            : .secondaryLabelColor
        wallpaperButton.contentTintColor = tint
        settingsButton.contentTintColor = tint
    }

    /// 卡片化磨砂外观：半透明实色底 + 明确描边，保证深/浅壁纸下胶囊栏都清晰可辨。
    /// 本视图是普通 NSView，其 layer 底色可正常合成；半透明下父级毛玻璃透出形成磨砂感。
    private func applyCardChrome(lightContent: Bool) {
        guard let layer else { return }
        if lightContent {
            // 深壁纸：偏白半透明底 + 亮边，形成浅色磨砂卡片轮廓
            layer.backgroundColor = NSColor.white.withAlphaComponent(0.22).cgColor
            layer.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor
        } else {
            // 浅壁纸 / 无壁纸：语义控制底色半透明 + 常规分隔描边
            layer.backgroundColor = NSColor.controlBackgroundColor
                .withAlphaComponent(0.6)
                .resolvedCGColor(for: effectiveAppearance)
            layer.borderColor = NSColor.separatorColor.withAlphaComponent(0.5).cgColor
        }
    }
}
