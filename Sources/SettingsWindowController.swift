import Cocoa
import ServiceManagement
import WebKit

extension Notification.Name {
    static let pinbarOpenSettings = Notification.Name("pinbar.openSettings")
    static let pinbarWebConfigChanged = Notification.Name("pinbar.webConfigChanged")
}

/// 设置窗口：左侧分类列表 + 右侧滚动内容，窗口标题跟随当前分栏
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

    private var paneCache: [String: NSView] = [:]
    private var sidebarButtons = Array<(id: String, view: SidebarRowView)>()
    private var contentScroll: NSScrollView!
    private var contentHost: NSView!
    /// 控件接线只做一次（通用/功能两个 pane 都会调 wireSwitches）
    var switchesWired = false
    private var themeObserver: NSObjectProtocol?

    /// v0.3.1 重构：左侧分类列表 + 右侧滚动内容（macOS 原生 System Settings 风格）
    private static let tabs: [(id: String, title: String, symbol: String, fallback: String)] = [
        ("general", "pane.general", "gearshape", "gearshape"),
        ("appearance", "pane.appearance", "paintbrush", "paintbrush"),
        ("privacy", "pane.privacy", "shield", "shield"),
        ("features", "pane.features", "square.grid.2x2", "square.grid.2x2"),
        ("pro", "pane.pro", "crown", "star"),
        ("about", "pane.about", "info.circle", "info.circle"),
        ("news", "pane.news", "sparkles", "sparkles")
    ]

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 540),
                              styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 720, height: 480)
        super.init(window: window)
        buildChrome()
        selectTab("general")
        themeObserver = NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.sidebarButtons.forEach { $0.view.applyTheme() }
        }
    }

    deinit {
        if let themeObserver {
            NotificationCenter.default.removeObserver(themeObserver)
        }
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

    // MARK: - 左侧列表 + 右侧滚动内容

    private func buildChrome() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 780, height: 540))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        // 左侧 sidebar 使用系统材质，自动适配深浅色，避免半透明灰色叠成重底
        let sidebar = NSVisualEffectView()
        sidebar.material = .sidebar
        sidebar.blendingMode = .behindWindow
        sidebar.state = .active
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(sidebar)

        let sidebarStack = NSStackView()
        sidebarStack.orientation = .vertical
        sidebarStack.spacing = 2
        sidebarStack.alignment = .leading
        sidebarStack.edgeInsets = NSEdgeInsets(top: 14, left: 10, bottom: 10, right: 10)
        sidebarStack.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(sidebarStack)

        for def in Self.tabs {
            let row = SidebarRowView(title: L(def.title), symbol: def.symbol,
                                     fallback: def.fallback)
            row.onTap = { [weak self] in self?.selectTab(def.id) }
            sidebarStack.addArrangedSubview(row)
            sidebarButtons.append((def.id, row))
        }

        let separator = NSView()
        separator.wantsLayer = true
        separator.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.28).cgColor
        separator.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(separator)

        // 右侧滚动内容：分组卡片多时垂直滚动，彻底解决溢出裁切
        contentScroll = NSScrollView()
        contentScroll.drawsBackground = false
        contentScroll.hasVerticalScroller = true
        contentScroll.verticalScroller?.controlSize = .small
        contentScroll.borderType = .noBorder
        contentScroll.autohidesScrollers = true
        contentScroll.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(contentScroll)

        contentHost = FlippedContentView()
        contentHost.translatesAutoresizingMaskIntoConstraints = false
        contentScroll.documentView = contentHost

        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: 780),
            container.heightAnchor.constraint(equalToConstant: 540),
            sidebar.topAnchor.constraint(equalTo: container.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            sidebar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 176),

            sidebarStack.topAnchor.constraint(equalTo: sidebar.topAnchor),
            sidebarStack.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            sidebarStack.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),

            separator.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            separator.widthAnchor.constraint(equalToConstant: 1),
            separator.topAnchor.constraint(equalTo: container.topAnchor),
            separator.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            contentScroll.topAnchor.constraint(equalTo: container.topAnchor),
            contentScroll.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 1),
            contentScroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            contentScroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            contentHost.widthAnchor.constraint(equalTo: contentScroll.contentView.widthAnchor),
            contentHost.heightAnchor.constraint(greaterThanOrEqualTo: contentScroll.contentView.heightAnchor)
        ])

        window?.contentView = container
    }

    private func selectTab(_ id: String) {
        for (tid, view) in sidebarButtons {
            view.setSelected(tid == id)
        }
        if let def = Self.tabs.first(where: { $0.id == id }) {
            window?.title = L(def.title)
        }
        let pane = cachedPane(id)
        contentHost.subviews.forEach { $0.removeFromSuperview() }
        pane.translatesAutoresizingMaskIntoConstraints = false
        contentHost.addSubview(pane)
        NSLayoutConstraint.activate([
            pane.topAnchor.constraint(equalTo: contentHost.topAnchor, constant: 18),
            pane.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor, constant: 24),
            pane.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor, constant: -24),
            pane.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor, constant: -18)
        ])
        // FlippedContentView 以左上角为原点，切换分栏后回到顶部
        contentScroll.contentView.scroll(to: .zero)
        contentScroll.reflectScrolledClipView(contentScroll.contentView)
    }

    private func cachedPane(_ id: String) -> NSView {
        if let cached = paneCache[id] { return cached }
        let view: NSView
        switch id {
        case "general": view = buildGeneralPane()
        case "appearance": view = buildAppearancePane()
        case "privacy": view = buildPrivacyPane()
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
        // v0.3.0
        privacySwitch.state = Preferences.privacyProtectionEnabled ? .on : .off
        antiTrackingSwitch.state = Preferences.antiTrackingEnabled ? .on : .off
        mobileOptSwitch.state = Preferences.mobileOptimizeEnabled ? .on : .off
        themePopup.selectItem(at: max(0, ThemeManager.themes.firstIndex {
            $0.id == (Preferences.string(.themeID) ?? "indigo")
        } ?? 0))
        let proxy = ProxySettings.current
        proxyTypePopup.selectItem(at: proxy.type == "socks5" ? 1 : 0)
        proxyHostField.stringValue = proxy.host
        proxyPortField.stringValue = proxy.port > 0 ? String(proxy.port) : ""
        homeField.stringValue = Preferences.homeURL
        homeBackgroundPopup.selectItem(at: homeBackgroundIndex())
        homeColorWell.color = Self.homeBackgroundColor()
        updateHomeBackgroundControls()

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
        case hoverSwitch:
            Preferences.set(on, for: .hoverToOpen)
            PanelManager.shared.applyHoverPreference()
        case iconRoundedSwitch:
            Preferences.set(on, for: .iconRounded)
            NotificationCenter.default.post(name: .pinbarBookmarksChanged, object: nil)
        case newTabExternalSwitch: Preferences.set(on, for: .openNewTabInBrowser)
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
        case loginSwitch:
            Preferences.set(on, for: .restoreLastSession)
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
        let engines = ["google", "bing", "duckduckgo", "baidu"]
        guard engines.indices.contains(searchPopup.indexOfSelectedItem) else { return }
        Preferences.set(engines[searchPopup.indexOfSelectedItem], for: .quickSearchEngine)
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
        PanelManager.shared.applyPanelSize()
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
    }

    @objc func applyProxy() {
        let config = ProxySettings.Config(
            enabled: true,
            type: proxyTypePopup.indexOfSelectedItem == 1 ? "socks5" : "http",
            host: proxyHostField.stringValue.trimmingCharacters(in: .whitespaces),
            port: Int(proxyPortField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0)
        // 再次点击 = 关闭自定义代理，恢复跟随系统代理
        if Preferences.bool(.proxyEnabled) {
            var off = config
            off.enabled = false
            if let err = ProxySettings.apply(off) {
                proxyStatusField.stringValue = err
            } else {
                proxyStatusField.stringValue = L("proxy.status_off")
            }
            return
        }
        if let err = ProxySettings.apply(config) {
            proxyStatusField.stringValue = err
        } else {
            proxyStatusField.stringValue = L("proxy.status_on")
        }
    }

    @objc func openScriptsFolder() {
        NSWorkspace.shared.open(ScriptManager.folderURL)
    }

    /// 打开用户脚本编辑器（v2）
    @objc func openScriptEditor() {
        ScriptEditorWindowController.shared.showEditor()
    }

    func homeBackgroundIndex() -> Int {
        switch Preferences.homeBackgroundMode {
        case "color": return 1
        case "image": return 2
        default: return 0
        }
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
    }

    private func notifyHomeBackgroundChanged() {
        NotificationCenter.default.post(name: .pinbarBookmarksChanged, object: nil)
    }

    @objc func homeBackgroundChanged() {
        let modes = ["system", "color", "image"]
        guard modes.indices.contains(homeBackgroundPopup.indexOfSelectedItem) else { return }
        Preferences.homeBackgroundMode = modes[homeBackgroundPopup.indexOfSelectedItem]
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
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self, weak window] response in
            guard response == .OK, let url = panel.url, let self, let window else { return }
            do {
                let manager = FileManager.default
                let directory = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true)
                    .appendingPathComponent("PinBar", isDirectory: true)
                try manager.createDirectory(at: directory, withIntermediateDirectories: true)
                let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension
                let destination = directory.appendingPathComponent("HomeBackground.\(ext)")
                if manager.fileExists(atPath: destination.path) {
                    try manager.removeItem(at: destination)
                }
                try manager.copyItem(at: url, to: destination)
                Preferences.homeBackgroundImagePath = destination.path
                Preferences.homeBackgroundMode = "image"
                self.homeBackgroundPopup.selectItem(at: 2)
                self.updateHomeBackgroundControls()
                self.notifyHomeBackgroundChanged()
            } catch {
                self.presentMessage(error.localizedDescription, in: window)
            }
        }
    }

    @objc func clearHomeBackgroundImage() {
        if let path = Preferences.homeBackgroundImagePath {
            try? FileManager.default.removeItem(atPath: path)
        }
        Preferences.homeBackgroundImagePath = nil
        Preferences.homeBackgroundMode = "system"
        homeBackgroundPopup.selectItem(at: 0)
        updateHomeBackgroundControls()
        notifyHomeBackgroundChanged()
    }

    /// 配置导出（本站设置 + 脚本 + 白名单）
    @objc func exportConfig() {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "PinBar-config.json"
        panel.beginSheetModal(for: window) { [weak self, weak window] response in
            guard response == .OK, let url = panel.url, let window else { return }
            do {
                guard let data = ConfigTransfer.exportData() else {
                    self?.presentMessage(L("settings.config_export_failed"), in: window)
                    return
                }
                try data.write(to: url, options: .atomic)
                self?.presentMessage(L("settings.config_exported"), in: window)
            } catch {
                self?.presentMessage(error.localizedDescription, in: window)
            }
        }
    }

    /// 配置导入
    @objc func importConfig() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.beginSheetModal(for: window) { [weak self, weak window] response in
            guard response == .OK, let url = panel.url, let window else { return }
            do {
                let data = try Data(contentsOf: url)
                guard ConfigTransfer.importData(data) else {
                    self?.presentMessage(L("settings.config_import_failed"), in: window)
                    return
                }
                self?.presentMessage(L("settings.config_imported"), in: window)
            } catch {
                self?.presentMessage(error.localizedDescription, in: window)
            }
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

private final class FlippedContentView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - 左侧列表行（图标 + 文案，选中 accent 胶囊）

final class SidebarRowView: NSControl {
    var onTap: (() -> Void)?
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var selected = false

    init(title: String, symbol: String, fallback: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous

        icon.image = NSImage(systemSymbolName: symbol,
                             accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: fallback, accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 17).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 17).isActive = true

        label.stringValue = title
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)

        addSubview(icon)
        addSubview(label)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 156),
            heightAnchor.constraint(equalToConstant: 34),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 9),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setSelected(_ selected: Bool) {
        self.selected = selected
        applyTheme()
    }

    /// 主题切换后重绘选中态
    func applyTheme() {
        layer?.backgroundColor = selected
            ? ThemeManager.accent.withAlphaComponent(0.16).cgColor
            : NSColor.clear.cgColor
        icon.contentTintColor = selected ? ThemeManager.accent : .secondaryLabelColor
        label.textColor = selected ? ThemeManager.accent : .labelColor
        label.font = selected ? .systemFont(ofSize: 13, weight: .medium) : .systemFont(ofSize: 13)
    }

    override func mouseDown(with event: NSEvent) {
        onTap?()
    }
}
