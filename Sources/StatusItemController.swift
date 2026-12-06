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
    private var browser: BrowserViewController!

    private var detachWindow: NSWindow?
    private var windowCloseObserver: NSObjectProtocol?
    private var isRemoved = false
    private var hoverTimer: Timer?
    private var hoverTrackingArea: NSTrackingArea?
    private var destroyTimer: Timer?
    private var themeObserver: NSObjectProtocol?
    private var showWorkItem: DispatchWorkItem?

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
        browser.onPanelResize = { [weak self] width, height in
            self?.updatePanelSize(width, height)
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
        // 主题切换 → 重绘菜单栏主图标（accent 实色随深浅外观变化）
        themeObserver = NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.isMainSession, let btn = self.statusItem.button else { return }
            btn.image = MenuBarIcon.statusItemImage()
        }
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
        } else if isTemporarySession, let displayURL {
            url = displayURL
        } else {
            return
        }
        guard FaviconCache.host(of: url) == host else { return }
        refreshIcon()
    }

    func refreshIcon() {
        if let site {
            statusItem.button?.image = IconGenerator.statusIcon(for: site)
        } else if isTemporarySession, let displayURL {
            statusItem.button?.image = IconGenerator.statusIcon(
                url: displayURL, title: displayTitle ?? displayURL)
        }
    }

    private func updatePageInfo(url: String, title: String) {
        guard isTemporarySession else { return }
        displayURL = url
        displayTitle = title.isEmpty ? url : title
        statusItem.button?.toolTip = displayTitle
        detachWindow?.title = displayTitle ?? "PinBar"
        refreshIcon()
    }

    /// 被摘除图标时的完整清理（含 Detach 窗口与面板）
    func uninstallAndClose() {
        isRemoved = true
        showWorkItem?.cancel()
        showWorkItem = nil
        detachWindow?.close()
        detachWindow = nil
        if let observer = windowCloseObserver {
            NotificationCenter.default.removeObserver(observer)
            windowCloseObserver = nil
        }
        popover.close()
        uninstall()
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
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.toggleDetach()
            }
        }
    }

    // MARK: - 点击处理

    @objc private func handleClick(_ sender: Any?) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        if detachWindow != nil {
            detachWindow?.makeKeyAndOrderFront(nil)
            return
        }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopoverIfNeeded()
        }
    }

    private func showPopoverIfNeeded() {
        guard !isRemoved, detachWindow == nil, !popover.isShown,
              let button = statusItem.button else { return }
        popover.contentSize = NSSize(width: Preferences.panelWidth,
                                     height: Preferences.panelHeight)   // 拖拽/设置后的尺寸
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
        detachWindow == nil ? detach() : reattach(closeWindow: true)
    }

    private func detach() {
        popover.performClose(nil)
        popover.contentViewController = nil

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 560),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = displayTitle ?? "PinBar"
        window.contentMinSize = NSSize(width: Metrics.panelMinWidth,
                                       height: Metrics.panelMinHeight)
        window.isReleasedWhenClosed = false
        let autosaveName: String
        if let temporaryID {
            autosaveName = "pinbar.detach.tab.\(temporaryID.uuidString)"
        } else if let site {
            autosaveName = "pinbar.detach.\(site.id.uuidString)"
        } else {
            autosaveName = "pinbar.detach"
        }
        window.setFrameAutosaveName(autosaveName)
        window.contentViewController = browser
        browser.isDetached = true
        window.center()
        window.makeKeyAndOrderFront(nil)
        detachWindow = window

        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            self?.reattach()
        }
    }

    private func reattach(closeWindow: Bool = false) {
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
        showPopoverIfNeeded()
    }

    // MARK: - 面板尺寸（PopoverResize 拖拽持久化）

    func updatePanelSize(_ width: CGFloat, _ height: CGFloat) {
        Preferences.panelWidth = width
        Preferences.panelHeight = height
        popover.contentSize = NSSize(width: width, height: height)
        // Detach 窗口同样跟随设备档位/尺寸切换
        detachWindow?.setContentSize(NSSize(width: width, height: height))
    }

    // MARK: - NSPopoverDelegate：自动销毁调度

    func popoverWillShow(_ notification: Notification) {
        destroyTimer?.invalidate()
        destroyTimer = nil
        browser.resumeFromAutoDestroy()
    }

    func popoverDidClose(_ notification: Notification) {
        guard Preferences.bool(.autoDestroy) else { return }
        destroyTimer?.invalidate()
        destroyTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: false) { [weak self] _ in
            self?.browser.destroyPageForMemory()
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
                it.state = option.1 == Preferences.string(.customUserAgent) ? .on : .off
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

            // ④ 设置 / 随系统启动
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
        browser.load(Preferences.homeURL)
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
        if let url = URL(string: "https://menubarx.app") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openFeedback() {
        if let url = URL(string: "mailto:support@pinbar.app?subject=PinBar%20Feedback") {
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
        let ua = SettingsWindowController.uaOptions[sender.tag].1
        Preferences.set(ua, for: .customUserAgent)
        browser.webView.customUserAgent = ua
        browser.webView.reload()
    }

    @objc func pinAction() {
        let pinned = !Preferences.bool(.pinned)
        Preferences.set(pinned, for: .pinned)
        browser.toolbar.setPinned(pinned)
        popover.behavior = pinned ? .applicationDefined : .transient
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
        browser.webView.reloadFromOrigin()
    }

    @objc private func unpinSite() {
        guard let site else { return }
        BookmarkManager.shared.setPinned(id: site.id, false)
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
