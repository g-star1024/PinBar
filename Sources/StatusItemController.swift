import Cocoa
import ServiceManagement

/// 菜单栏图标 + 弹出面板 + Detach 独立窗口的总控。
/// site == nil → 主图标（起始页/主页）；site != nil → 该站点的独立菜单栏图标（对标 MenubarX 多站点）。
/// 左键 = 开/关面板；右键 = 快捷菜单；⧉ = Detach（frameAutosaveName 记忆位置）。
/// NSResponder：接收状态栏按钮 tracking area 的 mouseEntered/Exited（悬停展开）
final class StatusItemController: NSResponder, NSPopoverDelegate {

    private let site: Bookmark?
    private let temporaryID: UUID?
    private let initialURL: String?
    private var displayURL: String?
    private var displayTitle: String?

    /// 由 PanelManager 注入，避免临时标签伪装成 Bookmark。
    var newTabHandler: ((String) -> Void)?
    var closeTemporaryHandler: ((UUID) -> Void)?

    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private(set) var browser: BrowserViewController!

    private var detachWindow: NSWindow?
    private var windowCloseObserver: NSObjectProtocol?
    private var isRemoved = false
    private var hoverTimer: Timer?
    private var hoverTrackingArea: NSTrackingArea?
    private var destroyTimer: Timer?
    private var isDetaching = false
    private var themeObserver: NSObjectProtocol?
    private var bookmarkObserver: NSObjectProtocol?
    private var showWorkItem: DispatchWorkItem?
    /// Popover 三态状态机：替代旧的双布尔标志，消除关闭动画期间连续点击的丢点击窗口。
    private enum PopoverPhase {
        case hidden, shown, closing
    }
    private var popoverPhase: PopoverPhase = .hidden
    /// 关闭动画期间用户点击的最新意图：true=关闭完成后重开，false=保持关闭，nil=无新点击。
    private var pendingOpenOnClose: Bool?
    /// closing 看门狗：popoverDidClose 理论上必回调，但 transient 行为下系统侧关闭
    /// （点击外部、应用失活、空间切换）曾观测到回调丢失，会让状态机永久卡在 .closing，
    /// 表现为图标点几十次都无响应。用一次性保底计时器强制结算，杜绝死锁。
    private var closeWatchdog: DispatchWorkItem?
    private var didPrewarmBrowser = false
    private var badgeCount = 0
    /// 本次拖拽开始时的内容宽度；用于补偿 NSPopover 的水平居中锚点。
    private var resizeStartWidth: CGFloat?
    /// 本次手势开始前已经生效的锚点偏移，连续拖拽时必须继承。
    private var resizeStartAnchorOffset: CGFloat = 0
    /// 当前为保持左边固定而应用的累计锚点偏移；popover 关闭后由系统重置。
    private var resizeAnchorOffset: CGFloat = 0

    init(site: Bookmark? = nil, temporaryID: UUID? = nil, initialURL: String? = nil) {
        let resolvedURL = initialURL ?? site?.url
        self.site = site
        self.temporaryID = temporaryID
        self.initialURL = resolvedURL
        self.displayURL = resolvedURL
        self.displayTitle = site?.title ?? resolvedURL
        super.init()
    }

    var isMainSession: Bool { site == nil && temporaryID == nil }
    var isTemporarySession: Bool { temporaryID != nil }

    /// 状态栏按钮（测试用于断言图标切换）
    var statusItemButton: NSStatusBarButton? { statusItem?.button }

    var notificationPanelID: String {
        if let site { return "site.\(site.id.uuidString)" }
        if let temporaryID { return "temporary.\(temporaryID.uuidString)" }
        return "main"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func install() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        guard let button = statusItem.button else { return }

        if let site {
            button.image = IconGenerator.statusIcon(for: site)
            button.toolTip = site.title
        } else if isTemporarySession {
            button.image = IconGenerator.statusIcon(url: displayURL ?? "",
                                                    title: displayTitle ?? "")
            button.toolTip = displayTitle
        } else {
            // v0.3.0：重设计图钉矢量图标（主题 accent 实色，深浅菜单栏均清晰）
            button.image = MenuBarIcon.statusItemImage()
        }
        button.target = self
        button.action = #selector(handleClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        installFileDropOverlay(on: button)

        browser = BrowserViewController()
        browser.initialURL = initialURL
        browser.onNewTabRequest = newTabHandler
        if isTemporarySession {
            browser.onCloseTabRequest = { [weak self] _ in
                guard let self, let id = self.temporaryID else { return }
                self.closeTemporaryHandler?(id)
            }
        }
        browser.onPageInfoChange = { [weak self] url, title in
            self?.updatePageInfo(url: url, title: title)
        }
        browser.onPinToggle = { [weak self] pinned in
            self?.popover.behavior = pinned ? .applicationDefined : .transient
        }
        browser.onClose = { [weak self] in
            if self?.detachWindow != nil {
                self?.detachWindow?.performClose(nil)
            } else {
                self?.popover.performClose(nil)
            }
        }
        browser.onDetachToggle = { [weak self] in self?.toggleDetach() }
        browser.onPanelResize = { [weak self] width, height, interactive in
            self?.updatePanelSize(width, height, interactive: interactive)
        }
        browser.isDetached = false

        popover.contentViewController = browser
        popover.contentSize = NSSize(width: Preferences.panelWidth,
                                     height: Preferences.panelHeight)
        popover.behavior = Preferences.bool(.pinned) ? .applicationDefined : .transient
        popover.animates = true
        popover.delegate = self

        checkNotchCoverage()
        applyHoverPreference()
        // 主题切换 → 重绘菜单栏图标：浏览态重新着色 monogram/favicon，首页恢复图钉
        themeObserver = NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.isMainSession else { return }
            self.refreshIcon()
        }
        bookmarkObserver = NotificationCenter.default.addObserver(
            forName: .pinbarBookmarksChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.refreshIcon()
        }
        // 首点卡顿治理：启动后空闲时提前构建 BrowserViewController 与 WKWebView。
        // 否则第一次点击会在 popover 显示动画中同步执行 viewDidLoad 的整套重活
        // （WKWebViewConfiguration、脚本注册、标签恢复、首页加载），表现为点击后
        // 长时间空白。预热只触发视图层级构建与初始页加载，不显示任何窗口。
        DispatchQueue.main.async { [weak self] in
            self?.prewarmBrowser()
        }
    }

    /// 离屏预热：强制 viewDidLoad 提前执行。访问 .view 即完成懒加载，
    /// 视图不附加到任何窗口，对用户不可见；后续 popover.show 直接复用。
    private func prewarmBrowser() {
        guard !didPrewarmBrowser, !isRemoved, detachWindow == nil else { return }
        didPrewarmBrowser = true
        _ = browser.view
        browser.view.layoutSubtreeIfNeeded()
    }

    // MARK: - 悬停展开（对标 MenubarX v1.7.5 hover 图标显示窗口）

    func applyHoverPreference() {
        guard let button = statusItem?.button else { return }
        hoverTimer?.invalidate()
        hoverTimer = nil
        if let hoverTrackingArea {
            button.removeTrackingArea(hoverTrackingArea)
            self.hoverTrackingArea = nil
        }
        guard Preferences.bool(.hoverToOpen) else { return }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        button.addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard Preferences.bool(.hoverToOpen), detachWindow == nil, !popover.isShown else { return }
        hoverTimer?.invalidate()
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in
            self?.showPopoverIfNeeded()
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoverTimer?.invalidate()
        hoverTimer = nil
    }

    func uninstall() {
        if let themeObserver {
            NotificationCenter.default.removeObserver(themeObserver)
        }
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
    }

    /// favicon 抓取完成后刷新对应会话图标（PanelManager 监听通知调用）
    func refreshIcon(ifHost host: String) {
        let url: String
        if let site {
            url = site.url
        } else if let displayURL {
            // 临时会话与主面板浏览态都按当前展示 URL 的 host 命中。
            url = displayURL
        } else {
            return
        }
        guard FaviconCache.host(of: url) == host else { return }
        refreshIcon()
    }

    /// 重置为菜单栏默认图钉图标（主面板回首页时调用）
    func resetDefaultIcon() {
        guard isMainSession, let btn = statusItem.button else { return }
        btn.image = MenuBarIcon.statusItemImage()
        btn.toolTip = "PinBar"
    }

    func refreshIcon() {
        if let site {
            let current = BookmarkManager.shared.bookmark(id: site.id) ?? site
            statusItem.button?.image = IconGenerator.statusIcon(for: current, badge: badgeCount)
        } else if let displayURL, FaviconCache.host(of: displayURL) != nil {
            // 主面板/临时会话浏览真实网页：favicon 命中用真图标，否则字母徽章兜底并后台抓取。
            statusItem.button?.image = IconGenerator.statusIcon(
                url: displayURL, title: displayTitle ?? displayURL)
        } else if isMainSession {
            // 主面板在首页（无有效 host）：恢复默认图钉。
            resetDefaultIcon()
        }
    }

    func updatePageInfo(url: String, title: String) {
        displayURL = url
        displayTitle = title.isEmpty ? url : title
        if site != nil {
            let nextBadge = Self.badgeCount(from: title)
            if nextBadge != badgeCount {
                badgeCount = nextBadge
                refreshIcon()
            }
            return
        }
        // 主面板与临时会话：URL 带有效 host → 站点 favicon/字母徽章；空 URL（回首页）→ 默认图钉。
        statusItem.button?.toolTip = displayTitle
        detachWindow?.title = displayTitle ?? "PinBar"
        refreshIcon()
    }

    /// 被摘除图标时的完整清理（含 Detach 窗口与面板）
    func uninstallAndClose() {
        isRemoved = true
        showWorkItem?.cancel()
        showWorkItem = nil
        closeWatchdog?.cancel()
        closeWatchdog = nil
        detachWindow?.close()
        detachWindow = nil
        if let observer = windowCloseObserver {
            NotificationCenter.default.removeObserver(observer)
            windowCloseObserver = nil
        }
        popover.close()
        uninstall()
    }

    private static func badgeCount(from title: String) -> Int {
        let patterns = [#"^\((\d{1,3})\)"#, #"^\[(\d{1,3})\]"#]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
                  match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: title) else { continue }
            return Int(title[range]) ?? 0
        }
        return 0
    }

    private func installFileDropOverlay(on button: NSStatusBarButton) {
        let overlay = MenuBarDropOverlay(frame: button.bounds)
        overlay.autoresizingMask = [.width, .height]
        overlay.onFiles = { urls in
            for url in urls {
                PanelManager.shared.openTemporaryPanel(url: url.absoluteString)
            }
        }
        button.addSubview(overlay)
    }

    // MARK: - Notch 避让（对标 MenubarX：图标被刘海遮挡 → 自动分离窗口）

    private func checkNotchCoverage() {
        guard #available(macOS 12.0, *),
              let screen = statusItem?.button?.window?.screen,
              screen.safeAreaInsets.top > 24,
              let button = statusItem?.button,
              let window = button.window else { return }
        let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        let notchHalfWidth: CGFloat = 120
        let distance = abs(frame.midX - screen.frame.midX)
        if distance < notchHalfWidth + frame.width / 2 {
            let guidedKey = "pinbar.notchGuideShown.v1"
            guard !UserDefaults.standard.bool(forKey: guidedKey) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self,
                      !UserDefaults.standard.bool(forKey: guidedKey) else { return }
                UserDefaults.standard.set(true, forKey: guidedKey)
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = L("notch.title")
                alert.informativeText = L("notch.message")
                alert.addButton(withTitle: L("notch.detach"))
                alert.addButton(withTitle: L("notch.later"))
                if alert.runModal() == .alertFirstButtonReturn {
                    self.toggleDetach()
                }
            }
        }
    }

    // MARK: - 点击处理

    @objc private func handleClick(_ sender: Any?) {
        handleStatusClick(NSApp.currentEvent)
    }

    private func handleStatusClick(_ event: NSEvent?) {
        hoverTimer?.invalidate()
        hoverTimer = nil
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        if let detachWindow {
            NSApp.activate(ignoringOtherApps: true)
            detachWindow.makeKeyAndOrderFront(nil)
            return
        }
        // 自愈：以系统真实的 popover.isShown 为权威事实源校正内存状态机。
        // 一旦发现内存态与系统态背离（典型为 didClose 回调丢失导致卡在 .closing），
        // 立即复位到与系统一致，避免图标永久点不动。
        reconcilePopoverPhase()
        switch popoverPhase {
        case .hidden:
            showPopoverIfNeeded()
        case .shown:
            popover.performClose(nil)
        case .closing:
            // 关闭动画期间的点击只记录「最新净意图」，不再触碰 popover 状态：
            // 连续点击在 open/close 间翻转，最终状态由最后一次点击决定，
            // 关闭完成后在 popoverDidClose 统一结算，杜绝丢点击。
            pendingOpenOnClose = !(pendingOpenOnClose ?? false)
        }
    }

    /// 用系统权威状态校正内存状态机。仅在两者背离时复位，正常路径零副作用。
    private func reconcilePopoverPhase() {
        if popover.isShown {
            // 系统仍在显示：内存态却以为在关闭/隐藏，说明回调时序错乱，纠正为 shown。
            if popoverPhase != .shown {
                popoverPhase = .shown
                pendingOpenOnClose = nil
                closeWatchdog?.cancel()
                closeWatchdog = nil
            }
        } else {
            // 系统已不显示：内存态若仍停在 shown/closing，说明 willClose/didClose 未配对，
            // 直接结算为 hidden，并消化掉可能挂起的重开意图（点击时会重新决策）。
            if popoverPhase != .hidden {
                popoverPhase = .hidden
                pendingOpenOnClose = nil
                closeWatchdog?.cancel()
                closeWatchdog = nil
            }
        }
    }

    private func showPopoverIfNeeded() {
        guard !isRemoved, detachWindow == nil,
              popoverPhase != .shown, popoverPhase != .closing,
              let button = statusItem.button else { return }
        prewarmBrowser()   // 兜底：预热未跑（如极早点击）时仍保证视图已构建
        popover.behavior = Preferences.bool(.pinned) ? .applicationDefined : .transient
        resizeStartWidth = nil
        resizeAnchorOffset = 0
        let panelSize = NSSize(width: Preferences.panelWidth,
                               height: Preferences.panelHeight)
        popover.contentSize = panelSize   // 拖拽/设置后的尺寸
        browser.setAttachedPanelSize(panelSize)
        // 菜单栏 App 默认不是活动应用；只把 popover 窗口设为 key 并不能保证
        // 中文输入法获得正确的焦点和组合状态。
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    /// 新会话先让原 popover 完成关闭，再显示自己的面板。
    func presentAfterCreation() {
        let work = DispatchWorkItem { [weak self] in
            self?.showPopoverIfNeeded()
        }
        showWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    // MARK: - Detach / Reattach

    private func toggleDetach() {
        browser?.aiPanelDidBecomeActive()
        detachWindow == nil ? detach() : reattach(closeWindow: true)
    }

    private func detach() {
        destroyTimer?.invalidate()
        destroyTimer = nil
        isDetaching = popover.isShown
        popover.performClose(nil)
        popover.contentViewController = nil

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 560),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = displayTitle ?? "PinBar"
        window.contentMinSize = NSSize(width: Metrics.panelMinWidth,
                                       height: Metrics.panelMinHeight)
        window.isReleasedWhenClosed = false
        // 拖拽流畅度：显式声明窗口不透明并给实色背景，窗口服务器移动时无需逐帧与桌面做
        // alpha 混合，消除 WKWebView 内容跟不上拖拽节奏导致的撕裂/忽闪。外观切换时由
        // effectiveAppearance 监听同步背景色（见 syncWindowBackground）。
        window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor
        window.hasShadow = true
        // 背景色随系统明暗外观切换，避免深色模式下残留浅色底。
        window.appearance = browser.view.effectiveAppearance
        let autosaveName: String
        if let temporaryID {
            autosaveName = "pinbar.detach.tab.\(temporaryID.uuidString)"
        } else if let site {
            autosaveName = "pinbar.detach.\(site.id.uuidString)"
        } else {
            autosaveName = "pinbar.detach"
        }
        let hasSavedFrame = UserDefaults.standard.string(forKey: "NSWindow Frame \(autosaveName)") != nil
        window.setFrameAutosaveName(autosaveName)
        window.contentViewController = browser
        browser.isDetached = true
        if !hasSavedFrame {
            window.center()
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        detachWindow = window

        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            self?.reattach(showPopover: false)
        }
    }

    private func reattach(closeWindow: Bool = false, showPopover: Bool = true) {
        let window = detachWindow
        if let observer = windowCloseObserver {
            NotificationCenter.default.removeObserver(observer)
            windowCloseObserver = nil
        }
        detachWindow = nil
        guard !isRemoved else {
            if closeWindow { window?.close() }
            return
        }
        browser.isDetached = false
        if closeWindow {
            window?.contentViewController = nil
            window?.orderOut(nil)
            window?.close()
        }
        popover.contentSize = NSSize(width: Preferences.panelWidth,
                                     height: Preferences.panelHeight)   // 用拖拽后的尺寸
        popover.contentViewController = browser
        browser.setAttachedPanelSize(NSSize(width: Preferences.panelWidth,
                                             height: Preferences.panelHeight))
        if showPopover {
            showPopoverIfNeeded()
        }
    }

    // MARK: - 面板尺寸（PopoverResize 拖拽持久化）

    func updatePanelSize(_ width: CGFloat, _ height: CGFloat, interactive: Bool = false) {
        let size = NSSize(width: width, height: height)
        let resizeWindow = popover.isShown ? browser.view.window : nil
        let oldFrame = resizeWindow?.frame
        let oldPreferencesSize = NSSize(width: Preferences.panelWidth,
                                        height: Preferences.panelHeight)
        let isFinishingInteractiveResize = !interactive && resizeStartWidth != nil

        Preferences.panelWidth = width
        Preferences.panelHeight = height

        if interactive, resizeWindow != nil {
            if resizeStartWidth == nil {
                resizeStartWidth = oldPreferencesSize.width
                resizeStartAnchorOffset = resizeAnchorOffset
            }
            let widthDelta = width - (resizeStartWidth ?? width)
            let anchorOffset = resizeStartAnchorOffset + widthDelta / 2
            resizeAnchorOffset = anchorOffset
            if let button = statusItem.button {
                // NSPopover 默认围绕状态栏图标水平居中。宽度变化 Δ 时，左边会
                // 反向移动 Δ/2；把定位矩形同步平移 Δ/2，使左上角保持固定。
                // 连续拖拽还要继承上一次手势的偏移，否则起点会突然跳回居中。
                popover.positioningRect = button.bounds.offsetBy(dx: anchorOffset, dy: 0)
            }
        } else {
            // 鼠标抬起后的最终同步仍沿用本次累计偏移，不能在这里重置窗口位置。
            resizeStartWidth = nil
            if !isFinishingInteractiveResize {
                // 设备预设和设置页缩放不是边缘拖拽：清除上一次拖拽的定位偏移，
                // 交回 AppKit 围绕状态栏图标重新计算箭头与窗口位置。
                resizeAnchorOffset = 0
                resizeStartAnchorOffset = 0
                if let button = statusItem.button {
                    popover.positioningRect = button.bounds
                }
            }
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            popover.contentSize = size
            // 同步根视图，避免窗口已放大而 WKWebView 仍保留旧宽度。
            browser.setAttachedPanelSize(size)
            browser.view.layoutSubtreeIfNeeded()
            resizeWindow?.layoutIfNeeded()
            detachWindow?.setContentSize(size)
            detachWindow?.layoutIfNeeded()
        }

        // 拖拽时以变化前的实际顶边和左边为锚点，只让右、下边缘跟随指针。
        // 程序化缩放保留 AppKit 计算出的水平位置，否则旧左边会把窗口拉走，
        // 而箭头仍指向状态栏图标。
        if let resizeWindow, let oldFrame, interactive || isFinishingInteractiveResize {
            let newFrame = resizeWindow.frame
            resizeWindow.setFrameOrigin(NSPoint(
                x: oldFrame.minX,
                y: oldFrame.maxY - newFrame.height
            ))
        }
    }

    // MARK: - NSPopoverDelegate：自动销毁调度

    func popoverWillShow(_ notification: Notification) {
        browser?.aiPanelDidBecomeActive()
        popoverPhase = .shown
        pendingOpenOnClose = nil
        closeWatchdog?.cancel()
        closeWatchdog = nil
        destroyTimer?.invalidate()
        destroyTimer = nil
        browser.panelWillShow()
    }

    func popoverWillClose(_ notification: Notification) {
        // Detach 与外部关闭也统一进入 closing；用户点击意图默认保持关闭。
        popoverPhase = .closing
        pendingOpenOnClose = nil
        // 看门狗：正常关闭动画在百毫秒级完成。若约 0.8s 后仍未收到 didClose，
        // 判定回调丢失，主动按系统事实源结算，防止状态机永久停在 .closing。
        closeWatchdog?.cancel()
        let watchdog = DispatchWorkItem { [weak self] in
            guard let self, self.popoverPhase == .closing else { return }
            self.popoverPhase = self.popover.isShown ? .shown : .hidden
            self.pendingOpenOnClose = nil
            self.closeWatchdog = nil
        }
        closeWatchdog = watchdog
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: watchdog)
    }

    func popoverDidClose(_ notification: Notification) {
        closeWatchdog?.cancel()
        closeWatchdog = nil
        let shouldReopen = pendingOpenOnClose == true
        popoverPhase = .hidden
        pendingOpenOnClose = nil
        if shouldReopen {
            DispatchQueue.main.async { [weak self] in
                self?.showPopoverIfNeeded()
            }
        }
        if isDetaching {
            isDetaching = false
            return
        }
        guard detachWindow == nil else { return }
        if browser.destroyPageForSiteReloadAfterCloseIfNeeded() { return }
        guard Preferences.bool(.autoDestroy) else { return }
        destroyTimer?.invalidate()
        destroyTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: false) { [weak self] _ in
            guard let self, Preferences.bool(.autoDestroy) else { return }
            self.destroyTimer = nil
            self.browser.destroyPageForMemory()
        }
    }

    // MARK: - 通知定位

    func notificationSource(for webView: AnyObject) -> (panelID: String, tabID: UUID?)? {
        guard browser.ownsWebView(webView) else { return nil }
        return (notificationPanelID, browser.currentTabID)
    }

    func presentFromNotification(tabID: UUID?) {
        if detachWindow != nil {
            detachWindow?.makeKeyAndOrderFront(nil)
        } else {
            showPopoverIfNeeded()
            popover.contentViewController?.view.window?.makeKey()
        }
        if let tabID {
            browser.revealNotificationTab(id: tabID)
        }
    }

    // MARK: - URL Scheme（pinbar://open?url=xxx）

    func openURLFromScheme(_ urlString: String) {
        if detachWindow != nil {
            browser.load(urlString)
            detachWindow?.makeKeyAndOrderFront(nil)
        } else {
            showPopoverIfNeeded()
            browser.load(urlString)
        }
    }

    // MARK: - 右键菜单

    private func showContextMenu() {
        let menu = NSMenu()

        if let site {
            let open = NSMenuItem(title: site.title, action: #selector(openSite), keyEquivalent: "")
            open.target = self
            let reload = NSMenuItem(title: L("toolbar.reload"), action: #selector(reloadSite), keyEquivalent: "")
            reload.target = self
            let unpin = NSMenuItem(title: L("menu.unpin"), action: #selector(unpinSite), keyEquivalent: "")
            unpin.target = self
            [open, reload, unpin].forEach { menu.addItem($0) }
        } else {
            @discardableResult
            func icon(_ item: NSMenuItem, _ symbol: String) -> NSMenuItem {
                item.image = NSImage(systemSymbolName: symbol,
                                     accessibilityDescription: item.title)
                return item
            }

            // ① 新建 / 关闭标签页（对标 MenubarX ⌘N / ⇧⌘W）
            let newTab = NSMenuItem(title: L("menu.new_tab"),
                                    action: #selector(newTabAction), keyEquivalent: "n")
            newTab.target = self
            newTab.keyEquivalentModifierMask = [.command]
            icon(newTab, "plus")
            let closeTab = NSMenuItem(title: L("menu.close_tab"),
                                      action: #selector(closeTabAction), keyEquivalent: "w")
            closeTab.target = self
            closeTab.keyEquivalentModifierMask = [.command, .shift]
            closeTab.isEnabled = browser.tabs.count > 1 || isTemporarySession
            icon(closeTab, "minus")
            menu.addItem(newTab)
            menu.addItem(closeTab)

            menu.addItem(.separator())

            // ② 信息项 + 窗口选项 › + 固定/摘下
            let info = NSMenuItem(title: browser.infoLine(), action: nil, keyEquivalent: "")
            menu.addItem(info)

            let optionsTitle = NSMenuItem(title: L("menu.window_options"),
                                          action: nil, keyEquivalent: "")
            icon(optionsTitle, "slider.horizontal.3")
            let optionsMenu = NSMenu()
            for (key, w, h) in SettingsWindowController.sizeOptions.prefix(4) {
                let it = NSMenuItem(title: "\(L(key))  \(Int(w))×\(Int(h))",
                                    action: #selector(setSizeAction(_:)), keyEquivalent: "")
                it.target = self
                it.representedObject = NSSize(width: w, height: h)
                optionsMenu.addItem(it)
            }
            optionsMenu.addItem(.separator())
            for (index, option) in SettingsWindowController.uaOptions.enumerated() {
                let it = NSMenuItem(title: option.0,
                                    action: #selector(setUAAction(_:)), keyEquivalent: "")
                it.target = self
                it.tag = index
                it.state = DevicePresets.all.indices.contains(index)
                    && DevicePresets.all[index].id == DevicePresets.current?.id ? .on : .off
                optionsMenu.addItem(it)
            }
            optionsTitle.submenu = optionsMenu
            menu.addItem(optionsTitle)

            let pinItem = NSMenuItem(title: L("toolbar.pin"),
                                     action: #selector(pinAction), keyEquivalent: "p")
            pinItem.target = self
            pinItem.keyEquivalentModifierMask = [.command, .shift]
            icon(pinItem, "pin")
            pinItem.state = Preferences.bool(.pinned) ? .on : .off
            menu.addItem(pinItem)

            let detachItem = NSMenuItem(title: L("menu.detach_window"),
                                        action: #selector(detachAction), keyEquivalent: "d")
            detachItem.target = self
            detachItem.keyEquivalentModifierMask = [.command, .shift]
            icon(detachItem, "arrow.down.right.and.arrow.up.left")
            detachItem.state = browser.isDetached ? .on : .off
            menu.addItem(detachItem)

            menu.addItem(.separator())

            // ③ 书签 › + 本地文件
            let bookmarkTitle = NSMenuItem(title: L("menu.bookmarks"),
                                           action: nil, keyEquivalent: "")
            icon(bookmarkTitle, "bookmark")
            let bookmarkMenu = NSMenu()
            for bookmark in BookmarkManager.shared.bookmarks.prefix(8) {
                let item = NSMenuItem(title: bookmark.title,
                                      action: #selector(openBookmark(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = bookmark.url
                bookmarkMenu.addItem(item)
            }
            let localFile = NSMenuItem(title: L("menu.open_local_file"),
                                       action: #selector(openLocalFile), keyEquivalent: "")
            localFile.target = self
            bookmarkMenu.addItem(localFile)
            bookmarkTitle.submenu = bookmarkMenu
            menu.addItem(bookmarkTitle)

            menu.addItem(.separator())

            // ④ AI 助手 / 设置 / 随系统启动
            let assistantItem = NSMenuItem(
                title: LT("Assistant", "assistant.title"),
                action: #selector(openAIAssistant), keyEquivalent: "")
            assistantItem.target = self
            icon(assistantItem, "sparkles")
            AIAssistantWindowController.shared.onOpenAISettings = {
                SettingsWindowController.shared.showSettings(pane: "ai")
            }
            menu.addItem(assistantItem)

            let settingsItem = NSMenuItem(title: L("menu.settings"),
                                          action: #selector(openSettingsMenu), keyEquivalent: ",")
            settingsItem.target = self
            settingsItem.keyEquivalentModifierMask = [.command]
            icon(settingsItem, "gearshape")
            menu.addItem(settingsItem)

            if #available(macOS 13.0, *) {
                let loginItem = NSMenuItem(title: L("menu.launch_at_login"),
                                           action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
                loginItem.target = self
                icon(loginItem, "power")
                loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
                menu.addItem(loginItem)
            }

            menu.addItem(.separator())

            // ⑤ 支持 › / 关于
            let supportTitle = NSMenuItem(title: L("menu.support"), action: nil, keyEquivalent: "")
            let supportMenu = NSMenu()
            let website = NSMenuItem(title: L("support.website"),
                                     action: #selector(openSupportWebsite), keyEquivalent: "")
            website.target = self
            let feedback = NSMenuItem(title: L("support.feedback"),
                                      action: #selector(openFeedback), keyEquivalent: "")
            feedback.target = self
            supportMenu.addItem(website)
            supportMenu.addItem(feedback)
            supportTitle.submenu = supportMenu
            menu.addItem(supportTitle)

            let about = NSMenuItem(title: L("menu.about"),
                                   action: #selector(openAbout), keyEquivalent: "")
            about.target = self
            icon(about, "info.circle")
            menu.addItem(about)
        }

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: L("menu.quit"),
                                  action: #selector(NSApplication.terminate(_:)),
                                  keyEquivalent: "q")
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil   // 恢复左键弹面板逻辑
    }

    @objc private func openHome() {
        showPopoverIfNeeded()
        browser.showHomeGrid()
    }

    @objc private func openLocalFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.showPopoverIfNeeded()
            self?.browser.loadFile(url)
        }
    }

    @objc private func openBookmark(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? String else { return }
        showPopoverIfNeeded()
        if Preferences.bool(.openBookmarksInNewTab) {
            browser.newTab(url: url)
        } else {
            browser.load(url)
        }
    }

    @objc private func openSite() {
        showPopoverIfNeeded()
    }

    @objc private func newTabAction() {
        showPopoverIfNeeded()
        browser.newTab()
    }

    @objc private func closeTabAction() {
        browser.closeTab(browser.currentTabIndex)
    }

    @objc private func openSupportWebsite() {
        if let url = URL(string: "https://g-star1024.github.io/PinBar/") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openFeedback() {
        if let url = URL(string: "mailto:itworker-001@out.com?subject=PinBar%20Feedback") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openAbout() {
        SettingsWindowController.shared.showSettings(pane: "about")
    }

    // MARK: - 窗口选项 / 固定 / 摘下（主菜单动作）

    @objc func setSizeAction(_ sender: NSMenuItem) {
        guard let size = sender.representedObject as? NSSize else { return }
        updatePanelSize(size.width, size.height)
    }

    @objc func setUAAction(_ sender: NSMenuItem) {
        guard DevicePresets.all.indices.contains(sender.tag) else { return }
        browser.applyDevice(DevicePresets.all[sender.tag], resizesPanel: false)
    }

    @objc func pinAction() {
        browser.togglePinned()
    }

    @objc func detachAction() {
        toggleDetach()
    }

    /// 全局快捷键 ⌃X：显示/隐藏主面板
    func toggleMainPanelFromHotKey() {
        if detachWindow != nil {
            detachWindow?.makeKeyAndOrderFront(nil)
            return
        }
        togglePopover()
    }

    @objc private func reloadSite() {
        browser.reloadCurrentPageIgnoringErrorPage()
    }

    @objc private func unpinSite() {
        guard let site else { return }
        BookmarkManager.shared.setPinned(id: site.id, false)
    }

    @objc private func openAIAssistant() {
        NSApp.activate(ignoringOtherApps: true)
        AIAssistantWindowController.shared.showAssistant()
    }

    @objc private func openSettingsMenu() {
        NotificationCenter.default.post(name: .pinbarOpenSettings, object: nil)
    }

    @objc private func toggleLaunchAtLogin() {
        guard #available(macOS 13.0, *) else { return }
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            NSLog("PinBar launch-at-login toggle failed: \(error.localizedDescription)")
        }
    }

}

/// 覆盖在状态栏按钮上的透明拖放层；鼠标事件交回原按钮，避免重复触发开关。
private final class MenuBarDropOverlay: NSView {
    var onFiles: (([URL]) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var statusButton: NSStatusBarButton? { superview as? NSStatusBarButton }

    override func mouseDown(with event: NSEvent) {
        if let statusButton {
            statusButton.mouseDown(with: event)
        } else {
            super.mouseDown(with: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if let statusButton {
            statusButton.mouseUp(with: event)
        } else {
            super.mouseUp(with: event)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if let statusButton {
            statusButton.rightMouseDown(with: event)
        } else {
            super.rightMouseDown(with: event)
        }
    }

    override func rightMouseUp(with event: NSEvent) {
        if let statusButton {
            statusButton.rightMouseUp(with: event)
        } else {
            super.rightMouseUp(with: event)
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self],
                                               options: [.urlReadingFileURLsOnly: true])
            ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        onFiles?(urls)
        return true
    }
}
