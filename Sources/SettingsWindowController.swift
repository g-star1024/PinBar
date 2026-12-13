import Cocoa
import WebKit

extension Notification.Name {
    static let pinbarOpenSettings = Notification.Name("pinbar.openSettings")
    static let pinbarWebConfigChanged = Notification.Name("pinbar.webConfigChanged")
}

/// 设置窗口：左侧分类列表 + 右侧滚动内容，窗口标题跟随当前分栏
final class SettingsWindowController: NSWindowController, NSSearchFieldDelegate, NSWindowDelegate {

    static let shared = SettingsWindowController()

    // 通用
    let restoreSessionSwitch = NSSwitch()
    let hoverSwitch = NSSwitch()
    let homeField = NSTextField()
    let iconRoundedSwitch = NSSwitch()
    let searchPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let uaPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let sizePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let newTabExternalSwitch = NSSwitch()
    let bookmarksNewTabSwitch = NSSwitch()
    // 功能
    let icloudSwitch = NSSwitch()
    let adblockSwitch = NSSwitch()
    let inspectorSwitch = NSSwitch()
    // v0.9.0：底部工具栏脚本管理入口
    let scriptToolbarSwitch = NSSwitch()
    // 高级
    let locationSwitch = NSSwitch()
    let autoClearSwitch = NSSwitch()
    let clearCacheOnQuitSwitch = NSSwitch()
    let cacheCleanupPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let autoDestroySwitch = NSSwitch()
    let darkModeSwitch = NSSwitch()
    // v0.3.0：外观主题 / 隐私 / 移动端优化 / 代理
    let themePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let privacySwitch = NSSwitch()
    let antiTrackingSwitch = NSSwitch()
    let mobileOptSwitch = NSSwitch()
    let proxyTypePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let proxyHostField = NSTextField()
    let proxyPortField = NSTextField()
    let proxyStatusField = NSTextField(labelWithString: "")
    let homeBackgroundPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let homeColorWell = NSColorWell()
    var homeImageButtons: [NSButton] = []
    /// 内置壁纸缩略图条（仅壁纸模式启用），按钮 tag 存壁纸枚举序号
    var wallpaperButtons: [NSButton] = []
    var wallpaperRow: NSView?

    private var paneCache: [String: NSView] = [:]
    private var aiSettingsController: AISettingsViewController?
    private var mcpSettingsController: MCPSettingsViewController?
    private var skillsSettingsController: SkillsSettingsViewController?
    private var sidebarButtons = Array<(id: String, view: SidebarRowView)>()
    private var sidebarGroupLabels = [SidebarGroup: NSTextField]()
    private var sidebarSearchField: NSSearchField?
    private var contentScroll: NSScrollView!
    private var contentHost: NSView!
    /// 控件接线只做一次（通用/功能两个 pane 都会调 wireSwitches）
    var switchesWired = false
    private var themeObserver: NSObjectProtocol?
    private var backgroundObserver: NSObjectProtocol?

    /// v0.3.1 重构：左侧分类列表 + 右侧滚动内容（macOS 原生 System Settings 风格）
    private static let tabs: [(id: String, title: String, symbol: String, fallback: String)] = [
        ("general", "pane.general", "gearshape", "gearshape"),
        ("appearance", "pane.appearance", "paintbrush", "paintbrush"),
        ("privacy", "pane.privacy", "shield", "shield"),
        ("features", "pane.features", "square.grid.2x2", "square.grid.2x2"),
        ("scripts", "pane.scripts", "chevron.left.forwardslash.chevron.right", "doc.text"),
        ("ai", "settings.title", "sparkles", "cpu"),
        ("mcp", "mcp.title", "cube.connected.to.folder", "cube"),
        ("skills", "skills.title", "wand.and.stars", "star"),
        ("pro", "pane.pro", "crown", "star"),
        ("about", "pane.about", "info.circle", "info.circle"),
        ("help", "help.title", "questionmark.circle", "questionmark.circle")
    ]

    private enum SidebarGroup: String, CaseIterable {
        case common
        case automation
        case intelligence
        case support

        var title: String { L("settings.sidebar.group.\(rawValue)") }

        var tabIDs: [String] {
            switch self {
            case .common: return ["general", "appearance", "privacy", "features"]
            case .automation: return ["scripts"]
            case .intelligence: return ["ai", "mcp", "skills"]
            case .support: return ["pro", "about", "help"]
            }
        }
    }

    private static let searchKeywords: [String: String] = [
        "general": "general basic startup restore session home homepage search engine user agent 通用 基础 启动 恢复 会话 主页 首页 搜索引擎",
        "appearance": "appearance theme dark light wallpaper background icon rounded 外观 主题 深色 浅色 壁纸 背景 图标 圆角",
        "privacy": "privacy ads adblock tracking anti fingerprint proxy location cache clear cleaning 隐私 广告 拦截 跟踪 指纹 代理 位置 缓存 清理",
        "features": "features icloud cloud sync inspector mobile optimize bookmarks new tab external download 功能 云同步 检查器 移动端 书签 标签页 外部 下载",
        "scripts": "scripts userscript user script javascript css tampermonkey greasyfork 脚本 用户脚本 油猴",
        "ai": "ai assistant chat model provider openai claude gemini 人工智能 助手 模型",
        "mcp": "mcp model context protocol server tools 工具 服务器",
        "skills": "skills skill prompt instructions 技能 提示词",
        "pro": "pro premium license unlock 专业版 高级 会员 授权",
        "about": "about version updates check 关于 版本 更新",
        "help": "help support guide feedback faq 帮助 支持 指南 常见问题 反馈"
    ]

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 540),
                              styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 720, height: 480)
        super.init(window: window)
        window.delegate = self
        buildChrome()
        selectTab("general")
        themeObserver = NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.sidebarButtons.forEach { $0.view.applyTheme() }
        }
        // 首页背景卡片改动时实时反向同步下拉项与壁纸选中态（无需重开设置窗）
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: .pinbarHomeBackgroundChanged, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.isWindowLoaded, self.window?.isVisible == true else { return }
            self.homeBackgroundPopup.selectItem(at: self.homeBackgroundIndex())
            self.updateHomeBackgroundControls()
        }
    }

    deinit {
        if let themeObserver {
            NotificationCenter.default.removeObserver(themeObserver)
        }
        if let backgroundObserver {
            NotificationCenter.default.removeObserver(backgroundObserver)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showSettings(pane: String = "general") {
        syncState()
        selectTab(pane)
        if window?.isVisible == false {
            window?.center()
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - 左侧列表 + 右侧滚动内容

    private func buildChrome() {
        let container = DynamicColorView(frame: NSRect(x: 0, y: 0, width: 780, height: 540))
        container.dynamicBackgroundColor = .windowBackgroundColor

        // 左侧 sidebar 使用系统材质，自动适配深浅色，避免半透明灰色叠成重底
        let sidebar = NSVisualEffectView()
        sidebar.material = Glass.sidebar
        sidebar.blendingMode = .behindWindow
        sidebar.state = .active
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(sidebar)

        let searchField = NSSearchField()
        searchField.placeholderString = L("settings.sidebar.search_placeholder")
        searchField.font = Typography.body()
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(sidebarSearchChanged(_:))
        searchField.setAccessibilityLabel(searchField.placeholderString)
        searchField.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(searchField)
        sidebarSearchField = searchField

        // 分组较多且窗口可缩小，列表单独滚动；搜索框保持固定。
        let sidebarScroll = NSScrollView()
        sidebarScroll.drawsBackground = false
        sidebarScroll.borderType = .noBorder
        sidebarScroll.hasVerticalScroller = true
        sidebarScroll.autohidesScrollers = true
        sidebarScroll.verticalScroller?.controlSize = .small
        sidebarScroll.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(sidebarScroll)

        let sidebarList = FlippedContentView()
        sidebarList.translatesAutoresizingMaskIntoConstraints = false
        sidebarScroll.documentView = sidebarList

        let sidebarStack = NSStackView()
        sidebarStack.orientation = .vertical
        sidebarStack.spacing = 2
        sidebarStack.alignment = .leading
        sidebarStack.edgeInsets = NSEdgeInsets(top: Spacing.xs, left: Spacing.s,
                                               bottom: Spacing.s, right: Spacing.s)
        sidebarStack.translatesAutoresizingMaskIntoConstraints = false
        sidebarList.addSubview(sidebarStack)

        for group in SidebarGroup.allCases {
            if group != .common, let previous = sidebarStack.arrangedSubviews.last {
                sidebarStack.setCustomSpacing(Spacing.s, after: previous)
            }
            let label = NSTextField(labelWithString: group.title)
            label.font = Typography.micro(.semibold)
            label.textColor = .tertiaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
            sidebarStack.addArrangedSubview(label)
            label.widthAnchor.constraint(
                equalTo: sidebarStack.widthAnchor,
                constant: -(Spacing.s * 2)
            ).isActive = true
            sidebarStack.setCustomSpacing(Spacing.xs, after: label)
            sidebarGroupLabels[group] = label

            for id in group.tabIDs {
                guard let def = Self.tabs.first(where: { $0.id == id }) else { continue }
                let row = SidebarRowView(title: Self.tabTitle(def), symbol: def.symbol,
                                         fallback: def.fallback)
                row.onTap = { [weak self] in self?.selectTab(def.id) }
                sidebarStack.addArrangedSubview(row)
                row.widthAnchor.constraint(
                    equalTo: sidebarStack.widthAnchor,
                    constant: -(Spacing.s * 2)
                ).isActive = true
                sidebarButtons.append((def.id, row))
            }
        }

        let separator = DynamicColorView()
        separator.dynamicBackgroundColor = NSColor.separatorColor.withDynamicAlphaComponent(0.28)
        separator.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(separator)

        // 右侧滚动内容：分组卡片多时垂直滚动，彻底解决溢出裁切
        contentScroll = NSScrollView()
        contentScroll.drawsBackground = false
        contentScroll.hasVerticalScroller = true
        contentScroll.verticalScroller?.controlSize = .small
        contentScroll.borderType = .noBorder
        contentScroll.autohidesScrollers = true
        contentScroll.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(contentScroll)

        contentHost = FlippedContentView()
        contentHost.translatesAutoresizingMaskIntoConstraints = false
        contentScroll.documentView = contentHost

        NSLayoutConstraint.activate([
            sidebar.topAnchor.constraint(equalTo: container.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            sidebar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 190),

            searchField.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: Spacing.m),
            searchField.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: Spacing.m),
            searchField.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -Spacing.m),
            searchField.heightAnchor.constraint(equalToConstant: 28),

            sidebarScroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: Spacing.s),
            sidebarScroll.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            sidebarScroll.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            sidebarScroll.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),

            sidebarList.topAnchor.constraint(equalTo: sidebarScroll.contentView.topAnchor),
            sidebarList.leadingAnchor.constraint(equalTo: sidebarScroll.contentView.leadingAnchor),
            sidebarList.trailingAnchor.constraint(equalTo: sidebarScroll.contentView.trailingAnchor),
            sidebarList.widthAnchor.constraint(equalTo: sidebarScroll.contentView.widthAnchor),
            sidebarList.bottomAnchor.constraint(equalTo: sidebarStack.bottomAnchor),

            sidebarStack.topAnchor.constraint(equalTo: sidebarList.topAnchor),
            sidebarStack.leadingAnchor.constraint(equalTo: sidebarList.leadingAnchor),
            sidebarStack.trailingAnchor.constraint(equalTo: sidebarList.trailingAnchor),

            separator.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            separator.widthAnchor.constraint(equalToConstant: 1),
            separator.topAnchor.constraint(equalTo: container.topAnchor),
            separator.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            contentScroll.topAnchor.constraint(equalTo: container.topAnchor),
            contentScroll.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 1),
            contentScroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            contentScroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            contentHost.widthAnchor.constraint(equalTo: contentScroll.contentView.widthAnchor),
            contentHost.heightAnchor.constraint(greaterThanOrEqualTo: contentScroll.contentView.heightAnchor)
        ])

        window?.contentView = container
    }

    private func selectTab(_ id: String) {
        if let row = sidebarButtons.first(where: { $0.id == id })?.view, row.isHidden {
            sidebarSearchField?.stringValue = ""
            filterSidebar(with: "")
        }
        for (tid, view) in sidebarButtons {
            view.setSelected(tid == id)
        }
        if let def = Self.tabs.first(where: { $0.id == id }) {
            window?.title = Self.tabTitle(def)
        }
        let wasCached = paneCache[id] != nil
        let pane = cachedPane(id)
        let isScriptsPane = id == "scripts"
        let isEdgeToEdgePane = isScriptsPane || id == "ai" || id == "mcp" || id == "skills"
        contentHost.subviews.forEach { $0.removeFromSuperview() }
        pane.translatesAutoresizingMaskIntoConstraints = false
        contentHost.addSubview(pane)
        NSLayoutConstraint.activate([
            pane.topAnchor.constraint(equalTo: contentHost.topAnchor, constant: isEdgeToEdgePane ? 0 : 18),
            pane.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor, constant: isEdgeToEdgePane ? 0 : 24),
            pane.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor, constant: isEdgeToEdgePane ? 0 : -24),
            pane.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor, constant: isEdgeToEdgePane ? 0 : -18)
        ])
        if isScriptsPane {
            ScriptEditorWindowController.shared.prepareForSettingsDisplay(shouldReload: wasCached)
        }
        // FlippedContentView 以左上角为原点，切换分栏后回到顶部
        contentScroll.contentView.scroll(to: .zero)
        contentScroll.reflectScrolledClipView(contentScroll.contentView)
    }

    private func cachedPane(_ id: String) -> NSView {
        if let cached = paneCache[id] { return cached }
        let view: NSView
        switch id {
        case "general": view = buildGeneralPane()
        case "appearance": view = buildAppearancePane()
        case "privacy": view = buildPrivacyPane()
        case "features": view = buildFeaturesPane()
        case "scripts": view = ScriptEditorWindowController.shared.settingsContentView
        case "pro": view = buildProPane()
        case "about": view = buildAboutPane()
        case "help": view = HelpCenterPane.makeView()
        case "ai":
            let controller = AISettingsViewController()
            aiSettingsController = controller
            view = controller.view
        case "mcp":
            let controller = MCPSettingsViewController()
            mcpSettingsController = controller
            view = controller.view
        case "skills":
            let controller = SkillsSettingsViewController()
            skillsSettingsController = controller
            view = controller.view
        default: view = NSView()
        }
        paneCache[id] = view
        return view
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field === sidebarSearchField else { return }
        filterSidebar(with: field.stringValue)
    }

    @objc private func sidebarSearchChanged(_ sender: NSSearchField) {
        filterSidebar(with: sender.stringValue)
    }

    private func filterSidebar(with query: String) {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        let queryTokens = normalizedQuery.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
        var visibleGroups = Set<SidebarGroup>()

        for (id, row) in sidebarButtons {
            let def = Self.tabs.first { $0.id == id }
            let title = def.map { Self.tabTitle($0) } ?? ""
            let keywords = Self.searchKeywords[id] ?? ""
            let searchable = "\(title) \(id) \(keywords)"
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            let matches = queryTokens.isEmpty || queryTokens.allSatisfy {
                searchable.localizedCaseInsensitiveContains($0)
            }
            row.isHidden = !matches
            if matches {
                if let group = SidebarGroup.allCases.first(where: { $0.tabIDs.contains(id) }) {
                    visibleGroups.insert(group)
                }
            }
        }

        for (group, label) in sidebarGroupLabels {
            label.isHidden = !visibleGroups.contains(group)
        }
    }

    private static func tabTitle(_ tab: (id: String, title: String, symbol: String, fallback: String)) -> String {
        switch tab.id {
        case "help": return LT("HelpCenter", tab.title)
        case "ai": return LT("AI", tab.title)
        case "mcp": return LT("MCP", tab.title)
        case "skills": return LT("Skills", tab.title)
        default: return L(tab.title)
        }
    }

    // MARK: - 状态同步 & 动作

    func syncState() {
        sessionStateSync()
    }

    private func sessionStateSync() {
        hoverSwitch.state = Preferences.bool(.hoverToOpen) ? .on : .off
        iconRoundedSwitch.state = Preferences.bool(.iconRounded) ? .on : .off
        newTabExternalSwitch.state = Preferences.openNewTabInPanel ? .on : .off
        bookmarksNewTabSwitch.state = Preferences.bool(.openBookmarksInNewTab) ? .on : .off
        adblockSwitch.state = AdBlocker.shared.isEnabled ? .on : .off
        scriptToolbarSwitch.state = Preferences.scriptToolbarButtonEnabled ? .on : .off
        #if DEBUG
        inspectorSwitch.isEnabled = true
        inspectorSwitch.state = Preferences.bool(.allowInspector) ? .on : .off
        #else
        inspectorSwitch.isEnabled = false
        inspectorSwitch.state = .off
        #endif
        locationSwitch.state = Preferences.bool(.locationOverride) ? .on : .off
        autoClearSwitch.state = Preferences.bool(.autoClearCache) ? .on : .off
        clearCacheOnQuitSwitch.state = Preferences.bool(.clearCacheOnQuit) ? .on : .off
        let cleanupDays = Preferences.integer(.periodicCacheCleanupDays)
        let cleanupOptions = [0, 1, 7, 30]
        cacheCleanupPopup.selectItem(at: cleanupOptions.firstIndex(of: cleanupDays) ?? 0)
        autoDestroySwitch.state = Preferences.bool(.autoDestroy) ? .on : .off
        darkModeSwitch.state = Preferences.bool(.darkMode) ? .on : .off
        // v0.3.0
        privacySwitch.state = Preferences.privacyProtectionEnabled ? .on : .off
        antiTrackingSwitch.state = Preferences.antiTrackingEnabled ? .on : .off
        mobileOptSwitch.state = Preferences.mobileOptimizeEnabled ? .on : .off
        themePopup.selectItem(at: max(0, ThemeManager.themes.firstIndex {
            $0.id == (Preferences.string(.themeID) ?? "indigo")
        } ?? 0))
        let proxy = ProxySettings.current
        let proxyMode = Preferences.bool(.proxyEnabled) ? (proxy.type == "socks5" ? 2 : 1) : 0
        proxyTypePopup.selectItem(at: proxyMode)
        updateProxyFieldStates()
        proxyHostField.stringValue = proxy.host
        proxyPortField.stringValue = proxy.port > 0 ? String(proxy.port) : ""
        proxyStatusField.stringValue = proxy.enabled && !ProxySettings.supportsCustomWebProxy
            ? L("proxy.err_requires_macos14") : ""
        homeField.stringValue = Preferences.homeURL
        homeField.placeholderString = L("settings.home.placeholder")
        homeBackgroundPopup.selectItem(at: homeBackgroundIndex())
        homeColorWell.color = Self.homeBackgroundColor()
        updateHomeBackgroundControls()

        searchPopup.selectItem(withTitle: searchEngineTitle())
        uaPopup.selectItem(at: uaIndex())
        selectCurrentSize()
        restoreSessionSwitch.state = Preferences.bool(.restoreLastSession) ? .on : .off
    }

    private func searchEngineTitle() -> String {
        SearchEngine.current.displayName
    }

    func uaIndex() -> Int {
        if let id = Preferences.string(.devicePreset),
           let preset = DevicePresets.all.first(where: { $0.id == id }),
           let idx = Self.uaOptions.firstIndex(where: { $0.1 == preset.userAgent }) {
            return idx
        }
        return Self.uaOptions.firstIndex { $0.1 == Preferences.string(.customUserAgent) } ?? 0
    }

    func sizeIndex() -> Int {
        let sizes = Self.sizeOptions
        if let idx = sizes.firstIndex(where: {
            abs($0.1 - Preferences.panelWidth) < 1 && abs($0.2 - Preferences.panelHeight) < 1
        }) { return idx }
        return -1
    }

    private func selectCurrentSize() {
        if let index = sizePopup.menu?.items.firstIndex(where: { $0.tag == 9001 }) {
            sizePopup.removeItem(at: index)
        }
        let index = sizeIndex()
        guard index < 0 else {
            sizePopup.selectItem(at: index)
            return
        }
        let title = "\(Int(Preferences.panelWidth))×\(Int(Preferences.panelHeight))（\(L("settings.size.custom"))）"
        sizePopup.addItem(withTitle: title)
        sizePopup.lastItem?.tag = 9001
        sizePopup.selectItem(at: sizePopup.numberOfItems - 1)
    }

    /// 与 MenubarX 设备矩阵一致（REA 提取的 8 档 UA）
    static var uaOptions: [(String, String?)] {
        DevicePresets.all.map { ($0.title, $0.userAgent) }
    }

    static var sizeOptions: [(String, CGFloat, CGFloat)] {
        WindowSizes.all.map { ($0.titleKey, $0.width, $0.height) }
    }

    func notifyWebConfig() {
        NotificationCenter.default.post(name: .pinbarWebConfigChanged, object: nil)
    }

    @objc func switchChanged(_ sender: NSSwitch) {
        let on = sender.state == .on
        switch sender {
        case hoverSwitch:
            Preferences.set(on, for: .hoverToOpen)
            PanelManager.shared.applyHoverPreference()
        case iconRoundedSwitch:
            Preferences.set(on, for: .iconRounded)
            NotificationCenter.default.post(name: .pinbarBookmarksChanged, object: nil)
        case newTabExternalSwitch: Preferences.openNewTabInPanel = on
        case bookmarksNewTabSwitch: Preferences.set(on, for: .openBookmarksInNewTab)
        case adblockSwitch:
            AdBlocker.shared.isEnabled = on
            notifyWebConfig()
        case inspectorSwitch:
            Preferences.set(on, for: .allowInspector)
            notifyWebConfig()
        case locationSwitch:
            Preferences.set(on, for: .locationOverride)
            notifyWebConfig()
        case autoClearSwitch: Preferences.set(on, for: .autoClearCache)
        case clearCacheOnQuitSwitch: Preferences.set(on, for: .clearCacheOnQuit)
        case autoDestroySwitch: Preferences.set(on, for: .autoDestroy)
        case darkModeSwitch:
            Preferences.set(on, for: .darkMode)
            notifyWebConfig()
        case privacySwitch:
            Preferences.privacyProtectionEnabled = on
            notifyWebConfig()
        case antiTrackingSwitch:
            Preferences.antiTrackingEnabled = on
            notifyWebConfig()
        case mobileOptSwitch:
            Preferences.mobileOptimizeEnabled = on
            notifyWebConfig()
        case restoreSessionSwitch:
            Preferences.set(on, for: .restoreLastSession)
        case scriptToolbarSwitch:
            // 仅控制工具栏按钮可见性，不影响 WebView 配置，无需 notifyWebConfig。
            Preferences.scriptToolbarButtonEnabled = on
        default: break
        }
    }

    @objc func saveHomeURL() {
        var value = homeField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            Preferences.homeURL = ""
            homeField.stringValue = ""
            return
        }
        if !(value.hasPrefix("http://") || value.hasPrefix("https://")) {
            value = "https://" + value
        }
        guard let url = URL(string: value), url.host != nil else {
            homeField.stringValue = Preferences.homeURL
            return
        }
        value = url.absoluteString
        Preferences.set(value, for: .homeURL)
        homeField.stringValue = value
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field === homeField else { return }
        saveHomeURL()
    }

    @objc func searchChanged() {
        let engines = SearchEngine.allCases
        guard engines.indices.contains(searchPopup.indexOfSelectedItem) else { return }
        Preferences.set(engines[searchPopup.indexOfSelectedItem].rawValue, for: .quickSearchEngine)
        NotificationCenter.default.post(name: .pinbarSearchEngineChanged, object: nil)
    }

    @objc func uaChanged() {
        let ua = Self.uaOptions[uaPopup.indexOfSelectedItem].1
        Preferences.set(ua, for: .customUserAgent)
        Preferences.set(DevicePresets.id(forUserAgent: ua), for: .devicePreset)
        notifyWebConfig()
    }

    @objc func sizeChanged() {
        let index = sizePopup.indexOfSelectedItem
        guard Self.sizeOptions.indices.contains(index) else { return }
        if let index = sizePopup.menu?.items.firstIndex(where: { $0.tag == 9001 }) {
            sizePopup.removeItem(at: index)
        }
        let option = Self.sizeOptions[index]
        Preferences.panelWidth = option.1
        Preferences.panelHeight = option.2
        PanelManager.shared.applyPanelSize()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        window?.makeFirstResponder(nil)
        saveHomeURL()
        if paneCache["scripts"] != nil,
           !ScriptEditorWindowController.shared.confirmBeforeSettingsClose() {
            return false
        }
        return true
    }

    /// v0.3.0：主题切换（accent 即时刷新，全窗口生效）
    @objc func themeChanged() {
        let index = themePopup.indexOfSelectedItem
        guard index >= 0, index < ThemeManager.themes.count else { return }
        ThemeManager.set(ThemeManager.themes[index].id)
    }

    /// v0.3.0：代理表单修改 / 应用
    @objc func proxyFieldEdited() {
        proxyStatusField.stringValue = ""
        updateProxyFieldStates()
    }

    private func updateProxyFieldStates() {
        let customProxy = proxyTypePopup.indexOfSelectedItem > 0
        proxyHostField.isEnabled = customProxy
        proxyPortField.isEnabled = customProxy
    }

    @objc func applyProxy() {
        let mode = proxyTypePopup.indexOfSelectedItem
        let config = ProxySettings.Config(
            enabled: mode > 0,
            type: mode == 2 ? "socks5" : "http",
            host: proxyHostField.stringValue.trimmingCharacters(in: .whitespaces),
            port: Int(proxyPortField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0)
        if let err = ProxySettings.apply(config) {
            proxyStatusField.stringValue = err
        } else {
            proxyStatusField.stringValue = L(mode == 0 ? "proxy.status_off" : "proxy.status_on")
        }
    }

    @objc func openScriptsFolder() {
        NSWorkspace.shared.open(ScriptManager.folderURL)
    }

    /// 在设置中心打开完整脚本管理器。
    @objc func showScripts() {
        showSettings(pane: "scripts")
    }

    /// 兼容旧调用点。
    @objc func openScriptEditor() {
        showScripts()
    }

    @objc func showDownloadManager() {
        DownloadManager.shared.showManager()
    }

    /// 背景下拉项序号：0 系统 / 1 纯色 / 2 图片 / 3 壁纸
    private static let homeBackgroundModes = ["system", "color", "image", "wallpaper"]

    func homeBackgroundIndex() -> Int {
        Self.homeBackgroundModes.firstIndex(of: Preferences.homeBackgroundMode) ?? 0
    }

    static func homeBackgroundColor() -> NSColor {
        let value = Preferences.homeBackgroundColorHex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard value.count == 6, let rgb = UInt64(value, radix: 16) else { return .underPageBackgroundColor }
        return NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                       green: CGFloat((rgb >> 8) & 0xFF) / 255,
                       blue: CGFloat(rgb & 0xFF) / 255,
                       alpha: 1)
    }

    func updateHomeBackgroundControls() {
        let index = homeBackgroundIndex()
        homeColorWell.isEnabled = index == 1
        homeImageButtons.forEach { $0.isEnabled = index == 2 }
        wallpaperRow?.isHidden = index != 3
        updateWallpaperSelection()
    }

    /// 按当前 wallpaperID 刷新缩略图选中边框（选中项 controlAccent 描边）
    func updateWallpaperSelection() {
        let selectedID = Preferences.homeWallpaperID
        for button in wallpaperButtons {
            guard HomeWallpaper.allCases.indices.contains(button.tag) else { continue }
            let isSelected = HomeWallpaper.allCases[button.tag].rawValue == selectedID
            button.layer?.borderWidth = isSelected ? 2 : 0
        }
    }

    private func notifyHomeBackgroundChanged() {
        // 背景改动统一走专用通知；书签通知保留，确保旧的 configure 刷新监听仍触发
        NotificationCenter.default.post(name: .pinbarHomeBackgroundChanged, object: nil)
        NotificationCenter.default.post(name: .pinbarBookmarksChanged, object: nil)
    }

    @objc func homeBackgroundChanged() {
        let modes = Self.homeBackgroundModes
        guard modes.indices.contains(homeBackgroundPopup.indexOfSelectedItem) else { return }
        let mode = modes[homeBackgroundPopup.indexOfSelectedItem]
        Preferences.homeBackgroundMode = mode
        // 首次切到壁纸且尚未选过：默认首张，避免壁纸模式无 wallpaperID 而回退系统
        if mode == "wallpaper", Preferences.homeWallpaperID == nil {
            Preferences.homeWallpaperID = HomeWallpaper.allCases.first?.rawValue
        }
        updateHomeBackgroundControls()
        notifyHomeBackgroundChanged()
    }

    /// 点选某张内置壁纸：写入 wallpaperID 并确保处于壁纸模式
    @objc func wallpaperPicked(_ sender: NSButton) {
        guard HomeWallpaper.allCases.indices.contains(sender.tag) else { return }
        Preferences.homeWallpaperID = HomeWallpaper.allCases[sender.tag].rawValue
        Preferences.homeBackgroundMode = "wallpaper"
        homeBackgroundPopup.selectItem(at: homeBackgroundIndex())
        updateHomeBackgroundControls()
        notifyHomeBackgroundChanged()
    }

    @objc func homeColorChanged() {
        let color = homeColorWell.color.usingColorSpace(.sRGB) ?? homeColorWell.color
        Preferences.homeBackgroundColorHex = String(format: "#%02X%02X%02X",
            Int(round(color.redComponent * 255)),
            Int(round(color.greenComponent * 255)),
            Int(round(color.blueComponent * 255)))
        notifyHomeBackgroundChanged()
    }

    @objc func chooseHomeBackgroundImage() {
        // 选图与复制逻辑与首页背景卡片共用 HomeBackgroundStore
        guard let path = HomeBackgroundStore.chooseAndImportImage() else { return }
        Preferences.homeBackgroundImagePath = path
        Preferences.homeBackgroundMode = "image"
        homeBackgroundPopup.selectItem(at: 2)
        updateHomeBackgroundControls()
        notifyHomeBackgroundChanged()
    }

    @objc func clearHomeBackgroundImage() {
        if let path = Preferences.homeBackgroundImagePath {
            try? FileManager.default.removeItem(atPath: path)
        }
        Preferences.homeBackgroundImagePath = nil
        Preferences.homeBackgroundMode = "system"
        homeBackgroundPopup.selectItem(at: 0)
        updateHomeBackgroundControls()
        notifyHomeBackgroundChanged()
    }

    /// 配置导出（本站设置 + 脚本 + 白名单）
    @objc func exportConfig() {
        BackupManagerUI.presentExport()
    }

    /// 配置导入：先选择文件，再勾选恢复类别。
    @objc func importConfig() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        guard let window else { return }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url,
                  let data = try? Data(contentsOf: url) else { return }
            BackupManagerUI.presentImport(data: data)
        }
    }

    @objc func checkForUpdates() {
        guard let window,
              let url = URL(string: "https://api.github.com/repos/g-star1024/PinBar/releases/latest") else { return }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("PinBar", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: ProxySettings.makeURLSessionConfiguration(ephemeral: true))
        session.dataTask(with: request) { [weak self, weak window] data, response, error in
            DispatchQueue.main.async {
                guard let window else { return }
                let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
                guard error == nil,
                      (response as? HTTPURLResponse)?.statusCode == 200,
                      let data,
                      let release = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let tag = release["tag_name"] as? String else {
                    self?.presentMessage(L("settings.update_failed"), in: window)
                    return
                }
                let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
                if latest.compare(current, options: .numeric) == .orderedDescending {
                    let alert = NSAlert()
                    alert.messageText = String(format: L("settings.update_available"), latest)
                    alert.informativeText = "v\(current) → \(tag)"
                    alert.addButton(withTitle: L("settings.update_download"))
                    alert.addButton(withTitle: L("dialog.cancel"))
                    alert.beginSheetModal(for: window) { response in
                        guard response == .alertFirstButtonReturn,
                              let releaseURL = (release["html_url"] as? String).flatMap(URL.init) else { return }
                        NSWorkspace.shared.open(releaseURL)
                    }
                } else {
                    let alert = NSAlert()
                    alert.messageText = L("settings.up_to_date")
                    alert.informativeText = "v\(current)"
                    alert.addButton(withTitle: L("dialog.ok"))
                    alert.beginSheetModal(for: window) { _ in }
                }
            }
        }.resume()
    }

    private func presentMessage(_ message: String, in window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: L("dialog.ok"))
        alert.beginSheetModal(for: window) { _ in }
    }

    @objc func clearBrowsingData() {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = L("settings.clear.confirm")
        alert.addButton(withTitle: L("dialog.ok"))
        alert.addButton(withTitle: L("dialog.cancel"))
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            PrivacyDataManager.shared.clearAllWebsiteData { [weak self] in
                guard let self, let window = self.window else { return }
                self.presentMessage(L("settings.data_cleared"), in: window)
            }
        }
    }

    @objc func deleteAllBookmarks() {
        let alert = NSAlert()
        alert.messageText = L("bookmarks.delete_all_confirm_title")
        alert.informativeText = L("bookmarks.delete_all_confirm_message")
        alert.alertStyle = .critical
        alert.addButton(withTitle: L("bookmarks.delete_all_confirm"))
        alert.addButton(withTitle: L("dialog.cancel"))
        guard let window else {
            if alert.runModal() == .alertFirstButtonReturn {
                BookmarkManager.shared.removeAll()
            }
            return
        }
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn {
                BookmarkManager.shared.removeAll()
            }
        }
    }

    @objc func clearCacheOnly() {
        PrivacyDataManager.shared.clearCache { [weak self] in
            guard let self, let window = self.window else { return }
            self.presentMessage(L("settings.cache_cleared"), in: window)
        }
    }

    @objc func cacheCleanupChanged() {
        let options = [0, 1, 7, 30]
        let index = cacheCleanupPopup.indexOfSelectedItem
        guard options.indices.contains(index) else { return }
        Preferences.set(options[index], for: .periodicCacheCleanupDays)
        PrivacyDataManager.shared.schedulePeriodicCleanup()
    }
}

/// 卡片、分隔线等使用 CALayer 背景的视图；在系统深浅色切换后重新解析动态颜色。
class DynamicColorView: NSView {
    var dynamicBackgroundColor: NSColor? { didSet { updateColors() } }
    var dynamicBorderColor: NSColor? { didSet { updateColors() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        layer?.backgroundColor = (dynamicBackgroundColor ?? .clear).resolvedCGColor(
            for: effectiveAppearance
        )
        layer?.borderColor = dynamicBorderColor?.resolvedCGColor(for: effectiveAppearance)
    }
}

private final class FlippedContentView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - 左侧列表行（图标 + 文案，选中 accent 胶囊）

final class SidebarRowView: NSControl {
    var onTap: (() -> Void)?
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var selected = false

    init(title: String, symbol: String, fallback: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Radius.control
        layer?.cornerCurve = .continuous

        icon.image = NSImage(systemSymbolName: symbol,
                             accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: fallback, accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 17).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 17).isActive = true

        label.stringValue = title
        label.font = Typography.emphasized()
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)

        addSubview(icon)
        addSubview(label)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(greaterThanOrEqualToConstant: 156),
            heightAnchor.constraint(equalToConstant: 34),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 9),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setSelected(_ selected: Bool) {
        self.selected = selected
        applyTheme()
    }

    /// 主题或系统外观切换后重绘选中态
    func applyTheme() {
        let background = selected
            ? ThemeManager.accent.withDynamicAlphaComponent(0.16)
            : NSColor.clear
        layer?.backgroundColor = background.resolvedCGColor(for: effectiveAppearance)
        icon.contentTintColor = selected ? ThemeManager.accent : .secondaryLabelColor
        label.textColor = selected ? ThemeManager.accent : .labelColor
        label.font = selected ? Typography.emphasized(.medium) : Typography.emphasized()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    override func mouseDown(with event: NSEvent) {
        onTap?()
    }
}
