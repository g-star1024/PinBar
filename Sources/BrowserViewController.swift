import Cocoa
@preconcurrency import WebKit

/// 浏览器主视图 — 1:1 复刻 MenubarX 结构：
/// WKWebView 全幅铺满 + 常驻底部工具栏（无 hover 机器）。
/// PinBar 自有优化：顶部 2px 进度线、钉住态、起始页图标网格、设备模拟菜单。
/// 铁律 3：WebView 只创建一次常驻复用。
final class BrowserViewController: NSViewController, WKNavigationDelegate, WKUIDelegate,
                                   WKScriptMessageHandler {

    var onPinToggle: ((Bool) -> Void)?
    var onClose: (() -> Void)?
    var onDetachToggle: (() -> Void)?
    /// 新建标签交给 PanelManager 创建独立菜单栏会话。
    var onNewTabRequest: ((String) -> Void)?
    /// 临时会话的关闭标签操作直接回收整个菜单栏面板。
    var onCloseTabRequest: ((Int) -> Void)?
    /// 当前页面 URL/标题变化，供状态栏图标和窗口标题更新。
    var onPageInfoChange: ((String, String) -> Void)?
    /// 拖拽改面板尺寸（PopoverResize），由 StatusItemController 更新 Popover + 持久化
    var onPanelResize: ((CGFloat, CGFloat) -> Void)?

    /// 面板 ↔ 独立窗口 双态标记（由 StatusItemController 切换）
    var isDetached = false {
        didSet {
            toolbar.setDetached(isDetached)
            // Detach 后由 NSWindow 原生缩放；面板内保留可见手柄和边缘拖拽。
            resizeOverlay.isActive = !isDetached
            resizeGrip.isHidden = isDetached
        }
    }

    var webView: WKWebView!
    let toolbar = BottomToolbar()
    let homeGrid = HomeGridView()
    let progressBar = NSView()
    let hairline = NSView()
    let resizeOverlay = PopoverResizeView()
    /// 右下角缩放提示（纯视觉，交互由覆盖层接管）
    let resizeGrip = NSImageView()
    let sizeToast = NSTextField(labelWithString: "")
    let tabBar = TabBar()

    /// 多标签系统（对标 MenubarX TabManager/⌘N/⇧⌘W）
    var tabs: [TabInfo] = []
    var currentTabIndex = 0
    private var tabBarHeightConstraint: NSLayoutConstraint!
    private var isMainPanel: Bool { initialURL == nil }

    private var progressWidthConstraint: NSLayoutConstraint!
    private var progressObservation: NSKeyValueObservation?
    var homeGridVisible = false
    var keyMonitor: Any?
    private var webViewConstraints: [NSLayoutConstraint] = []
    private var webConfigObserver: NSObjectProtocol?
    private var themeObserver: NSObjectProtocol?
    private var bookmarkObserver: NSObjectProtocol?
    private var sizeToastHideTask: DispatchWorkItem?

    /// 自动销毁（对标 MenubarX Auto Destroy Page）：闲置页面卸载释放内存
    private var savedURLForDestroy: String?
    private var isPageDestroyed = false

    /// 站点面板的初始地址（site != nil 时由 StatusItemController 注入）
    var initialURL: String?

    /// 自动刷新（对标 MenubarX 按站点自动重载）
    var autoReloadInterval: Double = 0
    var autoReloadTimer: Timer?

    /// 记录当前 config 是否挂了广告规则（本站开关切换时判断是否需要重建）
    private var configHasAdRules = false

    /// 保留失败请求，内部错误页的 about:blank 不覆盖真实地址与会话。
    private var pendingRequestURL: URL?
    private var failedRequestURL: URL?
    private var showingErrorPage = false

    // MARK: - 脚本桥（页面 → App）

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.body is [String: Any] else { return }
        let payload = message.body as? [String: Any] ?? [:]
        if payload["type"] as? String == "script-error",
           message.frameInfo.isMainFrame {
            let name = payload["script"] as? String ?? "script"
            let detail = payload["message"] as? String ?? ""
            showToastMessage("⚠︎ \(name): \(detail)")
        }
    }

    /// 复用尺寸 toast 的通用消息提示
    func showToastMessage(_ text: String) {
        sizeToast.stringValue = text
        sizeToast.isHidden = false
        CATransaction.begin()
        CATransaction.setAnimationDuration(Motion.spring)
        CATransaction.setAnimationTimingFunction(Motion.easeSpring)
        sizeToast.layer?.setAffineTransform(.identity)
        CATransaction.commit()
        sizeToast.alphaValue = 1
        sizeToastHideTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.slow
                self?.sizeToast.animator().alphaValue = 0
            } completionHandler: {
                self?.sizeToast.isHidden = true
            }
        }
        sizeToastHideTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: task)
    }

    // MARK: - 设备模拟（UA + 窗口尺寸，对标 MenubarX 设备矩阵）

    lazy var deviceMenu: NSMenu = makeDeviceMenu()
    /// 透明度滑块弹层（对标 MenubarX OpacityPopover）
    lazy var opacityPopover: NSPopover = makeOpacityPopover()

    @objc func showOpacitySlider() {
        if opacityPopover.isShown {
            opacityPopover.performClose(nil)
        } else {
            opacityPopover.show(relativeTo: toolbar.bounds, of: toolbar,
                                preferredEdge: .minY)
        }
    }

    private func makeOpacityPopover() -> NSPopover {
        let controller = OpacitySliderViewController()
        controller.initialValue = Preferences.webOpacity
        controller.onChange = { [weak self] value in
            self?.webView.alphaValue = CGFloat(value)
            Preferences.set(value, for: .webOpacity)
        }
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 200, height: 56)
        return popover
    }

    // MARK: - Lifecycle

    /// 可接收文件拖放的根视图（对标 MenubarX 本地文件预览）
    private final class DropView: NSView {
        var onFileDrop: ((URL) -> Void)?

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            sender.draggingPasteboard.canReadObject(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]) ? .copy : []
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            guard let urls = sender.draggingPasteboard.readObjects(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]) as? [URL],
                let url = urls.first else { return false }
            onFileDrop?(url)
            return true
        }
    }

    override func loadView() {
        let dropView = DropView(frame: NSRect(x: 0, y: 0,
                                              width: Preferences.panelWidth,
                                              height: Preferences.panelHeight))
        dropView.registerForDraggedTypes([.fileURL])
        dropView.onFileDrop = { [weak self] url in
            self?.loadFile(url)
        }
        view = dropView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupWebView()
        setupToolbar()
        layout()
        loadInitialPage()
        webConfigObserver = NotificationCenter.default.addObserver(
            forName: .pinbarWebConfigChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.rebuildWebView()
        }
        themeObserver = NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.applyTheme()
        }
        // 书签增删 → 若首页可见则刷新
        bookmarkObserver = NotificationCenter.default.addObserver(
            forName: .pinbarBookmarksChanged, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.homeGridVisible else { return }
            self.homeGrid.configure()
        }
    }

    /// 主题切换后刷新所有已解析为 cgColor 的 accent（动态 NSColor 不会自动重绘 layer）
    func applyTheme() {
        let accent = ThemeManager.accent.cgColor
        progressBar.layer?.backgroundColor = accent
        toolbar.applyTheme()
        tabBar.applyTheme()
        view.needsDisplay = true
    }

    deinit {
        progressObservation?.invalidate()
        autoReloadTimer?.invalidate()
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        if let webConfigObserver {
            NotificationCenter.default.removeObserver(webConfigObserver)
        }
        if let themeObserver {
            NotificationCenter.default.removeObserver(themeObserver)
        }
        if let bookmarkObserver {
            NotificationCenter.default.removeObserver(bookmarkObserver)
        }
    }

    // MARK: - WebView

    private func setupWebView() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()   // 登录态持久化
        ProxySettings.configure(config)
        config.mediaTypesRequiringUserActionForPlayback = []
        // macOS WKWebView 原生支持 webkitSetPresentationMode 画中画，无需 iOS 专有开关

        #if DEBUG
        if Preferences.bool(.allowInspector) {
            config.preferences.setValue(true, forKey: "developerExtrasEnabled")
        }
        #endif

        // 脚本桥：页面 → App（脚本错误上报等）。Weak 盒子断开 controller→self 的保留环
        config.userContentController.add(WeakScriptMessageHandler(target: self),
                                         name: ScriptStore.bridgeName)

        let adHost = webView?.url?.host
        let applyRules = siteEffectiveAdBlock(host: adHost)
        configHasAdRules = applyRules
        if applyRules {
            AdBlocker.shared.apply(to: config.userContentController) { [weak self] in
                // 规则就绪后重载一次，保证首屏广告也被拦截（页面加载中则跳过）
                guard let self, self.webView != nil,
                      !self.webView.isLoading, self.webView.url != nil else { return }
                self.webView.reload()
            }
        }
        if Preferences.bool(.locationOverride) {
            let script = WKUserScript(source: TweakJS.locationOverride,
                                      injectionTime: .atDocumentEnd, forMainFrameOnly: true)
            config.userContentController.addUserScript(script)
        }
        if Preferences.bool(.darkMode) {
            let script = WKUserScript(source: TweakJS.darkModeFilter,
                                      injectionTime: .atDocumentEnd, forMainFrameOnly: true)
            config.userContentController.addUserScript(script)
        }
        // v0.3.0 隐私保护：document-start 指纹防护
        if Preferences.privacyProtectionEnabled {
            let shield = WKUserScript(source: PrivacyBlocker.fingerprintShield,
                                      injectionTime: .atDocumentStart, forMainFrameOnly: true)
            config.userContentController.addUserScript(shield)
            // 全局 DNT + referrer 收敛
            config.userContentController.addUserScript(WKUserScript(
                source: "navigator.doNotTrack = '1';",
                injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        // v0.3.0 防跟踪：跟踪器域名拦截规则（内置离线）
        PrivacyBlocker.shared.apply(to: config.userContentController)
        // v0.3.0 移动端显示优化：首屏前注入，由脚本按 UA 和实际宽度启用
        if Preferences.mobileOptimizeEnabled {
            config.userContentController.addUserScript(WKUserScript(
                source: TweakJS.mobileFit,
                injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        config.userContentController.addUserScript(WKUserScript(
            source: TweakJS.youtubeShortsFit,
            injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        // 脚本 v2（URL 安装 / 站点匹配 / 注入时机 / 文件夹遗留脚本）
        ScriptStore.shared.injectedScripts().forEach {
            config.userContentController.addUserScript($0)
        }

        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.customUserAgent = effectiveUserAgent(forHost: nil)
        webView.pageZoom = CGFloat(Preferences.zoomLevel)
        webView.translatesAutoresizingMaskIntoConstraints = false

        progressObservation = webView.observe(\.estimatedProgress, options: [.new]) {
            [weak self] webView, _ in
            self?.updateProgress(webView.estimatedProgress)
        }
    }

    /// 重建 WebView 使 AdBlock / 位置模拟 / 自定义脚本的新配置生效
    func rebuildWebView() {
        let snapshot = webView.url
        progressObservation?.invalidate()
        webViewConstraints.forEach { $0.isActive = false }
        webView.removeFromSuperview()
        setupWebView()
        view.addSubview(webView, positioned: .below, relativeTo: progressBar)
        webViewConstraints = makeWebViewConstraints()
        NSLayoutConstraint.activate(webViewConstraints)
        if let snapshot {
            load(snapshot.absoluteString)
        } else {
            loadInitialPage()
        }
    }

    private func makeWebViewConstraints() -> [NSLayoutConstraint] {
        [webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
         webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
         webView.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
         webView.bottomAnchor.constraint(equalTo: toolbar.topAnchor)]
    }

    private func setupToolbar() {
        toolbar.onAction = { [weak self] in self?.handle($0) }
        toolbar.onURLSubmit = { [weak self] in self?.load($0) }
        toolbar.setPinned(Preferences.bool(.pinned))
        toolbar.setDetached(false)
        toolbar.setURLBarHidden(Preferences.bool(.hideURLBar))
        if let preset = DevicePresets.current {
            toolbar.setDeviceSymbol(preset.symbol)
        }
        toolbar.menu = makeChromeMenu()
        homeGrid.tileMenuProvider = { [weak self] in self?.makeTileMenu($0) }
        homeGrid.builtinMenuProvider = { [weak self] in self?.makeBuiltinTileMenu($0) }
        homeGrid.onSelectURL = { [weak self] in self?.openURLFromHome($0) }
        homeGrid.onAddCustom = { [weak self] in self?.showAddCustomSheet() }
        installKeyboardShortcuts()

        tabBar.onSelect = { [weak self] in self?.switchTab($0) }
        tabBar.onClose = { [weak self] in self?.closeTab($0) }
        tabBar.onNew = { [weak self] in self?.newTab() }
        // 拖拽排序（P1）：按最终 cell 顺序重排 tabs，保持当前标签激活
        tabBar.onReorder = { [weak self] uids in
            guard let self, uids.count == self.tabs.count else { return }
            let activeID = self.tabs.indices.contains(self.currentTabIndex)
                ? self.tabs[self.currentTabIndex].id : nil
            let dict = Dictionary(uniqueKeysWithValues: self.tabs.map { ($0.id, $0) })
            self.tabs = uids.compactMap { dict[$0] }
            if let activeID, let index = self.tabs.firstIndex(where: { $0.id == activeID }) {
                self.currentTabIndex = index
            }
            self.updateTabBarUI()
            self.saveTabs()
        }
    }

    private func layout() {
        // 铁律：所有参与 autolayout 的子视图必须关闭 autoresizing 约束，
        // 否则 frame 初始化视图自带 (0,0,0,0) 约束，冲突后视图退化为 0 尺寸（本次白屏根因）
        [webView, progressBar, homeGrid, hairline, toolbar, resizeGrip, sizeToast, tabBar].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }
        // 边缘缩放覆盖层最后添加；底部工具栏保留完整事件处理。
        resizeOverlay.translatesAutoresizingMaskIntoConstraints = false
        resizeOverlay.excludedView = toolbar
        view.addSubview(resizeOverlay)

        progressWidthConstraint = progressBar.widthAnchor.constraint(equalToConstant: 0)
        webViewConstraints = makeWebViewConstraints()
        tabBarHeightConstraint = tabBar.heightAnchor.constraint(equalToConstant: 0)

        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: view.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tabBarHeightConstraint,

            toolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            toolbar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 26),

            hairline.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hairline.bottomAnchor.constraint(equalTo: toolbar.topAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1),

            homeGrid.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            homeGrid.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            homeGrid.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            homeGrid.bottomAnchor.constraint(equalTo: toolbar.topAnchor),

            progressBar.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            progressBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            progressBar.heightAnchor.constraint(equalToConstant: 2),
            progressWidthConstraint,

            resizeGrip.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -3),
            resizeGrip.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -3),
            resizeGrip.widthAnchor.constraint(equalToConstant: 12),
            resizeGrip.heightAnchor.constraint(equalToConstant: 12),

            sizeToast.trailingAnchor.constraint(equalTo: resizeGrip.leadingAnchor, constant: -6),
            sizeToast.centerYAnchor.constraint(equalTo: resizeGrip.centerYAnchor),
            sizeToast.heightAnchor.constraint(equalToConstant: 20),

            // 覆盖层铺满：命中仅限右/下边缘与右下角
            resizeOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            resizeOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            resizeOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            resizeOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ] + webViewConstraints)

        progressBar.wantsLayer = true
        progressBar.layer?.backgroundColor = ThemeManager.accent.cgColor
        progressBar.layer?.cornerRadius = 1
        progressBar.alphaValue = 0

        hairline.wantsLayer = true
        hairline.layer?.backgroundColor = NSColor.separatorColor.cgColor

        homeGrid.alphaValue = 0
        homeGrid.isHidden = true

        sizeToast.wantsLayer = true
        sizeToast.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        sizeToast.layer?.cornerRadius = 5
        sizeToast.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        sizeToast.textColor = .secondaryLabelColor
        sizeToast.alignment = .center
        sizeToast.alphaValue = 0
        // 初始偏移态：spring 出场的起点（蓝图 W3）
        sizeToast.layer?.setAffineTransform(
            CGAffineTransform(translationX: 0, y: 5).scaledBy(x: 0.96, y: 0.96))

        // 手柄位于窗口真正的右下角；工具栏右侧预留 20pt，避免遮挡菜单按钮。
        resizeGrip.image = NSImage(
            systemSymbolName: "arrow.up.left.and.arrow.down.right",
            accessibilityDescription: L("toolbar.resize.tip")
        )?.withSymbolConfiguration(.init(pointSize: 9, weight: .medium))
        resizeGrip.contentTintColor = .secondaryLabelColor
        resizeGrip.imageAlignment = .alignCenter
        resizeGrip.imageScaling = .scaleProportionallyDown
        resizeGrip.toolTip = L("toolbar.resize.tip")
        resizeGrip.wantsLayer = true
        resizeGrip.layer?.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.78).cgColor
        resizeGrip.layer?.cornerRadius = 4
        resizeGrip.isHidden = isDetached
        resizeOverlay.gripView = resizeGrip
        resizeOverlay.isActive = !isDetached

        // PopoverResize：右/下边缘与右下角拖拽 → 回调 StatusItemController 更新 Popover + 持久化
        resizeOverlay.onResize = { [weak self] width, height in
            guard let self else { return }
            let clamped = self.clampedPanelSize(width, height)
            self.onPanelResize?(clamped.width, clamped.height)
        }
        resizeOverlay.onResizing = { [weak self] width, height in
            guard let self else { return }
            if width > 0 {
                let clamped = self.clampedPanelSize(width, height)
                self.showSizeToast("\(Int(clamped.width)) × \(Int(clamped.height))")
            } else {
                self.hideSizeToast()
            }
        }
    }

    /// 面板尺寸合法区间：Token 上下限，并保证不超出当前屏幕可用区域
    private func clampedPanelSize(_ width: CGFloat, _ height: CGFloat) -> NSSize {
        let visible = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        let maxWidth = min(Metrics.panelMaxWidth, visible.width - 48)
        let maxHeight = min(Metrics.panelMaxHeight, visible.height - 120)
        return NSSize(width: min(max(width, Metrics.panelMinWidth), maxWidth),
                      height: min(max(height, Metrics.panelMinHeight), maxHeight))
    }

    // MARK: - 尺寸 Toast（对标 MenubarX v1.5.2 拖拽尺寸提示）

    private func showSizeToast(_ text: String) {
        sizeToast.stringValue = text
        sizeToast.isHidden = false
        // spring 出场（蓝图 W3）：位移+缩放回弹归位
        CATransaction.begin()
        CATransaction.setAnimationDuration(Motion.spring)
        CATransaction.setAnimationTimingFunction(Motion.easeSpring)
        sizeToast.layer?.setAffineTransform(.identity)
        CATransaction.commit()
        sizeToast.alphaValue = 1
        sizeToastHideTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.slow
                self?.sizeToast.animator().alphaValue = 0
            } completionHandler: {
                self?.sizeToast.isHidden = true
            }
        }
        sizeToastHideTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: task)
    }

    private func hideSizeToast() {
        sizeToastHideTask?.cancel()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.fast
            sizeToast.animator().alphaValue = 0
        } completionHandler: {
            self.sizeToast.isHidden = true
        }
    }

    // MARK: - 工具栏动作

    private func handle(_ action: ToolbarAction) {
        switch action {
        case .back: webView.goBack()
        case .forward: webView.goForward()
        case .reload: reloadCurrentPage()
        case .home: homeGridVisible ? hideHomeGrid() : showHomeGrid()
        case .pinToggle:
            let pinned = !toolbar.isPinned
            toolbar.setPinned(pinned)
            Preferences.set(pinned, for: .pinned)
            onPinToggle?(pinned)
        case .close: onClose?()
        case .detach: onDetachToggle?()
        case .menu:
            toolbar.setMenuHighlight(true)   // 菜单开启期间保持 accent 高亮
            if let menu = toolbar.menu {
                Self.popUpMenu(menu, above: toolbar.menuAnchor)
            }
            toolbar.setMenuHighlight(false)
        case .device:
            Self.popUpMenu(deviceMenu, above: toolbar.deviceAnchor)
        }
    }

    private static func popUpMenu(_ menu: NSMenu, above anchor: NSView) {
        menu.update()
        let point = NSPoint(x: anchor.bounds.minX,
                            y: anchor.bounds.maxY + menu.size.height + 4)
        menu.popUp(positioning: nil, at: point, in: anchor)
    }

    func reloadCurrentPage() {
        if let failedRequestURL {
            load(failedRequestURL)
            return
        }
        if webView.url?.absoluteString == "about:blank",
           tabs.indices.contains(currentTabIndex) {
            load(tabs[currentTabIndex].url)
            return
        }
        guard webView.url != nil else { return }
        webView.reloadFromOrigin()
    }

    // MARK: - 设备模拟

    private func makeDeviceMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let currentID = DevicePresets.current?.id
        var lastGroup: DevicePreset.Group?

        for preset in DevicePresets.all {
            if let lastGroup, lastGroup != preset.group {
                menu.addItem(.separator())
            }
            lastGroup = preset.group

            let item = NSMenuItem(title: preset.title,
                                  action: #selector(pickDevice(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = preset.id
            item.isEnabled = true
            item.state = preset.id == currentID ? .on : .off
            item.image = NSImage(systemSymbolName: preset.symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        return menu
    }

    @objc private func pickDevice(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let preset = DevicePresets.all.first(where: { $0.id == id }) else { return }
        applyDevice(preset)
    }

    /// 应用设备档位：UA + 窗口尺寸一起生效（对标 MenubarX 机型 + 屏幕大小）
    func applyDevice(_ preset: DevicePreset) {
        Preferences.set(preset.userAgent, for: .customUserAgent)
        Preferences.set(preset.id, for: .devicePreset)
        webView.customUserAgent = effectiveUserAgent(forHost: webView.url?.host)
        toolbar.setDeviceSymbol(preset.symbol)

        let clamped = clampedPanelSize(preset.size.width, preset.size.height)
        onPanelResize?(clamped.width, clamped.height)

        webView.reload()
        refreshDeviceMenuState()
    }

    /// 复用同一菜单实例刷新勾选态（chrome 菜单里的子菜单引用也同步生效）
    private func refreshDeviceMenuState() {
        let currentID = DevicePresets.current?.id
        for item in deviceMenu.items {
            guard let id = item.representedObject as? String else { continue }
            item.state = id == currentID ? .on : .off
        }
    }

    // MARK: - Navigation

    private func loadInitialPage() {
        if let initialURL {
            // 站点面板：单标签直达目标站点
            tabs = [TabInfo(url: initialURL, title: "")]
            currentTabIndex = 0
            load(initialURL)
            updateTabBarUI()
            return
        }
        if restoreTabs() {
            load(tabs[currentTabIndex].url)
            updateTabBarUI()
            return
        }
        tabs = [TabInfo(url: Preferences.homeURL, title: "")]
        currentTabIndex = 0
        load(Preferences.homeURL)
        showHomeGrid()   // 首启：站点网格作为起始页
        updateTabBarUI()
    }

    // MARK: - 多标签（对标 MenubarX ⌘N / ⇧⌘W）

    func newTab() {
        newTab(url: Preferences.homeURL)
    }

    func newTab(url urlString: String) {
        if let onNewTabRequest {
            onNewTabRequest(urlString)
            return
        }
        tabs.append(TabInfo(url: urlString, title: ""))
        switchTab(tabs.count - 1, force: true)
    }

    func closeTab(_ index: Int) {
        guard tabs.indices.contains(index) else { return }
        if let onCloseTabRequest {
            onCloseTabRequest(index)
            return
        }
        view.window?.makeFirstResponder(nil)
        tabs.remove(at: index)
        if tabs.isEmpty {
            tabs = [TabInfo(url: Preferences.homeURL, title: "")]
        }
        if !tabs.indices.contains(currentTabIndex) {
            currentTabIndex = tabs.count - 1
        }
        load(tabs[currentTabIndex].url)
        updateTabBarUI()
        saveTabs()
    }

    func switchTab(_ index: Int, force: Bool = false) {
        guard tabs.indices.contains(index) else { return }
        guard force || index != currentTabIndex else { return }
        view.window?.makeFirstResponder(nil)
        currentTabIndex = index
        toolbar.syncURL(tabs[index].url)
        load(tabs[index].url)
        updateTabBarUI()
    }

    func updateTabBarUI() {
        let show = tabs.count > 1
        // 标签条动效（蓝图 W2）：高度 0↔28 + 透明度过渡（Motion.base）
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.base
            context.timingFunction = Motion.easeOut
            context.allowsImplicitAnimation = true
            tabBarHeightConstraint.animator().constant = show ? Metrics.tabbarHeight : 0
            tabBar.animator().alphaValue = show ? 1 : 0
        }
        tabBar.configure(tabs: tabs, current: currentTabIndex)
    }

    private func saveTabs() {
        guard isMainPanel else { return }
        if let data = try? JSONEncoder().encode(tabs) {
            UserDefaults.standard.set(data, forKey: "pinbar.tabs.v1")
            UserDefaults.standard.set(currentTabIndex, forKey: "pinbar.tabIndex")
        }
    }

    private func restoreTabs() -> Bool {
        guard isMainPanel, Preferences.bool(.restoreLastSession),
              let data = UserDefaults.standard.data(forKey: "pinbar.tabs.v1"),
              let saved = try? JSONDecoder().decode([TabInfo].self, from: data),
              !saved.isEmpty else { return false }
        tabs = saved
        let index = UserDefaults.standard.integer(forKey: "pinbar.tabIndex")
        currentTabIndex = tabs.indices.contains(index) ? index : 0
        return true
    }

    func load(_ urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let url = URL(string: trimmed), url.isFileURL {
            loadFile(url)
            return
        }
        if let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
           let host = url.host, !host.isEmpty,
           host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil {
            load(url)
            return
        }
        if looksLikeWebAddress(trimmed) {
            let lowercased = trimmed.lowercased()
            let useHTTP = lowercased.hasPrefix("localhost") || lowercased.hasPrefix("127.")
                || lowercased.hasPrefix("[::1]")
            if let url = URL(string: "\(useHTTP ? "http" : "https")://\(trimmed)"),
               let host = url.host, !host.isEmpty,
               host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil {
                load(url)
                return
            }
        }
        guard let url = makeSearchURL(for: trimmed) else { return }
        load(url)
    }

    private func looksLikeWebAddress(_ input: String) -> Bool {
        guard input.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return false }
        if input.contains("://") {
            return input.hasPrefix("http://") || input.hasPrefix("https://")
        }
        let end = input.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? input.endIndex
        let authority = String(input[..<end])
        let host = authority.hasPrefix("[")
            ? authority.components(separatedBy: "]").first ?? authority
            : authority.components(separatedBy: ":").first ?? authority
        if host.lowercased() == "localhost" || authority.hasPrefix("[") { return true }
        if host.contains(".") { return true }
        let parts = authority.components(separatedBy: ":")
        return parts.count == 2 && !parts[0].isEmpty && parts[1].allSatisfy(\.isNumber)
    }

    private func makeSearchURL(for query: String) -> URL? {
        let template = Preferences.searchURLTemplate
        guard var components = URLComponents(string: template) else { return nil }
        let key = template.contains("wd=") ? "wd" : "q"
        components.queryItems = [URLQueryItem(name: key, value: query)]
        return components.url
    }

    /// Google 会把移动 UA 的首页跳到已返回 404 的 google.cn/m，改走可用的香港域名。
    private func legacyGoogleMobileHomeURL(_ url: URL) -> URL? {
        guard let host = url.host?.lowercased(),
              host == "google.cn" || host == "www.google.cn",
              url.path == "/m" || url.path == "/m/",
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.scheme = "https"
        components.host = "www.google.com.hk"
        components.path = "/"
        return components.url
    }

    private func load(_ url: URL) {
        failedRequestURL = nil
        pendingRequestURL = url
        showingErrorPage = false
        hideHomeGrid()
        // v0.3.0 隐私保护：导航前清洗跟踪参数（utm_*/fbclid/gclid 等）
        let cleaned = PrivacyBlocker.shared.cleanURL(url.absoluteString)
        let target = URL(string: cleaned) ?? url
        applySiteOverrides(forHost: target.host)
        webView.load(URLRequest(url: target))
    }

    /// 本地文件预览（对标 MenubarX v1.5.5 Local File Preview）
    func loadFile(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        failedRequestURL = nil
        pendingRequestURL = url
        showingErrorPage = false
        hideHomeGrid()
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    // MARK: - 自动销毁闲置页面（对标 MenubarX v1.5.5 Auto Destroy Page）

    func destroyPageForMemory() {
        guard !isPageDestroyed, !homeGridVisible else { return }
        savedURLForDestroy = webView.url?.absoluteString
        isPageDestroyed = true
        webView.loadHTMLString("<html><body></body></html>", baseURL: nil)
    }

    func resumeFromAutoDestroy() {
        guard isPageDestroyed else { return }
        isPageDestroyed = false
        load(savedURLForDestroy ?? Preferences.homeURL)
    }

    // MARK: - 首页网格

    func showHomeGrid() {
        homeGridVisible = true
        homeGrid.isHidden = false
        homeGrid.configure()
        homeGrid.scrollToTop()
        // Popover 首次显示时布局可能尚未完成，下一轮布局后再校准一次。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.homeGridVisible else { return }
            self.homeGrid.scrollToTop()
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.fast
            context.timingFunction = Motion.easeOut
            homeGrid.animator().alphaValue = 1
        }
    }

    /// 首页 tile 点击：打开 URL 并收起首页
    func openURLFromHome(_ url: String) {
        let isBookmark = BookmarkManager.shared.bookmarks.contains { $0.url == url }
        if isBookmark && Preferences.bool(.openBookmarksInNewTab) {
            newTab(url: url)
        } else {
            load(url)
        }
        hideHomeGrid()
    }

    /// 添加自定义站点：弹出输入面板（标题 + URL）
    func showAddCustomSheet() {
        let alert = NSAlert()
        alert.messageText = L("nav.add_title")
        alert.informativeText = L("nav.add_hint")
        alert.addButton(withTitle: L("menu.save"))
        alert.addButton(withTitle: L("menu.cancel"))

        let access = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 64))
        let titleField = NSTextField(frame: NSRect(x: 0, y: 36, width: 300, height: 24))
        titleField.placeholderString = L("nav.field_title")
        let urlField = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        urlField.placeholderString = L("nav.field_url")
        access.addSubview(titleField)
        access.addSubview(urlField)
        alert.accessoryView = access

        let window = view.window ?? NSApp.mainWindow ?? NSApp.windows.first
        if let window {
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn {
                    self.commitAddCustom(title: titleField.stringValue, url: urlField.stringValue)
                }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            commitAddCustom(title: titleField.stringValue, url: urlField.stringValue)
        }
    }

    private func commitAddCustom(title: String, url: String) {
        let t = title.trimmingCharacters(in: .whitespaces)
        var u = url.trimmingCharacters(in: .whitespaces)
        guard !u.isEmpty else { return }
        if !u.contains("://") { u = "https://" + u }
        let finalTitle: String
        if t.isEmpty || t == u {
            finalTitle = URL(string: u)?.host ?? u
        } else {
            finalTitle = t
        }
        BookmarkManager.shared.add(title: finalTitle, url: u)
        if homeGridVisible { homeGrid.configure() }
    }

    func hideHomeGrid() {
        guard homeGridVisible else { return }
        homeGridVisible = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.fast
            context.timingFunction = Motion.easeOut
            homeGrid.animator().alphaValue = 0
        } completionHandler: {
            self.homeGrid.isHidden = true
        }
    }

    // MARK: - 进度线（PinBar 自有：替代 MenubarX 的旋转刷新动画）

    private func updateProgress(_ progress: Double) {
        progressWidthConstraint.constant = view.bounds.width * CGFloat(progress)
        progressBar.alphaValue = progress >= 0.99 ? 0 : 1
    }

    /// 本站广告拦截最终值：站点覆盖 > 全局（含白名单）
    private func siteEffectiveAdBlock(host: String?) -> Bool {
        guard let host else { return AdBlocker.shared.shouldBlock(host: nil) }
        if let block = SiteOverrides.override(forHost: host)?.blockAds {
            return block && !AdBlocker.shared.isWhitelisted(host: host)
        }
        return AdBlocker.shared.shouldBlock(host: host)
    }

    /// 实际 UA：本站覆盖 > 显式全局 UA > 当前设备档位。
    func effectiveUserAgent(forHost host: String?) -> String? {
        if let ua = SiteOverrides.override(forHost: host)?.userAgent { return ua }
        return Preferences.string(.customUserAgent) ?? DevicePresets.current?.userAgent
    }

    /// 应用本站覆盖（UA / 缩放）；internal 供 BrowserMenus 调用
    func applySiteOverrides(forHost host: String?) {
        let effectiveUA = effectiveUserAgent(forHost: host)
        if webView.customUserAgent != effectiveUA {
            webView.customUserAgent = effectiveUA
        }
        applySiteZoom(forHost: host)
    }

    private func applySiteZoom(forHost host: String?) {
        let effectiveZoom = SiteOverrides.override(forHost: host)?.zoom ?? Preferences.zoomLevel
        if abs(Double(webView.pageZoom) - effectiveZoom) > 0.001 {
            webView.pageZoom = CGFloat(effectiveZoom)
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if let url = webView.url, let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
            pendingRequestURL = url
        }
        updateToolbarState()
        applySiteZoom(forHost: webView.url?.host)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        hideHomeGrid()   // 页面真正开始加载后收起起始页
        // 本站广告开关与当前配置不一致时重建 WebView（重建后自动以新 URL 重载）
        if siteEffectiveAdBlock(host: webView.url?.host) != configHasAdRules {
            rebuildWebView()
        }
    }

    // MARK: - 下载决策（macOS 11.3+ 转为下载任务）

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if #available(macOS 11.3, *), navigationResponse.canShowMIMEType == false {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView.url?.absoluteString == "about:blank" {
            updateToolbarState()
            return
        }
        showingErrorPage = false
        failedRequestURL = nil
        pendingRequestURL = nil
        updateToolbarState()
        syncLocationState()
        if tabs.indices.contains(currentTabIndex) {
            tabs[currentTabIndex].url = webView.url?.absoluteString ?? tabs[currentTabIndex].url
            tabs[currentTabIndex].title = webView.title ?? tabs[currentTabIndex].url
            saveTabs()
            FaviconCache.shared.warm(tabs[currentTabIndex].url)   // 预热 favicon（蓝图 W4）
            updateTabBarUI()
        }
        if let url = webView.url?.absoluteString {
            onPageInfoChange?(url, webView.title ?? url)
        }
    }

    /// 权限管理（对标 MenubarX 权限管理）：摄像头/麦克风全局放行开关
    @available(macOS 12.0, *)
    func webView(_ webView: WKWebView,
                 requestMediaCapturePermissionFor initiatedByFrame: WKFrameInfo,
                 type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        let allow: Bool
        switch type {
        case .camera: allow = Preferences.bool(.permissionCamera)
        case .microphone: allow = Preferences.bool(.permissionMic)
        case .cameraAndMicrophone:
            allow = Preferences.bool(.permissionCamera) && Preferences.bool(.permissionMic)
        @unknown default: allow = false
        }
        decisionHandler(allow ? .grant : .deny)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        updateToolbarState()
        showErrorPageIfNeeded(error)
    }

    func webView(_ webView: WKWebView,
                 didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        updateToolbarState()
        showErrorPageIfNeeded(error)
    }

    /// 加载失败 → 双语错误兜底页（对标 MenubarX ErrorPage.html）
    private func showErrorPageIfNeeded(_ error: Error) {
        let nsError = error as NSError
        let isCancellation = nsError.code == NSURLErrorCancelled ||
            (nsError.domain == "WebKitErrorDomain" && nsError.code == 102)
        guard !isCancellation else { return }
        let errorURL = (nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
            ?? (nsError.userInfo[NSURLErrorFailingURLStringErrorKey] as? String).flatMap(URL.init)
        let currentURL = webView.url?.absoluteString ?? ""
        guard let failingURL = errorURL ?? pendingRequestURL ?? webView.url,
              let scheme = failingURL.scheme?.lowercased(),
              ["http", "https"].contains(scheme) else { return }
        let url = failingURL.absoluteString
        failedRequestURL = failingURL
        pendingRequestURL = failingURL
        showingErrorPage = true
        toolbar.syncURL(url)
        webView.loadHTMLString(errorPageHTML(url: url), baseURL: nil)
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if #available(macOS 11.3, *), navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        if let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() {
            if scheme == "pinbar-action" {
                if url.host == "retry" { reloadCurrentPage() }
                decisionHandler(.cancel)
                return
            }
            if !["http", "https", "file", "about", "data", "blob"].contains(scheme) {
                if navigationAction.targetFrame?.isMainFrame != false {
                    NSWorkspace.shared.open(url)
                }
                decisionHandler(.cancel)
                return
            }
        }
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            // 对标 MenubarX「在浏览器中打开新标签页请求」：开关控制，按住 ⌘ 临时反转
            let preferInternal = Preferences.bool(.openNewTabInBrowser)
            let cmdPressed = NSApp.currentEvent?.modifierFlags.contains(.command) ?? false
            if preferInternal != cmdPressed {
                newTab(url: url.absoluteString)
                decisionHandler(.cancel)
                return
            }
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        // v0.3.0 隐私保护：主框架导航清洗跟踪参数（幂等，清洗后重定向一次即稳定）
        if navigationAction.targetFrame?.isMainFrame == true,
           let url = navigationAction.request.url {
            applySiteOverrides(forHost: url.host)
            if let replacement = legacyGoogleMobileHomeURL(url) {
                decisionHandler(.cancel)
                webView.load(URLRequest(url: replacement))
                return
            }
            let cleaned = PrivacyBlocker.shared.cleanURL(url.absoluteString)
            if cleaned != url.absoluteString, let cleanURL = URL(string: cleaned) {
                decisionHandler(.cancel)
                webView.load(URLRequest(url: cleanURL))
                return
            }
        }
        decisionHandler(.allow)
    }

    private func updateToolbarState() {
        if showingErrorPage, let failedRequestURL {
            toolbar.syncURL(failedRequestURL.absoluteString)
        } else if webView.url?.absoluteString == "about:blank", tabs.indices.contains(currentTabIndex) {
            toolbar.syncURL(tabs[currentTabIndex].url)
        } else {
            toolbar.syncURL(webView.url?.absoluteString ?? "")
        }
    }

    private func syncLocationState() {
        if !showingErrorPage, let url = webView.url?.absoluteString, url != "about:blank" {
            Preferences.set(url, for: .lastURL)
        }
        updateToolbarState()
    }

    // MARK: - WKUIDelegate

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        guard let window = view.window else { completionHandler(); return }
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: L("dialog.ok"))
        alert.beginSheetModal(for: window) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        guard let window = view.window else { completionHandler(false); return }
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: L("dialog.ok"))
        alert.addButton(withTitle: L("dialog.cancel"))
        alert.beginSheetModal(for: window) { response in
            completionHandler(response == .alertFirstButtonReturn)
        }
    }
}

// MARK: - 透明度滑块控制器（对标 MenubarX OpacityPopover + SmallSliderCell）

private final class OpacitySliderViewController: NSViewController {

    var onChange: ((Double) -> Void)?
    var initialValue: Double = 1

    private let slider = NSSlider(value: 1, minValue: 0.3, maxValue: 1,
                                  target: nil, action: nil)

    override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 56))
        let label = NSTextField(labelWithString: L("toolbar.opacity"))
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor

        slider.isContinuous = true
        slider.doubleValue = initialValue
        slider.target = self
        slider.action = #selector(sliderChanged)

        slider.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        container.addSubview(slider)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            slider.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 4),
            slider.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            slider.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            container.heightAnchor.constraint(equalToConstant: 56)
        ])
        view = container
    }

    @objc private func sliderChanged() {
        onChange?(slider.doubleValue)
    }
}
