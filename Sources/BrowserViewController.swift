import Cocoa
@preconcurrency import WebKit

extension Notification.Name {
    static let pinbarPanelOpacityChanged = Notification.Name("pinbar.panelOpacityChanged")
    static let pinbarPinnedChanged = Notification.Name("pinbar.pinnedChanged")
    /// 起始页搜索引擎切换（首页胶囊栏与设置窗共用）
    static let pinbarSearchEngineChanged = Notification.Name("pinbar.searchEngineChanged")
    /// 起始页背景任何改动（模式/纯色/图片/壁纸/透明度/模糊），统一发此通知
    static let pinbarHomeBackgroundChanged = Notification.Name("pinbar.homeBackgroundChanged")
}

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
    /// 拖拽改面板尺寸（PopoverResize）；interactive 表示正在拖动右下角。
    var onPanelResize: ((CGFloat, CGFloat, Bool) -> Void)?

    /// 面板 ↔ 独立窗口 双态标记（由 StatusItemController 切换）
    var isDetached = false {
        didSet {
            toolbar.setDetached(isDetached)
            // Detach 后由 NSWindow 原生缩放；面板内保留右下角和右边缘拖拽。
            resizeOverlay.isActive = !isDetached
            panelWidthConstraint?.isActive = !isDetached
            panelHeightConstraint?.isActive = !isDetached
        }
    }

    var webView: WKWebView!
    let toolbar = BottomToolbar()
    let homeGrid = HomeGridView()
    let progressBar = NSView()
    let hairline = NSView()
    let resizeOverlay = PopoverResizeView()
    /// 拖拽时的实时宽高提示。
    let sizeToast = NSTextField(labelWithString: "")
    let tabBar = TabBar()
    /// 右下角 AI 悬浮入口与窗内沉浸会话覆盖层。
    private let chatOverlay = BrowserChatOverlayController()

    /// 多标签系统（对标 MenubarX TabManager/⌘N/⇧⌘W）
    var tabs: [TabInfo] = []
    var currentTabIndex = 0
    var currentTabID: UUID? {
        tabs.indices.contains(currentTabIndex) ? tabs[currentTabIndex].id : nil
    }
    /// 冷启动点击通知时，初始标签恢复完成后再选中来源标签。
    private var pendingNotificationTabID: UUID?
    /// 每个内部标签独立保存 WKWebView 交互状态，切换时不重新 load(url)。
    private var tabInteractionStates: [UUID: Any] = [:]
    /// WK interactionState 在部分页面不能保留表单值；额外保存内存态 DOM 快照。
    private var tabInteractionSnapshots: [UUID: [String: Any]] = [:]
    private var interactionTokens: [String: UUID] = [:]
    private var activeInteractionTokens: [UUID: String] = [:]
    private var pendingInteractionRestoreTabID: UUID?
    private var interactionRestoreGeneration = UUID()
    private var hasAppearedOnce = false
    private var savedInteractionStateForDestroy: Any?
    private var tabBarHeightConstraint: NSLayoutConstraint!
    /// 旧版本会把多个内部标签恢复到同一面板；普通恢复不再显示顶部标签条。
    private var showsInternalTabBar = false
    private var isMainPanel: Bool { initialURL == nil }

    private var progressWidthConstraint: NSLayoutConstraint!
    private var progressObservation: NSKeyValueObservation?
    private var canGoBackObservation: NSKeyValueObservation?
    private var canGoForwardObservation: NSKeyValueObservation?
    private var urlObservation: NSKeyValueObservation?
    private var panelOpacityObserver: NSObjectProtocol?
    private var pinnedObserver: NSObjectProtocol?
    var homeGridVisible = false
    var keyMonitor: Any?
    /// 触控板捏合缩放（v0.17.18）：手势起始时的基准倍率（BrowserMenus 扩展读写）
    var pinchBaseZoom: Double = 1.0
    private var webViewConstraints: [NSLayoutConstraint] = []
    private var panelWidthConstraint: NSLayoutConstraint?
    private var panelHeightConstraint: NSLayoutConstraint?
    private var webConfigObserver: NSObjectProtocol?
    private var adblockStoreObserver: NSObjectProtocol?
    private var scriptOpenTabObserver: NSObjectProtocol?
    private var themeObserver: NSObjectProtocol?
    private var bookmarkObserver: NSObjectProtocol?
    private var tabSessionObserver: NSObjectProtocol?
    private var homeBackgroundObserver: NSObjectProtocol?
    private var sizeToastHideTask: DispatchWorkItem?

    /// 复刻 MenubarX 的箭头同色层：铺满整个 Popover 窗口（含箭头区）的不透明色层，
    /// 插入带系统轮廓蒙版的根 layer、位于 contentView backing 之下，于是被蒙版裁成
    /// 「圆角矩形 + 箭头」形状，仅在箭头所在的顶端露出，使箭头与首页背景同色。
    private var arrowFillLayer: CALayer?

    /// 自动销毁（对标 MenubarX Auto Destroy Page）：闲置页面卸载释放内存
    private var savedURLForDestroy: String?
    private var isPageDestroyed = false

    /// 站点面板的初始地址（site != nil 时由 StatusItemController 注入）
    var initialURL: String?
    /// Temporary task scope. Cleared when a recipe run finishes; never persisted.
    var activeAIRecipeScope: AIRecipeScope?

    /// 自动刷新（对标 MenubarX 按站点自动重载）
    var autoReloadInterval: Double = 0
    var autoReloadTimer: Timer?

    /// 记录当前 config 是否挂了广告规则（本站开关切换时判断是否需要重建）
    private var configHasAdRules = false
    private var configLocationSignature: String?
    private var webViewGeneration = 0
    private var pendingAdRulesReload = false
    private var didReloadAfterAdRules = false
    private var mainFrameNavigation: WKNavigation?
    private var webViewRebuildWorkItem: DispatchWorkItem?
    private var pendingTabSessionImport = false

    // MARK: 网络抖动自动重试
    //
    // 背景：经不稳定代理（如机房 IP 节点）访问时，TLS 握手可能被对端重置，
    // WKWebView 主帧导航直接失败。同一直连下每次握手相互独立，有界重试可把约 50%
    // 的单次成功率提升到近乎必成，且不改动任何浏览器指纹。
    /// 主帧导航失败后的自动重试计数（成功加载或发起新导航时清零）。
    private var networkRetryCount = 0
    /// 待执行的自动重试任务，便于在新导航/重建 WebView 时取消。
    private var autoRetryWorkItem: DispatchWorkItem?
    private let maxNetworkRetries = 3

    // MARK: Cloudflare 验证页单向 Safari-UA 自愈
    /// 每 host 一次的决策状态机（切换后绝不自动切回，避免 UA 乒乓）。
    private var challengeRecoveryState = ChallengeRecovery.State()
    /// 挑战刷新循环检测：45s 内同 host 反复挑战时，每 host 每次运行最多重建一次。
    private var challengeLoopDetector = ChallengeLoopDetector()
    /// didFinish 后延迟执行的只读挑战探测；新导航开始时取消。
    private var challengeProbeWorkItem: DispatchWorkItem?
    /// window.open / target=_blank 由 WKUIDelegate 就地承接的弹出网页协调器。
    private var popupCoordinators: [PopupWebViewCoordinator] = []
    /// 挑战页首屏（含 Turnstile 子帧挂载）渲染较慢，稍作延迟再探测。
    private let challengeProbeDelay: TimeInterval = 6

    private struct MainFrameNavigationContext {
        let tabID: UUID
        let generation: UUID
    }
    private var navigationGeneration = UUID()
    private var navigationContexts: [ObjectIdentifier: MainFrameNavigationContext] = [:]
    private var expectedNavigationContext: MainFrameNavigationContext?

    /// 保留失败请求，内部错误页的 about:blank 不覆盖真实地址与会话。
    private var pendingRequestURL: URL?
    private var failedRequestURL: URL?
    private var showingErrorPage = false

    /// 菜单操作针对的真实页面；内部错误页和销毁后的空白 WebView 不返回 about:blank。
    var effectiveCurrentURL: URL? {
        guard !homeGridVisible else { return nil }
        if showingErrorPage, let failedRequestURL { return failedRequestURL }
        if let url = webView.url, url.scheme?.lowercased() != "about" { return url }
        if tabs.indices.contains(currentTabIndex) {
            return URL(string: tabs[currentTabIndex].url)
        }
        return nil
    }

    var currentSiteHost: String? {
        effectiveCurrentURL?.host
    }

    // MARK: - 密码保存与确认填充

    private lazy var passwordAutofill = PasswordAutofillCoordinator()

    private func handlePasswordMessage(_ payload: [String: Any],
                                       message: WKScriptMessage) -> Bool {
        guard payload["type"] as? String == "password-submit" else { return false }
        guard let submission = PasswordFormSubmission(payload: payload, message: message),
              passwordAutofill.acceptSubmission(submission) != nil else { return true }
        let vault = PasswordVaultStore.shared
        guard vault.state == .unlocked else {
            // 锁定时不提示保存，也不在内存中保留网页密码。
            passwordAutofill.discardPending(submission.requestID)
            return true
        }
        if Preferences.bool(.passwordAutoSaveEnabled) {
            do {
                if try passwordAutofill.saveNewAccountPending(submission.requestID) {
                    showToastMessage(LT("Passwords", "autosave.saved"))
                    return true
                }
                // Existing account: do not silently replace a possibly stale or
                // failed-login password. Fall through to the review prompt.
            } catch {
                passwordAutofill.discardPending(submission.requestID)
                showToastMessage(error.localizedDescription)
                return true
            }
        }
        // 确认框期间可能锁定；运行 Modal 前记录 generation，保存时再次核验。
        let lockGeneration = vault.lockGeneration
        let alert = NSAlert()
        alert.messageText = LT("Passwords", "save.prompt_title")
        alert.informativeText = LT("Passwords", "save.prompt_message",
                                   submission.originURL.host ?? "",
                                   submission.userName)
        alert.addButton(withTitle: LT("Passwords", "save.confirm"))
        alert.addButton(withTitle: LT("Passwords", "action.cancel"))
        let response = alert.runModal()
        guard vault.state == .unlocked, vault.lockGeneration == lockGeneration else {
            passwordAutofill.discardPending(submission.requestID)
            return true
        }
        if response == .alertFirstButtonReturn {
            do {
                try passwordAutofill.savePending(submission.requestID)
                showToastMessage(LT("Passwords", "save.saved"))
            } catch {
                passwordAutofill.discardPending(submission.requestID)
                showToastMessage(error.localizedDescription)
            }
        } else {
            passwordAutofill.discardPending(submission.requestID)
        }
        return true
    }

    @objc func showPasswordFillCandidates() {
        guard let url = webView.url else { return }
        let vault = PasswordVaultStore.shared
        guard vault.isSetup else {
            SettingsWindowController.shared.showSettings(pane: "passwords")
            return
        }
        if vault.state == .locked, vault.needsCatalogMigration, vault.catalog.isEmpty {
            showPasswordUnlockPrompt(message: LT("Passwords", "empty.locked_legacy"))
            return
        }
        let candidates = passwordAutofill.candidates(for: url)
        guard !candidates.isEmpty else {
            showToastMessage(LT("Passwords", "fill.none"))
            return
        }
        let alert = NSAlert()
        alert.messageText = LT("Passwords", "fill.confirm_title")
        alert.informativeText = LT("Passwords", "fill.confirm_message", url.host ?? "")
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 25))
        for entry in candidates {
            popup.addItem(withTitle: "\(entry.title) · \(entry.username)")
            popup.lastItem?.representedObject = entry.id
        }
        alert.accessoryView = popup
        alert.addButton(withTitle: LT("Passwords", "fill.confirm"))
        alert.addButton(withTitle: LT("Passwords", "action.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn,
              let id = popup.selectedItem?.representedObject as? UUID,
              let currentURL = webView.url,
              PasswordVaultStore.siteMatches(savedWebsite: url.absoluteString, target: currentURL),
              let authorization = passwordAutofill.authorize(entryID: id, for: currentURL) else { return }

        let script: String
        do {
            guard let resolvedScript = try passwordAutofill.fillScript(for: authorization) else { return }
            script = resolvedScript
        } catch PasswordVaultError.autofillKeyUnavailable {
            showPasswordUnlockPrompt(message: LT("Passwords", "error.autofill_key_unavailable"))
            return
        } catch {
            showToastMessage(error.localizedDescription)
            return
        }
        webView.evaluateJavaScript(script) { [weak self] _, error in
            if error != nil { self?.showToastMessage(LT("Passwords", "fill.failed")) }
        }
    }

    private func showPasswordUnlockPrompt(message: String? = nil) {
        let alert = NSAlert()
        alert.messageText = LT("Passwords", "state.locked")
        if let message { alert.informativeText = message }
        alert.addButton(withTitle: LT("Passwords", "action.unlock"))
        alert.addButton(withTitle: LT("Passwords", "action.cancel"))
        if alert.runModal() == .alertFirstButtonReturn {
            SettingsWindowController.shared.showSettings(pane: "passwords")
        }
    }

    // MARK: - 脚本桥（页面 → App）

    /// 页面画中画是否处于激活态（MenubarX pipState 中继）。当前仅记录状态，
    /// 不新增 UI；菜单触发与系统 PiP 按钮引发的进入/离开都会经页面事件更新。
    private var pagePictureInPictureActive = false

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        // pipState 的消息体是 Bool（对齐 MenubarX），必须在 dict guard 之前处理。
        if message.name == "pipState" {
            pagePictureInPictureActive = (message.body as? Bool) ?? false
            return
        }
        guard message.body is [String: Any] else { return }
        let payload = message.body as? [String: Any] ?? [:]
        if message.name == PasswordAutofillCoordinator.bridgeName,
           payload["type"] as? String == "password-submit",
           Preferences.bool(.passwordAutofillEnabled) == false {
            if let requestText = payload["requestID"] as? String,
               let requestID = UUID(uuidString: requestText) {
                passwordAutofill.discardPending(requestID)
            }
            return
        }
        if message.name == PasswordAutofillCoordinator.bridgeName,
           handlePasswordMessage(payload, message: message) {
            return
        }
        if payload["type"] as? String == "interaction-state" {
            handleInteractionStateMessage(payload)
            return
        }
        if payload["type"] as? String == "script-error",
           message.frameInfo.isMainFrame {
            let name = payload["script"] as? String ?? "script"
            let detail = payload["message"] as? String ?? ""
            showToastMessage("⚠︎ \(name): \(detail)")
        }
        if payload["type"] as? String == AdblockElementPicker.messageType,
           message.frameInfo.isMainFrame,
           let selector = payload["selector"] as? String {
            let origin = message.frameInfo.securityOrigin
            let host = origin.host.isEmpty ? webView.url?.host : origin.host
            do {
                guard let host, !host.isEmpty else { throw AdblockError.invalidDomain }
                try AdBlocker.shared.hidePickedElement(host: host, selector: selector)
                showToastMessage(L("adblock.picker.saved"))
            } catch {
                showToastMessage(L("adblock.picker.failed", error.localizedDescription))
            }
        }
    }

    /// 复用尺寸 toast 的通用消息提示
    func showToastMessage(_ text: String) {
        sizeToast.stringValue = text
        sizeToast.isHidden = false
        if Motion.reduceMotion {
            // 减弱动态效果：跳过 spring 与淡入淡出，瞬时显隐。
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sizeToast.layer?.setAffineTransform(.identity)
            sizeToast.alphaValue = 1
            CATransaction.commit()
        } else {
            CATransaction.begin()
            CATransaction.setAnimationDuration(Motion.spring)
            CATransaction.setAnimationTimingFunction(Motion.easeSpring)
            sizeToast.layer?.setAffineTransform(.identity)
            CATransaction.commit()
            sizeToast.alphaValue = 1
        }
        sizeToastHideTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if Motion.reduceMotion {
                self.sizeToast.alphaValue = 0
                self.sizeToast.isHidden = true
                return
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.slow
                self.sizeToast.animator().alphaValue = 0
            } completionHandler: {
                self.sizeToast.isHidden = true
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
        // 等菜单完成关闭周期后再呈现，避免 transient popover 被同一次鼠标事件立即关闭。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.view.window != nil else { return }
            if self.opacityPopover.isShown {
                self.opacityPopover.performClose(nil)
            } else {
                self.opacityPopover.show(relativeTo: self.toolbar.menuButton.bounds,
                                         of: self.toolbar.menuButton,
                                         preferredEdge: .maxY)
            }
        }
    }

    private func makeOpacityPopover() -> NSPopover {
        let controller = OpacitySliderViewController()
        controller.initialValue = Preferences.webOpacity
        controller.onChange = { value in
            Preferences.set(value, for: .webOpacity)
            NotificationCenter.default.post(name: .pinbarPanelOpacityChanged, object: nil)
        }
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 64, height: 286)
        return popover
    }

    // MARK: - Lifecycle

    /// 可接收文件拖放的根视图（对标 MenubarX 本地文件预览）
    private final class DropView: NSView {
        var onFileDrop: ((URL) -> Void)?
        var onEffectiveAppearanceChange: (() -> Void)?

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            onEffectiveAppearanceChange?()
        }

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
        // 手工 loadView 不会像 xib 那样自带宽高自适应；拖拽和 popover 改变
        // contentSize 时，根视图必须同步缩放，否则网页与底栏会沿用旧宽度并被裁切。
        dropView.autoresizingMask = [.width, .height]
        dropView.registerForDraggedTypes([.fileURL])
        dropView.onFileDrop = { [weak self] url in
            self?.loadFile(url)
        }
        dropView.onEffectiveAppearanceChange = { [weak self] in
            self?.updateToolbarAppearance()
            // detached 窗口为不透明合成，外观切换时同步实色背景，避免深浅色模式残留错色底。
            self?.view.window?.backgroundColor = .windowBackgroundColor
            // WebView 垫底色与 underPage 背景跟随外观切换。
            self?.webView.layer?.backgroundColor = NSColor.windowBackgroundColor.resolvedCGColor(
                for: self?.view.effectiveAppearance ?? NSApp.effectiveAppearance)
            if #available(macOS 12.0, *) {
                self?.webView.underPageBackgroundColor = .windowBackgroundColor
            }
        }
        view = dropView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupWebView(adHost: initialAdblockHost())
        setupToolbar()
        installKeyboardShortcuts()
        // 双指捏合缩放页面（Chrome/Edge 同款手势）；根视图覆盖网页与工具栏区。
        view.addGestureRecognizer(NSMagnificationGestureRecognizer(
            target: self, action: #selector(handlePageMagnification(_:))))
        installAIBridge()
        layout()
        updateToolbarAppearance()
        loadInitialPage()
        webConfigObserver = NotificationCenter.default.addObserver(
            forName: .pinbarWebConfigChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.updateToolbarAppearance()
            self?.rebuildWebView()
        }
        themeObserver = NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.applyTheme()
        }
        // 书签增删 → 首页可见则立即重建，不可见只置脏标记（回首页时再建）
        bookmarkObserver = NotificationCenter.default.addObserver(
            forName: .pinbarBookmarksChanged, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.updateFavoriteButtonState()
            if self.homeGridVisible {
                self.homeGrid.refreshCustomBookmarks()
            } else {
                self.homeGrid.markGridDirty()
            }
        }
        tabSessionObserver = NotificationCenter.default.addObserver(
            forName: .pinbarTabSessionDidImport, object: nil, queue: .main
        ) { [weak self] _ in
            self?.reloadTabsAfterBackupImport()
        }
        homeBackgroundObserver = NotificationCenter.default.addObserver(
            forName: .pinbarHomeBackgroundChanged, object: nil, queue: .main
        ) { [weak self] _ in
            // 首页已显示时背景被改（首页卡片/设置），同步刷新 Popover 箭头底色。
            guard let self, self.homeGridVisible else { return }
            self.updateToolbarAppearance()
        }
        adblockStoreObserver = NotificationCenter.default.addObserver(
            forName: .adblockStoreDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            self?.rebuildWebView()
        }
        scriptOpenTabObserver = NotificationCenter.default.addObserver(
            forName: ScriptGM.openInTabNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self,
                  let source = note.object as? WKWebView,
                  source === self.webView,
                  let raw = note.userInfo?[ScriptGM.openURLKey] as? String else { return }
            if Preferences.openNewTabInPanel {
                self.newTab(url: raw)
            } else if let url = URL(string: raw) {
                NSWorkspace.shared.open(url)
            }
        }
        panelOpacityObserver = NotificationCenter.default.addObserver(
            forName: .pinbarPanelOpacityChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.applyPanelOpacity()
        }
        pinnedObserver = NotificationCenter.default.addObserver(
            forName: .pinbarPinnedChanged, object: nil, queue: .main
        ) { [weak self] note in
            let pinned = note.userInfo?["pinned"] as? Bool ?? Preferences.bool(.pinned)
            self?.toolbar.setPinned(pinned)
            self?.onPinToggle?(pinned)
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        chatOverlay.hostViewDidLayout()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        applyPanelOpacity()
        // 设置中心可能在面板关闭期间切换了 AI 悬浮开关。
        chatOverlay.syncFloatingVisibility()
        // 同步脚本管理工具栏按钮的显示偏好。
        toolbar.scriptButton.isHidden = !Preferences.scriptToolbarButtonEnabled
        updateFavoriteButtonState()
        // NSPopover 每次显示都会重建承载箭头的 NSPanel，窗口 backgroundColor 回退系统默认，
        // 必须在重新关联窗口后再染一次首页背景色，否则自定义背景下箭头尖端残留黑色。
        updateToolbarAppearance()
        // NSPopover 的显示动画会调整窗口 alpha，动画结束后重新应用用户设置，
        // 并再同步一次箭头同色层，确保色层已挂到重建后的窗口层上。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            self.applyPanelOpacity()
            self.updateToolbarAppearance()
        }
    }

    func applyPanelOpacity() {
        view.window?.alphaValue = CGFloat(Preferences.webOpacity)
    }

    func togglePinned() {
        let pinned = !Preferences.bool(.pinned)
        Preferences.set(pinned, for: .pinned)
        toolbar.setPinned(pinned)
        onPinToggle?(pinned)
        NotificationCenter.default.post(
            name: .pinbarPinnedChanged,
            object: nil,
            userInfo: ["pinned": pinned]
        )
    }

    private func updateNavigationButtons() {
        toolbar.setNavigation(backEnabled: webView.canGoBack,
                              forwardEnabled: webView.canGoForward)
    }

    /// 错误页不能 reload 内部 HTML；统一从原始 URL 重试。
    func reloadCurrentPageIgnoringErrorPage() {
        if showingErrorPage {
            reloadCurrentPage()
        } else {
            webView.reloadFromOrigin()
        }
    }

    /// 主题切换后刷新所有已解析为 cgColor 的 accent（动态 NSColor 不会自动重绘 layer）
    func applyTheme() {
        let accent = ThemeManager.accent.cgColor
        progressBar.layer?.backgroundColor = accent
        tabBar.applyTheme()
        updateToolbarAppearance()
        view.needsDisplay = true
    }

    /// 首页自定义背景延伸到底栏时，使用与首页一致的明暗前景；网页态恢复系统材质。
    private func updateToolbarAppearance() {
        let custom = homeGridVisible && homeGrid.hasCustomBackground
        let lightContent = homeGrid.usesLightContent
        let base: NSColor = lightContent ? .white : .black
        toolbar.setDarkWebMode(Preferences.bool(.darkMode))
        toolbar.setHomeBackground(
            color: custom ? homeGrid.customBackgroundColor : nil,
            image: custom ? homeGrid.customBackgroundImage : nil,
            lightContent: custom && lightContent
        )

        sizeToast.appearance = toolbar.appearance
        if custom {
            hairline.layer?.backgroundColor = base.withAlphaComponent(0.18).cgColor
            sizeToast.layer?.backgroundColor = base.withAlphaComponent(lightContent ? 0.20 : 0.10).cgColor
            sizeToast.textColor = base.withAlphaComponent(0.90)
        } else {
            hairline.layer?.backgroundColor = NSColor.separatorColor
                .resolvedCGColor(for: toolbar.effectiveAppearance)
            // 网页自身可能是深色，不能按系统外观使用半透明前景色充当 toast 底色。
            sizeToast.layer?.backgroundColor = NSColor.controlBackgroundColor
                .resolvedCGColor(for: sizeToast.effectiveAppearance)
            sizeToast.textColor = .labelColor
        }
        sizeToast.layer?.borderWidth = 0.5
        sizeToast.layer?.borderColor = NSColor.separatorColor
            .resolvedCGColor(for: sizeToast.effectiveAppearance)
        syncArrowFillLayer()
    }

    // MARK: - Popover 箭头同色（复刻 MenubarX 整窗色层 + 系统轮廓蒙版）

    /// 按当前首页背景状态刷新箭头同色层：自定义背景显示并染色，否则隐藏交还系统材质。
    /// 在 Popover 显示、首页显隐、背景偏好变更时调用；Popover 每次显示会重建窗口，
    /// 这里负责把色层重新挂到新窗口。
    ///
    /// 运行时层结构（lldb 实测）：蒙版根 layer（mask = 圆角矩形+箭头剪影）下，
    /// NSPopoverFrame 的 backing layer 同时包含「系统 chrome 子树」与「contentView backing」。
    /// 把色层插到 contentView backing 之下，即位于 chrome 之上（盖住箭头）、内容之下（不挡面板），
    /// 且被根层蒙版自动裁成箭头形状。
    private func syncArrowFillLayer() {
        // Detach 独立窗口没有 Popover 箭头，直接不处理。
        guard !isDetached,
              let window = view.window,
              NSStringFromClass(type(of: window)).contains("Popover") else {
            arrowFillLayer?.isHidden = true
            return
        }

        let arrowColor = homeGridVisible ? homeGrid.arrowColor : nil
        guard let arrowColor else {
            arrowFillLayer?.isHidden = true
            return
        }

        // contentView backing 的父层 = NSPopoverFrame backing（chrome 与 contentView 的共同宿主）。
        guard let contentBacking = view.layer, let host = contentBacking.superlayer else { return }

        let fill: CALayer
        if let existing = arrowFillLayer {
            fill = existing
        } else {
            let layer = CALayer()
            layer.name = "pinbar.arrowFill"
            // 关闭隐式动画，避免 Popover 显示动画期间色层淡入产生黑尖。
            layer.actions = ["backgroundColor": NSNull(), "hidden": NSNull(),
                             "onOrderIn": NSNull(), "onOrderOut": NSNull()]
            arrowFillLayer = layer
            fill = layer
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // 铺满宿主层（含 13pt 边距与顶端箭头区），由根层轮廓蒙版裁出箭头形状。
        fill.frame = host.bounds
        fill.backgroundColor = arrowColor.resolvedCGColor(for: view.effectiveAppearance)
        fill.isHidden = false

        // 宿主窗口被 Popover 重建、或尚未挂载时，重新插到 contentView backing 之下。
        if fill.superlayer !== host {
            fill.removeFromSuperlayer()
            host.insertSublayer(fill, below: contentBacking)
        }
        CATransaction.commit()
    }

    deinit {
        webViewRebuildWorkItem?.cancel()
        progressObservation?.invalidate()
        canGoBackObservation?.invalidate()
        canGoForwardObservation?.invalidate()
        urlObservation?.invalidate()
        autoReloadTimer?.invalidate()
        autoRetryWorkItem?.cancel()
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
        if let tabSessionObserver {
            NotificationCenter.default.removeObserver(tabSessionObserver)
        }
        if let homeBackgroundObserver {
            NotificationCenter.default.removeObserver(homeBackgroundObserver)
        }
        if let adblockStoreObserver {
            NotificationCenter.default.removeObserver(adblockStoreObserver)
        }
        if let scriptOpenTabObserver {
            NotificationCenter.default.removeObserver(scriptOpenTabObserver)
        }
        if let panelOpacityObserver {
            NotificationCenter.default.removeObserver(panelOpacityObserver)
        }
        if let pinnedObserver {
            NotificationCenter.default.removeObserver(pinnedObserver)
        }
    }

    // MARK: - WebView

    private func setupWebView(adHost: String?) {
        webViewGeneration &+= 1
        let generation = webViewGeneration
        pendingAdRulesReload = false
        didReloadAfterAdRules = false
        mainFrameNavigation = nil
        interactionTokens.removeAll()
        activeInteractionTokens.removeAll()

        let config = WKWebViewConfiguration()
        config.websiteDataStore = SpaceContext.makeWebsiteDataStore()   // 按空间持久化
        // install 内部已注册 PasswordFormDetection（documentEnd/main），
        // 此处不得重复 addUserScript（旧实现会导致检测脚本注册两次）。
        passwordAutofill.install(into: config.userContentController, handler: self)
        ProxySettings.configure(config)
        config.mediaTypesRequiringUserActionForPlayback = []
        // macOS WKWebView 原生支持 webkitSetPresentationMode 画中画，无需 iOS 专有开关

        let allowsInspector = Preferences.bool(.allowInspector)
        config.preferences.setValue(allowsInspector, forKey: "developerExtrasEnabled")

        // 脚本桥：页面 → App（脚本错误上报等）。Weak 盒子断开 controller→self 的保留环
        config.userContentController.add(WeakScriptMessageHandler(target: self),
                                         name: ScriptStore.bridgeName)
        // MenubarX 兼容 pipState 桥（Bool 消息体）：复用 self 的分发入口，
        // 由 userContentController(_:didReceive:) 按消息名在 dict guard 前截留。
        config.userContentController.add(WeakScriptMessageHandler(target: self),
                                         name: "pipState")
        // 这两个 tweak 只做 DOM 事件委托与快照，不承担首帧 API shim，
        // 按「注入默认在页面加载完成后」统一放到 documentEnd（监听在用户
        // 首次输入前就位即可），减少对挑战页首帧脚本时序的干扰。
        config.userContentController.addUserScript(WKUserScript(
            source: TweakJS.interactionState,
            injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        config.userContentController.addUserScript(WKUserScript(
            source: TweakJS.xUsernameCompositionGuard,
            injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        ScriptGM.shared.register(on: config.userContentController)
        WebsitePermissionBridge.shared.install(into: config.userContentController)

        // v0.6.2：敏感站点或本站手动停用防护时，广告规则与 scriptlet 整体不挂载
        let applyRules = siteEffectiveAdBlock(host: adHost) && !SiteProtection.isPaused(host: adHost)
        configHasAdRules = applyRules
        configLocationSignature = Self.locationInjectionSignature(host: adHost)
        if let location = LocationOverrideStore.isEnabled(for: adHost)
            ? LocationOverrideStore.override(for: adHost) : nil,
           !SiteProtection.isPaused(host: adHost),
           let source = TweakJS.customLocationOverride(location) {
            let script = WKUserScript(source: source,
                                      injectionTime: .atDocumentStart, forMainFrameOnly: true)
            config.userContentController.addUserScript(script)
        }
        if Preferences.bool(.darkMode) {
            let script = WKUserScript(source: TweakJS.darkModeFilter,
                                      injectionTime: .atDocumentEnd, forMainFrameOnly: true)
            config.userContentController.addUserScript(script)
        }
        // 隐私保护（默认关闭）：document-start 指纹防护。
        // 不再注入 navigator.doNotTrack——macOS WKWebView 默认不暴露 DNT，
        // 强制设置反而成为风控识别的异常信号。
        // v0.6.2：敏感站点（如 x.com）豁免指纹改写，避免重型 SPA 检测到环境矛盾。
        if Preferences.privacyProtectionEnabled, !SiteProtection.isPaused(host: adHost) {
            let shield = WKUserScript(source: PrivacyBlocker.fingerprintShield,
                                      injectionTime: .atDocumentStart, forMainFrameOnly: true)
            config.userContentController.addUserScript(shield)
        }
        // v0.3.0 防跟踪：跟踪器域名拦截规则（内置离线）
        // v0.6.2：敏感站点整体豁免，避免遥测/资源域名被拦导致 chunk 加载失败
        if !SiteProtection.isPaused(host: adHost) {
            PrivacyBlocker.shared.apply(to: config.userContentController)
        }
        // v0.3.0 移动端显示优化：首屏前注入，由脚本按 UA 和实际宽度启用
        if Preferences.mobileOptimizeEnabled {
            config.userContentController.addUserScript(WKUserScript(
                source: TweakJS.mobileFit,
                injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        // 设备环境层（screen/outer/screenTop/visibility + mxua + pipState 中继）
        // 对齐 MenubarX userAgentJs：所有 UA（含桌面）无条件在 document-start 仅主帧注入。
        // 用 effectiveUserAgent 覆盖站点级 UA、全局自定义 UA 与设备档三种来源。
        let effectiveUA = effectiveUserAgent(forHost: adHost) ?? ""
        let isMobileUA = effectiveUA.range(of: "iPhone|iPad|Android|Mobile",
                                           options: .regularExpression) != nil
        // 移动档使用所选设备预设的固定逻辑分辨率；桌面档传 0，脚本回退到
        // document-start 时刻的 window.innerWidth/innerHeight（MenubarX 用实时
        // view 宽与内容区高度插值，视口尺寸与之等价且无需依赖布局完成时机）。
        let emulation: String
        if isMobileUA {
            let preset = DevicePresets.all.first { $0.userAgent == effectiveUA }
            emulation = TweakJS.deviceEmulation(
                screenWidth: preset.map { Int($0.size.width) } ?? 0,
                screenHeight: preset.map { Int($0.size.height) } ?? 0,
                userAgent: effectiveUA)
        } else {
            emulation = TweakJS.deviceEmulation(
                screenWidth: 0, screenHeight: 0, userAgent: effectiveUA)
        }
        config.userContentController.addUserScript(WKUserScript(
            source: emulation,
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        // 触摸事件桥仅移动 UA 注入（对齐 MenubarX）：桌面档注入会让桌面网页
        // （尤其点选验证码 iframe）收到伪造的 ontouchstart 与合成 touch 事件。
        // 主帧与子帧都注入：部分站点把可点区域放在跨源 iframe 中；
        // 脚本内部不伪造 maxTouchPoints。
        if isMobileUA {
            config.userContentController.addUserScript(WKUserScript(
                source: TweakJS.mobileTouch,
                injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        // 桌面档平台指纹对齐：Windows/Linux 档的 UA 与 macOS WebKit 真实
        // navigator.platform（MacIntel）矛盾，CF Turnstile 等风控因此永久转圈。
        // 仅覆写 platform 使指纹自洽；Mac 档本身一致，不注入。
        if let platform = DevicePresets.platformOverride(forUserAgent: effectiveUA) {
            config.userContentController.addUserScript(WKUserScript(
                source: TweakJS.desktopPlatform(platform),
                injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        config.userContentController.addUserScript(WKUserScript(
            source: TweakJS.youtubeShortsFit,
            injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        // 脚本 v2（URL 安装 / 站点匹配 / 注入时机 / 文件夹遗留脚本）
        ScriptStore.shared.injectedScripts().forEach {
            config.userContentController.addUserScript($0)
        }

        let newWebView = WKWebView(frame: .zero, configuration: config)
        if #available(macOS 13.3, *) {
            newWebView.isInspectable = allowsInspector
        }
        webView = newWebView
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.customUserAgent = effectiveUserAgent(forHost: nil)
        // 重建 WebView 时按目标站点取有效缩放，避免站点覆盖被全局档位冲掉。
        webView.pageZoom = CGFloat(Self.effectiveZoom(forHost: adHost))
        webView.translatesAutoresizingMaskIntoConstraints = false
        // 拖拽/滚动流畅度：WebView 保持默认不透明绘制（drawsBackground=true），
        // 避免透明层逐帧与窗口/桌面合成。macOS 12+ 用公开的 underPageBackgroundColor
        // 给页面未绘制区域（滚动溢出/空白）垫实色；layer 背景色作为 11 的兜底。
        let pageBackground = NSColor.windowBackgroundColor.resolvedCGColor(
            for: view.effectiveAppearance)
        webView.wantsLayer = true
        webView.layer?.backgroundColor = pageBackground
        if #available(macOS 12.0, *) {
            webView.underPageBackgroundColor = NSColor.windowBackgroundColor
        }

        progressObservation = newWebView.observe(\.estimatedProgress, options: [.new]) {
            [weak self] webView, _ in
            self?.updateProgress(webView.estimatedProgress)
        }
        canGoBackObservation = newWebView.observe(\.canGoBack, options: [.new]) {
            [weak self] _, _ in
            DispatchQueue.main.async { self?.updateNavigationButtons() }
        }
        canGoForwardObservation = newWebView.observe(\.canGoForward, options: [.new]) {
            [weak self] _, _ in
            DispatchQueue.main.async { self?.updateNavigationButtons() }
        }
        urlObservation?.invalidate()
        urlObservation = newWebView.observe(\.url, options: [.new]) {
            [weak self, weak newWebView] _, _ in
            DispatchQueue.main.async {
                guard let self, let newWebView, self.webView === newWebView else { return }
                self.updateFavoriteButtonState()
            }
        }

        if applyRules {
            AdBlocker.shared.apply(to: config.userContentController, host: adHost) {
                [weak self, weak newWebView] in
                guard let self, let newWebView,
                      newWebView === self.webView,
                      generation == self.webViewGeneration else { return }
                self.handleAdRulesApplied(for: newWebView)
            }
        }
    }

    private func handleAdRulesApplied(for webView: WKWebView) {
        if webView.isLoading {
            // 规则在首屏加载途中才就绪：didFinish 后补刷一次。
            pendingAdRulesReload = true
            return
        }
        reloadOnceAfterAdRulesIfPossible(for: webView)
    }

    private func handleAdRulesDidFinish(for webView: WKWebView) {
        guard pendingAdRulesReload else { return }
        pendingAdRulesReload = false
        reloadOnceAfterAdRulesIfPossible(for: webView)
    }

    private func reloadOnceAfterAdRulesIfPossible(for webView: WKWebView) {
        guard !didReloadAfterAdRules,
              Self.validAdblockHTTPURL(webView.url) != nil else { return }
        didReloadAfterAdRules = true
        webView.reload()
    }

    /// 合并同一轮规则/备份/配置通知，避免连续重建造成重复加载。
    func rebuildWebView(targetURL: String? = nil) {
        scheduleWebViewRebuild(targetURL: targetURL)
    }

    private func scheduleWebViewRebuild(targetURL: String? = nil) {
        webViewRebuildWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.rebuildWebViewNow(targetURL: targetURL)
        }
        webViewRebuildWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: workItem)
    }

    private static func locationInjectionSignature(host: String?) -> String? {
        guard let host = LocationOverrideStore.normalizeHost(host),
              !SiteProtection.isPaused(host: host),
              LocationOverrideStore.isEnabled(for: host),
              let location = LocationOverrideStore.override(for: host) else { return nil }
        return "\(host)|\(location.latitude)|\(location.longitude)"
    }

    private func rebuildWebViewNow(targetURL: String? = nil) {
        webViewRebuildWorkItem?.cancel()
        webViewRebuildWorkItem = nil
        resetAutoRetryState()

        var forcedURL = targetURL
        if pendingTabSessionImport {
            pendingTabSessionImport = false
            if let importedURL = prepareImportedTabSession() {
                forcedURL = importedURL
            } else {
                rememberCurrentTabState()
            }
        } else {
            rememberCurrentTabState()
        }
        if forcedURL == nil, showingErrorPage, let failedRequestURL {
            forcedURL = failedRequestURL.absoluteString
            if let currentTabID {
                forgetTabInteractionState(currentTabID)
            }
        }

        let snapshot = webView.url
        let resolvedHost: String?
        if let forcedURL {
            resolvedHost = Self.validAdblockHTTPURL(URL(string: forcedURL))?.host
        } else if let host = Self.validAdblockHTTPURL(snapshot)?.host {
            resolvedHost = host
        } else if tabs.indices.contains(currentTabIndex),
                  let host = Self.validAdblockHTTPURL(URL(string: tabs[currentTabIndex].url))?.host {
            resolvedHost = host
        } else {
            resolvedHost = initialAdblockHost()
        }

        let currentID = tabs.indices.contains(currentTabIndex) ? tabs[currentTabIndex].id : nil
        let savedState = currentID.flatMap { tabInteractionStates[$0] }
        progressObservation?.invalidate()
        webViewConstraints.forEach { $0.isActive = false }
        webView.removeFromSuperview()
        setupWebView(adHost: resolvedHost)
        view.addSubview(webView, positioned: .below, relativeTo: progressBar)
        webViewConstraints = makeWebViewConstraints()
        NSLayoutConstraint.activate(webViewConstraints)
        if let forcedURL {
            load(forcedURL)
        } else if homeGridVisible, tabs.indices.contains(currentTabIndex),
                  tabs[currentTabIndex].url.isEmpty {
            // 配置或规则变化会重建 WebView；纯导航标签仍应停在主页，
            // 不能借此回退到 Preferences.homeURL 的后台网页。
            showEmptyHomeGrid()
        } else if let savedState, restoreInteractionState(savedState) {
            toolbar.syncURL(tabs[currentTabIndex].url)
        } else if let snapshot {
            load(snapshot.absoluteString)
        } else {
            loadInitialPage()
        }
    }

    private func initialAdblockHost() -> String? {
        if let initialURL {
            return Self.validAdblockHTTPURL(URL(string: initialURL))?.host
        }
        let defaults = SpaceContext.defaults
        let hasPendingImport = defaults.bool(forKey: BackupManager.pendingTabImportKey)
        if hasPendingImport || Preferences.bool(.restoreLastSession),
           let data = defaults.data(forKey: "pinbar.tabs.v1"),
           let saved = try? JSONDecoder().decode([TabInfo].self, from: data),
           !saved.isEmpty {
            let index = defaults.integer(forKey: "pinbar.tabIndex")
            let tab = saved.indices.contains(index) ? saved[index] : saved[0]
            if let host = Self.validAdblockHTTPURL(URL(string: tab.url))?.host {
                return host
            }
        }
        return Self.validAdblockHTTPURL(URL(string: Preferences.homeURL))?.host
    }

    private static func validAdblockHTTPURL(_ url: URL?) -> URL? {
        guard let url,
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { return nil }
        return url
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
        updateDeviceIndicator(forHost: nil)
        updateNavigationButtons()
        toolbar.menu = makeChromeMenu()
        homeGrid.tileMenuProvider = { [weak self] in self?.makeTileMenu($0) }
        homeGrid.builtinMenuProvider = { [weak self] in self?.makeBuiltinTileMenu($0) }
        homeGrid.onSelectURL = { [weak self] in self?.openURLFromHome($0) }
        homeGrid.onAddCustom = { [weak self] in self?.showAddCustomSheet() }
        // 首页胶囊搜索栏：回车复用 load(_:) 完整链路（URL 判定/搜索引擎/自动收首页）
        homeGrid.onSearchSubmit = { [weak self] in self?.load($0) }
        homeGrid.onOpenSettings = {
            SettingsWindowController.shared.showSettings(pane: "appearance")
        }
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
        [webView, progressBar, homeGrid, hairline, toolbar, sizeToast, tabBar].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }
        // 边缘缩放覆盖层最后添加；底部工具栏保留完整事件处理。
        resizeOverlay.translatesAutoresizingMaskIntoConstraints = false
        resizeOverlay.excludedView = toolbar
        resizeOverlay.cornerControlView = toolbar.menuAnchor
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
            toolbar.heightAnchor.constraint(equalToConstant: Metrics.toolbarHeight),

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

            sizeToast.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            sizeToast.bottomAnchor.constraint(equalTo: toolbar.topAnchor, constant: -8),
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
        sizeToast.layer?.backgroundColor = NSColor.controlBackgroundColor
            .resolvedCGColor(for: view.effectiveAppearance)
        sizeToast.layer?.cornerRadius = Radius.sheet
        sizeToast.font = .monospacedDigitSystemFont(ofSize: Typography.caption, weight: .medium)
        sizeToast.textColor = .labelColor
        sizeToast.alignment = .center
        sizeToast.alphaValue = 0
        // 初始偏移态：spring 出场的起点（蓝图 W3）
        sizeToast.layer?.setAffineTransform(
            CGAffineTransform(translationX: 0, y: 5).scaledBy(x: 0.96, y: 0.96))

        // 工具栏右侧预留 22pt；右下角透明热区不绘制常驻缩放图标。
        resizeOverlay.isActive = !isDetached

        // PopoverResize：右边缘与右下角拖拽 → 回调 StatusItemController 更新 Popover + 持久化
        resizeOverlay.onResize = { [weak self] width, height in
            guard let self else { return }
            let clamped = self.clampedPanelSize(width, height)
            self.onPanelResize?(clamped.width, clamped.height, true)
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
        resizeOverlay.onResizeEnded = { [weak self] width, height in
            guard let self else { return }
            let clamped = self.clampedPanelSize(width, height)
            self.onPanelResize?(clamped.width, clamped.height, false)
        }

        // AI 悬浮层最后安装，浮在缩放覆盖层之上；重复 layout() 调用幂等。
        chatOverlay.currentPageProvider = { [weak self] in
            (self?.webView.title, self?.effectiveCurrentURL)
        }
        chatOverlay.browserReader = self
        chatOverlay.install(in: view)
    }

    /// NSPopover 的 contentViewController.view 可能由 Auto Layout 接管。隐藏地址栏后，
    /// 工具栏的固有宽度会反向压缩根视图，因此弹窗模式需要显式保持 contentSize；
    /// 分离窗口时停用这些约束，交给 NSWindow 原生缩放。
    func setAttachedPanelSize(_ size: NSSize) {
        guard !isDetached else { return }
        if panelWidthConstraint == nil {
            panelWidthConstraint = view.widthAnchor.constraint(equalToConstant: size.width)
            panelHeightConstraint = view.heightAnchor.constraint(equalToConstant: size.height)
        }
        panelWidthConstraint?.constant = size.width
        panelHeightConstraint?.constant = size.height
        panelWidthConstraint?.isActive = true
        panelHeightConstraint?.isActive = true
        view.setFrameSize(size)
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
        // spring 出场（蓝图 W3）：位移+缩放回弹归位；减弱动态效果时瞬时归位。
        CATransaction.begin()
        if Motion.reduceMotion { CATransaction.setDisableActions(true) }
        else {
            CATransaction.setAnimationDuration(Motion.spring)
            CATransaction.setAnimationTimingFunction(Motion.easeSpring)
        }
        sizeToast.layer?.setAffineTransform(.identity)
        CATransaction.commit()
        sizeToast.alphaValue = 1
        sizeToastHideTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if Motion.reduceMotion {
                self.sizeToast.alphaValue = 0
                self.sizeToast.isHidden = true
                return
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.slow
                self.sizeToast.animator().alphaValue = 0
            } completionHandler: {
                self.sizeToast.isHidden = true
            }
        }
        sizeToastHideTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: task)
    }

    private func hideSizeToast() {
        sizeToastHideTask?.cancel()
        if Motion.reduceMotion {
            sizeToast.alphaValue = 0
            sizeToast.isHidden = true
            return
        }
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
        case .addToCustom: menuAddCurrentToHome()
        case .home: menuHome()
        case .pinToggle:
            togglePinned()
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
        case .script:
            toggleScriptOverlay()
        }
    }

    /// 脚本管理弹层：展示当前页命中的 JS/CSS 脚本并可停用库脚本。
    lazy var scriptPopover: NSPopover = makeScriptPopover()

    private func makeScriptPopover() -> NSPopover {
        let controller = ScriptOverlayViewController()
        controller.currentURLProvider = { [weak self] in self?.webView.url }
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 320, height: 440)
        return popover
    }

    @objc private func toggleScriptOverlay() {
        // 等本次鼠标事件结束再呈现，避免 transient popover 被同事件立即关闭。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.view.window != nil else { return }
            if self.scriptPopover.isShown {
                self.scriptPopover.performClose(nil)
            } else {
                (self.scriptPopover.contentViewController as? ScriptOverlayViewController)?
                    .currentURLProvider = { [weak self] in self?.webView.url }
                (self.scriptPopover.contentViewController as? ScriptOverlayViewController)?.reload()
                // 卡片固定 320 宽，不超过面板最小可视宽度（Preferences.panelWidth 下限 320）；
                // 高度 440，内容超出时弹窗内部滚动。
                self.scriptPopover.contentSize = NSSize(width: 320, height: 440)
                self.scriptPopover.show(relativeTo: self.toolbar.scriptButton.bounds,
                                        of: self.toolbar.scriptAnchor,
                                        preferredEdge: .maxY)
            }
        }
    }

    private static func popUpMenu(_ menu: NSMenu, above anchor: NSView) {
        menu.update()
        let point = NSPoint(x: anchor.bounds.minX,
                            y: anchor.bounds.maxY + menu.size.height + 4)
        menu.popUp(positioning: nil, at: point, in: anchor)
    }

    func reloadCurrentPage() {
        guard !homeGridVisible else { return }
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
            item.image = PinBarIcon.image(preset.icon)
            menu.addItem(item)
        }
        return menu
    }

    @objc private func pickDevice(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let preset = DevicePresets.all.first(where: { $0.id == id }) else { return }
        applyDevice(preset)
    }

    /// 应用全局设备档位；显式选择会解除当前站点的 UA 覆盖，避免菜单选择被静默忽略。
    func applyDevice(_ preset: DevicePreset, resizesPanel: Bool = true) {
        if let host = currentSiteHost {
            SiteOverrides.clearUA(host: host)
        }
        Preferences.set(preset.userAgent, for: .customUserAgent)
        Preferences.set(preset.id, for: .devicePreset)
        webView.customUserAgent = effectiveUserAgent(forHost: currentSiteHost)
        toolbar.setDevice(preset.icon)

        if resizesPanel {
            let clamped = clampedPanelSize(preset.size.width, preset.size.height)
            onPanelResize?(clamped.width, clamped.height, false)
        }

        // 移动 UA 下注册的 deviceEmulation 等 WKUserScript 会留在同一配置中；
        // 仅修改 customUserAgent 后 reload 仍会执行旧脚本，导致桌面页面被继续缩放。
        // 重建 WebView，让脚本集合与新的设备模式一致。
        rebuildWebView()
        refreshDeviceMenuState()
    }

    func updateDeviceIndicator(forHost host: String?) {
        let site = SiteOverrides.override(forHost: host)
        if site?.forcesSafariUA == true {
            toolbar.setDevice(.desktop)
        } else if let ua = site?.userAgent,
                  let preset = DevicePresets.all.first(where: { $0.userAgent == ua }) {
            toolbar.setDevice(preset.icon)
        } else if let preset = DevicePresets.current {
            toolbar.setDevice(preset.icon)
        }
    }

    /// 复用同一菜单实例刷新勾选态（chrome 菜单里的子菜单引用也同步生效）
    func refreshDeviceMenuState() {
        let currentID = DevicePresets.current?.id
        for item in deviceMenu.items {
            guard let id = item.representedObject as? String else { continue }
            item.state = id == currentID ? .on : .off
        }
    }

    // MARK: - Navigation

    private func loadInitialPage() {
        defer { applyPendingNotificationTab() }
        if let initialURL {
            // 站点面板：单标签直达目标站点
            tabs = [TabInfo(url: initialURL, title: "")]
            currentTabIndex = 0
            load(initialURL)
            updateTabBarUI()
            return
        }
        let defaults = SpaceContext.defaults
        let hasPendingTabImport = defaults.bool(forKey: BackupManager.pendingTabImportKey)
        if restoreTabs(force: hasPendingTabImport) {
            defaults.removeObject(forKey: BackupManager.pendingTabImportKey)
            if tabs[currentTabIndex].url.isEmpty {
                showEmptyHomeGrid()
            } else {
                load(tabs[currentTabIndex].url)
            }
            if tabs.count > 1 { updateTabBarUI() }
            return
        }
        if hasPendingTabImport {
            defaults.removeObject(forKey: BackupManager.pendingTabImportKey)
        }
        // 默认使用内置导航页；只有用户明确填写自定义主页时才加载网页。
        // 不要在后台预加载搜索引擎，否则地址栏、会话和返回操作都会误判。
        let homeURL = Preferences.homeURL
        tabs = [TabInfo(url: homeURL, title: "")]
        currentTabIndex = 0
        if homeURL.isEmpty {
            showEmptyHomeGrid()
        } else {
            load(homeURL)
        }
    }

    // MARK: - 多标签（对标 MenubarX ⌘N / ⇧⌘W）

    /// ⌘N / 网页新窗口：默认创建独立菜单栏面板。
    func newTab() {
        newTab(url: Preferences.homeURL)
    }

    func newTab(url urlString: String) {
        if let onNewTabRequest {
            onNewTabRequest(urlString)
            return
        }
        newInternalTab(url: urlString)
    }

    /// 标签条“+”或 ⌥⌘N：在当前面板内创建辅助内部标签。
    func newInternalTab(url urlString: String = Preferences.homeURL) {
        showsInternalTabBar = true
        rememberCurrentTabState()
        tabs.append(TabInfo(url: urlString, title: ""))
        switchTab(tabs.count - 1, force: true)
    }

    func closeTab(_ index: Int) {
        guard tabs.indices.contains(index) else { return }
        if let onCloseTabRequest, tabs.count == 1 {
            onCloseTabRequest(index)
            return
        }
        view.window?.makeFirstResponder(nil)
        let wasCurrent = index == currentTabIndex
        let closedID = tabs[index].id
        forgetTabInteractionState(closedID)
        tabs.remove(at: index)

        if tabs.isEmpty {
            tabs = [TabInfo(url: Preferences.homeURL, title: "")]
            currentTabIndex = 0
            resetTabInteractionStates()
            restoreCurrentTab(force: true)
        } else if wasCurrent {
            currentTabIndex = min(index, tabs.count - 1)
            restoreCurrentTab(force: true)
        } else if index < currentTabIndex {
            currentTabIndex -= 1
        }
        updateTabBarUI()
        saveTabs()
    }

    func switchTab(_ index: Int, force: Bool = false) {
        guard tabs.indices.contains(index) else { return }
        guard force || index != currentTabIndex else { return }
        cacheCurrentPageForAI()
        rememberCurrentTabState()
        view.window?.makeFirstResponder(nil)
        currentTabIndex = index
        restoreCurrentTab(force: force)
    }

    func selectNextTab() {
        guard tabs.count > 1 else { return }
        switchTab((currentTabIndex + 1) % tabs.count)
    }

    func selectPreviousTab() {
        guard tabs.count > 1 else { return }
        switchTab((currentTabIndex - 1 + tabs.count) % tabs.count)
    }

    func selectTab(at index: Int) {
        guard tabs.indices.contains(index) else { return }
        switchTab(index)
    }

    /// 从本地工作区恢复标签和面板尺寸。无效 URL 已在调用方逐项报告；
    /// 此方法不删除书签、脚本、技能或其他未包含在快照中的资产。
    @discardableResult
    func restoreWorkspace(_ workspace: PinBarWorkspace) -> WorkspaceRestoreReport {
        let validated = workspace.validatedTabs()
        let activeIndex = min(workspace.activeTabIndex, max(0, validated.valid.count - 1))
        if !validated.valid.isEmpty {
            rememberCurrentTabState()
            resetTabInteractionStates()
            tabs = validated.valid
            currentTabIndex = activeIndex
            showsInternalTabBar = tabs.count > 1
            restoreCurrentTab(force: true)
            updateTabBarUI()
            saveTabs()
        }
        if workspace.panelWidth >= 320 { Preferences.panelWidth = workspace.panelWidth }
        if workspace.panelHeight >= 400 { Preferences.panelHeight = workspace.panelHeight }
        for (host, override) in workspace.siteOverrides {
            SiteOverrides.set(override, forHost: host)
        }
        for (key, value) in workspace.moduleToggles {
            guard let preferenceKey = Preferences.Key(rawValue: key),
                  Self.workspaceModuleKeys.contains(preferenceKey) else { continue }
            Preferences.set(value, for: preferenceKey)
        }
        NotificationCenter.default.post(name: .pinbarWebConfigChanged, object: nil)
        NotificationCenter.default.post(name: .pinbarWorkspaceAppearanceChanged, object: nil)
        return WorkspaceRestoreReport(
            workspaceName: workspace.name,
            restoredTabCount: validated.valid.count,
            invalidURLs: validated.invalid,
            missingResources: []
        )
    }

    func currentWorkspaceSnapshot(name: String) throws -> PinBarWorkspace {
        let sessionTabs = tabs.isEmpty ? [TabInfo(url: Preferences.homeURL, title: "")] : tabs
        return try PinBarWorkspace(
            name: name,
            tabs: sessionTabs,
            activeTabIndex: currentTabIndex,
            panelWidth: Double(Preferences.panelWidth),
            panelHeight: Double(Preferences.panelHeight),
            siteOverrides: SiteOverrides.all,
            moduleToggles: Self.workspaceModuleKeys.reduce(into: [:]) { result, key in
                result[key.rawValue] = Preferences.bool(key)
            }
        )
    }

    private static let workspaceModuleKeys: Set<Preferences.Key> = [
        .adBlockEnabled, .locationOverride, .aiFloatingButton, .scriptToolbarButton
    ]

    func ownsWebView(_ candidate: AnyObject) -> Bool {
        webView === candidate
    }

    #if DEBUG
    func debugDeveloperExtrasEnabled() -> Bool {
        webView.configuration.preferences.value(forKey: "developerExtrasEnabled") as? Bool ?? false
    }

    func debugWebViewIsInspectable() -> Bool? {
        if #available(macOS 13.3, *) { return webView.isInspectable }
        return nil
    }
    #endif

    func revealNotificationTab(id: UUID) {
        guard webView != nil else {
            pendingNotificationTabID = id
            return
        }
        if let index = tabs.firstIndex(where: { $0.id == id }) {
            selectTab(at: index)
        }
    }

    private func applyPendingNotificationTab() {
        guard let id = pendingNotificationTabID else { return }
        pendingNotificationTabID = nil
        if let index = tabs.firstIndex(where: { $0.id == id }) {
            selectTab(at: index)
        }
    }

    private func beginMainFrameNavigation(for tabID: UUID? = nil) -> MainFrameNavigationContext? {
        guard let tabID = tabID ?? currentTabID else { return nil }
        let context = MainFrameNavigationContext(tabID: tabID, generation: UUID())
        navigationGeneration = context.generation
        navigationContexts.removeAll()
        expectedNavigationContext = context
        mainFrameNavigation = nil
        return context
    }

    private func invalidateMainFrameNavigation() {
        navigationGeneration = UUID()
        navigationContexts.removeAll()
        expectedNavigationContext = nil
        mainFrameNavigation = nil
    }

    private func trackMainFrameNavigation(_ navigation: WKNavigation?,
                                          context: MainFrameNavigationContext) {
        guard let navigation else { return }
        navigationContexts[ObjectIdentifier(navigation)] = context
        if expectedNavigationContext?.generation == context.generation {
            expectedNavigationContext = nil
        }
    }

    private func navigationContext(for navigation: WKNavigation?) -> MainFrameNavigationContext? {
        if let navigation,
           let context = navigationContexts[ObjectIdentifier(navigation)] {
            return context
        }
        return expectedNavigationContext
    }

    private func isCurrentMainFrameNavigation(_ navigation: WKNavigation?) -> Bool {
        guard let context = navigationContext(for: navigation),
              let tabID = currentTabID else { return false }
        return context.tabID == tabID && context.generation == navigationGeneration
    }

    private func finishMainFrameNavigation(_ navigation: WKNavigation?) {
        if let navigation {
            navigationContexts.removeValue(forKey: ObjectIdentifier(navigation))
        }
        expectedNavigationContext = nil
        mainFrameNavigation = nil
    }

    private func rememberCurrentTabState() {
        guard tabs.indices.contains(currentTabIndex) else { return }
        var tab = tabs[currentTabIndex]
        guard !tab.url.isEmpty else {
            forgetTabInteractionState(tab.id)
            return
        }

        // 导航进行中保留 load 时记录的目标 URL，不能被共享 WebView 的旧地址覆盖。
        if pendingRequestURL == nil, failedRequestURL == nil,
           !showingErrorPage, !isPageDestroyed,
           let url = webView.url, url.scheme?.lowercased() != "about" {
            tab.url = url.absoluteString
            if let title = webView.title, !title.isEmpty {
                tab.title = title
            }
            tabInteractionStates[tab.id] = captureInteractionState()
        }
        tabs[currentTabIndex] = tab
    }

    private func captureInteractionState() -> Any? {
        guard #available(macOS 12.0, *) else { return nil }
        return webView.interactionState
    }

    private func restoreInteractionState(_ state: Any) -> Bool {
        guard #available(macOS 12.0, *), let tabID = currentTabID else { return false }
        _ = beginMainFrameNavigation(for: tabID)
        webView.stopLoading()
        webView.interactionState = state
        return true
    }

    private func forgetTabInteractionState(_ tabID: UUID) {
        if let token = activeInteractionTokens.removeValue(forKey: tabID) {
            interactionTokens.removeValue(forKey: token)
        }
        tabInteractionSnapshots.removeValue(forKey: tabID)
        if pendingInteractionRestoreTabID == tabID {
            pendingInteractionRestoreTabID = nil
            interactionRestoreGeneration = UUID()
        }
    }

    private func resetTabInteractionStates() {
        tabInteractionStates.removeAll()
        tabInteractionSnapshots.removeAll()
        interactionTokens.removeAll()
        activeInteractionTokens.removeAll()
        pendingInteractionRestoreTabID = nil
        interactionRestoreGeneration = UUID()
    }

    private func sameInteractionDocument(_ href: String, _ urlString: String) -> Bool {
        func normalized(_ value: String) -> String {
            guard var components = URLComponents(string: value) else {
                return value.split(separator: "#", omittingEmptySubsequences: false)
                    .first.map(String.init) ?? value
            }
            components.fragment = nil
            return components.string ?? value
        }
        return normalized(href) == normalized(urlString)
    }

    private func handleInteractionStateMessage(_ payload: [String: Any]) {
        guard let token = payload["token"] as? String else { return }
        let event = payload["event"] as? String ?? "snapshot"
        let tabID: UUID?

        if event == "document" {
            let expectedID = expectedNavigationContext?.tabID ?? currentTabID
            let href = payload["href"] as? String
            if let expectedID,
               tabs.indices.contains(currentTabIndex),
               let expectedTab = tabs.first(where: { $0.id == expectedID }),
               let href, sameInteractionDocument(href, expectedTab.url) {
                tabID = expectedID
            } else if let href,
                      let matchingTab = tabs.first(where: {
                          sameInteractionDocument(href, $0.url)
                      }) {
                tabID = matchingTab.id
            } else {
                tabID = expectedID
            }
            guard let tabID else { return }
            if let oldToken = activeInteractionTokens[tabID] {
                interactionTokens.removeValue(forKey: oldToken)
            }
            activeInteractionTokens[tabID] = token
            interactionTokens[token] = tabID
            return
        }

        guard let tabID = interactionTokens[token],
              activeInteractionTokens[tabID] == token else { return }

        if event == "input", payload["trusted"] as? Bool == true,
           pendingInteractionRestoreTabID == tabID {
            // 用户已开始真实输入，不能让延迟回填覆盖新内容。
            pendingInteractionRestoreTabID = nil
            interactionRestoreGeneration = UUID()
        }
        guard pendingInteractionRestoreTabID != tabID else { return }
        if payload["fields"] != nil {
            tabInteractionSnapshots[tabID] = payload
        }
    }

    private func scheduleInteractionRestore(for tabID: UUID) {
        interactionRestoreGeneration = UUID()
        guard tabInteractionSnapshots[tabID] != nil else {
            pendingInteractionRestoreTabID = nil
            return
        }
        pendingInteractionRestoreTabID = tabID
        attemptInteractionRestore(tabID: tabID, attempt: 0,
                                  generation: interactionRestoreGeneration)
    }

    private func attemptInteractionRestore(tabID: UUID, attempt: Int, generation: UUID) {
        guard pendingInteractionRestoreTabID == tabID,
              interactionRestoreGeneration == generation,
              currentTabID == tabID else { return }
        guard let snapshot = tabInteractionSnapshots[tabID],
              JSONSerialization.isValidJSONObject(snapshot),
              let data = try? JSONSerialization.data(withJSONObject: snapshot),
              let json = String(data: data, encoding: .utf8) else {
            pendingInteractionRestoreTabID = nil
            return
        }

        let source = """
        window.__pinbarRestoreInteractionState
          ? window.__pinbarRestoreInteractionState(\(json))
          : 'missing-hook';
        """
        webView.evaluateJavaScript(source) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self,
                      self.pendingInteractionRestoreTabID == tabID,
                      self.interactionRestoreGeneration == generation else { return }
                let status = result as? String ?? "javascript-error"
                if status.hasPrefix("restored:") || status == "missing-hook"
                    || status == "restore-error" {
                    self.pendingInteractionRestoreTabID = nil
                    return
                }
                if error == nil, attempt >= 50 {
                    self.pendingInteractionRestoreTabID = nil
                    return
                }
                guard attempt < 50 else {
                    self.pendingInteractionRestoreTabID = nil
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                    self?.attemptInteractionRestore(tabID: tabID, attempt: attempt + 1,
                                                    generation: generation)
                }
            }
        }
    }

    private func showEmptyHomeGrid() {
        invalidateMainFrameNavigation()
        webView.stopLoading()
        pendingRequestURL = nil
        failedRequestURL = nil
        showingErrorPage = false
        isPageDestroyed = false
        savedURLForDestroy = nil
        savedInteractionStateForDestroy = nil

        var tabDidChange = false
        if tabs.indices.contains(currentTabIndex) {
            let tabID = tabs[currentTabIndex].id
            forgetTabInteractionState(tabID)
            tabDidChange = !tabs[currentTabIndex].url.isEmpty || !tabs[currentTabIndex].title.isEmpty
            tabs[currentTabIndex].url = ""
            tabs[currentTabIndex].title = ""
        }
        toolbar.syncURL("")
        showHomeGrid()
        if tabDidChange {
            updateTabBarUI()
            saveTabs()
        }
    }

    private func restoreCurrentTab(force: Bool) {
        guard tabs.indices.contains(currentTabIndex) else { return }
        let tab = tabs[currentTabIndex]
        isPageDestroyed = false
        savedURLForDestroy = nil
        savedInteractionStateForDestroy = nil

        guard !tab.url.isEmpty else {
            pendingInteractionRestoreTabID = nil
            interactionRestoreGeneration = UUID()
            showEmptyHomeGrid()
            return
        }

        invalidateMainFrameNavigation()
        webView.stopLoading()
        pendingRequestURL = nil
        failedRequestURL = nil
        showingErrorPage = false
        hideHomeGrid()
        toolbar.syncURL(tab.url)
        updateFavoriteButtonState()
        let targetHost = URL(string: tab.url)?.host
        let refreshOnOpen = SiteOverrides.openReloadMode(forHost: targetHost) == .reloadOnOpen

        let cachedState = tabInteractionStates[tab.id]
        if let state = cachedState, !refreshOnOpen,
           restoreInteractionState(state) {
            // 恢复同一 WKWebView 的前进/后退列表和滚动位置；表单由内存快照补充。
            // 缓存恢复不走 load() 链路，必须手动重放本站缩放，否则沿用上一个标签的档位。
            applySiteZoom(forHost: targetHost)
        } else {
            load(tab.url)
        }
        scheduleInteractionRestore(for: tab.id)
        onPageInfoChange?(tab.url, webView.title ?? tab.title)
        updateTabBarUI()
        saveTabs()
    }

    func updateTabBarUI() {
        let show = showsInternalTabBar && tabs.count > 1
        guard show || tabBarHeightConstraint.constant != 0 || !tabBar.isHidden else {
            tabBar.configure(tabs: tabs, current: currentTabIndex)
            return
        }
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
            SpaceContext.defaults.set(data, forKey: "pinbar.tabs.v1")
            SpaceContext.defaults.set(currentTabIndex, forKey: "pinbar.tabIndex")
        }
    }

    private func restoreTabs(force: Bool = false) -> Bool {
        guard isMainPanel, force || Preferences.bool(.restoreLastSession),
              let data = SpaceContext.defaults.data(forKey: "pinbar.tabs.v1"),
              let saved = try? JSONDecoder().decode([TabInfo].self, from: data),
              !saved.isEmpty else { return false }
        resetTabInteractionStates()
        tabs = saved
        let index = SpaceContext.defaults.integer(forKey: "pinbar.tabIndex")
        currentTabIndex = tabs.indices.contains(index) ? index : 0
        return true
    }

    @objc private func reloadTabsAfterBackupImport() {
        pendingTabSessionImport = true
        scheduleWebViewRebuild()
    }

    /// 返回导入后当前标签的 URL；非主面板或没有有效会话时返回 nil。
    private func prepareImportedTabSession() -> String? {
        guard isMainPanel else { return nil }
        SpaceContext.defaults.removeObject(forKey: BackupManager.pendingTabImportKey)
        guard restoreTabs(force: true), tabs.indices.contains(currentTabIndex) else { return nil }
        // 丢弃导入前页面的销毁快照，避免下次打开面板时旧 URL 覆盖备份会话。
        isPageDestroyed = false
        savedURLForDestroy = nil
        savedInteractionStateForDestroy = nil
        failedRequestURL = nil
        webView.stopLoading()
        updateTabBarUI()
        saveTabs()
        return tabs[currentTabIndex].url
    }

    func load(_ urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showEmptyHomeGrid()
            return
        }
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
        if url.isFileURL {
            loadFile(url)
            return
        }
        // v0.3.0 隐私保护：导航前清洗跟踪参数（utm_*/fbclid/gclid 等）
        // v0.6.2：敏感站点保留原始 URL，避免改写影响其路由与模块加载
        let cleaned = SiteProtection.isPaused(host: url.host)
            ? url.absoluteString
            : PrivacyBlocker.shared.cleanURL(url.absoluteString)
        let target = URL(string: cleaned) ?? url
        guard let context = beginMainFrameNavigation() else { return }
        webView.stopLoading()
        resetAutoRetryState()
        failedRequestURL = nil
        pendingRequestURL = target
        showingErrorPage = false
        isPageDestroyed = false
        savedURLForDestroy = nil
        savedInteractionStateForDestroy = nil
        if tabs.indices.contains(currentTabIndex) {
            tabs[currentTabIndex].url = target.absoluteString
            saveTabs()
        }
        hideHomeGrid()
        applySiteOverrides(forHost: target.host)
        toolbar.syncURL(target.absoluteString)
        let navigation = webView.load(URLRequest(url: target))
        trackMainFrameNavigation(navigation, context: context)
    }

    /// 本地文件预览（对标 MenubarX v1.5.5 Local File Preview）
    func loadFile(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path),
              let context = beginMainFrameNavigation() else { return }
        webView.stopLoading()
        failedRequestURL = nil
        pendingRequestURL = url
        showingErrorPage = false
        isPageDestroyed = false
        savedURLForDestroy = nil
        savedInteractionStateForDestroy = nil
        if tabs.indices.contains(currentTabIndex) {
            tabs[currentTabIndex].url = url.absoluteString
            saveTabs()
        }
        hideHomeGrid()
        toolbar.syncURL(url.absoluteString)
        let navigation = webView.loadFileURL(
            url, allowingReadAccessTo: url.deletingLastPathComponent()
        )
        trackMainFrameNavigation(navigation, context: context)
    }

    // MARK: - 自动销毁闲置页面（对标 MenubarX v1.5.5 Auto Destroy Page）

    func destroyPageForMemory() {
        guard !isPageDestroyed, !homeGridVisible else { return }
        savedURLForDestroy = webView.url?.absoluteString
        savedInteractionStateForDestroy = showingErrorPage ? nil : captureInteractionState()
        rememberCurrentTabState()
        isPageDestroyed = true
        webView.loadHTMLString("<html><body></body></html>", baseURL: nil)
    }

    /// 关闭站点面板时仅对显式选择“关闭后销毁、下次重开”的页面执行销毁。
    /// - Returns: 是否真的销毁了当前页面。
    @discardableResult
    func destroyPageForSiteReloadAfterCloseIfNeeded() -> Bool {
        guard !isPageDestroyed, !homeGridVisible else { return false }
        let tabURL = tabs.indices.contains(currentTabIndex)
            ? URL(string: tabs[currentTabIndex].url) : nil
        let host = Self.validAdblockHTTPURL(webView.url)?.host
            ?? Self.validAdblockHTTPURL(tabURL)?.host
        guard SiteOverrides.openReloadMode(forHost: host) == .reloadAfterDestroy else {
            return false
        }
        destroyPageForMemory()
        return true
    }

    /// 每次重新打开面板时调用；首次展示不重复加载初始页。
    func panelWillShow() {
        guard webView != nil else { return }
        if isPageDestroyed {
            resumeFromAutoDestroy()
        } else if hasAppearedOnce, !homeGridVisible,
                  SiteOverrides.openReloadMode(forHost: webView.url?.host) == .reloadOnOpen {
            reloadCurrentPage()
        }
        hasAppearedOnce = true
    }

    func resumeFromAutoDestroy() {
        guard isPageDestroyed else { return }
        isPageDestroyed = false
        let mode = SiteOverrides.openReloadMode(forHost: URL(string: savedURLForDestroy ?? "")?.host
                                                ?? webView.url?.host)
        if mode == .keep, let state = savedInteractionStateForDestroy,
           restoreInteractionState(state) {
            // 恢复销毁前的历史与滚动状态。
        } else {
            load(savedURLForDestroy ?? Preferences.homeURL)
        }
        savedInteractionStateForDestroy = nil
    }

    // MARK: - 首页网格

    func showHomeGrid() {
        homeGridVisible = true
        homeGrid.isHidden = false
        homeGrid.alphaValue = 1
        // 缓存优先：网格只在脏标记时重建，背景图/模糊位图走缓存，回首页近乎零成本。
        homeGrid.refreshIfNeeded()
        updateToolbarState()
        updateToolbarAppearance()
        // 进入起始页即把菜单栏图标复位为默认图钉：displayURL 置空后 StatusItemController 会清掉网站 favicon。
        onPageInfoChange?("", "")
        homeGrid.scrollToTop()
        // Popover 首次显示时布局可能尚未完成，下一轮布局后再校准一次。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.homeGridVisible else { return }
            self.homeGrid.scrollToTop()
        }
        // 减弱动态效果：首页遮罩瞬时显示，不做淡入。
        if Motion.reduceMotion {
            homeGrid.alphaValue = 1
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.fast
            context.timingFunction = Motion.easeOut
            homeGrid.animator().alphaValue = 1
        }
    }

    /// 首页 tile 点击：打开 URL 并收起首页
    func openURLFromHome(_ url: String) {
        let flags = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isBookmark = BookmarkManager.shared.bookmarks.contains { $0.url == url }
        if flags.contains(.command) {
            if flags.contains(.option) {
                newInternalTab(url: url)
            } else {
                newTab(url: url)
            }
        } else if isBookmark && Preferences.bool(.openBookmarksInNewTab) {
            newTab(url: url)
        } else {
            load(url)
        }
        hideHomeGrid()
    }

    @objc func openInIndependentPanelFromMenu(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? String else { return }
        newTab(url: url)
    }

    @objc func openInInternalTabFromMenu(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? String else { return }
        newInternalTab(url: url)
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
        PBTextFieldCellGeometry.install(on: titleField)
        PBTextFieldCellGeometry.install(on: urlField)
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
        if !homeGridVisible {
            homeGrid.markGridDirty()
        }
    }

    func hideHomeGrid() {
        guard homeGridVisible else { return }
        homeGridVisible = false
        updateToolbarState()
        updateToolbarAppearance()
        // 收起起始页遮罩、露出底层网页时，按当前网址恢复菜单栏网站 favicon（无网址则保持默认图钉）。
        if let url = webView.url?.absoluteString, url != "about:blank" {
            onPageInfoChange?(url, webView.title ?? url)
        }
        // 减弱动态效果：首页遮罩瞬时隐藏，不做淡出。
        if Motion.reduceMotion {
            homeGrid.alphaValue = 0
            homeGrid.isHidden = true
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.fast
            context.timingFunction = Motion.easeOut
            homeGrid.animator().alphaValue = 0
        } completionHandler: {
            guard !self.homeGridVisible else { return }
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
        if let site = SiteOverrides.override(forHost: host) {
            if site.forcesSafariUA == true { return nil }
            if let ua = site.userAgent { return ua }
        }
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

    /// 有效缩放：本站覆盖 > 全局默认档位（v0.17.17 Chrome 语义）
    static func effectiveZoom(forHost host: String?) -> Double {
        SiteOverrides.override(forHost: host)?.zoom ?? Preferences.zoomLevel
    }

    func applySiteZoom(forHost host: String?) {
        let effectiveZoom = Self.effectiveZoom(forHost: host)
        if abs(Double(webView.pageZoom) - effectiveZoom) > 0.001 {
            webView.pageZoom = CGFloat(effectiveZoom)
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        // 新导航使上一页安排的挑战探测失效，避免在新页面上误执行旧 host 的决策。
        challengeProbeWorkItem?.cancel()
        challengeProbeWorkItem = nil
        let context: MainFrameNavigationContext
        if let existing = navigationContext(for: navigation) {
            guard isCurrentMainFrameNavigation(navigation) else { return }
            context = existing
        } else {
            guard let newContext = beginMainFrameNavigation() else { return }
            context = newContext
        }
        trackMainFrameNavigation(navigation, context: context)
        mainFrameNavigation = navigation
        if pendingRequestURL == nil,
           let url = webView.url,
           let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
            pendingRequestURL = url
        }
        updateToolbarState()
        applySiteZoom(forHost: pendingRequestURL?.host ?? webView.url?.host)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard webView === self.webView,
              isCurrentMainFrameNavigation(navigation) else { return }
        hideHomeGrid()   // 页面真正开始加载后收起起始页
        aiNoteNavigation()
    }

    // MARK: - 下载决策（macOS 11.3+ 转为下载任务）

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.canShowMIMEType == false {
            if #available(macOS 11.3, *) {
                decisionHandler(.download)
            } else if let url = navigationResponse.response.url,
                      let scheme = url.scheme?.lowercased(),
                      scheme == "http" || scheme == "https" {
                decisionHandler(.cancel)
                DownloadManager.shared.startLegacyDownload(url: url, webView: webView)
            } else {
                decisionHandler(.allow)
            }
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView,
              isCurrentMainFrameNavigation(navigation) else { return }
        if mainFrameNavigation == nil || mainFrameNavigation === navigation {
            handleAdRulesDidFinish(for: webView)
        }
        finishMainFrameNavigation(navigation)
        if webView.url?.absoluteString == "about:blank" {
            updateToolbarState()
            return
        }
        showingErrorPage = false
        failedRequestURL = nil
        pendingRequestURL = nil
        networkRetryCount = 0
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
        if let url = webView.url {
            KnowledgeIndexBuilder.recordVisit(title: webView.title ?? "", url: url)
        }
        // 脚本管理弹层打开期间完成导航，按新页面 URL 重新计算命中脚本。
        if scriptPopover.isShown,
           let controller = scriptPopover.contentViewController as? ScriptOverlayViewController {
            controller.reload()
        }
        scheduleChallengeRecoveryProbe(host: webView.url?.host)
    }

    // MARK: - Cloudflare 验证页自愈（只读探测 + 单向 Safari UA 回退）

    private func scheduleChallengeRecoveryProbe(host: String?) {
        challengeProbeWorkItem?.cancel()
        guard let host = host?.lowercased(), !host.isEmpty else { return }
        let workItem = DispatchWorkItem { [weak self] in
            self?.runChallengeRecoveryProbe(host: host)
        }
        challengeProbeWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + challengeProbeDelay, execute: workItem)
    }

    private func runChallengeRecoveryProbe(host: String) {
        challengeProbeWorkItem = nil
        // 用户已导航离开、显示错误页或回到起始页时不再探测。
        guard webView.url?.host?.lowercased() == host,
              !showingErrorPage,
              !homeGridVisible else { return }
        webView.evaluateJavaScript(ChallengeRecovery.probeJavaScript) { [weak self] result, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                guard self.webView.url?.host?.lowercased() == host,
                      !self.showingErrorPage,
                      !self.homeGridVisible,
                      let info = result as? [String: Any] else { return }
                let signals = ChallengeRecovery.Signals(
                    title: info["title"] as? String ?? "",
                    bodyExcerpt: info["body"] as? String ?? "",
                    hasChallengeElement: info["element"] as? Bool ?? false,
                    urlHost: host)
                // 伪装 UA = 当前有效 UA 非 nil（本站 safari 覆盖/原生档位均为 nil）。
                let uaIsSpoofed = self.effectiveUserAgent(forHost: host) != nil
                // 循环检测优先：meta-refresh/旧 clearance 失效导致的连续挑战导航，
                // 45s 内 ≥3 次即判定死循环；每 host 每次运行最多自动重建一次，
                // 检测器自身保证不会反复 reload。
                if ChallengeRecovery.isChallenge(signals),
                   self.challengeLoopDetector.record(host: host) == .requestRebuild {
                    let challengedURL = self.webView.url?.absoluteString
                    self.showToastMessage(L("challenge.loop_rebuilding"))
                    self.rebuildWebView(targetURL: challengedURL)
                    return
                }
                let action = self.challengeRecoveryState.decide(
                    host: host, uaIsSpoofed: uaIsSpoofed, signals: signals)
                switch action {
                case .none:
                    break
                case .switchToNativeUA:
                    // 与菜单「本站 User Agent → Safari」走同一持久化与重建路径，
                    // 保证 document-start 脚本按原生 UA 重新注册。显式带上被挑战
                    // 页面的 URL，避免冷启动/面板竞态时重建落回起始页。
                    let challengedURL = self.webView.url?.absoluteString
                    SiteOverrides.useSafariUA(host: host)
                    self.applySiteOverrides(forHost: host)
                    self.updateDeviceIndicator(forHost: host)
                    self.showToastMessage(L("challenge.switched_to_safari"))
                    self.rebuildWebView(targetURL: challengedURL)
                case .showGuidance:
                    self.showToastMessage(L("challenge.guidance_click_checkbox"))
                }
            }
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
        guard webView === self.webView,
              isCurrentMainFrameNavigation(navigation) else { return }
        if navigation === mainFrameNavigation {
            pendingAdRulesReload = false
        }
        finishMainFrameNavigation(navigation)
        updateToolbarState()
        showErrorPageIfNeeded(error)
    }

    func webView(_ webView: WKWebView,
                 didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        guard webView === self.webView,
              isCurrentMainFrameNavigation(navigation) else { return }
        if navigation === mainFrameNavigation {
            pendingAdRulesReload = false
        }
        finishMainFrameNavigation(navigation)
        updateToolbarState()
        showErrorPageIfNeeded(error)
    }

    /// 加载失败 → 优先对瞬时网络错误做有界自动重试，重试用尽再展示双语错误兜底页。
    private func showErrorPageIfNeeded(_ error: Error) {
        let nsError = error as NSError
        let isCancellation = nsError.code == NSURLErrorCancelled ||
            (nsError.domain == "WebKitErrorDomain" && nsError.code == 102)
        guard !isCancellation else { return }
        let errorURL = (nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
            ?? (nsError.userInfo[NSURLErrorFailingURLStringErrorKey] as? String).flatMap(URL.init)
        guard let failingURL = errorURL ?? pendingRequestURL ?? webView.url,
              let scheme = failingURL.scheme?.lowercased(),
              ["http", "https"].contains(scheme) else { return }

        if Self.retryableNetworkErrorCodes.contains(nsError.code),
           networkRetryCount < maxNetworkRetries {
            scheduleNetworkRetry(url: failingURL)
            return
        }

        let url = failingURL.absoluteString
        failedRequestURL = failingURL
        pendingRequestURL = failingURL
        showingErrorPage = true
        toolbar.syncURL(url)
        if let context = beginMainFrameNavigation() {
            let navigation = webView.loadHTMLString(errorPageHTML(url: url), baseURL: nil)
            trackMainFrameNavigation(navigation, context: context)
        }
    }

    /// 可安全自动重试的瞬时网络错误：断连、超时、TLS 握手失败等；
    /// 不含证书错误、不受信任的主机等需要用户决策的情况。
    private static let retryableNetworkErrorCodes: Set<Int> = [
        NSURLErrorTimedOut,
        NSURLErrorCannotFindHost,
        NSURLErrorCannotConnectToHost,
        NSURLErrorNetworkConnectionLost,
        NSURLErrorNotConnectedToInternet,
        NSURLErrorSecureConnectionFailed,
        NSURLErrorCannotLoadFromNetwork,
        NSURLErrorDataNotAllowed
    ]

    /// 指数退避（约 1s / 2s / 4s）后从原始 URL 重新发起主帧导航。
    private func scheduleNetworkRetry(url: URL) {
        networkRetryCount += 1
        let attempt = networkRetryCount
        let delay = pow(2.0, Double(attempt - 1))
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // 期间用户已手动导航或离开首页态则放弃这次自动重试。
            guard !self.homeGridVisible else { return }
            self.load(url)
        }
        autoRetryWorkItem?.cancel()
        autoRetryWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// 取消所有自动重试，并把计数归零（发起新导航 / 重建 WebView 时调用）。
    private func resetAutoRetryState() {
        autoRetryWorkItem?.cancel()
        autoRetryWorkItem = nil
        networkRetryCount = 0
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard webView === self.webView else {
            decisionHandler(.cancel)
            return
        }
        let recipeScope = activeAIRecipeScope ?? AIRecipeScope.activeNavigationScope
        if let scope = recipeScope,
           navigationAction.targetFrame?.isMainFrame != false,
           let url = navigationAction.request.url,
           ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
           !scope.allows(domain: url.host) {
            decisionHandler(.cancel)
            return
        }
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
            if ExternalAppPolicy.shared.isExternalScheme(scheme) {
                let sourceSite = navigationAction.sourceFrame.request.url?.host
                    ?? webView.url?.host
                let presentingWindow = view.window
                ExternalAppPolicy.shared.requestPermission(
                    url: url, sourceSite: sourceSite,
                    presentingWindow: presentingWindow, presentingView: webView
                ) { allowed in
                    guard allowed else {
                        decisionHandler(.cancel)
                        return
                    }
                    ExternalAppPolicy.shared.open(
                        url: url, presentingWindow: presentingWindow, presentingView: webView
                    )
                    decisionHandler(.cancel)
                }
                return
            }
        }
        if navigationAction.targetFrame == nil {
            // Recipe navigation cannot be enforced in an external browser.
            if recipeScope != nil {
                if let url = navigationAction.request.url {
                    newInternalTab(url: url.absoluteString)
                }
                decisionHandler(.cancel)
                return
            }
            // 页面脚本发起的 window.open（navigationType == .other）：放行给
            // WKUIDelegate.createWebViewWithConfiguration 在页内弹窗承接，
            // 以保留验证/OAuth 弹窗所需的同一 WebKit configuration 与进程。
            // 链接点击（target=_blank、⌘/⌥ 点击）仍走下面的既有分流逻辑。
            if navigationAction.navigationType == .other {
                decisionHandler(.allow)
                return
            }
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            // 默认独立面板；⌥ 强制当前面板的内部标签。设置关闭时交给默认浏览器。
            let flags = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
            if flags.contains(.option) {
                newInternalTab(url: url.absoluteString)
            } else if flags.contains(.command) || Preferences.openNewTabInPanel {
                newTab(url: url.absoluteString)
            } else {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
            return
        }
        // v0.3.0 隐私保护：主框架导航清洗跟踪参数（幂等，清洗后重定向一次即稳定）
        if navigationAction.targetFrame?.isMainFrame == true,
           let url = navigationAction.request.url {
            if let httpURL = Self.validAdblockHTTPURL(url) {
                let targetHasAdRules = siteEffectiveAdBlock(host: httpURL.host)
                    && !SiteProtection.isPaused(host: httpURL.host)
                let targetLocationSignature = Self.locationInjectionSignature(host: httpURL.host)
                if targetHasAdRules != configHasAdRules
                    || targetLocationSignature != configLocationSignature {
                    // 在文档开始前按目标站点重建 content rules / document-start scriptlet / 定位脚本。
                    decisionHandler(.cancel)
                    rebuildWebViewNow(targetURL: httpURL.absoluteString)
                    return
                }
            }
            applySiteOverrides(forHost: url.host)
            if let replacement = legacyGoogleMobileHomeURL(url) {
                decisionHandler(.cancel)
                webView.load(URLRequest(url: replacement))
                return
            }
            let cleaned = SiteProtection.isPaused(host: url.host)
                ? url.absoluteString
                : PrivacyBlocker.shared.cleanURL(url.absoluteString)
            if cleaned != url.absoluteString, let cleanURL = URL(string: cleaned) {
                decisionHandler(.cancel)
                webView.load(URLRequest(url: cleanURL))
                return
            }
        }
        decisionHandler(.allow)
    }

    private func updateToolbarState() {
        updateFavoriteButtonState()
        updateDeviceIndicator(forHost: currentSiteHost)
        if homeGridVisible {
            toolbar.syncURL("")
        } else if showingErrorPage, let failedRequestURL {
            toolbar.syncURL(failedRequestURL.absoluteString)
        } else if webView.url?.absoluteString == "about:blank", tabs.indices.contains(currentTabIndex) {
            toolbar.syncURL(tabs[currentTabIndex].url)
        } else {
            toolbar.syncURL(webView.url?.absoluteString ?? "")
        }
    }

    func updateFavoriteButtonState() {
        let currentURL = effectiveCurrentURL
        toolbar.addToCustomButton.isEnabled = currentURL != nil
        let isSaved = currentURL.map {
            HomeSiteCatalog.contains($0, bookmarks: BookmarkManager.shared.bookmarks)
        } ?? false
        toolbar.setFavoriteSaved(isSaved)
    }

    private func syncLocationState() {
        let currentTabIsEmpty = tabs.indices.contains(currentTabIndex)
            && tabs[currentTabIndex].url.isEmpty
        if !currentTabIsEmpty, !showingErrorPage,
           let url = webView.url?.absoluteString, url != "about:blank" {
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

    /// 承接 `window.open` / `target=_blank` 弹出的网页（对齐 MenubarX 的
    /// `webView:createWebViewWithConfiguration:forNavigationAction:windowFeatures:`）。
    /// 必须使用 WebKit 传入的 configuration（共享同一 process pool / 数据存储 /
    /// 脚本注册），并把返回的 WKWebView 加入视图层级，否则 OAuth/验证类弹窗
    /// 会静默失败或陷入循环。普通链接的 targetFrame==nil 分流仍由
    /// decidePolicyForNavigationAction 走外部浏览器/新标签设置；这里只承接
    /// WebKit 明确要求新建 WKWebView 的弹窗。
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard webView === self.webView else { return nil }
        let coordinator = PopupWebViewCoordinator(configuration: configuration) { [weak self] coord in
            self?.popupCoordinators.removeAll { $0 === coord }
        }
        popupCoordinators.append(coordinator)
        coordinator.present(in: webView)
        return coordinator.popupWebView
    }
}

/// 页内弹窗（window.open）的轻量承接器：覆盖在主 WKWebView 之上的带关闭条容器，
/// 使用 WebKit 给定的 configuration；`window.close()` 时经 webViewDidClose 移除。
/// 导航策略使用 WKWebView 默认放行（其 navigationDelegate 不是 BrowserViewController，
/// 避免主 webView 的 `webView === self.webView` 守卫误取消弹窗请求）。
private final class PopupWebViewCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
    let popupWebView: WKWebView
    private let onClose: (PopupWebViewCoordinator) -> Void
    private weak var overlayView: NSView?
    private var progressObservation: NSKeyValueObservation?
    private var progressWidthConstraint: NSLayoutConstraint?
    private let progressBar = NSView()

    init(configuration: WKWebViewConfiguration,
         onClose: @escaping (PopupWebViewCoordinator) -> Void) {
        self.onClose = onClose
        self.popupWebView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        popupWebView.navigationDelegate = self
        popupWebView.uiDelegate = self
        popupWebView.allowsBackForwardNavigationGestures = true
    }

    func present(in hostWebView: WKWebView) {
        guard let container = hostWebView.superview else {
            // 没有可挂载的父视图时直接释放，避免返回的 webview 无处显示。
            onClose(self)
            return
        }
        let overlay = NSView(frame: container.bounds)
        overlay.autoresizingMask = [.width, .height]
        overlay.wantsLayer = true
        overlay.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        let topBar = NSView()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        let closeButton = NSButton(title: "✕", target: self, action: #selector(closeTapped))
        closeButton.bezelStyle = .inline
        closeButton.isBordered = false
        closeButton.font = .systemFont(ofSize: 13, weight: .medium)
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        let titleLabel = NSTextField(labelWithString: "")
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        popupWebView.translatesAutoresizingMaskIntoConstraints = false
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.wantsLayer = true
        progressBar.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        let progressWidth = progressBar.widthAnchor.constraint(equalToConstant: 0)
        progressWidthConstraint = progressWidth

        overlay.addSubview(topBar)
        topBar.addSubview(closeButton)
        topBar.addSubview(titleLabel)
        overlay.addSubview(popupWebView)
        overlay.addSubview(progressBar)
        container.addSubview(overlay)
        overlayView = overlay

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: overlay.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 30),

            closeButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 8),
            closeButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 28),
            closeButton.heightAnchor.constraint(equalToConstant: 24),

            titleLabel.leadingAnchor.constraint(equalTo: closeButton.trailingAnchor, constant: 6),
            titleLabel.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -10),
            titleLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            popupWebView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            popupWebView.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
            popupWebView.trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
            popupWebView.bottomAnchor.constraint(equalTo: overlay.bottomAnchor),

            progressBar.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            progressBar.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
            progressBar.heightAnchor.constraint(equalToConstant: 2),
            progressWidth
        ])

        progressObservation = popupWebView.observe(\.estimatedProgress, options: [.new]) {
            [weak self, weak overlay] webView, _ in
            guard let self, let overlay else { return }
            let progress = CGFloat(webView.estimatedProgress)
            self.progressWidthConstraint?.constant =
                max(0, min(1, progress)) * overlay.bounds.width
            self.progressBar.isHidden = progress >= 1.0
            titleLabel.stringValue = webView.title ?? webView.url?.host ?? ""
        }
    }

    @objc private func closeTapped() {
        dismiss()
    }

    func webViewDidClose(_ webView: WKWebView) {
        dismiss()
    }

    private func dismiss() {
        progressObservation?.invalidate()
        progressObservation = nil
        overlayView?.removeFromSuperview()
        overlayView = nil
        onClose(self)
    }
}

// MARK: - 透明度滑块控制器（对标 MenubarX OpacityPopover + SmallSliderCell）

private final class OpacitySliderViewController: NSViewController {

    var onChange: ((Double) -> Void)?
    var initialValue: Double = 1

    private let slider = NSSlider(value: 1, minValue: 0.3, maxValue: 1,
                                  target: nil, action: nil)
    private let percentLabel = NSTextField(labelWithString: "100%")

    override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 64, height: 286))
        percentLabel.font = .monospacedDigitSystemFont(ofSize: Typography.caption, weight: .medium)
        percentLabel.textColor = .secondaryLabelColor
        percentLabel.alignment = .center

        slider.isVertical = true
        slider.controlSize = .small
        slider.isContinuous = true
        slider.doubleValue = initialValue
        slider.target = self
        slider.action = #selector(sliderChanged)
        slider.setAccessibilityLabel(L("menu.opacity"))

        slider.translatesAutoresizingMaskIntoConstraints = false
        percentLabel.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(percentLabel)
        container.addSubview(slider)
        NSLayoutConstraint.activate([
            percentLabel.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            percentLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 6),
            percentLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -6),
            percentLabel.heightAnchor.constraint(equalToConstant: 16),

            slider.topAnchor.constraint(equalTo: percentLabel.bottomAnchor, constant: 10),
            slider.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            slider.widthAnchor.constraint(equalToConstant: 30),
            slider.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12)
        ])
        view = container
        updatePercentLabel()
    }

    @objc private func sliderChanged() {
        updatePercentLabel()
        onChange?(slider.doubleValue)
    }

    private func updatePercentLabel() {
        let percent = Int((slider.doubleValue * 100).rounded())
        percentLabel.stringValue = "\(percent)%"
        slider.setAccessibilityValue("\(percent)%")
    }
}

extension Notification.Name {
    static let pinbarWorkspaceAppearanceChanged = Notification.Name("pinbar.workspaceAppearanceChanged")
}
