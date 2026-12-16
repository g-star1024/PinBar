import Cocoa

/// 设置窗口分栏内容 —— 分组卡片化（蓝图 W3）：
/// 分区标题（11pt 灰）+ 圆角卡片组，行高 40，行分隔 inset hairline，元信息等宽右对齐。

extension SettingsWindowController {

    // MARK: - 卡片系统

    private func sectionTitle(_ key: String) -> NSTextField {
        let l = NSTextField(labelWithString: L(key))
        l.font = .systemFont(ofSize: 11, weight: .semibold)
        l.textColor = .secondaryLabelColor
        l.setContentHuggingPriority(.required, for: .vertical)
        return l
    }

    private func groupCard(rows: [NSView]) -> NSView {
        let card = DynamicColorView()
        card.dynamicBackgroundColor = .controlBackgroundColor
        card.layer?.cornerRadius = SettingsMetrics.cardRadius
        card.layer?.borderWidth = 1
        card.dynamicBorderColor = NSColor.separatorColor.withDynamicAlphaComponent(0.30)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        for (index, row) in rows.enumerated() {
            stack.addArrangedSubview(row)
            if index < rows.count - 1 {
                let line = DynamicColorView()
                line.dynamicBackgroundColor = NSColor.separatorColor.withDynamicAlphaComponent(0.18)
                line.translatesAutoresizingMaskIntoConstraints = false
                line.heightAnchor.constraint(equalToConstant: 1).isActive = true
                // 铁律：先入层级再激活相对父视图的约束，否则 no common ancestor 直接崩溃
                stack.addArrangedSubview(line)
                line.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 15).isActive = true
                line.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
            }
        }

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor)
        ])
        return card
    }

    private func settingRow(labelKey: String, control: NSView,
                            hint: String? = nil, meta: NSView? = nil) -> NSView {
        let row = NSView()
        let label = NSTextField(labelWithString: L(labelKey))
        label.alignment = .left
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false

        let mainColumn = NSStackView(views: [label])
        mainColumn.orientation = .vertical
        mainColumn.alignment = .leading
        mainColumn.spacing = 3
        if let hint {
            let detail = NSTextField(wrappingLabelWithString: hint)
            detail.font = .systemFont(ofSize: 10.5)
            detail.textColor = .secondaryLabelColor
            detail.preferredMaxLayoutWidth = 430
            mainColumn.addArrangedSubview(detail)
        }
        mainColumn.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(mainColumn)

        control.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(control)
        if let meta {
            meta.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(meta)
        }

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: SettingsMetrics.rowMinHeight),
            mainColumn.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 10),
            mainColumn.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -10),
            mainColumn.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            mainColumn.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 15),
            mainColumn.trailingAnchor.constraint(lessThanOrEqualTo: control.leadingAnchor, constant: -18),

            control.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 10),
            control.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -10),
            control.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            control.trailingAnchor.constraint(equalTo: meta?.leadingAnchor ?? row.trailingAnchor,
                                              constant: meta == nil ? -15 : -Spacing.m)
        ])
        if let meta {
            NSLayoutConstraint.activate([
                meta.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                meta.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -15)
            ])
        }
        return row
    }

    private func metaText(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .monospacedDigitSystemFont(ofSize: Typography.micro, weight: .regular)
        l.textColor = .tertiaryLabelColor
        return l
    }

    private func paneColumn(_ views: [NSView]) -> NSView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (index, view) in views.enumerated() {
            stack.setCustomSpacing(view is NSTextField ? 7 : 19, after: view)
            if index == views.count - 1 { break }
        }
        // 短页面由底部占位吸收剩余高度，避免卡片或设置行被纵向拉伸
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        let spacerHeight = spacer.heightAnchor.constraint(equalToConstant: 0)
        spacerHeight.priority = .init(1)
        spacerHeight.isActive = true
        stack.addArrangedSubview(spacer)
        let host = NSView()
        host.addSubview(stack)
        let constraints: [NSLayoutConstraint] = [
            stack.topAnchor.constraint(equalTo: host.topAnchor),
            stack.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            stack.widthAnchor.constraint(equalTo: host.widthAnchor)
        ] + views.map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor) }  // v0.3.1 卡片铺满宽度
        NSLayoutConstraint.activate(constraints)
        return host
    }

    private func wireSwitches() {
        guard !switchesWired else { return }
        switchesWired = true
        [restoreSessionSwitch, hoverSwitch, iconRoundedSwitch, newTabExternalSwitch,
         bookmarksNewTabSwitch, adblockSwitch, inspectorSwitch, locationSwitch,
         autoClearSwitch, clearCacheOnQuitSwitch, autoDestroySwitch, darkModeSwitch, icloudSwitch,
         privacySwitch, antiTrackingSwitch, mobileOptSwitch, scriptToolbarSwitch].forEach {
            $0.target = self
            $0.action = #selector(switchChanged(_:))
        }
        themePopup.target = self
        themePopup.action = #selector(themeChanged)
        themePopup.widthAnchor.constraint(equalToConstant: 150).isActive = true
        proxyTypePopup.target = self
        proxyTypePopup.action = #selector(proxyFieldEdited)
        proxyTypePopup.widthAnchor.constraint(equalToConstant: 150).isActive = true
        proxyHostField.target = self
        proxyHostField.action = #selector(proxyFieldEdited)
        proxyHostField.widthAnchor.constraint(equalToConstant: 160).isActive = true
        proxyHostField.placeholderString = "proxy.example.com"
        proxyPortField.target = self
        proxyPortField.action = #selector(proxyFieldEdited)
        proxyPortField.widthAnchor.constraint(equalToConstant: 64).isActive = true
        proxyPortField.placeholderString = "8080"
        homeField.delegate = self
        homeField.target = self
        homeField.action = #selector(saveHomeURL)
        homeField.widthAnchor.constraint(equalToConstant: 220).isActive = true
        searchPopup.target = self
        searchPopup.action = #selector(searchChanged)
        searchPopup.widthAnchor.constraint(equalToConstant: 150).isActive = true
        uaPopup.target = self
        uaPopup.action = #selector(uaChanged)
        uaPopup.widthAnchor.constraint(equalToConstant: 190).isActive = true
        sizePopup.target = self
        sizePopup.action = #selector(sizeChanged)
        sizePopup.widthAnchor.constraint(equalToConstant: 210).isActive = true
        searchPopup.addItems(withTitles: SearchEngine.allCases.map { $0.displayName })
        uaPopup.addItems(withTitles: Self.uaOptions.map { $0.0 })
        sizePopup.addItems(withTitles: Self.sizeOptions.map { "\($0.1)×\($0.2)（\(L($0.0))）" })
        themePopup.addItems(withTitles: ThemeManager.themes.map { L($0.nameKey) })
        homeBackgroundPopup.addItems(withTitles: [
            L("settings.home_background.system"),
            L("settings.home_background.color"),
            L("settings.home_background.image"),
            L("settings.home_background.wallpaper")
        ])
        homeBackgroundPopup.target = self
        homeBackgroundPopup.action = #selector(homeBackgroundChanged)
        homeBackgroundPopup.widthAnchor.constraint(equalToConstant: 150).isActive = true
        homeColorWell.target = self
        homeColorWell.action = #selector(homeColorChanged)
        homeColorWell.widthAnchor.constraint(equalToConstant: 48).isActive = true
        homeColorWell.heightAnchor.constraint(equalToConstant: 26).isActive = true
        proxyTypePopup.addItems(withTitles: [L("proxy.system"), L("proxy.http"), L("proxy.socks5")])
        cacheCleanupPopup.addItems(withTitles: [
            L("settings.cache_cleanup.never"),
            L("settings.cache_cleanup.daily"),
            L("settings.cache_cleanup.weekly"),
            L("settings.cache_cleanup.monthly")
        ])
        cacheCleanupPopup.target = self
        cacheCleanupPopup.action = #selector(cacheCleanupChanged)
        cacheCleanupPopup.widthAnchor.constraint(equalToConstant: 170).isActive = true
        icloudSwitch.isEnabled = false   // 需 CloudKit entitlements
    }

    private func actionButton(_ key: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: L(key), target: self, action: action)
        b.applySubtleStyle()
        return b
    }

    // MARK: - 通用

    func buildGeneralPane() -> NSView {
        wireSwitches()

        let hotkeyChip = actionButton("settings.configure_shortcuts", #selector(showShortcuts))
        hotkeyChip.widthAnchor.constraint(equalToConstant: 190).isActive = true

        return paneColumn([
            sectionTitle("settings.sec.launch"),
            groupCard(rows: [
                settingRow(labelKey: "settings.session", control: restoreSessionSwitch),
                settingRow(labelKey: "settings.show_hide", control: hotkeyChip,
                           hint: L("settings.hotkey_hint")),
                settingRow(labelKey: "settings.hover_open", control: hoverSwitch),
            ]),
            sectionTitle("settings.sec.home_search"),
            groupCard(rows: [
                settingRow(labelKey: "settings.home_toggle", control: homeField),
                settingRow(labelKey: "settings.search", control: searchPopup),
            ]),
            sectionTitle("settings.sec.icon_window"),
            groupCard(rows: [
                settingRow(labelKey: "settings.icon_style", control: iconRoundedSwitch),
                settingRow(labelKey: "settings.ua", control: uaPopup),
                settingRow(labelKey: "settings.window_size", control: sizePopup),
            ]),
            sectionTitle("settings.sec.browser"),
            groupCard(rows: [
                settingRow(labelKey: "settings.newtab_external", control: newTabExternalSwitch,
                           hint: L("settings.newtab_hint")),
                settingRow(labelKey: "settings.newtab_bookmark", control: bookmarksNewTabSwitch),
                settingRow(labelKey: "settings.bookmarks.delete_all",
                           control: actionButton("settings.bookmarks.delete_all", #selector(deleteAllBookmarks))),
            ]),
        ])
    }

    // MARK: - 外观（v0.3.1 从功能分栏拆出）

    func buildAppearancePane() -> NSView {
        wireSwitches()

        homeImageButtons = [
            actionButton("settings.home_background.choose", #selector(chooseHomeBackgroundImage)),
            actionButton("settings.home_background.clear", #selector(clearHomeBackgroundImage))
        ]
        let imageActions = NSStackView(views: homeImageButtons)
        imageActions.orientation = .horizontal
        imageActions.spacing = Spacing.s
        // 内置壁纸缩略图条：常驻构建，仅壁纸模式可见，点击切换并双向同步
        let wallpaperRow = makeWallpaperRow()
        self.wallpaperRow = wallpaperRow
        homeBackgroundPopup.selectItem(at: homeBackgroundIndex())
        homeColorWell.color = Self.homeBackgroundColor()
        updateHomeBackgroundControls()

        return paneColumn([
            sectionTitle("settings.sec.theme"),
            groupCard(rows: [
                settingRow(labelKey: "settings.theme", control: themePopup,
                           hint: L("settings.theme.hint")),
                settingRow(labelKey: "settings.darkmode", control: darkModeSwitch),
                settingRow(labelKey: "settings.location", control: locationSwitch),
                settingRow(labelKey: "settings.mobile_opt", control: mobileOptSwitch,
                           hint: L("settings.mobile_opt.hint")),
            ]),
            sectionTitle("settings.sec.home_background"),
            groupCard(rows: [
                settingRow(labelKey: "settings.home_background", control: homeBackgroundPopup),
                settingRow(labelKey: "settings.home_background.custom_color", control: homeColorWell),
                settingRow(labelKey: "settings.home_background.custom_image", control: imageActions),
                settingRow(labelKey: "settings.home_background.custom_wallpaper",
                           control: wallpaperRow),
            ]),
        ])
    }

    /// 构建 6 张内置壁纸的缩略图条；按钮 tag 存枚举序号，点击走 wallpaperPicked(_:)
    private func makeWallpaperRow() -> NSView {
        wallpaperButtons.removeAll()
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = Spacing.s
        stack.alignment = .centerY
        for (index, wallpaper) in HomeWallpaper.allCases.enumerated() {
            let button = NSButton()
            button.bezelStyle = .regularSquare
            button.isBordered = false
            button.imageScaling = .scaleAxesIndependently
            button.target = self
            button.action = #selector(wallpaperPicked(_:))
            button.tag = index
            // 缩略图按固定条尺寸渲染，NSCache 同 id 同尺寸命中同一实例
            button.image = wallpaper.render(size: NSSize(width: 56, height: 38))
            button.wantsLayer = true
            button.layer?.cornerRadius = Radius.control
            button.layer?.masksToBounds = true
            button.layer?.borderColor = NSColor.controlAccentColor.cgColor
            button.widthAnchor.constraint(equalToConstant: 56).isActive = true
            button.heightAnchor.constraint(equalToConstant: 38).isActive = true
            button.toolTip = wallpaper.rawValue
            wallpaperButtons.append(button)
            stack.addArrangedSubview(button)
        }
        updateWallpaperSelection()
        return stack
    }

    // MARK: - 隐私与广告（v0.3.1：广告 / 隐私 / 防跟踪 / 代理 独立分栏）

    func buildPrivacyPane() -> NSView {
        wireSwitches()

        return paneColumn([
            sectionTitle("settings.sec.adblock"),
            groupCard(rows: [
                settingRow(labelKey: "settings.adblock", control: adblockSwitch,
                           meta: metaText(L("settings.adblock.meta"))),
                settingRow(labelKey: "settings.adblock.manage",
                           control: actionButton("settings.adblock.manage_button",
                                                 #selector(showAdblockManager)),
                           hint: L("settings.adblock.manage_hint")),
            ]),
            sectionTitle("settings.sec.privacy"),
            groupCard(rows: [
                settingRow(labelKey: "settings.privacy", control: privacySwitch,
                           hint: L("settings.privacy.hint")),
                settingRow(labelKey: "settings.antitrack", control: antiTrackingSwitch,
                           hint: L("settings.antitrack.hint")),
                settingRow(labelKey: "settings.clear_cache",
                           control: actionButton("settings.clear_cache", #selector(clearCacheOnly))),
                settingRow(labelKey: "settings.data",
                           control: actionButton("settings.clear", #selector(clearBrowsingData))),
                settingRow(labelKey: "site_data.manage",
                           control: actionButton("site_data.manage", #selector(manageWebsiteData)),
                           hint: L("site_data.manage_hint")),
                settingRow(labelKey: "settings.autoclear", control: autoClearSwitch),
                settingRow(labelKey: "settings.clear_on_quit", control: clearCacheOnQuitSwitch),
                settingRow(labelKey: "settings.periodic_cleanup", control: cacheCleanupPopup),
                settingRow(labelKey: "settings.autodestroy", control: autoDestroySwitch),
                settingRow(labelKey: "settings.external_apps",
                           control: actionButton("settings.external_apps.manage",
                                                 #selector(manageExternalAppPermissions)),
                           hint: L("settings.external_apps.hint")),
            ]),
            sectionTitle("settings.sec.proxy"),
            groupCard(rows: [
                settingRow(labelKey: "settings.proxy_type", control: proxyTypePopup,
                           hint: L("settings.proxy.hint")),
                settingRow(labelKey: "settings.proxy_addr",
                           control: NSStackView(views: [proxyHostField, proxyPortField])),
                settingRow(labelKey: "settings.proxy_apply",
                           control: actionButton("settings.proxy_action", #selector(applyProxy)),
                           meta: proxyStatusField),
            ]),
        ])
    }

    // MARK: - 功能

    func buildFeaturesPane() -> NSView {
        wireSwitches()

        return paneColumn([
            sectionTitle("settings.sec.debug_compat"),
            groupCard(rows: [
                settingRow(labelKey: "settings.inspector", control: inspectorSwitch,
                           hint: L("settings.inspector_hint")),
                settingRow(labelKey: "settings.downloads",
                           control: actionButton("settings.downloads.open", #selector(showDownloadManager)),
                           hint: L("settings.downloads.hint")),
                settingRow(labelKey: "settings.scripts",
                           control: actionButton("settings.scripts.open", #selector(showScripts)),
                           hint: L("settings.scripts.hint")),
                settingRow(labelKey: "settings.scripts.floating",
                           control: scriptToolbarSwitch,
                           hint: L("settings.scripts.floating_hint")),
                settingRow(labelKey: "settings.config",
                           control: NSStackView(views: [
                               actionButton("settings.export", #selector(exportConfig)),
                               actionButton("settings.import", #selector(importConfig))])),

                settingRow(labelKey: "settings.compat",
                           control: metaText(""),
                           hint: L("settings.compat_hint")),
            ]),
        ])
    }

    // MARK: - Pro（全功能免费，诚实展示）

    func buildProPane() -> NSView {
        let headline = NSTextField(labelWithString: L("pro.title"))
        headline.font = Typography.headline()
        let freeBadge = NSTextField(labelWithString: L("pro.free_badge"))
        freeBadge.textColor = .systemGreen
        freeBadge.font = Typography.body(.medium)

        let items = L("pro.list").components(separatedBy: "\n").map {
            NSTextField(labelWithString: "· " + $0)
        }

        var views: [NSView] = [headline, freeBadge]
        views.append(contentsOf: items)
        return paneColumn(views)
    }

    // MARK: - 关于

    func buildAboutPane() -> NSView {
        let icon = NSImageView()
        icon.image = NSApp.applicationIconImage
        icon.widthAnchor.constraint(equalToConstant: 72).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 72).isActive = true

        let name = NSTextField(labelWithString: "PinBar · 钉栏")
        name.font = Typography.title(.semibold)
        let slogan = NSTextField(labelWithString: L("about.slogan"))
        slogan.textColor = .secondaryLabelColor
        let version = NSTextField(labelWithString: "v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1")")
        version.textColor = .tertiaryLabelColor

        let homeButton = NSButton(title: "GitHub", target: self,
                                  action: #selector(openGitHub))
        homeButton.applySubtleStyle()
        let websiteButton = NSButton(title: "menubarx.app（对标项目）", target: self,
                                     action: #selector(openReferenceSite))
        websiteButton.applySubtleStyle()

        let copyright = NSTextField(labelWithString: "Copyright © 2026 PinBar · 学习项目，Clean-room 复刻自 MenubarX")
        copyright.font = Typography.mini()
        copyright.textColor = .tertiaryLabelColor

        let buttonRow = NSStackView(views: [homeButton, websiteButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 10

        let column = NSStackView(views: [icon, name, slogan, version, buttonRow, copyright])
        column.orientation = .vertical
        column.spacing = 8
        column.alignment = .centerX
        column.translatesAutoresizingMaskIntoConstraints = false

        let host = NSView()
        host.addSubview(column)
        NSLayoutConstraint.activate([
            column.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            column.centerYAnchor.constraint(equalTo: host.centerYAnchor)
        ])
        return host
    }

    @objc func openGitHub() {
        NSWorkspace.shared.open(URL(string: "https://github.com/g-star1024/PinBar")!)
    }

    @objc func openReferenceSite() {
        NSWorkspace.shared.open(URL(string: "https://g-star1024.github.io/PinBar/")!)
    }
}
