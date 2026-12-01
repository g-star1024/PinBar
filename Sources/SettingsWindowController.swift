import Cocoa
import ServiceManagement
import WebKit

extension Notification.Name {
    static let pinbarOpenSettings = Notification.Name("pinbar.openSettings")
    static let pinbarWebConfigChanged = Notification.Name("pinbar.webConfigChanged")
}

/// 设置窗口 —— 1:1 对标 MenubarX 设置中心：
/// 顶部图标工具栏（通用/功能/Pro/关于/新鲜事）+ 窗口标题跟随当前分栏
final class SettingsWindowController: NSWindowController {

    static let shared = SettingsWindowController()

    // 通用
    let loginSwitch = NSSwitch()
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
    // 高级
    let locationSwitch = NSSwitch()
    let autoClearSwitch = NSSwitch()
    let autoDestroySwitch = NSSwitch()
    let darkModeSwitch = NSSwitch()

    private var paneCache: [String: NSView] = [:]
    private var tabButtons = Array<(id: String, view: TabButtonView)>()
    private var contentArea: NSView!
    private var titleLabel: NSTextField!
    /// 控件接线只做一次（通用/功能两个 pane 都会调 wireSwitches）
    var switchesWired = false

    private static let tabs: [(id: String, title: String, symbol: String, fallback: String)] = [
        ("general", "pane.general", "gearshape", "gearshape"),
        ("features", "pane.features", "square.grid.2x2", "square.grid.2x2"),
        ("pro", "pane.pro", "crown", "star"),
        ("about", "pane.about", "xmark", "info.circle"),
        ("news", "pane.news", "sparkles", "sparkles")
    ]

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 440),
                              styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        buildChrome()
        selectTab("general")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showSettings(pane: String = "general") {
        syncState()
        selectTab(pane)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - 顶部图标工具栏

    private func buildChrome() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 440))

        titleLabel = NSTextField(labelWithString: "")
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.alignment = .center
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(titleLabel)

        let tabBar = NSStackView()
        tabBar.orientation = .horizontal
        tabBar.spacing = 6
        tabBar.alignment = .top
        tabBar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(tabBar)

        for def in Self.tabs {
            let button = TabButtonView(title: L(def.title), symbol: def.symbol,
                                       fallback: def.fallback)
            button.onTap = { [weak self] in self?.selectTab(def.id) }
            tabBar.addArrangedSubview(button)
            tabButtons.append((def.id, button))
        }

        let separator = NSView()
        separator.wantsLayer = true
        separator.layer?.backgroundColor = NSColor.separatorColor.cgColor
        separator.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(separator)

        contentArea = NSView()
        contentArea.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(contentArea)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            titleLabel.centerXAnchor.constraint(equalTo: container.centerXAnchor),

            tabBar.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 10),
            tabBar.centerXAnchor.constraint(equalTo: container.centerXAnchor),

            separator.topAnchor.constraint(equalTo: tabBar.bottomAnchor, constant: 10),
            separator.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),

            contentArea.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 16),
            contentArea.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 36),
            contentArea.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -36),
            contentArea.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -18)
        ])

        window?.contentView = container
    }

    private func selectTab(_ id: String) {
        for (tid, view) in tabButtons {
            view.setSelected(tid == id)
        }
        if let def = Self.tabs.first(where: { $0.id == id }) {
            window?.title = L(def.title)
            titleLabel.stringValue = L(def.title)
        }
        let pane = cachedPane(id)
        contentArea.subviews.forEach { $0.removeFromSuperview() }
        pane.translatesAutoresizingMaskIntoConstraints = false
        contentArea.addSubview(pane)
        NSLayoutConstraint.activate([
            pane.topAnchor.constraint(equalTo: contentArea.topAnchor),
            pane.leadingAnchor.constraint(equalTo: contentArea.leadingAnchor),
            pane.trailingAnchor.constraint(equalTo: contentArea.trailingAnchor)
        ])
    }

    private func cachedPane(_ id: String) -> NSView {
        if let cached = paneCache[id] { return cached }
        let view: NSView
        switch id {
        case "general": view = buildGeneralPane()
        case "features": view = buildFeaturesPane()
        case "pro": view = buildProPane()
        case "about": view = buildAboutPane()
        case "news": view = buildNewsPane()
        default: view = NSView()
        }
        paneCache[id] = view
        return view
    }

    // MARK: - 状态同步 & 动作

    func syncState() {
        sessionStateSync()
    }

    private func sessionStateSync() {
        hoverSwitch.state = Preferences.bool(.hoverToOpen) ? .on : .off
        iconRoundedSwitch.state = Preferences.bool(.iconRounded) ? .on : .off
        newTabExternalSwitch.state = Preferences.bool(.openNewTabInBrowser) ? .on : .off
        bookmarksNewTabSwitch.state = Preferences.bool(.openBookmarksInNewTab) ? .on : .off
        adblockSwitch.state = AdBlocker.shared.isEnabled ? .on : .off
        inspectorSwitch.state = Preferences.bool(.allowInspector) ? .on : .off
        locationSwitch.state = Preferences.bool(.locationOverride) ? .on : .off
        autoClearSwitch.state = Preferences.bool(.autoClearCache) ? .on : .off
        autoDestroySwitch.state = Preferences.bool(.autoDestroy) ? .on : .off
        darkModeSwitch.state = Preferences.bool(.darkMode) ? .on : .off
        homeField.stringValue = Preferences.homeURL

        searchPopup.selectItem(withTitle: searchEngineTitle())
        uaPopup.selectItem(at: uaIndex())
        sizePopup.selectItem(at: sizeIndex())
        if #available(macOS 13.0, *) {
            loginSwitch.isEnabled = true
            loginSwitch.state = SMAppService.mainApp.status == .enabled ? .on : .off
        } else {
            loginSwitch.isEnabled = false
        }
    }

    private func searchEngineTitle() -> String {
        switch Preferences.string(.quickSearchEngine) {
        case "bing": return "Bing"
        case "duckduckgo": return "DuckDuckGo"
        case "baidu": return "百度"
        default: return "Google"
        }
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
        return 1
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
        case hoverSwitch: Preferences.set(on, for: .hoverToOpen)
        case iconRoundedSwitch: Preferences.set(on, for: .iconRounded)
        case newTabExternalSwitch: Preferences.set(on, for: .openNewTabInBrowser)
        case bookmarksNewTabSwitch: Preferences.set(on, for: .openBookmarksInNewTab)
        case adblockSwitch:
            AdBlocker.shared.isEnabled = on
            notifyWebConfig()
        case inspectorSwitch: Preferences.set(on, for: .allowInspector)
        case locationSwitch:
            Preferences.set(on, for: .locationOverride)
            notifyWebConfig()
        case autoClearSwitch: Preferences.set(on, for: .autoClearCache)
        case autoDestroySwitch: Preferences.set(on, for: .autoDestroy)
        case darkModeSwitch:
            Preferences.set(on, for: .darkMode)
            notifyWebConfig()
        case loginSwitch:
            guard #available(macOS 13.0, *) else { return }
            let service = SMAppService.mainApp
            try? (on ? service.register() : service.unregister())
        default: break
        }
    }

    @objc func saveHomeURL() {
        var value = homeField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        if !(value.hasPrefix("http://") || value.hasPrefix("https://")) {
            value = "https://" + value
        }
        Preferences.set(value, for: .homeURL)
    }

    @objc func searchChanged() {
        let engines = ["Google", "Bing", "DuckDuckGo", "百度"]
        Preferences.set(engines[searchPopup.indexOfSelectedItem].lowercased()
            .replacingOccurrences(of: "duckduckgo", with: "duckduckgo"),
            for: .quickSearchEngine)
    }

    @objc func uaChanged() {
        let ua = Self.uaOptions[uaPopup.indexOfSelectedItem].1
        Preferences.set(ua, for: .customUserAgent)
        Preferences.set(DevicePresets.id(forUserAgent: ua), for: .devicePreset)
        notifyWebConfig()
    }

    @objc func sizeChanged() {
        let option = Self.sizeOptions[sizePopup.indexOfSelectedItem]
        Preferences.panelWidth = option.1
        Preferences.panelHeight = option.2
    }

    @objc func openScriptsFolder() {
        NSWorkspace.shared.open(ScriptManager.folderURL)
    }

    /// 打开用户脚本编辑器（v2）
    @objc func openScriptEditor() {
        ScriptEditorWindowController.shared.showEditor()
    }

    /// 配置导出（本站设置 + 脚本 + 白名单）
    @objc func exportConfig() {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "PinBar-config.json"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url,
                  let data = ConfigTransfer.exportData() else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// 配置导入
    @objc func importConfig() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url,
                  let data = try? Data(contentsOf: url) else { return }
            _ = ConfigTransfer.importData(data)
            NotificationCenter.default.post(name: .pinbarWebConfigChanged, object: nil)
        }
    }

    @objc func checkForUpdates() {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = L("settings.up_to_date")
        alert.informativeText = "v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1")"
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
            let store = WKWebsiteDataStore.default()
            store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                             modifiedSince: .distantPast) { }
        }
    }

    @objc func clearCacheOnly() {
        WKWebsiteDataStore.default().removeData(
            ofTypes: [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache],
            modifiedSince: .distantPast) { }
    }
}

// MARK: - 顶部竖排图标 Tab 按钮

final class TabButtonView: NSControl {
    var onTap: (() -> Void)?
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var selected = false

    init(title: String, symbol: String, fallback: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8

        icon.image = NSImage(systemSymbolName: symbol,
                             accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: fallback, accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor

        label.stringValue = title
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.alignment = .center

        let column = NSStackView(views: [icon, label])
        column.orientation = .vertical
        column.spacing = 3
        column.alignment = .centerX
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 62),
            heightAnchor.constraint(equalToConstant: 52),
            column.centerXAnchor.constraint(equalTo: centerXAnchor),
            column.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setSelected(_ selected: Bool) {
        self.selected = selected
        layer?.backgroundColor = selected
            ? NSColor.quaternaryLabelColor.cgColor
            : NSColor.clear.cgColor
        icon.contentTintColor = selected ? .controlAccentColor : .secondaryLabelColor
        label.textColor = selected ? .controlAccentColor : .secondaryLabelColor
    }

    override func mouseDown(with event: NSEvent) {
        onTap?()
    }
}
