import Cocoa
@preconcurrency import WebKit

/// BrowserViewController 扩展：快捷键、右键菜单（1:1 对齐 MenubarX 菜单树）、
/// 缩放、透明度、错误页。存储属性在主类。

extension BrowserViewController {

    // MARK: - 页面快捷键

    func installKeyboardShortcuts() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.view.window else { return event }
            return self.handleKey(event)
        }
    }

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let hasCmd = flags.contains(.command)
        let hasShift = flags.contains(.shift)
        guard hasCmd, flags.isSubset(of: [.command, .shift]) else { return event }
        guard let key = event.charactersIgnoringModifiers else { return event }

        switch (key, hasShift) {
        case ("r", false): webView.reloadFromOrigin()
        case ("r", true): reloadWithClearedCache()
        case ("=", false), ("+", true): zoomBy(1.25)
        case ("-", false): zoomBy(1 / 1.25)
        case ("0", false): resetZoom()
        case ("\u{F702}", false), ("[", false): webView.goBack()
        case ("\u{F703}", false), ("]", false): webView.goForward()
        case ("n", false): newTab()
        case ("w", true): closeTab(currentTabIndex)
        case ("b", true): toggleURLBar()
        case ("p", true): performPinToggle()
        case ("d", true): onDetachToggle?()
        case ("m", true): menuMuteMedia()
        case ("h", true): menuHome()
        case ("o", true): openInSystemBrowser()
        case ("\u{1B}", _): onClose?()   // Esc 关闭面板
        default: return event
        }
        return nil
    }

    // MARK: - 通用动作

    private func zoomBy(_ factor: Double) {
        let next = min(max(Preferences.zoomLevel * factor, 0.5), 3.0)
        Preferences.set(next, for: .zoomLevel)
        webView.pageZoom = CGFloat(next)
    }

    private func resetZoom() {
        Preferences.set(1.0, for: .zoomLevel)
        webView.pageZoom = 1.0
    }

    func reloadWithClearedCache() {
        let store = WKWebsiteDataStore.default()
        store.removeData(ofTypes: [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache],
                         modifiedSince: .distantPast) { [weak self] in
            DispatchQueue.main.async { self?.webView.reloadFromOrigin() }
        }
    }

    /// 刷新 / 释放内存（对标 MenubarX：卸载页面后重载，回收 WebView 内存）
    @objc func menuReloadRelease() {
        let url = webView.url?.absoluteString ?? Preferences.homeURL
        webView.loadHTMLString("<html><body></body></html>", baseURL: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.load(url)
        }
    }

    private func performPinToggle() {
        let pinned = !toolbar.isPinned
        toolbar.setPinned(pinned)
        Preferences.set(pinned, for: .pinned)
        onPinToggle?(pinned)
    }

    @objc func toggleURLBar() {
        let next = !Preferences.bool(.hideURLBar)
        Preferences.set(next, for: .hideURLBar)
        toolbar.setURLBarHidden(next)
    }

    @objc func openInSystemBrowser() {
        if let url = webView.url {
            NSWorkspace.shared.open(url)
        }
    }

    /// 删除网站数据（对标 MenubarX：按当前站点 host 清数据）
    @objc func menuClearSiteData() {
        guard let host = webView.url?.host else { return }
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.fetchDataRecords(ofTypes: types) { records in
            let target = records.filter { record in
                record.displayName.contains(host) || host.hasSuffix(record.displayName)
            }
            store.removeData(ofTypes: types, for: target) { }
        }
    }

    // MARK: - 右键菜单（1:1 对齐 MenubarX chrome 菜单树）

    func makeChromeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        func item(_ titleKey: String, _ action: Selector?, key: String = "",
                  mask: NSEvent.ModifierFlags = []) -> NSMenuItem {
            let it = NSMenuItem(title: L(titleKey), action: action, keyEquivalent: key)
            it.target = action == nil ? nil : self
            it.keyEquivalentModifierMask = mask
            it.isEnabled = action != nil
            return it
        }

        // ① 信息项：尺寸 | 模式
        menu.addItem(item(infoLine(), nil))

        // ② 用户代理 ›
        let uaTitle = NSMenuItem(title: L("menu.user_agent"), action: nil, keyEquivalent: "")
        uaTitle.submenu = deviceMenu
        menu.addItem(uaTitle)

        // ③ 窗口尺寸 ›
        let sizeTitle = NSMenuItem(title: L("menu.window_size"), action: nil, keyEquivalent: "")
        let sizeMenu = NSMenu()
        for preset in WindowSizes.all {
            let it = NSMenuItem(title: "\(L(preset.titleKey))  \(Int(preset.width))×\(Int(preset.height))",
                                action: #selector(menuSetSize(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = NSSize(width: preset.width, height: preset.height)
            sizeMenu.addItem(it)
        }
        sizeTitle.submenu = sizeMenu
        menu.addItem(sizeTitle)

        // ③b 本站设置 ›（P0：按站点覆盖 UA / 广告拦截）
        if let host = webView.url?.host {
            let siteTitle = NSMenuItem(title: L("menu.site"), action: nil, keyEquivalent: "")
            let siteMenu = NSMenu()

            let uaItem = NSMenuItem(title: L("menu.site_ua"), action: nil, keyEquivalent: "")
            let uaSub = NSMenu()
            let followUA = NSMenuItem(title: L("menu.site_follow"),
                                      action: #selector(menuSiteUA(_:)), keyEquivalent: "")
            followUA.target = self
            followUA.tag = -1
            followUA.isEnabled = true
            followUA.state = SiteOverrides.override(forHost: host)?.userAgent == nil ? .on : .off
            uaSub.addItem(followUA)
            for (index, preset) in DevicePresets.all.enumerated() {
                let it = NSMenuItem(title: preset.title,
                                    action: #selector(menuSiteUA(_:)), keyEquivalent: "")
                it.target = self
                it.tag = index
                it.isEnabled = true
                it.state = SiteOverrides.override(forHost: host)?.userAgent == preset.userAgent ? .on : .off
                uaSub.addItem(it)
            }
            uaItem.submenu = uaSub
            siteMenu.addItem(uaItem)

            let adsItem = NSMenuItem(title: L("menu.site_ads"), action: nil, keyEquivalent: "")
            let adsSub = NSMenu()
            let currentAds = SiteOverrides.override(forHost: host)?.blockAds
            for (tag, key) in [(0, "menu.site_follow"), (1, "menu.adblock_on"), (2, "menu.adblock_off")] {
                let it = NSMenuItem(title: L(key),
                                    action: #selector(menuSiteAds(_:)), keyEquivalent: "")
                it.target = self
                it.tag = tag
                it.isEnabled = true
                let selected = tag == 0 ? currentAds == nil : (tag == 1 ? currentAds == true : currentAds == false)
                it.state = selected ? .on : .off
                adsSub.addItem(it)
            }
            adsItem.submenu = adsSub
            siteMenu.addItem(adsItem)

            siteTitle.submenu = siteMenu
            menu.addItem(siteTitle)
        }

        // ④ 刷新 / 释放内存
        menu.addItem(item("menu.reload_release", #selector(menuReloadRelease)))

        menu.addItem(.separator())

        // ⑤ 隐藏地址栏 ⇧⌘B
        let hide = item("menu.hide_urlbar", #selector(toggleURLBar),
                        key: "B", mask: [.command, .shift])
        hide.state = Preferences.bool(.hideURLBar) ? .on : .off
        menu.addItem(hide)

        // ⑥ 透明度（滑块弹层）
        menu.addItem(item("menu.opacity", #selector(showOpacitySlider)))

        // ⑦ 固定窗口 ⇧⌘P
        let pin = item("toolbar.pin", #selector(menuPinToggleAction),
                       key: "P", mask: [.command, .shift])
        pin.state = toolbar.isPinned ? .on : .off
        menu.addItem(pin)

        // ⑧ 摘下窗口 ⇧⌘D
        let detach = item("menu.detach_window", #selector(menuDetachAction),
                          key: "D", mask: [.command, .shift])
        detach.state = isDetached ? .on : .off
        menu.addItem(detach)

        // ⑨ 权限管理 ›
        let permTitle = NSMenuItem(title: L("menu.permissions"), action: nil, keyEquivalent: "")
        let permMenu = NSMenu()
        let camera = item("menu.perm_camera", #selector(menuToggleCamera))
        camera.state = Preferences.bool(.permissionCamera) ? .on : .off
        let mic = item("menu.perm_mic", #selector(menuToggleMic))
        mic.state = Preferences.bool(.permissionMic) ? .on : .off
        [camera, mic].forEach { permMenu.addItem($0) }
        permTitle.submenu = permMenu
        menu.addItem(permTitle)

        // ⑩ 静音 ⇧⌘M
        menu.addItem(item("menu.mute_media", #selector(menuMuteMedia),
                          key: "M", mask: [.command, .shift]))

        menu.addItem(.separator())

        // ⑪ 自定义 ›
        let customTitle = NSMenuItem(title: L("menu.custom"), action: nil, keyEquivalent: "")
        let customMenu = NSMenu()
        [item("menu.open_scripts", #selector(menuOpenScriptsFolder)),
         item("menu.home_grid", #selector(menuHome)),
         item("menu.zoom_reset", #selector(menuZoomReset))].forEach {
            customMenu.addItem($0)
        }
        customTitle.submenu = customMenu
        menu.addItem(customTitle)

        // ⑫ 广告屏蔽 ›
        let adTitle = NSMenuItem(title: L("menu.adblock"), action: nil, keyEquivalent: "")
        let adMenu = NSMenu()
        let adToggle = item("menu.adblock_enable", #selector(menuToggleAdBlock))
        adToggle.state = AdBlocker.shared.isEnabled ? .on : .off
        adMenu.addItem(adToggle)
        // 当前站点加入白名单
        let adWhitelist = item("menu.adblock_whitelist", #selector(menuWhitelistCurrentSite))
        if let host = webView.url?.host {
            adWhitelist.state = AdBlocker.shared.isWhitelisted(host: host) ? .on : .off
        }
        adMenu.addItem(adWhitelist)
        adTitle.submenu = adMenu
        menu.addItem(adTitle)

        // ⑬ 用户脚本
        menu.addItem(item("menu.scripts", #selector(menuOpenScriptEditor)))

        menu.addItem(.separator())

        // ⑬ 主页 ⇧⌘H
        menu.addItem(item("toolbar.home", #selector(menuHome),
                          key: "H", mask: [.command, .shift]))

        // ⑭ 刷新 ⌘R
        menu.addItem(item("toolbar.reload", #selector(menuReload),
                          key: "R", mask: [.command]))

        // ⑮ 删除网站数据
        menu.addItem(item("menu.clear_site_data", #selector(menuClearSiteData)))

        // ⑯ 在浏览器中打开 ⇧⌘O
        menu.addItem(item("menu.open_in_browser", #selector(openInSystemBrowser),
                          key: "O", mask: [.command, .shift]))

        return menu
    }

    /// 「587 × 993 | 手机」样式信息行
    func infoLine() -> String {
        let size = "\(Int(view.bounds.width)) × \(Int(view.bounds.height))"
        let mode: String
        switch Preferences.string(.customUserAgent) {
        case nil: mode = L("mode.desktop")
        case let ua? where ua.contains("iPhone"): mode = "iPhone"
        case let ua? where ua.contains("iPad"): mode = "iPad"
        case let ua? where ua.contains("Edg"): mode = "Edge"
        default: mode = L("mode.mobile")
        }
        return "\(size) | \(mode)"
    }

    @objc func menuReload() { webView.reloadFromOrigin() }
    @objc func menuHome() { homeGridVisible ? hideHomeGrid() : showHomeGrid() }
    @objc func menuZoomReset() { resetZoom() }
    @objc func menuPinToggleAction() { performPinToggle() }
    @objc func menuDetachAction() { onDetachToggle?() }

    /// 用户脚本编辑器（对标 MenubarX EditScript）
    @objc func menuOpenScriptEditor() {
        ScriptEditorWindowController.shared.showEditor()
    }

    /// 当前站点加入/移出广告白名单
    @objc func menuWhitelistCurrentSite() {
        guard let host = webView.url?.host else { return }
        AdBlocker.shared.toggleWhitelist(host)
        NotificationCenter.default.post(name: .pinbarWebConfigChanged, object: nil)
    }

    /// 本站 UA 覆盖（tag -1 = 跟随全局）
    @objc func menuSiteUA(_ sender: NSMenuItem) {
        guard let host = webView.url?.host else { return }
        if sender.tag == -1 {
            SiteOverrides.clearUA(host: host)
        } else if sender.tag >= 0, sender.tag < DevicePresets.all.count {
            SiteOverrides.setUA(DevicePresets.all[sender.tag].userAgent, host: host)
        }
        applySiteOverrides(forHost: host)
        webView.reload()
    }

    /// 本站广告拦截覆盖（tag 0 = 跟随全局 / 1 = 拦截 / 2 = 放行）
    @objc func menuSiteAds(_ sender: NSMenuItem) {
        guard let host = webView.url?.host else { return }
        switch sender.tag {
        case 1: SiteOverrides.setAds(true, host: host)
        case 2: SiteOverrides.setAds(false, host: host)
        default: SiteOverrides.clearAds(host: host)
        }
        rebuildWebView()
    }

    @objc func menuToggleCamera() {
        Preferences.set(!Preferences.bool(.permissionCamera), for: .permissionCamera)
    }

    @objc func menuToggleMic() {
        Preferences.set(!Preferences.bool(.permissionMic), for: .permissionMic)
    }

    @objc func menuSetSize(_ sender: NSMenuItem) {
        guard let size = sender.representedObject as? NSSize else { return }
        onPanelResize?(size.width, size.height)
    }

    // MARK: - 保留项（缩放/透明度三档/脚本/设置）

    @objc func menuZoomIn() { zoomBy(1.25) }
    @objc func menuZoomOut() { zoomBy(1 / 1.25) }

    @objc func menuToggleAdBlock() {
        AdBlocker.shared.isEnabled.toggle()
        rebuildWebView()
    }

    @objc func menuOpenScriptsFolder() {
        NSWorkspace.shared.open(ScriptManager.folderURL)
    }

    @objc func menuPictureInPicture() {
        webView.evaluateJavaScript(TweakJS.pip, completionHandler: nil)
    }

    @objc func menuMuteMedia() {
        webView.evaluateJavaScript(TweakJS.muteAll, completionHandler: nil)
    }

    @objc func menuAutoRefresh(_ sender: NSMenuItem) {
        guard let interval = sender.representedObject as? Double else { return }
        autoReloadTimer?.invalidate()
        autoReloadTimer = nil
        autoReloadInterval = interval
        guard interval > 0 else { return }
        autoReloadTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.webView.reloadFromOrigin() }
        }
    }

    @objc func menuOpenSettings() {
        NotificationCenter.default.post(name: .pinbarOpenSettings, object: nil)
    }

    // MARK: - 起始页 tile 右键

    func makeTileMenu(_ bookmark: Bookmark) -> NSMenu {
        let menu = NSMenu()
        let open = NSMenuItem(title: L("menu.bookmark_open"),
                              action: #selector(tileOpen(_:)), keyEquivalent: "")
        open.target = self
        open.representedObject = bookmark.id.uuidString
        let pin = NSMenuItem(title: bookmark.pinnedToMenuBar ? L("menu.unpin") : L("menu.pin_menubar"),
                             action: #selector(tileTogglePin(_:)), keyEquivalent: "")
        pin.target = self
        pin.representedObject = bookmark.id.uuidString
        let delete = NSMenuItem(title: L("menu.bookmark_delete"),
                                action: #selector(deleteBookmark(_:)), keyEquivalent: "")
        delete.target = self
        delete.representedObject = bookmark.id.uuidString
        [open, pin, delete].forEach { menu.addItem($0) }
        return menu
    }

    private func bookmarkID(from sender: NSMenuItem) -> UUID? {
        (sender.representedObject as? String).flatMap(UUID.init(uuidString:))
    }

    @objc func tileOpen(_ sender: NSMenuItem) {
        guard let id = bookmarkID(from: sender),
              let bookmark = BookmarkManager.shared.bookmark(id: id) else { return }
        load(bookmark.url)
        hideHomeGrid()
    }

    @objc func tileTogglePin(_ sender: NSMenuItem) {
        guard let id = bookmarkID(from: sender),
              let bookmark = BookmarkManager.shared.bookmark(id: id) else { return }
        BookmarkManager.shared.setPinned(id: id, !bookmark.pinnedToMenuBar)
    }

    @objc func deleteBookmark(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let id = UUID(uuidString: raw) else { return }
        BookmarkManager.shared.remove(id: id)
        homeGridVisible = true
        showHomeGrid()
    }

    // MARK: - 错误页 HTML（双语）

    func errorPageHTML(url: String) -> String {
        let title = L("error.title")
        let body = L("error.body")
        let retry = L("error.retry")
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8">
        <style>
          body { font-family: -apple-system, "PingFang SC", sans-serif;
                 display: flex; align-items: center; justify-content: center;
                 height: 100vh; margin: 0; background: #f6f6fa; color: #3a3b55; }
          .card { text-align: center; max-width: 300px; }
          h1 { font-size: 16px; margin: 12px 0 6px; }
          p { font-size: 12.5px; color: #8b8ba0; margin: 0 0 16px;
              word-break: break-all; }
          button { font-size: 13px; padding: 6px 22px; border: none;
                   border-radius: 8px; background: #4f46e5; color: #fff; cursor: pointer; }
          button:active { opacity: .8; }
        </style></head>
        <body><div class="card">
          <div style="font-size:44px">🌐</div>
          <h1>\(title)</h1>
          <p>\(body)<br><small>\(url)</small></p>
          <button onclick="location.reload()">\(retry)</button>
        </div></body></html>
        """
    }
}
