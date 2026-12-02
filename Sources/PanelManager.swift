import Cocoa

/// 面板管理器：主图标（默认面板/起始页）+ N 个站点图标。
/// 监听书签钉选变更，动态增删菜单栏图标（对标 MenubarX 多站点多图标）。
final class PanelManager {

    static let shared = PanelManager()
    private init() {}

    private(set) var mainPanel: StatusItemController!
    private var sitePanels: [UUID: StatusItemController] = [:]
    private var observer: NSObjectProtocol?
    private var faviconObserver: NSObjectProtocol?

    func installAll() {
        mainPanel = StatusItemController(site: nil)
        mainPanel.install()

        BookmarkManager.shared.pinnedBookmarks.forEach { addSitePanel($0) }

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
            self?.sitePanels.values.forEach { $0.refreshIcon(ifHost: host) }
        }
    }

    func uninstallAll() {
        mainPanel?.uninstall()
        sitePanels.values.forEach { $0.uninstallAndClose() }
        sitePanels.removeAll()
        [observer, faviconObserver].forEach { token in
            if let token { NotificationCenter.default.removeObserver(token) }
        }
        observer = nil
        faviconObserver = nil
    }

    private func syncPinned() {
        let pinnedIDs = Set(BookmarkManager.shared.pinnedBookmarks.map { $0.id })

        for (id, panel) in sitePanels where !pinnedIDs.contains(id) {
            panel.uninstallAndClose()
            sitePanels.removeValue(forKey: id)
        }
        for bookmark in BookmarkManager.shared.pinnedBookmarks
        where sitePanels[bookmark.id] == nil {
            addSitePanel(bookmark)
        }
        sitePanels.values.forEach { $0.refreshIcon() }
    }

    func applyPanelSize() {
        ([mainPanel] + Array(sitePanels.values)).forEach {
            $0.updatePanelSize(Preferences.panelWidth, Preferences.panelHeight)
        }
    }

    func applyHoverPreference() {
        mainPanel.applyHoverPreference()
        sitePanels.values.forEach { $0.applyHoverPreference() }
    }

    private func addSitePanel(_ bookmark: Bookmark) {
        let panel = StatusItemController(site: bookmark)
        panel.install()
        sitePanels[bookmark.id] = panel
    }
}
