import Cocoa

/// 设置窗口分栏内容 —— 分组卡片化（蓝图 W3）：
/// 分区标题（11pt 灰）+ 圆角卡片组，行高 40，行分隔 inset hairline，元信息等宽右对齐。

extension SettingsWindowController {

    // MARK: - 卡片系统

    private func sectionTitle(_ key: String) -> NSTextField {
        let l = NSTextField(labelWithString: L(key))
        l.font = .systemFont(ofSize: 11, weight: .semibold)
        l.textColor = .tertiaryLabelColor
        return l
    }

    private func groupCard(rows: [NSView]) -> NSView {
        let card = NSView()
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.45).cgColor
        card.layer?.cornerRadius = Radius.card
        card.layer?.borderWidth = 0.5
        card.layer?.borderColor = NSColor.separatorColor.cgColor

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        for (index, row) in rows.enumerated() {
            stack.addArrangedSubview(row)
            if index < rows.count - 1 {
                let line = NSView()
                line.wantsLayer = true
                line.layer?.backgroundColor = NSColor.separatorColor.cgColor
                line.translatesAutoresizingMaskIntoConstraints = false
                line.heightAnchor.constraint(equalToConstant: 1).isActive = true
                // 铁律：先入层级再激活相对父视图的约束，否则 no common ancestor 直接崩溃
                stack.addArrangedSubview(line)
                line.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: Spacing.l).isActive = true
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
        label.alignment = .right
        label.translatesAutoresizingMaskIntoConstraints = false

        let controlColumn: NSView
        if let hint {
            let h = NSTextField(labelWithString: hint)
            h.font = .systemFont(ofSize: 10.5)
            h.textColor = .tertiaryLabelColor
            let col = NSStackView(views: [control, h])
            col.orientation = .vertical
            col.alignment = .leading
            col.spacing = 4
            controlColumn = col
        } else {
            controlColumn = control
        }
        controlColumn.translatesAutoresizingMaskIntoConstraints = false

        let line = NSStackView(views: [label, controlColumn])
        line.orientation = .horizontal
        line.spacing = Spacing.m
        line.alignment = .centerY
        line.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(line)

        let centerY = line.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        centerY.priority = .defaultHigh
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
            line.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: Spacing.s),
            line.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -Spacing.s),
            centerY,
            line.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: Spacing.l),
            line.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor, constant: -Spacing.l),
            label.widthAnchor.constraint(equalToConstant: 132)
        ])
        return row
    }

    private func metaText(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        l.textColor = .tertiaryLabelColor
        return l
    }

    private func paneColumn(_ views: [NSView]) -> NSView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.spacing = Spacing.l
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        let host = NSView()
        host.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: host.topAnchor),
            stack.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: host.trailingAnchor)
        ])
        return host
    }

    private func wireSwitches() {
        guard !switchesWired else { return }
        switchesWired = true
        [loginSwitch, hoverSwitch, iconRoundedSwitch, newTabExternalSwitch,
         bookmarksNewTabSwitch, adblockSwitch, inspectorSwitch, locationSwitch,
         autoClearSwitch, autoDestroySwitch, darkModeSwitch, icloudSwitch].forEach {
            $0.target = self
            $0.action = #selector(switchChanged(_:))
        }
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
        searchPopup.addItems(withTitles: ["Google", "Bing", "DuckDuckGo", "百度"])
        uaPopup.addItems(withTitles: Self.uaOptions.map { $0.0 })
        sizePopup.addItems(withTitles: Self.sizeOptions.map { "\($0.1)×\($0.2)（\(L($0.0))）" })
        icloudSwitch.isEnabled = false   // 需 CloudKit entitlements
    }

    private func actionButton(_ key: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: L(key), target: self, action: action)
        b.bezelStyle = .rounded
        return b
    }

    // MARK: - 通用

    func buildGeneralPane() -> NSView {
        wireSwitches()

        let hotkeyChip = NSTextField(labelWithString: "⌃X")
        hotkeyChip.wantsLayer = true
        hotkeyChip.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        hotkeyChip.layer?.cornerRadius = Radius.control
        hotkeyChip.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        hotkeyChip.alignment = .center
        hotkeyChip.translatesAutoresizingMaskIntoConstraints = false
        hotkeyChip.widthAnchor.constraint(equalToConstant: 190).isActive = true
        hotkeyChip.heightAnchor.constraint(equalToConstant: 24).isActive = true
        hotkeyChip.toolTip = L("settings.hotkey_hint")

        let version = metaText("v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1")")

        return paneColumn([
            sectionTitle("settings.sec.launch"),
            groupCard(rows: [
                settingRow(labelKey: "settings.session", control: loginSwitch),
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
            ]),
            sectionTitle("settings.sec.update"),
            groupCard(rows: [
                settingRow(labelKey: "settings.check_update",
                           control: actionButton("settings.check_update", #selector(checkForUpdates)),
                           meta: version),
            ]),
        ])
    }

    // MARK: - 功能

    func buildFeaturesPane() -> NSView {
        wireSwitches()

        return paneColumn([
            sectionTitle("settings.sec.sync"),
            groupCard(rows: [
                settingRow(labelKey: "settings.icloud", control: icloudSwitch,
                           meta: metaText("上次同步: —")),
            ]),
            sectionTitle("settings.sec.adblock"),
            groupCard(rows: [
                settingRow(labelKey: "settings.adblock_enable", control: adblockSwitch,
                           meta: metaText("EasyList + EasyListChina")),
            ]),
            sectionTitle("settings.sec.appearance"),
            groupCard(rows: [
                settingRow(labelKey: "settings.darkmode", control: darkModeSwitch),
                settingRow(labelKey: "settings.location", control: locationSwitch),
            ]),
            sectionTitle("settings.sec.debug_compat"),
            groupCard(rows: [
                settingRow(labelKey: "settings.inspector", control: inspectorSwitch,
                           hint: L("settings.inspector_hint")),
                settingRow(labelKey: "settings.scripts",
                           control: actionButton("settings.scripts.open", #selector(openScriptEditor)),
                           hint: L("settings.scripts.hint")),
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
        headline.font = .systemFont(ofSize: 16, weight: .semibold)
        let freeBadge = NSTextField(labelWithString: L("pro.free_badge"))
        freeBadge.textColor = .systemGreen
        freeBadge.font = .systemFont(ofSize: 12, weight: .medium)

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
        name.font = .systemFont(ofSize: 20, weight: .semibold)
        let slogan = NSTextField(labelWithString: L("about.slogan"))
        slogan.textColor = .secondaryLabelColor
        let version = NSTextField(labelWithString: "v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1")")
        version.textColor = .tertiaryLabelColor

        let homeButton = NSButton(title: "GitHub", target: self,
                                  action: #selector(openGitHub))
        homeButton.bezelStyle = .rounded
        let websiteButton = NSButton(title: "menubarx.app（对标项目）", target: self,
                                     action: #selector(openReferenceSite))
        websiteButton.bezelStyle = .rounded

        let copyright = NSTextField(labelWithString: "Copyright © 2026 PinBar · 学习项目，Clean-room 复刻自 MenubarX")
        copyright.font = .systemFont(ofSize: 10)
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
        NSWorkspace.shared.open(URL(string: "https://menubarx.app")!)
    }

    @objc func openReferenceSite() {
        NSWorkspace.shared.open(URL(string: "https://menubarx.app")!)
    }

    // MARK: - 新鲜事（内置更新日志）

    func buildNewsPane() -> NSView {
        let headline = NSTextField(labelWithString: "What's New")
        headline.font = .systemFont(ofSize: 20, weight: .bold)

        let log = NSTextField(wrappingLabelWithString: L("news.log"))
        log.font = .systemFont(ofSize: 12)
        log.textColor = .secondaryLabelColor
        log.translatesAutoresizingMaskIntoConstraints = false

        let host = NSView()
        host.addSubview(headline)
        host.addSubview(log)
        NSLayoutConstraint.activate([
            headline.topAnchor.constraint(equalTo: host.topAnchor),
            headline.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            log.topAnchor.constraint(equalTo: headline.bottomAnchor, constant: 12),
            log.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            log.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            log.bottomAnchor.constraint(lessThanOrEqualTo: host.bottomAnchor)
        ])
        return host
    }
}
