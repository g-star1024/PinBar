import Cocoa
@preconcurrency import WebKit

/// 文案 + 尾部 NSSwitch 的菜单项视图（v0.3.0：开关移到文案后面，替代前置对勾）
final class SwitchMenuItemView: NSView {

    private let label: NSTextField
    private let toggle: NSSwitch
    private let onChange: (Bool) -> Void

    init(title: String, isOn: Bool, changeHandler: @escaping (Bool) -> Void) {
        label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        toggle = NSSwitch()
        toggle.state = isOn ? .on : .off
        onChange = changeHandler
        super.init(frame: NSRect(x: 0, y: 0, width: 260, height: 26))

        label.translatesAutoresizingMaskIntoConstraints = false
        toggle.translatesAutoresizingMaskIntoConstraints = false
        toggle.target = self
        toggle.action = #selector(toggled(_:))
        addSubview(label)
        addSubview(toggle)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -8),
            toggle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            toggle.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 26)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func toggled(_ sender: NSSwitch) {
        onChange(sender.state == .on)
    }

    /// 菜单即将展示时同步外部状态（其它入口可能改过开关）
    func refresh(isOn: Bool) {
        toggle.state = isOn ? .on : .off
    }
}

/// Chrome/Edge 标准缩放档位（v0.17.17）：⌘+/⌘-/⌘0 与齿轮菜单缩放行都按此档位表
/// 步进；当前值不在档位上时，取方向上最近的下一档。
enum ZoomSteps {
    static let all: [Double] = [0.25, 0.33, 0.5, 0.67, 0.75, 0.8, 0.9, 1.0,
                                1.1, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0, 4.0, 5.0]
    static let min: Double = all.first!
    static let max: Double = all.last!

    /// direction +1 放大 / -1 缩小；已在边界档时保持不变
    static func next(after value: Double, direction: Int) -> Double {
        if direction >= 0 {
            return all.first(where: { $0 > value + 0.001 }) ?? max
        }
        return all.last(where: { $0 < value - 0.001 }) ?? min
    }

    /// 吸附到最近档位（捏合手势结束时归位用）
    static func snap(_ value: Double) -> Double {
        all.min(by: { abs($0 - value) < abs($1 - value) }) ?? 1.0
    }

    /// 捏合连续缩放：base × magnification，钳制到档位表边界（v0.17.18）
    static func pinchValue(base: Double, magnification: Double) -> Double {
        Swift.min(Swift.max(base * magnification, ZoomSteps.min), ZoomSteps.max)
    }

    static func canStep(from value: Double, direction: Int) -> Bool {
        direction >= 0 ? value < max - 0.001 : value > min + 0.001
    }
}

/// 齿轮菜单缩放行（v0.17.17，Chrome 样式）：`−  125%  +`，点按百分比回到实际大小。
final class ZoomRowView: NSView {

    private let minusButton: NSButton
    private let percentButton: NSButton
    private let plusButton: NSButton
    private let onStep: (Int) -> Double
    private let onReset: () -> Double

    init(percent: Int,
         onStep: @escaping (Int) -> Double,
         onReset: @escaping () -> Double) {
        self.onStep = onStep
        self.onReset = onReset
        self.minusButton = NSButton()
        self.percentButton = NSButton()
        self.plusButton = NSButton()
        super.init(frame: NSRect(x: 0, y: 0, width: 260, height: 28))

        configure(minusButton, title: "−", action: #selector(zoomOutPressed),
                  tooltip: L("menu.zoom_out"), size: 13)
        configure(plusButton, title: "+", action: #selector(zoomInPressed),
                  tooltip: L("menu.zoom_in"), size: 13)
        configure(percentButton, title: "\(percent)%", action: #selector(resetPressed),
                  tooltip: L("menu.zoom_reset"), size: 12)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            minusButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            minusButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            minusButton.widthAnchor.constraint(equalToConstant: 26),
            minusButton.heightAnchor.constraint(equalToConstant: 20),
            percentButton.leadingAnchor.constraint(equalTo: minusButton.trailingAnchor, constant: 6),
            percentButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            percentButton.widthAnchor.constraint(equalToConstant: 56),
            percentButton.heightAnchor.constraint(equalToConstant: 20),
            plusButton.leadingAnchor.constraint(equalTo: percentButton.trailingAnchor, constant: 6),
            plusButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            plusButton.widthAnchor.constraint(equalToConstant: 26),
            plusButton.heightAnchor.constraint(equalToConstant: 20)
        ])
        refresh(value: Double(percent) / 100)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func configure(_ b: NSButton, title: String, action: Selector,
                           tooltip: String, size: CGFloat) {
        b.title = title
        b.target = self
        b.action = action
        b.bezelStyle = .roundRect
        b.setButtonType(.momentaryPushIn)
        b.font = .systemFont(ofSize: size, weight: .medium)
        b.toolTip = tooltip
        b.translatesAutoresizingMaskIntoConstraints = false
        addSubview(b)
    }

    @objc private func zoomOutPressed() { refresh(value: onStep(-1)) }
    @objc private func zoomInPressed() { refresh(value: onStep(1)) }
    @objc private func resetPressed() { refresh(value: onReset()) }

    private func refresh(value: Double) {
        percentButton.title = "\(Int((value * 100).rounded()))%"
        minusButton.isEnabled = ZoomSteps.canStep(from: value, direction: -1)
        plusButton.isEnabled = ZoomSteps.canStep(from: value, direction: 1)
    }
}

/// BrowserViewController 扩展：快捷键、右键菜单（1:1 对齐 MenubarX 菜单树）、
/// 缩放、透明度、错误页。存储属性在主类。

extension BrowserViewController: NSMenuDelegate {

    // MARK: - 页面快捷键

    func installKeyboardShortcuts() {
        // viewDidLoad 与 setupToolbar 都会调用；重复安装会泄漏旧 monitor，这里保证只装一次。
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.view.window else { return event }
            return self.handleKey(event)
        }
    }

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard let key = event.charactersIgnoringModifiers?.lowercased() else { return event }

        // 普通 Esc 单独放行，不再被 Command 前置条件挡住。
        if key == "\u{1B}" && flags.isEmpty {
            // 正在编辑地址栏时先把 Esc 交给文本框，用于取消输入。
            if !toolbar.isEditingURL { onClose?(); return nil }
            return event
        }
        if (key == "\t" || key == "\u{19}") && (flags == [.control] || flags == [.control, .shift]) {
            if flags.contains(.shift) || key == "\u{19}" { selectPreviousTab() } else { selectNextTab() }
            return nil
        }
        if key == "n" && flags == [.command, .option] {
            newInternalTab()
            return nil
        }

        let hasCmd = flags.contains(.command)
        let hasShift = flags.contains(.shift)
        guard hasCmd, flags.isSubset(of: [.command, .shift]) else { return event }

        if let number = Int(key), (1...9).contains(number), !hasShift {
            selectTab(at: number - 1)
            return nil
        }

        switch (key, hasShift) {
        case ("r", false): reloadCurrentPage()
        case ("r", true): reloadWithClearedCache()
        case ("=", _), ("+", _): stepZoom(direction: 1)
        case ("-", _): stepZoom(direction: -1)
        case ("0", false): resetZoom()
        case ("\u{F702}", false), ("[", false): webView.goBack()
        case ("\u{F703}", false), ("]", false): webView.goForward()
        case ("[", true), ("{", true): selectPreviousTab()
        case ("]", true), ("}", true): selectNextTab()
        case ("n", false): newTab()
        case ("w", true): closeTab(currentTabIndex)
        case ("b", true): toggleURLBar()
        case ("l", false): toolbar.focusAddressBar(); return nil
        case ("p", true) where flags.contains(.command): showPasswordFillCandidates()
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

    /// 当前缩放百分比（菜单缩放行与「显示」菜单标题共用）
    var currentZoomPercent: Int { Int((Double(webView.pageZoom) * 100).rounded()) }

    /// v0.17.17 Chrome/Edge 语义：按标准档位步进缩放。
    /// 有 host 的页面写入本站覆盖（SiteOverrides），无 host（首页/错误页）写全局默认缩放。
    private func stepZoom(direction: Int) {
        applyZoom(ZoomSteps.next(after: Double(webView.pageZoom), direction: direction))
    }

    /// 双指捏合缩放（v0.17.18，Chrome/Edge 同款）：捏合过程连续改 `pageZoom`（不落盘），
    /// 手势结束吸附到最近档位再按站点/全局语义持久化。
    @objc func handlePageMagnification(_ gesture: NSMagnificationGestureRecognizer) {
        switch gesture.state {
        case .began:
            pinchBaseZoom = Double(webView.pageZoom)
        case .changed:
            let value = ZoomSteps.pinchValue(base: pinchBaseZoom,
                                             magnification: gesture.magnification)
            webView.pageZoom = CGFloat(value)
        case .ended, .cancelled:
            applyZoom(ZoomSteps.snap(Double(webView.pageZoom)))
        default:
            break
        }
    }

    func applyZoom(_ value: Double) {
        if let host = currentSiteHost {
            SiteOverrides.setZoom(value, host: host)
        } else {
            Preferences.set(value, for: .zoomLevel)
        }
        webView.pageZoom = CGFloat(value)
    }

    /// ⌘0 = 本站回到 100%（Chrome 语义）：清本站覆盖并直接归一，
    /// 而不是回到全局默认档位。
    private func resetZoom() {
        if let host = currentSiteHost {
            SiteOverrides.setZoom(nil, host: host)
        } else {
            Preferences.set(1.0, for: .zoomLevel)
        }
        webView.pageZoom = 1.0
    }

    func reloadWithClearedCache() {
        let store = SpaceContext.makeWebsiteDataStore()
        store.removeData(ofTypes: [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache],
                         modifiedSince: .distantPast) { [weak self] in
            DispatchQueue.main.async { self?.reloadCurrentPage() }
        }
    }

    /// 刷新 / 释放内存（对标 MenubarX：卸载页面后重载，回收 WebView 内存）
    @objc func menuReloadRelease() {
        let currentURL = effectiveCurrentURL?.absoluteString
        let tabURL = tabs.indices.contains(currentTabIndex) ? tabs[currentTabIndex].url : nil
        let url = currentURL ?? tabURL ?? Preferences.homeURL
        webView.loadHTMLString("<html><body></body></html>", baseURL: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.load(url)
        }
    }

    private func performPinToggle() {
        togglePinned()
    }

    @objc func toggleURLBar() {
        let next = !Preferences.bool(.hideURLBar)
        let oldFrame = view.window?.frame
        let oldSize = view.bounds.size
        Preferences.set(next, for: .hideURLBar)
        toolbar.setURLBarHidden(next)
        toolbar.layoutSubtreeIfNeeded()

        // 隐藏地址栏只改变工具栏内部布局，不能让 fitting size 顺手改掉面板尺寸。
        if !isDetached {
            onPanelResize?(oldSize.width, oldSize.height, false)
        }
        if let oldFrame {
            view.window?.setFrame(oldFrame, display: true, animate: false)
        }
    }

    @objc func openInSystemBrowser() {
        if let url = effectiveCurrentURL {
            NSWorkspace.shared.open(url)
        }
    }

    /// 删除网站数据（对标 MenubarX：按当前站点 host 清数据）
    @objc func menuClearSiteData() {
        guard let host = currentSiteHost else { return }
        PrivacyDataManager.shared.clearSite(
            host,
            types: WKWebsiteDataStore.allWebsiteDataTypes()
        )
    }

    // MARK: - 右键菜单（1:1 对齐 MenubarX chrome 菜单树）

    /// v0.3.0：菜单在每次即将打开时重建（menuWillOpen），保证开关视图状态新鲜
    func makeChromeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.identifier = NSUserInterfaceItemIdentifier("pinbar.chrome")
        menu.delegate = self
        populateChromeMenu(menu)
        return menu
    }

    /// 菜单即将打开 → 重建全部条目（开关/勾选状态同步）
    func menuWillOpen(_ menu: NSMenu) {
        guard menu.identifier?.rawValue == "pinbar.chrome" else { return }
        populateChromeMenu(menu)
    }

    /// 文案 + 尾部开关的菜单项（v0.3.0：开关放到文案后面，替代前置对勾）
    private func switchItem(_ titleKey: String, isOn: Bool,
                            selector: Selector) -> NSMenuItem {
        let it = NSMenuItem(title: L(titleKey), action: nil, keyEquivalent: "")
        let view = SwitchMenuItemView(title: L(titleKey), isOn: isOn) { [weak self] _ in
            _ = self?.perform(selector, with: nil)
        }
        it.view = view
        return it
    }

    private func populateChromeMenu(_ menu: NSMenu) {
        menu.removeAllItems()

        func item(_ titleKey: String, _ action: Selector?, key: String = "",
                  mask: NSEvent.ModifierFlags = [], symbol: String? = nil,
                  destructive: Bool = false, table: String? = nil) -> NSMenuItem {
            let title = table.map { LT($0, titleKey) } ?? L(titleKey)
            let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
            it.target = action == nil ? nil : self
            it.keyEquivalentModifierMask = mask
            it.isEnabled = action != nil
            if let symbol {
                it.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
            }
            if destructive {
                it.attributedTitle = NSAttributedString(
                    string: it.title,
                    attributes: [.foregroundColor: NSColor.systemRed])
            }
            return it
        }

        // ① 信息项：尺寸 | 模式
        menu.addItem(item(infoLine(), nil))

        // ①b 缩放行（v0.17.17，Chrome 样式）：− 百分比 +，点按百分比回到实际大小
        let zoomRow = ZoomRowView(
            percent: currentZoomPercent,
            onStep: { [weak self] direction in
                guard let self else { return 1 }
                self.stepZoom(direction: direction)
                return Double(self.webView.pageZoom)
            },
            onReset: { [weak self] in
                guard let self else { return 1 }
                self.resetZoom()
                return Double(self.webView.pageZoom)
            })
        let zoomItem = NSMenuItem()
        zoomItem.view = zoomRow
        menu.addItem(zoomItem)

        // ② 用户代理 ›
        refreshDeviceMenuState()
        let uaTitle = NSMenuItem(title: L("menu.user_agent"), action: nil, keyEquivalent: "")
        uaTitle.image = NSImage(systemSymbolName: "safari", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        uaTitle.submenu = deviceMenu
        menu.addItem(uaTitle)

        // ③ 窗口尺寸 ›
        let sizeTitle = NSMenuItem(title: L("menu.window_size"), action: nil, keyEquivalent: "")
        sizeTitle.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        let sizeMenu = NSMenu()
        for preset in WindowSizes.all {
            let it = NSMenuItem(title: "\(L(preset.titleKey))  \(Int(preset.width))×\(Int(preset.height))",
                                action: #selector(menuSetSize(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = NSSize(width: preset.width, height: preset.height)
            sizeMenu.addItem(it)
        }
        // v0.6.2：明确尺寸与 UA 是两套独立设置，消除“手机尺寸却没移动版”的困惑
        sizeMenu.addItem(.separator())
        let hint = NSMenuItem(title: L("menu.window_size_hint"), action: nil, keyEquivalent: "")
        hint.isEnabled = false
        sizeMenu.addItem(hint)
        sizeTitle.submenu = sizeMenu
        menu.addItem(sizeTitle)

        // ③b 本站设置 ›（P0：按站点覆盖 UA / 广告拦截）
        if let host = currentSiteHost {
            let siteTitle = NSMenuItem(title: L("menu.site"), action: nil, keyEquivalent: "")
            siteTitle.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
            let siteMenu = NSMenu()

            let uaItem = NSMenuItem(title: L("menu.site_ua"), action: nil, keyEquivalent: "")
            let uaSub = NSMenu()
            let followUA = NSMenuItem(title: L("menu.site_follow"),
                                      action: #selector(menuSiteUA(_:)), keyEquivalent: "")
            followUA.target = self
            followUA.tag = -1
            followUA.isEnabled = true
            let siteUA = SiteOverrides.override(forHost: host)
            followUA.state = (siteUA?.userAgent == nil && siteUA?.forcesSafariUA != true) ? .on : .off
            uaSub.addItem(followUA)
            for (index, preset) in DevicePresets.all.enumerated() {
                let it = NSMenuItem(title: preset.title,
                                    action: #selector(menuSiteUA(_:)), keyEquivalent: "")
                it.target = self
                it.tag = index
                it.isEnabled = true
                if index == 0 {
                    it.state = siteUA?.forcesSafariUA == true ? .on : .off
                } else {
                    it.state = siteUA?.userAgent == preset.userAgent ? .on : .off
                }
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

            // v0.6.2：增强防护总开关（广告 scriptlet / 网络拦截 / 防跟踪 / 指纹 / 参数清洗）
            let protectionItem = NSMenuItem(title: L("menu.site_protection"), action: nil, keyEquivalent: "")
            let protectionSub = NSMenu()
            let manualOff = SiteOverrides.override(forHost: host)?.blockAds == false
            let toggleEntry = NSMenuItem(
                title: L(manualOff ? "menu.site_protection_resume" : "menu.site_protection_pause"),
                action: #selector(menuToggleSiteProtection), keyEquivalent: "")
            toggleEntry.target = self
            protectionSub.addItem(toggleEntry)
            if SiteProtection.isBuiltinSensitive(host: host) {
                let autoItem = NSMenuItem(title: L("menu.site_protection_auto"),
                                          action: nil, keyEquivalent: "")
                autoItem.state = manualOff ? .off : .on
                protectionSub.addItem(autoItem)
            }
            protectionItem.submenu = protectionSub
            siteMenu.addItem(protectionItem)

            let openItem = NSMenuItem(title: L("menu.site_open_refresh"), action: nil, keyEquivalent: "")
            let openSub = NSMenu()
            let currentOpenMode = SiteOverrides.openReloadMode(forHost: host)
            let modes: [(Int, String, OpenRefreshMode?)] = [
                (0, "menu.site_open_default", nil),
                (1, "menu.site_open_keep", .keep),
                (2, "menu.site_open_reload", .reloadOnOpen),
                (3, "menu.site_open_after_destroy", .reloadAfterDestroy)
            ]
            for (tag, key, mode) in modes {
                let it = NSMenuItem(title: L(key), action: #selector(menuSiteOpenRefresh(_:)), keyEquivalent: "")
                it.target = self
                it.tag = tag
                it.state = currentOpenMode == mode ? .on : .off
                openSub.addItem(it)
            }
            openItem.submenu = openSub
            siteMenu.addItem(openItem)

            siteTitle.submenu = siteMenu
            menu.addItem(siteTitle)
        }

        // ④ 刷新 / 释放内存
        menu.addItem(item("menu.reload_release", #selector(menuReloadRelease), symbol: "arrow.clockwise"))

        menu.addItem(.separator())

        // ⑤ 隐藏地址栏（开关后置 ⇧⌘B 快捷键仍由键盘监听处理）
        menu.addItem(switchItem("menu.hide_urlbar",
                                isOn: Preferences.bool(.hideURLBar),
                                selector: #selector(toggleURLBar)))

        menu.addItem(item("menu.opacity", #selector(showOpacitySlider)))

        // ⑦ 固定窗口（开关后置）
        menu.addItem(switchItem("toolbar.pin",
                                isOn: toolbar.isPinned,
                                selector: #selector(menuPinToggleAction)))

        // ⑧ 摘下窗口（开关后置）
        menu.addItem(switchItem("menu.detach_window",
                                isOn: isDetached,
                                selector: #selector(menuDetachAction)))

        // ⑨ 权限管理 ›（开关后置）
        let permTitle = NSMenuItem(title: L("menu.permissions"), action: nil, keyEquivalent: "")
        let permMenu = NSMenu()
        permMenu.autoenablesItems = false
        permMenu.addItem(switchItem("menu.perm_camera",
                                    isOn: Preferences.bool(.permissionCamera),
                                    selector: #selector(menuToggleCamera)))
        permMenu.addItem(switchItem("menu.perm_mic",
                                    isOn: Preferences.bool(.permissionMic),
                                    selector: #selector(menuToggleMic)))
        permTitle.submenu = permMenu
        menu.addItem(permTitle)

        // ⑩ 静音 ⇧⌘M
        menu.addItem(item("menu.mute_media", #selector(menuMuteMedia),
                          key: "M", mask: [.command, .shift]))

        menu.addItem(.separator())

        // ⑪ 自定义 ›
        let customTitle = NSMenuItem(title: L("menu.custom"), action: nil, keyEquivalent: "")
        let customMenu = NSMenu()
        [item("menu.add_to_home", #selector(menuAddCurrentToHome)),
         item("menu.open_scripts", #selector(menuOpenScriptsFolder)),
         item("menu.home_grid", #selector(menuHome)),
         item("menu.pip", #selector(menuPictureInPicture)),
         item("menu.zoom_in", #selector(menuZoomIn)),
         item("menu.zoom_out", #selector(menuZoomOut)),
         item("menu.zoom_reset", #selector(menuZoomReset))].forEach {
            customMenu.addItem($0)
        }
        customTitle.submenu = customMenu
        menu.addItem(customTitle)

        let refreshTitle = NSMenuItem(title: L("menu.auto_refresh"), action: nil, keyEquivalent: "")
        let refreshMenu = NSMenu()
        for (title, interval) in [(L("menu.auto_refresh.off"), 0.0), ("30s", 30.0), ("1min", 60.0), ("5min", 300.0)] {
            let refreshItem = item(title, #selector(menuAutoRefresh(_:)))
            refreshItem.representedObject = interval
            refreshItem.state = autoReloadInterval == interval ? .on : .off
            refreshMenu.addItem(refreshItem)
        }
        refreshTitle.submenu = refreshMenu
        menu.addItem(refreshTitle)

        // ⑫ 广告屏蔽 ›（开关后置 + 白名单开关）
        let adTitle = NSMenuItem(title: L("menu.adblock"), action: nil, keyEquivalent: "")
        let adMenu = NSMenu()
        adMenu.autoenablesItems = false
        adMenu.addItem(switchItem("menu.adblock_enable",
                                  isOn: AdBlocker.shared.isEnabled,
                                  selector: #selector(menuToggleAdBlock)))
        if let host = currentSiteHost {
            adMenu.addItem(switchItem("menu.adblock_whitelist",
                                      isOn: AdBlocker.shared.isWhitelisted(host: host),
                                      selector: #selector(menuWhitelistCurrentSite)))
        }
        adMenu.addItem(.separator())
        adMenu.addItem(item("menu.adblock_pick_element", #selector(menuPickAdElement)))
        adMenu.addItem(item("menu.adblock_manager", #selector(menuOpenAdblockManager)))
        adTitle.submenu = adMenu
        menu.addItem(adTitle)

        // ⑬ 密码、下载与用户脚本
        menu.addItem(item("action.fill", #selector(showPasswordFillCandidates),
                          key: "P", mask: [.command, .shift], symbol: "key", table: "Passwords"))
        menu.addItem(item("pane.passwords", #selector(menuOpenPasswordSettings)))
        menu.addItem(item("menu.downloads", #selector(menuOpenDownloads)))
        menu.addItem(item("menu.scripts", #selector(menuOpenScriptEditor)))

        menu.addItem(.separator())

        // ⑭ 主页 ⇧⌘H
        menu.addItem(item("toolbar.home", #selector(menuHome),
                          key: "H", mask: [.command, .shift]))

        // ⑮ 刷新全局 ⌘R
        menu.addItem(item("menu.reload_global", #selector(menuReload),
                          key: "R", mask: [.command]))

        // ⑯ 删除网站数据（红色 destructive）
        menu.addItem(item("menu.clear_site_data", #selector(menuClearSiteData),
                          symbol: "trash", destructive: true))

        // ⑰ 在浏览器中打开 ⇧⌘O
        menu.addItem(item("menu.open_in_browser", #selector(openInSystemBrowser),
                          key: "O", mask: [.command, .shift], symbol: "safari"))

        menu.addItem(.separator())
        menu.addItem(item("menu.settings", #selector(menuOpenSettings), key: ",", mask: [.command]))
    }

    /// 「587 × 993 | 手机」样式信息行
    func infoLine() -> String {
        let size = "\(Int(view.bounds.width)) × \(Int(view.bounds.height))"
        let mode: String
        switch effectiveUserAgent(forHost: currentSiteHost) {
        case nil: mode = L("mode.desktop")
        case let ua? where ua.contains("iPhone"): mode = "iPhone"
        case let ua? where ua.contains("iPad"): mode = "iPad"
        case let ua? where ua.contains("Edg"): mode = "Edge"
        case let ua? where ua.contains("Mobile"): mode = L("mode.mobile")
        default: mode = L("mode.desktop")
        }
        return "\(size) | \(mode)"
    }

    @objc func menuReload() { reloadCurrentPage() }
    @objc func menuHome() {
        // 主页按钮语义为单向「回主页」：任何时候点击都展示起始页遮罩，不再切回底层网页；
        // 返回刚才的网页由工具栏后退按钮（或重新导航）承担。
        showHomeGrid()
    }
    @objc func menuZoomReset() { resetZoom() }
    @objc func menuPinToggleAction() { performPinToggle() }
    @objc func menuDetachAction() { onDetachToggle?() }

    /// 用户脚本管理已嵌入设置中心。
    @objc func menuOpenScriptEditor() {
        SettingsWindowController.shared.showScripts()
    }

    @objc func menuOpenDownloads() {
        DownloadManager.shared.showManager()
    }

    @objc func menuOpenPasswordSettings() {
        SettingsWindowController.shared.showSettings(pane: "passwords")
    }

    /// 当前站点加入/移出广告白名单
    @objc func menuWhitelistCurrentSite() {
        guard let host = currentSiteHost else { return }
        AdBlocker.shared.toggleWhitelist(host)
        NotificationCenter.default.post(name: .pinbarWebConfigChanged, object: nil)
    }

    @objc func menuPickAdElement() {
        webView.evaluateJavaScript(AdblockElementPicker.javaScript, completionHandler: nil)
    }

    @objc func menuOpenAdblockManager() {
        SettingsWindowController.shared.showAdblockManager()
    }

    /// 本站 UA 覆盖（tag -1 = 跟随全局）
    @objc func menuSiteUA(_ sender: NSMenuItem) {
        guard let host = currentSiteHost else { return }
        if sender.tag == -1 {
            SiteOverrides.clearUA(host: host)
        } else if sender.tag == 0 {
            SiteOverrides.useSafariUA(host: host)
        } else if sender.tag > 0, sender.tag < DevicePresets.all.count {
            SiteOverrides.setUA(DevicePresets.all[sender.tag].userAgent, host: host)
        }
        let previousUA = webView.customUserAgent
        applySiteOverrides(forHost: host)
        updateDeviceIndicator(forHost: host)
        if previousUA != webView.customUserAgent {
            // 本站覆盖同样决定 document-start 移动脚本是否注册；仅 reload 会沿用旧脚本。
            rebuildWebView()
        } else {
            reloadCurrentPage()
        }
    }

    /// 本站广告拦截覆盖（tag 0 = 跟随全局 / 1 = 拦截 / 2 = 放行）
    @objc func menuSiteAds(_ sender: NSMenuItem) {
        guard let host = currentSiteHost else { return }
        switch sender.tag {
        case 1: SiteOverrides.setAds(true, host: host)
        case 2: SiteOverrides.setAds(false, host: host)
        default: SiteOverrides.clearAds(host: host)
        }
        rebuildWebView()
    }

    /// v0.6.2：本站增强防护一键停用/恢复（复用广告站点覆盖承载，重建 WebView 后全链路生效）
    @objc func menuToggleSiteProtection() {
        guard let host = currentSiteHost else { return }
        if SiteOverrides.override(forHost: host)?.blockAds == false {
            SiteOverrides.clearAds(host: host)
        } else {
            SiteOverrides.setAds(false, host: host)
        }
        rebuildWebView()
    }

    @objc func menuSiteOpenRefresh(_ sender: NSMenuItem) {
        guard let host = currentSiteHost else { return }
        let mode: OpenRefreshMode?
        switch sender.tag {
        case 1: mode = .keep
        case 2: mode = .reloadOnOpen
        case 3: mode = .reloadAfterDestroy
        default: mode = nil
        }
        SiteOverrides.setOpenReloadMode(mode, host: host)
    }

    @objc func menuToggleCamera() {
        Preferences.set(!Preferences.bool(.permissionCamera), for: .permissionCamera)
    }

    @objc func menuToggleMic() {
        Preferences.set(!Preferences.bool(.permissionMic), for: .permissionMic)
    }

    @objc func menuSetSize(_ sender: NSMenuItem) {
        guard let size = sender.representedObject as? NSSize else { return }
        onPanelResize?(size.width, size.height, false)
    }

    // MARK: - 保留项（缩放/透明度三档/脚本/设置）

    @objc func menuZoomIn() { stepZoom(direction: 1) }
    @objc func menuZoomOut() { stepZoom(direction: -1) }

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
            DispatchQueue.main.async { self?.reloadCurrentPage() }
        }
    }

    @objc func menuOpenSettings() {
        NotificationCenter.default.post(name: .pinbarOpenSettings, object: nil)
    }

    // MARK: - 菜单样式助手（v0.6.2 统一图标与 destructive 着色）

    /// 给菜单项挂 SF Symbol 图标，统一 13pt 中等权重与模板渲染，保证深浅色自适应。
    @discardableResult
    func styled(_ item: NSMenuItem, symbol: String, destructive: Bool = false) -> NSMenuItem {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) {
            item.image = image
        }
        if destructive {
            // 系统红色 destructive 项，与 macOS 删除操作的视觉约定一致
            item.attributedTitle = NSAttributedString(
                string: item.title,
                attributes: [.foregroundColor: NSColor.systemRed])
        }
        return item
    }

    // MARK: - 起始页 tile 右键

    func makeTileMenu(_ bookmark: Bookmark) -> NSMenu {
        let menu = NSMenu()
        let open = NSMenuItem(title: L("menu.bookmark_open"),
                              action: #selector(tileOpen(_:)), keyEquivalent: "")
        open.target = self
        open.representedObject = bookmark.id.uuidString
        let independent = NSMenuItem(title: L("menu.bookmark_open_panel"),
                                     action: #selector(openInIndependentPanelFromMenu), keyEquivalent: "")
        independent.target = self
        independent.representedObject = bookmark.url
        let internalTab = NSMenuItem(title: L("menu.bookmark_open_internal"),
                                     action: #selector(openInInternalTabFromMenu), keyEquivalent: "")
        internalTab.target = self
        internalTab.representedObject = bookmark.url
        let icon = NSMenuItem(title: L("menu.custom_icon"),
                              action: #selector(chooseCustomBookmarkIcon(_:)), keyEquivalent: "")
        icon.target = self
        icon.representedObject = bookmark.id.uuidString
        let resetIcon = NSMenuItem(title: L("menu.reset_icon"),
                                   action: #selector(resetCustomBookmarkIcon(_:)), keyEquivalent: "")
        resetIcon.target = self
        resetIcon.representedObject = bookmark.id.uuidString
        resetIcon.isEnabled = bookmark.customIconData != nil
        let pin = NSMenuItem(title: bookmark.pinnedToMenuBar ? L("menu.unpin") : L("menu.pin_menubar"),
                             action: #selector(tileTogglePin(_:)), keyEquivalent: "")
        pin.target = self
        pin.representedObject = bookmark.id.uuidString
        let delete = NSMenuItem(title: L("menu.bookmark_delete"),
                                action: #selector(deleteBookmark(_:)), keyEquivalent: "")
        delete.target = self
        delete.representedObject = bookmark.id.uuidString

        // 打开方式 / 外观与钉选 / 删除 三段分组，图标语义化，删除项红色
        styled(open, symbol: "globe")
        styled(independent, symbol: "macwindow")
        styled(internalTab, symbol: "square.stack")
        menu.addItem(open); menu.addItem(independent); menu.addItem(internalTab)
        menu.addItem(.separator())
        styled(icon, symbol: "photo")
        styled(resetIcon, symbol: "arrow.counterclockwise")
        styled(pin, symbol: bookmark.pinnedToMenuBar ? "pin.slash" : "pin")
        menu.addItem(icon); menu.addItem(resetIcon); menu.addItem(pin)
        menu.addItem(.separator())
        styled(delete, symbol: "trash", destructive: true)
        menu.addItem(delete)
        return menu
    }

    private func bookmarkID(from sender: NSMenuItem) -> UUID? {
        (sender.representedObject as? String).flatMap(UUID.init(uuidString:))
    }

    @objc func tileOpen(_ sender: NSMenuItem) {
        guard let id = bookmarkID(from: sender),
              let bookmark = BookmarkManager.shared.bookmark(id: id) else { return }
        openURLFromHome(bookmark.url)
    }

    @objc func tileTogglePin(_ sender: NSMenuItem) {
        guard let id = bookmarkID(from: sender),
              let bookmark = BookmarkManager.shared.bookmark(id: id) else { return }
        BookmarkManager.shared.setPinned(id: id, !bookmark.pinnedToMenuBar)
    }

    @objc func chooseCustomBookmarkIcon(_ sender: NSMenuItem) {
        guard let id = bookmarkID(from: sender) else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedFileTypes = NSImage.imageTypes
        panel.message = L("menu.custom_icon")
        guard panel.runModal() == .OK, let url = panel.url,
              let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0,
              let data = customIconPNGData(from: image) else {
            if panel.url != nil { showToastMessage(L("menu.custom_icon_failed")) }
            return
        }
        BookmarkManager.shared.setCustomIconData(data, id: id)
    }

    @objc func resetCustomBookmarkIcon(_ sender: NSMenuItem) {
        guard let id = bookmarkID(from: sender) else { return }
        BookmarkManager.shared.setCustomIconData(nil, id: id)
    }

    private func customIconPNGData(from image: NSImage) -> Data? {
        let target = NSSize(width: 64, height: 64)
        let resized = NSImage(size: target)
        resized.lockFocus()
        let aspect = image.size.width / max(image.size.height, 1)
        var rect = NSRect(origin: .zero, size: target)
        if aspect > 1 {
            rect.size.height = target.height / aspect
            rect.origin.y = (target.height - rect.height) / 2
        } else if aspect < 1 {
            rect.size.width = target.width * aspect
            rect.origin.x = (target.width - rect.width) / 2
        }
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        resized.unlockFocus()
        guard let tiff = resized.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }

    @objc func deleteBookmark(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let id = UUID(uuidString: raw) else { return }
        BookmarkManager.shared.remove(id: id)
        if !homeGridVisible {
            showHomeGrid()
        }
    }

    // MARK: - 内置站点 tile 右键

    private final class TilePayload: NSObject {
        let title: String
        let url: String
        init(title: String, url: String) { self.title = title; self.url = url }
    }

    func makeBuiltinTileMenu(_ site: NavSite) -> NSMenu {
        let menu = NSMenu()
        let payload = TilePayload(title: site.title, url: site.url)
        let open = NSMenuItem(title: L("menu.bookmark_open"),
                              action: #selector(builtinOpen(_:)), keyEquivalent: "")
        open.target = self; open.representedObject = payload
        let independent = NSMenuItem(title: L("menu.bookmark_open_panel"),
                                     action: #selector(openInIndependentPanelFromMenu), keyEquivalent: "")
        independent.target = self; independent.representedObject = site.url
        let internalTab = NSMenuItem(title: L("menu.bookmark_open_internal"),
                                     action: #selector(openInInternalTabFromMenu), keyEquivalent: "")
        internalTab.target = self; internalTab.representedObject = site.url
        let pin = NSMenuItem(title: L("menu.pin_menubar"),
                             action: #selector(builtinPinToMenuBar(_:)), keyEquivalent: "")
        pin.target = self; pin.representedObject = payload
        let add = NSMenuItem(title: L("nav.add_to_custom"),
                             action: #selector(builtinAddToCustom(_:)), keyEquivalent: "")
        add.target = self; add.representedObject = payload

        // 与自定义 tile 菜单保持一致的图标语言与分组
        styled(open, symbol: "globe")
        styled(independent, symbol: "macwindow")
        styled(internalTab, symbol: "square.stack")
        menu.addItem(open); menu.addItem(independent); menu.addItem(internalTab)
        menu.addItem(.separator())
        styled(pin, symbol: "pin")
        styled(add, symbol: "plus.square.on.square")
        menu.addItem(pin); menu.addItem(add)
        return menu
    }

    private func payload(from sender: NSMenuItem) -> TilePayload? {
        sender.representedObject as? TilePayload
    }

    @objc func builtinOpen(_ sender: NSMenuItem) {
        guard let p = payload(from: sender) else { return }
        load(p.url); hideHomeGrid()
    }

    @objc func builtinPinToMenuBar(_ sender: NSMenuItem) {
        guard let p = payload(from: sender) else { return }
        let bm = BookmarkManager.shared.add(title: p.title, url: p.url)
        BookmarkManager.shared.setPinned(id: bm.id, true)
    }

    @objc func builtinAddToCustom(_ sender: NSMenuItem) {
        guard let p = payload(from: sender) else { return }
        BookmarkManager.shared.add(title: p.title, url: p.url)
    }

    /// 将当前浏览站点添加到首页「自定义」区
    @objc func menuAddCurrentToHome() {
        guard let pageURL = effectiveCurrentURL else { return }
        let url = pageURL.absoluteString
        let title = (webView.title.flatMap { $0.isEmpty ? nil : $0 })
            ?? (pageURL.host ?? url)
        BookmarkManager.shared.add(title: title, url: url)
        updateFavoriteButtonState()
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
          <button onclick="window.location.href='pinbar-action://retry'">\(retry)</button>
        </div></body></html>
        """
    }
}
