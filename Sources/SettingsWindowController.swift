import Cocoa
import WebKit

extension Notification.Name {
    static let pinbarOpenSettings = Notification.Name("pinbar.openSettings")
    static let pinbarWebConfigChanged = Notification.Name("pinbar.webConfigChanged")
}

enum SettingsWindowSizing {
    static let minimumContentSize = NSSize(width: 720, height: 480)

    /// 初始显示时限制到当前屏幕可见区域；已经小于设计尺寸的用户尺寸不放大。
    /// 极小可见区域以可用空间为上限，外层双向滚动仍保证固定画布可达。
    static func initialContentSize(design: NSSize = NSSize(width: 960, height: 640),
                                   current: NSSize? = nil,
                                   visibleFrame: NSRect) -> NSSize {
        let available = NSSize(width: max(320, visibleFrame.width - 24),
                                height: max(240, visibleFrame.height - 24))
        let validCurrent = current.flatMap { size -> NSSize? in
            guard size.width >= minimumContentSize.width,
                  size.height >= minimumContentSize.height else { return nil }
            return size
        }
        let base = validCurrent ?? design
        return NSSize(width: min(base.width, design.width, available.width),
                      height: min(base.height, design.height, available.height))
    }

    static func resizedFrameSize(_ proposed: NSSize) -> NSSize {
        NSSize(width: max(minimumContentSize.width, proposed.width),
               height: max(minimumContentSize.height, proposed.height))
    }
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
    private var passwordSettingsController: PasswordSettingsViewController?
    private var sidebarButtons = Array<(id: String, view: SidebarRowView)>()
    private var sidebarGroupLabels = [SidebarGroup: NSView]()
    private var sidebarSearchField: NSSearchField?
    private var sidebarWidthConstraint: NSLayoutConstraint?
    private var sidebarToggleTrailingConstraint: NSLayoutConstraint?
    private var sidebarBrandTrailingConstraints = [NSLayoutConstraint]()
    private weak var sidebarAppIcon: NSImageView?
    private weak var sidebarStack: NSStackView?
    private weak var sidebarVersionLabel: NSTextField?
    private weak var aboutStatusLabel: NSTextField?
    private var latestReleaseVersion: String?
    private var sidebarTextViews: [NSView] = []
    private var sidebarSearchButton: NSButton?
    private var sidebarCollapsed = false
    private var pageHeader: SettingsPageHeader!
    private var pageHeaderActions: NSStackView!
    private var contentScroll: NSScrollView!
    private var contentHost: NSView!
    private weak var outerScrollView: NSScrollView?
    /// 控件接线只做一次（通用/功能两个 pane 都会调 wireSwitches）
    var switchesWired = false
    private var themeObserver: NSObjectProtocol?
    private var backgroundObserver: NSObjectProtocol?

    /// v0.3.1 重构：左侧分类列表 + 右侧滚动内容（macOS 原生 System Settings 风格）
    private static let tabs: [(id: String, title: String, symbol: String, fallback: String)] = [
        ("general", "pane.general", "general", "gearshape"),
        ("appearance", "pane.appearance", "appearance", "paintbrush"),
        ("privacy", "pane.privacy", "privacy", "shield"),
        ("features", "pane.features", "features", "square.grid.2x2"),
        ("downloads", "pane.downloads", "downloads", "arrow.down.circle"),
        ("spaces", "pane.spaces", "spaces", "square.stack.3d.up"),
        ("passwords", "pane.passwords", "passwords", "key"),
        ("scripts", "pane.scripts", "script", "doc.text"),
        ("ai", "settings.title", "ai", "sparkles"),
        ("mcp", "mcp.title", "mcp", "cube"),
        ("skills", "skills.title", "skills", "star"),
        ("pro", "pane.pro", "pro", "crown"),
        ("about", "pane.about", "about", "info.circle"),
        ("help", "help.title", "help", "questionmark.circle")
    ]

    static var settingsPaneCountForTesting: Int { tabs.count }

    private enum SidebarGroup: String, CaseIterable {
        case common
        case automation
        case intelligence
        case support

        var title: String { L("settings.sidebar.group.\(rawValue)") }

        var tabIDs: [String] {
            switch self {
            case .common: return ["general", "appearance", "privacy", "features", "downloads", "spaces", "passwords"]
            case .automation: return ["scripts"]
            case .intelligence: return ["ai", "mcp", "skills"]
            case .support: return ["pro", "about", "help"]
            }
        }
    }

    private static func findView(_ identifier: String, in view: NSView) -> NSView? {
        if view.accessibilityIdentifier() == identifier
            || view.identifier?.rawValue == identifier { return view }
        for subview in view.subviews {
            if let match = findView(identifier, in: subview) { return match }
        }
        return nil
    }

    private static let pageSubtitleKeys: [String: String] = [
        "general": "settings.page_subtitle.general",
        "appearance": "settings.page_subtitle.appearance",
        "privacy": "settings.page_subtitle.privacy",
        "features": "settings.page_subtitle.features",
        "downloads": "settings.page_subtitle.downloads",
        "spaces": "settings.page_subtitle.spaces",
        "passwords": "settings.page_subtitle.passwords",
        "scripts": "settings.page_subtitle.scripts",
        "ai": "settings.page_subtitle.ai",
        "mcp": "settings.page_subtitle.mcp",
        "skills": "settings.page_subtitle.skills",
        "pro": "settings.page_subtitle.pro",
        "about": "settings.page_subtitle.about",
        "help": "settings.page_subtitle.help"
    ]

    private static let searchKeywords: [String: String] = [
        "general": "general basic startup restore session home homepage search engine user agent 通用 基础 启动 恢复 会话 主页 首页 搜索引擎",
        "appearance": "appearance theme dark light wallpaper background icon rounded 外观 主题 深色 浅色 壁纸 背景 图标 圆角",
        "privacy": "privacy ads adblock tracking anti fingerprint proxy location cache clear cleaning 隐私 广告 拦截 跟踪 指纹 代理 位置 缓存 清理",
        "features": "features icloud cloud sync inspector mobile optimize bookmarks new tab external 功能 云同步 检查器 移动端 书签 标签页 外部",
        "downloads": "download downloads manager progress pause cancel retry reveal finder open remove clear history 下载 下载管理 进度 取消 重试 历史 文件夹",
        "spaces": "spaces workspaces backup webdav cloud restore 空间 工作区 备份 云备份 恢复 webdav",
        "passwords": "password vault touch id autofill login credentials 密码 钥匙串 指纹 自动填充 登录",
        "scripts": "scripts userscript user script javascript css tampermonkey greasyfork 脚本 用户脚本 油猴",
        "ai": "ai assistant chat model provider openai claude gemini cli command line agent tools experimental 人工智能 助手 模型 命令行 智能体 工具 实验",
        "mcp": "mcp model context protocol server tools 工具 服务器",
        "skills": "skills skill prompt instructions 技能 提示词",
        "pro": "pro premium license unlock 专业版 高级 会员 授权",
        "about": "about version updates check 关于 版本 更新",
        "help": "help support guide feedback faq 帮助 支持 指南 常见问题 反馈"
    ]

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0,
                                                  width: SettingsMetrics.windowWidth,
                                                  height: SettingsMetrics.windowHeight),
                              styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        // 大屏使用完整 960×640 画布；较小屏幕可缩小窗口，由外层
        // NSScrollView 提供双向可达性。documentView 保持固定设计尺寸，
        // 避免内部 pane 的 fittingSize 反向压缩窗口。
        window.minSize = SettingsWindowSizing.minimumContentSize
        let visibleFrame = window.screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1280, height: 720)
        window.setContentSize(SettingsWindowSizing.initialContentSize(visibleFrame: visibleFrame))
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
        showWindow(nil)
        setSidebarCollapsed(
            UserDefaults.standard.bool(forKey: "pinbar.settings.sidebarCollapsed"),
            animated: false
        )
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(nil)
        if let window {
            let visibleFrame = window.screen?.visibleFrame
                ?? NSScreen.main?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 1280, height: 720)
            let desired = SettingsWindowSizing.initialContentSize(
                current: window.contentView?.frame.size,
                visibleFrame: visibleFrame)
            if abs(window.contentView?.frame.width ?? 0 - desired.width) > 0.5
                || abs(window.contentView?.frame.height ?? 0 - desired.height) > 0.5 {
                window.setContentSize(desired)
            }
        }
        window?.center()
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - 左侧列表 + 右侧滚动内容

    private func buildChrome() {
        let container = DynamicColorView(frame: NSRect(x: 0, y: 0,
                                                       width: SettingsMetrics.windowWidth,
                                                       height: SettingsMetrics.windowHeight))
        container.dynamicBackgroundColor = PBPreviewAppearance.windowBackground
        container.layer?.cornerRadius = 13
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1
        container.dynamicBorderColor = PBPreviewAppearance.lineStrong

        let titlebar = DynamicColorView()
        titlebar.dynamicBackgroundColor = PBPreviewAppearance.surfaceSubtle.withDynamicAlphaComponent(0.72)
        titlebar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(titlebar)
        let windowTitle = NSTextField(labelWithString: L("settings.title"))
        windowTitle.font = .systemFont(ofSize: 12, weight: .semibold)
        windowTitle.textColor = .secondaryLabelColor
        windowTitle.translatesAutoresizingMaskIntoConstraints = false
        titlebar.addSubview(windowTitle)
        let saveDot = NSView()
        saveDot.wantsLayer = true
        saveDot.layer?.backgroundColor = NSColor.systemGreen.cgColor
        saveDot.layer?.cornerRadius = 2.5
        saveDot.translatesAutoresizingMaskIntoConstraints = false
        titlebar.addSubview(saveDot)
        let saveLabel = NSTextField(labelWithString: L("settings.autosave"))
        saveLabel.font = Typography.micro()
        saveLabel.textColor = .tertiaryLabelColor
        saveLabel.translatesAutoresizingMaskIntoConstraints = false
        titlebar.addSubview(saveLabel)
        let titlebarSeparator = DynamicColorView()
        titlebarSeparator.dynamicBackgroundColor = NSColor.separatorColor.withDynamicAlphaComponent(0.24)
        titlebarSeparator.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(titlebarSeparator)

        let sidebar = DynamicColorView()
        sidebar.dynamicBackgroundColor = PBPreviewAppearance.sidebarBackground
        sidebar.identifier = NSUserInterfaceItemIdentifier("pinbar.settings.sidebar")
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
        searchField.identifier = NSUserInterfaceItemIdentifier("pinbar.settings.sidebar.search")
        searchField.wantsLayer = true
        searchField.layer?.cornerRadius = 7
        sidebar.addSubview(searchField)
        sidebarSearchField = searchField

        let searchButton = NSButton(frame: .zero)
        searchButton.isBordered = false
        searchButton.image = PBPreviewIcon.image("search", size: 15)
        searchButton.contentTintColor = PBPreviewAppearance.text3(for: .current)
        searchButton.target = self
        searchButton.action = #selector(expandSidebarForSearch)
        searchButton.setAccessibilityLabel(L("settings.sidebar.search_placeholder"))
        searchButton.translatesAutoresizingMaskIntoConstraints = false
        searchButton.isHidden = true
        sidebar.addSubview(searchButton)
        sidebarSearchButton = searchButton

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
        sidebarStack.edgeInsets = NSEdgeInsets(top: Spacing.xs, left: 10,
                                               bottom: Spacing.s, right: 10)
        sidebarStack.translatesAutoresizingMaskIntoConstraints = false
        sidebarStack.edgeInsets = NSEdgeInsets(top: 4, left: 7, bottom: 8, right: 7)
        sidebarList.addSubview(sidebarStack)
        self.sidebarStack = sidebarStack

        for group in SidebarGroup.allCases {
            if group != .common, let previous = sidebarStack.arrangedSubviews.last {
                sidebarStack.setCustomSpacing(Spacing.s, after: previous)
            }
            let label = NSTextField(labelWithString: group.title)
            label.font = Typography.micro(.semibold)
            label.textColor = .tertiaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
            label.textColor = PBPreviewAppearance.text3(for: sidebar.effectiveAppearance)
            label.identifier = NSUserInterfaceItemIdentifier("pinbar.settings.nav.group.\(group.rawValue)")
            let labelHost = NSView()
            labelHost.translatesAutoresizingMaskIntoConstraints = false
            labelHost.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: labelHost.leadingAnchor, constant: 11),
                label.trailingAnchor.constraint(lessThanOrEqualTo: labelHost.trailingAnchor),
                label.centerYAnchor.constraint(equalTo: labelHost.centerYAnchor),
                labelHost.heightAnchor.constraint(equalToConstant: 18)
            ])
            sidebarStack.addArrangedSubview(labelHost)
            sidebarTextViews.append(label)
            labelHost.widthAnchor.constraint(
                equalTo: sidebarStack.widthAnchor,
                constant: -(Spacing.s * 2)
            ).isActive = true
            sidebarStack.setCustomSpacing(Spacing.xs, after: labelHost)
            sidebarGroupLabels[group] = labelHost

            for id in group.tabIDs {
                guard let def = Self.tabs.first(where: { $0.id == id }) else { continue }
                let row = SidebarRowView(title: Self.tabTitle(def), symbol: def.symbol,
                                         fallback: def.fallback)
                row.identifier = NSUserInterfaceItemIdentifier("pinbar.settings.nav.\(def.id)")
                row.onTap = { [weak self] in self?.selectTab(def.id) }
                sidebarStack.addArrangedSubview(row)
                row.widthAnchor.constraint(
                    equalTo: sidebarStack.widthAnchor,
                    constant: -(Spacing.s * 2)
                ).isActive = true
                sidebarButtons.append((def.id, row))
            }
        }

        let sidebarFooter = NSView()
        sidebarFooter.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(sidebarFooter)
        let footerSeparator = DynamicColorView()
        footerSeparator.dynamicBackgroundColor = NSColor.separatorColor.withDynamicAlphaComponent(0.22)
        footerSeparator.translatesAutoresizingMaskIntoConstraints = false
        sidebarFooter.addSubview(footerSeparator)
        let appIcon = NSImageView()
        appIcon.image = NSApp.applicationIconImage
        appIcon.translatesAutoresizingMaskIntoConstraints = false
        sidebarFooter.addSubview(appIcon)
        sidebarAppIcon = appIcon
        let appName = NSTextField(labelWithString: "PinBar")
        appName.font = Typography.caption(.semibold)
        appName.translatesAutoresizingMaskIntoConstraints = false
        sidebarFooter.addSubview(appName)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1"
        let versionLabel = NSTextField(labelWithString: "v\(version) · \(L("settings.update.not_checked"))")
        versionLabel.font = .systemFont(ofSize: 10)
        versionLabel.textColor = PBPreviewAppearance.text3(for: sidebar.effectiveAppearance)
        sidebarVersionLabel = versionLabel
        versionLabel.setAccessibilityIdentifier("pinbar.settings.sidebar.version")
        versionLabel.translatesAutoresizingMaskIntoConstraints = false
        sidebarFooter.addSubview(versionLabel)
        sidebarTextViews.append(contentsOf: [appName, versionLabel])

        let sidebarToggle = NSButton(frame: .zero)
        sidebarToggle.isBordered = false
        sidebarToggle.bezelStyle = .inline
        sidebarToggle.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: nil)
        sidebarToggle.contentTintColor = PBPreviewAppearance.text3(for: sidebar.effectiveAppearance)
        sidebarToggle.target = self
        sidebarToggle.action = #selector(toggleSidebar)
        sidebarToggle.keyEquivalent = "b"
        sidebarToggle.keyEquivalentModifierMask = .command
        sidebarToggle.toolTip = L("settings.sidebar.toggle")
        sidebarToggle.setAccessibilityLabel(L("settings.sidebar.toggle"))
        sidebarToggle.setAccessibilityIdentifier("pinbar.settings.sidebar.toggle")
        sidebarToggle.translatesAutoresizingMaskIntoConstraints = false
        sidebarFooter.addSubview(sidebarToggle)

        let separator = DynamicColorView()
        separator.dynamicBackgroundColor = NSColor.separatorColor.withDynamicAlphaComponent(0.28)
        separator.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(separator)

        pageHeader = SettingsPageHeader(icon: "gearshape", title: "", subtitle: "")
        pageHeader.setAccessibilityIdentifier("pinbar.settings.page_header")
        container.addSubview(pageHeader)
        pageHeaderActions = NSStackView()
        pageHeaderActions.orientation = .horizontal
        pageHeaderActions.spacing = Spacing.s
        pageHeaderActions.translatesAutoresizingMaskIntoConstraints = false
        pageHeader.addTrailingView(pageHeaderActions)

        // 右侧滚动内容：分组卡片多时垂直滚动，彻底解决溢出裁切
        contentScroll = NSScrollView()
        contentScroll.drawsBackground = false
        contentScroll.hasVerticalScroller = true
        contentScroll.hasHorizontalScroller = true
        contentScroll.verticalScroller?.controlSize = .small
        contentScroll.horizontalScroller?.controlSize = .small
        contentScroll.borderType = .noBorder
        contentScroll.autohidesScrollers = true
        contentScroll.scrollerStyle = .overlay
        contentScroll.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(contentScroll)

        contentHost = FlippedContentView()
        contentHost.identifier = NSUserInterfaceItemIdentifier("pinbar.settings.content")
        contentHost.translatesAutoresizingMaskIntoConstraints = false
        contentScroll.documentView = contentHost

        let sidebarToggleTrailing = sidebarToggle.trailingAnchor.constraint(
            equalTo: sidebarFooter.trailingAnchor, constant: -12)
        sidebarToggleTrailingConstraint = sidebarToggleTrailing
        sidebarBrandTrailingConstraints = [
            appName.trailingAnchor.constraint(lessThanOrEqualTo: sidebarToggle.leadingAnchor, constant: -6),
            versionLabel.trailingAnchor.constraint(lessThanOrEqualTo: sidebarToggle.leadingAnchor, constant: -6)
        ]

        NSLayoutConstraint.activate([
            titlebar.topAnchor.constraint(equalTo: container.topAnchor),
            titlebar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            titlebar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            titlebar.heightAnchor.constraint(equalToConstant: SettingsMetrics.titlebarHeight),
            windowTitle.centerXAnchor.constraint(equalTo: titlebar.centerXAnchor),
            windowTitle.centerYAnchor.constraint(equalTo: titlebar.centerYAnchor),
            saveLabel.trailingAnchor.constraint(equalTo: titlebar.trailingAnchor, constant: -16),
            saveLabel.centerYAnchor.constraint(equalTo: titlebar.centerYAnchor),
            saveDot.trailingAnchor.constraint(equalTo: saveLabel.leadingAnchor, constant: -6),
            saveDot.centerYAnchor.constraint(equalTo: titlebar.centerYAnchor),
            saveDot.widthAnchor.constraint(equalToConstant: 5),
            saveDot.heightAnchor.constraint(equalToConstant: 5),
            titlebarSeparator.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            titlebarSeparator.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            titlebarSeparator.topAnchor.constraint(equalTo: titlebar.bottomAnchor),
            titlebarSeparator.heightAnchor.constraint(equalToConstant: 1),

            sidebar.topAnchor.constraint(equalTo: titlebar.bottomAnchor),
            sidebar.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            sidebar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: SettingsMetrics.sidebarWidth),

            searchField.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 12),
            searchField.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -11),
            searchField.heightAnchor.constraint(equalToConstant: 30),
            searchButton.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 12),
            searchButton.centerXAnchor.constraint(equalTo: sidebar.centerXAnchor),
            searchButton.widthAnchor.constraint(equalToConstant: 44),
            searchButton.heightAnchor.constraint(equalToConstant: 34),

            sidebarScroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 12),
            sidebarScroll.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            sidebarScroll.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            sidebarScroll.bottomAnchor.constraint(equalTo: sidebarFooter.topAnchor),

            sidebarFooter.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            sidebarFooter.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            sidebarFooter.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -12),
            sidebarFooter.heightAnchor.constraint(equalToConstant: 37),
            footerSeparator.topAnchor.constraint(equalTo: sidebarFooter.topAnchor),
            footerSeparator.leadingAnchor.constraint(equalTo: sidebarFooter.leadingAnchor, constant: 10),
            footerSeparator.trailingAnchor.constraint(equalTo: sidebarFooter.trailingAnchor, constant: -10),
            footerSeparator.heightAnchor.constraint(equalToConstant: 1),
            appIcon.leadingAnchor.constraint(equalTo: sidebarFooter.leadingAnchor, constant: 18),
            appIcon.centerYAnchor.constraint(equalTo: sidebarFooter.centerYAnchor, constant: 4),
            appIcon.widthAnchor.constraint(equalToConstant: 20),
            appIcon.heightAnchor.constraint(equalToConstant: 20),
            appName.leadingAnchor.constraint(equalTo: appIcon.trailingAnchor, constant: 8),
            appName.topAnchor.constraint(equalTo: sidebarFooter.topAnchor, constant: 9),
            versionLabel.leadingAnchor.constraint(equalTo: appName.leadingAnchor),
            versionLabel.centerYAnchor.constraint(equalTo: appName.centerYAnchor, constant: 11),
            sidebarToggle.centerYAnchor.constraint(equalTo: sidebarFooter.centerYAnchor, constant: 4),
            sidebarToggle.widthAnchor.constraint(equalToConstant: 28),
            sidebarToggle.heightAnchor.constraint(equalToConstant: 28),
            sidebarToggleTrailing,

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
            separator.topAnchor.constraint(equalTo: titlebar.bottomAnchor),
            separator.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            pageHeader.topAnchor.constraint(equalTo: titlebar.bottomAnchor),
            pageHeader.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: SettingsMetrics.contentInset),
            pageHeader.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -SettingsMetrics.contentInset),
            pageHeader.heightAnchor.constraint(equalToConstant: SettingsMetrics.pageHeaderHeight),

            contentScroll.topAnchor.constraint(equalTo: pageHeader.bottomAnchor),
            contentScroll.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            contentScroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            contentScroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            contentHost.widthAnchor.constraint(
                greaterThanOrEqualTo: contentScroll.contentView.widthAnchor)
        ])
        NSLayoutConstraint.activate(sidebarBrandTrailingConstraints)
        let contentWidth = contentHost.widthAnchor.constraint(
            equalTo: contentScroll.contentView.widthAnchor)
        contentWidth.priority = .defaultHigh
        contentWidth.isActive = true
        let fillViewport = contentHost.heightAnchor.constraint(
            greaterThanOrEqualTo: contentScroll.contentView.heightAnchor)
        fillViewport.priority = .init(250)
        fillViewport.isActive = true

        sidebarWidthConstraint = sidebar.constraints.first {
            $0.firstItem === sidebar && $0.firstAttribute == .width && $0.secondItem == nil
        }
        guard let window else { return }
        // 固定设计画布 + 外层双向滚动。pane 不参与窗口 fittingSize，
        // 因而不会在切换分栏时把 960pt 窗口反向压成内容的最小宽度。
        container.autoresizingMask = []
        container.frame = NSRect(x: 0, y: 0,
                                 width: SettingsMetrics.windowWidth,
                                 height: SettingsMetrics.windowHeight)
        let outerScroll = NSScrollView(frame: NSRect(
            x: 0, y: 0, width: SettingsMetrics.windowWidth, height: SettingsMetrics.windowHeight))
        outerScroll.autoresizingMask = [.width, .height]
        outerScroll.hasHorizontalScroller = true
        outerScroll.hasVerticalScroller = true
        outerScroll.autohidesScrollers = true
        outerScroll.drawsBackground = false
        outerScroll.borderType = .noBorder
        outerScroll.identifier = NSUserInterfaceItemIdentifier("pinbar.settings.outer_scroll")
        outerScroll.documentView = container
        outerScrollView = outerScroll
        window.contentView = outerScroll
        window.contentMinSize = .zero
        window.minSize = SettingsWindowSizing.minimumContentSize
        window.setContentSize(SettingsMetrics.designContentSize)
        window.center()
        setSidebarCollapsed(UserDefaults.standard.bool(forKey: "pinbar.settings.sidebarCollapsed"),
                            animated: false)
        refreshSidebarCounts()
    }

    @objc private func toggleSidebar() {
        setSidebarCollapsed(!sidebarCollapsed, animated: true)
    }

    @objc private func expandSidebarForSearch() {
        setSidebarCollapsed(false, animated: true)
        window?.makeFirstResponder(sidebarSearchField)
    }

    private func setSidebarCollapsed(_ collapsed: Bool, animated: Bool) {
        sidebarCollapsed = collapsed
        UserDefaults.standard.set(collapsed, forKey: "pinbar.settings.sidebarCollapsed")
        if collapsed {
            sidebarBrandTrailingConstraints.forEach { $0.isActive = false }
            sidebarToggleTrailingConstraint?.constant = -18
        }
        sidebarWidthConstraint?.constant = collapsed
            ? SettingsMetrics.sidebarCollapsedWidth
            : SettingsMetrics.sidebarWidth
        if !collapsed {
            sidebarToggleTrailingConstraint?.constant = -12
            sidebarBrandTrailingConstraints.forEach { $0.isActive = true }
        }
        sidebarSearchField?.isHidden = collapsed
        sidebarSearchButton?.isHidden = !collapsed
        sidebarGroupLabels.values.forEach { $0.isHidden = collapsed }
        sidebarTextViews.forEach { $0.isHidden = collapsed }
        sidebarButtons.forEach { $0.view.setCollapsed(collapsed) }
        sidebarAppIcon?.isHidden = collapsed
        window?.contentView?.layoutSubtreeIfNeeded()
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                context.allowsImplicitAnimation = true
                self.window?.contentView?.layoutSubtreeIfNeeded()
            }
        }
        if !collapsed {
            filterSidebar(with: sidebarSearchField?.stringValue ?? "")
        }
    }

    private func refreshSidebarCounts() {
        let scriptCount = ScriptStore.shared.scripts.count
        sidebarButtons.first(where: { $0.id == "scripts" })?.view.setCount(scriptCount)
        let mcpCount = try? MCPConfigStore().load().count
        sidebarButtons.first(where: { $0.id == "mcp" })?.view.setCount(mcpCount)
        let skillsCount = try? SkillCoordinator.shared.scan().count
        sidebarButtons.first(where: { $0.id == "skills" })?.view.setCount(skillsCount)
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
            let title = Self.tabTitle(def)
            window?.title = title
            let subtitle = Self.pageSubtitleKeys[id].map { L($0) } ?? ""
            pageHeader.setAndRender(icon: def.symbol, title: title, subtitle: subtitle)
        }
        pageHeaderActions.arrangedSubviews.forEach {
            pageHeaderActions.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        let wasCached = paneCache[id] != nil
        let pane = cachedPane(id)
        installHeaderActions(for: id)
        let isScriptsPane = id == "scripts"
        let isWorkspacePane = id == "ai" || id == "mcp" || id == "skills" || id == "downloads"
        let isEdgeToEdgePane = isScriptsPane || isWorkspacePane
        if isEdgeToEdgePane {
            pane.identifier = NSUserInterfaceItemIdentifier("PreviewWorkspace")
        }
        contentHost.subviews.forEach { $0.removeFromSuperview() }
        pane.translatesAutoresizingMaskIntoConstraints = false
        contentHost.addSubview(pane)
        NSLayoutConstraint.activate([
            pane.topAnchor.constraint(equalTo: contentHost.topAnchor, constant: 0),
            pane.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor,
                                          constant: SettingsMetrics.contentInset),
            pane.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor,
                                           constant: -SettingsMetrics.contentInset),
            pane.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor,
                                          constant: -SettingsMetrics.contentBottom)
        ])
        if isEdgeToEdgePane && !wasCached {
            pane.heightAnchor.constraint(equalToConstant: SettingsMetrics.workspaceHeight).isActive = true
        }
        if isScriptsPane {
            ScriptEditorWindowController.shared.prepareForSettingsDisplay(shouldReload: wasCached)
        }
        // 切换分栏后同时重置外层与内层滚动位置，避免上一页把页头/侧栏带走。
        outerScrollView?.contentView.scroll(to: .zero)
        if let outerClip = outerScrollView?.contentView {
            outerScrollView?.reflectScrolledClipView(outerClip)
        }
        contentScroll.contentView.scroll(to: .zero)
        contentScroll.reflectScrolledClipView(contentScroll.contentView)
    }

    private func installHeaderActions(for id: String) {
        switch id {
        case "general":
            let update = NSButton(title: L("settings.check_update"),
                                  target: self, action: #selector(checkForUpdates))
            update.image = PBPreviewIcon.image("refresh", size: 13)
            update.imagePosition = .imageLeading
            update.applySubtleStyle()
            pageHeaderActions.addArrangedSubview(update)
        case "about":
            let copy = NSButton(title: L("settings.copy_version_info"),
                                target: self, action: #selector(copyVersionInfo))
            copy.applySubtleStyle()
            pageHeaderActions.addArrangedSubview(copy)
        case "ai":
            pageHeaderActions.addArrangedSubview(aiSettingsController?.headerActions ?? NSView())
        case "mcp":
            pageHeaderActions.addArrangedSubview(mcpSettingsController?.headerActions ?? NSView())
        case "skills":
            pageHeaderActions.addArrangedSubview(skillsSettingsController?.headerActions ?? NSView())
        case "scripts":
            pageHeaderActions.addArrangedSubview(ScriptEditorWindowController.shared.headerActions)
        default:
            break
        }
    }

    @objc private func copyVersionInfo() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        let info = "PinBar \(version) (\(build)) · macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(info, forType: .string)
    }

    private func cachedPane(_ id: String) -> NSView {
        if let cached = paneCache[id] { return cached }
        let view: NSView
        switch id {
        case "general": view = buildPreviewGeneralPane()
        case "appearance": view = buildPreviewAppearancePane()
        case "privacy": view = buildPreviewPrivacyPane()
        case "features": view = buildPreviewFeaturesPane()
        case "downloads":
            view = DownloadManagerContentView(manager: DownloadManager.shared)
        case "spaces":
            do { view = SpacesSettingsPane(registry: try SpaceRegistry()).makeView() }
            catch {
                let label = NSTextField(wrappingLabelWithString: error.localizedDescription)
                view = label
            }
        case "passwords":
            let controller = PasswordSettingsViewController()
            passwordSettingsController = controller
            view = controller.view
        case "scripts": view = ScriptEditorWindowController.shared.settingsContentView
        case "pro": view = buildPreviewProPane()
        case "about":
            view = buildPreviewAboutPane()
            aboutStatusLabel = Self.findView("pinbar.about.update.status", in: view) as? NSTextField
        case "help": view = buildPreviewHelpPane()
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
        inspectorSwitch.isEnabled = true
        inspectorSwitch.state = Preferences.bool(.allowInspector) ? .on : .off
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

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        // 允许用户缩小，但不允许 AppKit 因 pane fittingSize 把窗口压到
        // minSize 以下；固定画布由外层 scroll view 提供可达性。
        SettingsWindowSizing.resizedFrameSize(frameSize)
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

    /// 设置内的下载入口直接切换到独立下载页；状态栏仍可打开独立窗口。
    @objc func showDownloadManager() {
        showSettings(pane: "downloads")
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
        // 选图与复制逻辑与首页背景卡片共用 HomeBackgroundStore。
        // 取消与导入失败必须区分，避免用户以为设置已经保存。
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let path = try HomeBackgroundStore.importImage(from: url)
            Preferences.homeBackgroundImagePath = path
            Preferences.homeBackgroundMode = "image"
            homeBackgroundPopup.selectItem(at: 2)
            updateHomeBackgroundControls()
            notifyHomeBackgroundChanged()
        } catch {
            presentError(error)
        }
    }

    @objc func clearHomeBackgroundImage() {
        HomeBackgroundStore.discardImportedImage(at: Preferences.homeBackgroundImagePath)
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
                    self?.latestReleaseVersion = latest
                    self?.sidebarVersionLabel?.stringValue = "v\(current) · \(L("settings.up_to_date_short"))"
                    if let about = self?.aboutStatusLabel {
                        about.stringValue = L("about.status.up_to_date")
                        about.textColor = .systemGreen
                    }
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

final class SidebarRowView: NSView {
    var onTap: (() -> Void)?
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let badge = SettingsBadge(text: "", tone: .neutral, compact: true)
    private var labelLeading: NSLayoutConstraint?
    private var labelTrailing: NSLayoutConstraint?
    private var selected = false
    private var hovering = false
    private var collapsed = false
    private var trackingArea: NSTrackingArea?

    override func layout() {
        super.layout()
        let x = collapsed ? (bounds.width - 15) / 2 : 9
        icon.frame = NSRect(x: x, y: (bounds.height - 15) / 2, width: 15, height: 15)
    }

    init(title: String, symbol: String, fallback: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous

        icon.image = PBPreviewIcon.image(symbol)
            ?? NSImage(systemSymbolName: fallback, accessibilityDescription: nil)
        icon.contentTintColor = PBPreviewAppearance.text2(for: effectiveAppearance)
        icon.identifier = NSUserInterfaceItemIdentifier("pinbar.settings.nav.icon")
        icon.imageScaling = .scaleProportionallyUpOrDown

        label.stringValue = title
        label.font = .systemFont(ofSize: 12, weight: .regular)
        label.textColor = PBPreviewAppearance.text2(for: effectiveAppearance)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        setAccessibilityIdentifier("pinbar.settings.nav.\(title)")

        badge.isHidden = true
        badge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        addSubview(label)
        addSubview(badge)

        labelLeading = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 33)
        labelTrailing = label.trailingAnchor.constraint(lessThanOrEqualTo: badge.leadingAnchor, constant: -6)
        labelTrailing?.priority = .init(999)
        labelLeading?.isActive = true
        labelTrailing?.isActive = true
        badge.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(greaterThanOrEqualToConstant: 36),
            heightAnchor.constraint(equalToConstant: 31),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setSelected(_ selected: Bool) {
        self.selected = selected
        applyTheme()
    }

    func setCollapsed(_ collapsed: Bool) {
        self.collapsed = collapsed
        label.isHidden = collapsed
        badge.isHidden = collapsed || badge.stringValue.isEmpty
        labelLeading?.isActive = !collapsed
        labelTrailing?.isActive = !collapsed
        needsLayout = true
        layoutSubtreeIfNeeded()
        toolTip = collapsed ? accessibilityLabel() : nil
    }

    func setCount(_ count: Int?) {
        badge.stringValue = count.map(String.init) ?? ""
        badge.isHidden = count == nil || count == 0
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        applyTheme()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        applyTheme()
    }

    /// 主题或系统外观切换后重绘选中态
    func applyTheme() {
        let accent = ThemeManager.accent
        let background: NSColor
        if selected {
            background = accent.withDynamicAlphaComponent(effectiveAppearance.pb_isDark ? 0.15 : 0.10)
        } else if hovering {
            background = NSColor.labelColor.withDynamicAlphaComponent(0.045)
        } else {
            background = .clear
        }
        layer?.backgroundColor = background.resolvedCGColor(for: effectiveAppearance)
        icon.contentTintColor = selected ? accent : PBPreviewAppearance.text2(for: effectiveAppearance)
        label.textColor = selected ? accent : PBPreviewAppearance.text2(for: effectiveAppearance)
        label.font = .systemFont(ofSize: 12, weight: selected ? .semibold : .regular)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    override func mouseDown(with event: NSEvent) {
        onTap?()
    }
}

extension NSAppearance {
    var pb_isDark: Bool {
        bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}
