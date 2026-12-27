import Cocoa

/// 面板管理器：主图标 + 固定站点图标 + 独立临时标签会话。
/// 固定站点由书签驱动；临时会话只在本次运行存在，不参与书签同步。
final class PanelManager {

    static let shared = PanelManager()
    private init() {}

    private(set) var mainPanel: StatusItemController!
    private var sitePanels: [UUID: StatusItemController] = [:]
    private var temporaryPanels: [UUID: StatusItemController] = [:]
    private var lastSyncedPinnedBookmarks: [Bookmark] = []
    private var observer: NSObjectProtocol?
    private var faviconObserver: NSObjectProtocol?
    private var preferencesImportObserver: NSObjectProtocol?

    private var allPanels: [StatusItemController] {
        var panels: [StatusItemController] = []
        if let mainPanel { panels.append(mainPanel) }
        panels.append(contentsOf: sitePanels.values)
        panels.append(contentsOf: temporaryPanels.values)
        return panels
    }

    /// 当前 key 窗口对应的浏览器（v0.17.17「显示」菜单转发用）；无面板持有 key 窗口时回退主面板。
    var activeBrowser: BrowserViewController? {
        if let keyWindow = NSApp.keyWindow {
            for panel in allPanels where panel.browser?.view.window === keyWindow {
                return panel.browser
            }
        }
        return mainPanel?.browser
    }

    func notificationSource(for webView: AnyObject) -> (panelID: String, tabID: UUID?)? {
        for panel in allPanels {
            if let source = panel.notificationSource(for: webView) {
                return source
            }
        }
        return nil
    }

    @discardableResult
    func presentNotificationPanel(identifier: String, tabID: UUID?) -> Bool {
        guard let panel = allPanels.first(where: { $0.notificationPanelID == identifier }) else {
            return false
        }
        panel.presentFromNotification(tabID: tabID)
        return true
    }

    func installAll() {
        mainPanel = StatusItemController(site: nil)
        prepareNewTabHandler(mainPanel)
        mainPanel.install()

        let pinned = BookmarkManager.shared.pinnedBookmarks
        pinned.forEach { addSitePanel($0) }
        lastSyncedPinnedBookmarks = pinned

        observer = NotificationCenter.default.addObserver(
            forName: .pinbarBookmarksChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.syncPinned()
        }

        // favicon 抓取完成 → 刷新对应站点图标（蓝图 W4）
        faviconObserver = NotificationCenter.default.addObserver(
            forName: .pinbarFaviconLoaded, object: nil, queue: .main
        ) { [weak self] note in
            guard let host = note.object as? String else { return }
            self?.allPanels.forEach { $0.refreshIcon(ifHost: host) }
        }

        preferencesImportObserver = NotificationCenter.default.addObserver(
            forName: .pinbarPreferencesDidImport, object: nil, queue: .main
        ) { [weak self] _ in
            self?.applyPanelSize()
            self?.applyHoverPreference()
        }
    }

    func uninstallAll() {
        mainPanel?.uninstall()
        sitePanels.values.forEach { $0.uninstallAndClose() }
        sitePanels.removeAll()
        temporaryPanels.values.forEach { $0.uninstallAndClose() }
        temporaryPanels.removeAll()
        [observer, faviconObserver, preferencesImportObserver].forEach { token in
            if let token { NotificationCenter.default.removeObserver(token) }
        }
        observer = nil
        faviconObserver = nil
        preferencesImportObserver = nil
    }

    private func syncPinned() {
        let pinned = BookmarkManager.shared.pinnedBookmarks
        let pinnedIDs = Set(pinned.map { $0.id })
        let previousPinned = lastSyncedPinnedBookmarks
        let shouldRefreshIcons = previousPinned != pinned
        guard shouldRefreshIcons || pinnedIDs != Set(sitePanels.keys) else { return }
        lastSyncedPinnedBookmarks = pinned

        for (id, panel) in sitePanels where !pinnedIDs.contains(id) {
            panel.uninstallAndClose()
            sitePanels.removeValue(forKey: id)
        }
        for bookmark in BookmarkManager.shared.pinnedBookmarks
        where sitePanels[bookmark.id] == nil {
            addSitePanel(bookmark)
        }
        sitePanels.values.forEach { $0.refreshIcon() }
        temporaryPanels.values.forEach { $0.refreshIcon() }
    }

    func applyPanelSize() {
        allPanels.forEach {
            $0.updatePanelSize(Preferences.panelWidth, Preferences.panelHeight)
        }
    }

    func applyHoverPreference() {
        allPanels.forEach { $0.applyHoverPreference() }
    }

    func performSiteHotkey(id: UUID) {
        if let panel = sitePanels[id] {
            panel.toggleMainPanelFromHotKey()
            return
        }
        guard let bookmark = BookmarkManager.shared.bookmarks.first(where: { $0.id == id }) else {
            return
        }
        addSitePanel(bookmark)
        sitePanels[id]?.presentAfterCreation()
    }

    func openTemporaryPanel(url: String) {
        let id = UUID()
        let panel = StatusItemController(temporaryID: id, initialURL: url)
        prepareNewTabHandler(panel)
        panel.closeTemporaryHandler = { [weak self] id in
            self?.closeTemporaryPanel(id: id)
        }
        temporaryPanels[id] = panel
        panel.install()
        panel.presentAfterCreation()
    }

    func closeTemporaryPanel(id: UUID) {
        guard let panel = temporaryPanels.removeValue(forKey: id) else { return }
        panel.uninstallAndClose()
    }

    private func prepareNewTabHandler(_ panel: StatusItemController) {
        panel.newTabHandler = { [weak self] url in
            self?.openTemporaryPanel(url: url)
        }
    }

    private func addSitePanel(_ bookmark: Bookmark) {
        let panel = StatusItemController(site: bookmark)
        prepareNewTabHandler(panel)
        panel.install()
        sitePanels[bookmark.id] = panel
    }
}
