import Cocoa

/// 完整本地备份。只包含用户主动选择的配置类别；
/// 不包含 Cookie、网站存储、代理密码、下载临时数据或脚本 GM 存储。
extension Notification.Name {
    static let pinbarTabSessionDidImport = Notification.Name("pinbar.tabSessionDidImport")
    static let pinbarPreferencesDidImport = Notification.Name("pinbar.preferencesDidImport")
}

enum BackupManager {
    private static let tabsKey = "pinbar.tabs.v1"
    private static let tabIndexKey = "pinbar.tabIndex"
    static let pendingTabImportKey = "pinbar.tabSession.importPending"
    private(set) static var lastImportWarnings: [String] = []

    /// 覆盖恢复可能修改的 defaults 键。全局空间选择、窗口 frame 和侧栏状态不在其中。
    static var restoreAffectedDefaultsKeys: Set<String> {
        preferenceKeyWhitelist.union([
            tabsKey, tabIndexKey, pendingTabImportKey,
            "pinbar.bookmarks.v1", "pinbar.bookmarks.seeded.v1",
            "pinbar.siteOverrides", "pinbar.adBlockWhitelist"
        ])
    }

    /// 只导出/导入真正的应用偏好；书签、标签会话、站点覆盖、广告白名单、
    /// 脚本授权和窗口状态等键由各自类别或模块管理。代理密码属于敏感信息，不在此列。
    static let preferenceKeyWhitelist: Set<String> = [
        "pinbar.homeURL",
        "pinbar.pinned",
        "pinbar.userAgent",
        "pinbar.restoreLastSession",
        "pinbar.webOpacity",
        "pinbar.zoomLevel",
        "pinbar.adBlockEnabled",
        "pinbar.locationOverride",
        "pinbar.location.siteOverrides.v1", "pinbar.location.default.v1",
        "pinbar.panelWidth",
        "pinbar.panelHeight",
        "pinbar.hoverToOpen",
        "pinbar.darkMode",
        "pinbar.autoClearCache",
        "pinbar.clearCacheOnQuit",
        "pinbar.periodicCacheCleanupDays",
        "pinbar.autoDestroy",
        "pinbar.hideURLBar",
        "pinbar.permissionCamera",
        "pinbar.permissionMic",
        "pinbar.quickSearchEngine",
        "pinbar.openNewTabInPanel",
        "pinbar.openNewTabInBrowser",
        "pinbar.openBookmarksInNewTab",
        "pinbar.iconRounded",
        "pinbar.allowInspector",
        "pinbar.devicePreset",
        "pinbar.themeID",
        "pinbar.homeBackgroundMode",
        "pinbar.homeBackgroundColor",
        "pinbar.homeBackgroundImagePath",
        "pinbar.homeBackgroundOpacity",
        "pinbar.homeBackgroundBlur",
        "pinbar.homeWallpaperID",
        "pinbar.privacyProtection",
        "pinbar.antiTracking",
        "pinbar.mobileOptimize",
        "pinbar.proxyEnabled",
        "pinbar.proxyType",
        "pinbar.proxyHost",
        "pinbar.proxyPort",
        "pinbar.proxyUser",
        "pinbar.aiFloatingButton",
        "pinbar.aiFloatingPosition.x",
        "pinbar.aiFloatingPosition.y",
        "pinbar.scriptToolbarButton",
        // 没有独立备份类别的用户设置。
        "pinbar.shortcut.global.v1",
        "pinbar.shortcut.sites.v1",
        ExternalAppPolicy.storageKeyForBackup,
        "pinbar.websitePermissionRules.v1",
        "pinbar.gm.allowedConnectHosts.v1"
    ]

    enum Category: String, CaseIterable {
        case bookmarks
        case scripts
        case siteOverrides
        case preferences
        case tabSessions

        var titleKey: String {
            switch self {
            case .bookmarks: return "backup.category.bookmarks"
            case .scripts: return "backup.category.scripts"
            case .siteOverrides: return "backup.category.sites"
            case .preferences: return "backup.category.preferences"
            case .tabSessions: return "backup.category.sessions"
            }
        }
    }

    struct TabSession: Codable {
        var tabs: [TabInfo]
        var activeIndex: Int
    }

    private struct Payload: Codable {
        var format: String = "PinBarBackup"
        var version: Int = 2
        var exportedAt: Date = Date()
        var appVersion: String? = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        var categories: [String]
        var bookmarks: [Bookmark]?
        var scripts: [UserScript]?
        var siteOverrides: [String: SiteOverride]?
        var adWhitelist: [String]?
        var adblockEnhancements: Data?
        var preferences: Data?
        var tabSession: TabSession?
    }

    private struct LegacyPayload: Codable {
        var siteOverrides: Data
        var scripts: [UserScript]
        var whitelist: [String]
    }

    static func exportData(categories: Set<Category>) throws -> Data {
        var payload = Payload(categories: categories.map(\.rawValue))
        if categories.contains(.bookmarks) {
            payload.bookmarks = BookmarkManager.shared.bookmarks
        }
        if categories.contains(.scripts) {
            payload.scripts = ScriptStore.shared.scripts
        }
        if categories.contains(.siteOverrides) {
            payload.siteOverrides = SiteOverrides.all
            payload.adWhitelist = AdBlocker.shared.whitelistedHosts
            payload.adblockEnhancements = try AdblockSubscriptionStore.shared.exportBackupData()
        }
        if categories.contains(.preferences) {
            payload.preferences = try exportPreferences()
        }
        if categories.contains(.tabSessions),
           let data = SpaceContext.defaults.data(forKey: tabsKey),
           let tabs = try? JSONDecoder().decode([TabInfo].self, from: data) {
            let index = SpaceContext.defaults.integer(forKey: tabIndexKey)
            payload.tabSession = TabSession(tabs: tabs, activeIndex: index)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(payload)
    }

    /// 导入所选类别。replace=true 时，所选类别用备份替换；否则按 ID 合并。
    @discardableResult
    static func importData(_ data: Data, categories: Set<Category>,
                           replace: Bool) -> Bool {
        lastImportWarnings = []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let payload = try? decoder.decode(Payload.self, from: data),
           payload.format == "PinBarBackup" {
            return importModern(payload, categories: categories, replace: replace)
        }
        if let legacy = try? JSONDecoder().decode(LegacyPayload.self, from: data) {
            return importLegacy(legacy, categories: categories)
        }
        return false
    }

    /// 在执行任何写入前验证核心备份结构及可解码的偏好/标签数据。
    /// 返回 false 时调用方不得开始覆盖当前空间。
    static func canImportDataForRestore(_ data: Data) -> Bool {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let payload = try? decoder.decode(Payload.self, from: data),
           payload.format == "PinBarBackup" {
            if let preferences = payload.preferences {
                let plist = try? PropertyListSerialization.propertyList(
                    from: preferences, options: [], format: nil
                )
                if (plist as? [String: Any]) == nil { return false }
            }
            if let session = payload.tabSession {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                guard (try? encoder.encode(session.tabs)) != nil,
                      session.activeIndex >= 0 else { return false }
            }
            return true
        }
        return (try? decoder.decode(LegacyPayload.self, from: data)) != nil
    }

    private static func importModern(_ payload: Payload, categories: Set<Category>,
                                     replace: Bool) -> Bool {
        if categories.contains(.bookmarks), let bookmarks = payload.bookmarks {
            if replace {
                BookmarkManager.shared.replaceForBackup(bookmarks)
            } else {
                let existing = BookmarkManager.shared.bookmarks
                var merged = existing
                for bookmark in bookmarks where !merged.contains(where: { $0.id == bookmark.id }) {
                    merged.append(bookmark)
                }
                BookmarkManager.shared.replaceForBackup(merged)
            }
        }

        if categories.contains(.scripts), let scripts = payload.scripts {
            if replace {
                ScriptStore.shared.replaceScripts(scripts)
            } else {
                var existing = ScriptStore.shared.scripts
                for script in scripts where !existing.contains(where: { $0.id == script.id }) {
                    existing.append(script)
                }
                ScriptStore.shared.replaceScripts(existing)
            }
        }

        if categories.contains(.siteOverrides) {
            if let overrides = payload.siteOverrides {
                if replace {
                    SiteOverrides.replaceAll(overrides)
                } else {
                    SiteOverrides.merge(overrides)
                }
            }
            if let whitelist = payload.adWhitelist {
                let key = "pinbar.adBlockWhitelist"
                let hosts = replace ? whitelist : Array(Set(
                    SpaceContext.defaults.stringArray(forKey: key) ?? []).union(whitelist)).sorted()
                SpaceContext.defaults.set(hosts, forKey: key)
            }
            if let adblockData = payload.adblockEnhancements {
                do {
                    try AdblockSubscriptionStore.shared.importBackupData(adblockData, replace: replace)
                } catch {
                    NSLog("PinBar adblock backup import failed: \(error.localizedDescription)")
                    lastImportWarnings.append(L("backup.warning.adblock", error.localizedDescription))
                }
            }
        }

        var didImportPreferences = false
        if categories.contains(.preferences) {
            if let data = payload.preferences {
                if !importPreferences(data, replace: replace) {
                    lastImportWarnings.append(L("backup.warning.preferences"))
                }
            } else {
                lastImportWarnings.append(L("backup.warning.preferences.missing"))
            }
            didImportPreferences = true
        }

        var didImportTabSession = false
        if categories.contains(.tabSessions), let session = payload.tabSession {
            if replace {
                writeTabSession(session.tabs, activeIndex: session.activeIndex)
            } else {
                mergeTabSession(session)
            }
            didImportTabSession = true
        }

        NotificationCenter.default.post(name: .pinbarWebConfigChanged, object: nil)
        NotificationCenter.default.post(name: .pinbarThemeChanged, object: nil)
        if didImportPreferences {
            NotificationCenter.default.post(name: .pinbarPreferencesDidImport, object: nil)
        }
        if didImportTabSession {
            // 当前 BrowserViewController 必须用合并后的内存标签重新加载，
            // 否则后续 saveTabs() 会用旧标签覆盖刚写入的会话。
            NotificationCenter.default.post(name: .pinbarTabSessionDidImport, object: nil)
        }
        return true
    }

    private static func importLegacy(_ payload: LegacyPayload, categories: Set<Category>) -> Bool {
        if categories.contains(.siteOverrides) {
            _ = SiteOverrides.importPayload(payload.siteOverrides)
            let merged = Set(AdBlocker.shared.whitelistedHosts).union(payload.whitelist).sorted()
            SpaceContext.defaults.set(merged, forKey: "pinbar.adBlockWhitelist")
        }
        if categories.contains(.scripts) {
            var existing = ScriptStore.shared.scripts
            for script in payload.scripts where !existing.contains(where: { $0.id == script.id }) {
                existing.append(script)
            }
            ScriptStore.shared.replaceScripts(existing)
        }
        return true
    }

    // MARK: - Preferences

    static func exportPreferences() throws -> Data {
        let all = SpaceContext.defaults.dictionaryRepresentation()
        var filtered: [String: Any] = [:]
        for key in preferenceKeyWhitelist {
            guard let value = all[key] else { continue }
            filtered[key] = value
        }
        return try PropertyListSerialization.data(fromPropertyList: filtered,
                                                  format: .binary, options: 0)
    }

    @discardableResult
    private static func importPreferences(_ data: Data, replace: Bool) -> Bool {
        var format: PropertyListSerialization.PropertyListFormat = .binary
        guard let values = try? PropertyListSerialization.propertyList(
            from: data, options: [], format: &format) as? [String: Any] else { return false }
        let defaults = SpaceContext.defaults
        if replace {
            // 只清理偏好白名单内的旧值；书签、标签、站点覆盖等键不在集合中。
            for key in preferenceKeyWhitelist {
                defaults.removeObject(forKey: key)
            }
        }
        // 旧“交给外部浏览器”开关与新“独立面板”开关语义相反。
        // 合并导入只带旧键时，必须移走当前新键，Preferences 才会按旧键反值读取。
        let newTabKey = "pinbar.openNewTabInPanel"
        let legacyBrowserKey = "pinbar.openNewTabInBrowser"
        if !replace, values[newTabKey] == nil, values[legacyBrowserKey] != nil {
            defaults.removeObject(forKey: newTabKey)
        }
        for (key, value) in values where preferenceKeyWhitelist.contains(key) {
            defaults.set(value, forKey: key)
        }
        return true
    }

    // MARK: - Tab sessions

    private static func mergeTabSession(_ session: TabSession) {
        let defaults = SpaceContext.defaults
        let existingTabs: [TabInfo]
        if let data = defaults.data(forKey: tabsKey),
           let tabs = try? JSONDecoder().decode([TabInfo].self, from: data) {
            existingTabs = tabs
        } else {
            existingTabs = []
        }

        var merged = existingTabs
        var seenURLs = Set(existingTabs.compactMap { tabURLIdentity($0.url) })
        var usedIDs = Set(existingTabs.map(\.id))

        for var tab in session.tabs {
            if let identity = tabURLIdentity(tab.url) {
                guard !seenURLs.contains(identity) else { continue }
                seenURLs.insert(identity)
            }
            if usedIDs.contains(tab.id) {
                tab.id = UUID()
            }
            usedIDs.insert(tab.id)
            merged.append(tab)
        }

        let activeIndex: Int
        if existingTabs.isEmpty, !session.tabs.isEmpty {
            let sourceIndex = min(max(session.activeIndex, 0), session.tabs.count - 1)
            let activeURL = tabURLIdentity(session.tabs[sourceIndex].url)
            activeIndex = activeURL.flatMap { url in
                merged.firstIndex { tabURLIdentity($0.url) == url }
            } ?? 0
        } else {
            let oldIndex = defaults.integer(forKey: tabIndexKey)
            activeIndex = merged.isEmpty ? 0 : min(max(oldIndex, 0), merged.count - 1)
        }
        writeTabSession(merged, activeIndex: activeIndex)
    }

    private static func writeTabSession(_ tabs: [TabInfo], activeIndex: Int) {
        guard let data = try? JSONEncoder().encode(tabs) else { return }
        let index = tabs.isEmpty ? 0 : min(max(activeIndex, 0), tabs.count - 1)
        SpaceContext.defaults.set(data, forKey: tabsKey)
        SpaceContext.defaults.set(index, forKey: tabIndexKey)
        SpaceContext.defaults.set(true, forKey: pendingTabImportKey)
    }

    private static func tabURLIdentity(_ url: String) -> String? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

enum BackupManagerUI {
    static func presentExport() {
        guard let selection = chooseCategories(title: L("backup.export_title"),
                                               message: L("backup.export_message"),
                                               showReplace: false) else { return }
        do {
            let data = try BackupManager.exportData(categories: selection.categories)
            let panel = NSSavePanel()
            panel.allowedFileTypes = ["json"]
            panel.nameFieldStringValue = "PinBar-Backup-\(Self.dateStamp()).json"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try data.write(to: url, options: .atomic)
            showInfo(L("backup.export_done"), L("backup.export_done_message", url.path))
        } catch {
            showError(error)
        }
    }

    static func presentImport(data: Data) {
        guard let selection = chooseCategories(title: L("backup.import_title"),
                                               message: L("backup.import_message"),
                                               showReplace: true) else { return }
        guard BackupManager.importData(data, categories: selection.categories,
                                       replace: selection.replace) else {
            showInfo(L("backup.import_failed"), L("backup.import_failed_message"))
            return
        }
        if BackupManager.lastImportWarnings.isEmpty {
            showInfo(L("backup.import_done"), L("backup.import_done_message"))
        } else {
            showInfo(L("backup.import_partial_title"),
                     L("backup.import_partial_message",
                       BackupManager.lastImportWarnings.joined(separator: "\n\n")))
        }
    }

    private static func chooseCategories(title: String, message: String,
                                          showReplace: Bool) -> (categories: Set<BackupManager.Category>, replace: Bool)? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: L("backup.continue"))
        alert.addButton(withTitle: L("external.cancel"))

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        let checkboxes = BackupManager.Category.allCases.map { category -> (BackupManager.Category, NSButton) in
            let button = NSButton(checkboxWithTitle: L(category.titleKey), target: nil, action: nil)
            button.state = .off
            stack.addArrangedSubview(button)
            return (category, button)
        }
        let replaceButton = NSButton(checkboxWithTitle: L("backup.replace_selected"),
                                     target: nil, action: nil)
        replaceButton.state = .off
        if showReplace {
            stack.addArrangedSubview(replaceButton)
        }
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320,
                                             height: showReplace ? 190 : 160))
        stack.frame = container.bounds
        stack.autoresizingMask = [.width, .height]
        container.addSubview(stack)
        alert.accessoryView = container

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let selected = Set(checkboxes.compactMap { category, button in
            button.state == .on ? category : nil
        })
        guard !selected.isEmpty else { return nil }
        return (selected, showReplace && replaceButton.state == .on)
    }

    private static func dateStamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmm"
        return formatter.string(from: Date())
    }

    private static func showError(_ error: Error) {
        showInfo(L("backup.error"), error.localizedDescription)
    }

    private static func showInfo(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: L("external.close"))
        alert.runModal()
    }
}
