import Cocoa
import WebKit

/// 缓存与网站数据清理。WebKit 的公开接口不提供单站点占用字节数，
/// 因此界面只展示站点名称和数据类别，不伪造大小。
final class PrivacyDataManager {
    static let shared = PrivacyDataManager()
    static let sitePermissionsCleared = Notification.Name("pinbarSitePermissionsCleared")

    private var periodicTimer: Timer?
    private var preferencesImportObserver: NSObjectProtocol?
    private let lastPeriodicCleanupKey = "pinbar.lastPeriodicCacheCleanup"

    init() {
        preferencesImportObserver = NotificationCenter.default.addObserver(
            forName: .pinbarPreferencesDidImport, object: nil, queue: .main
        ) { [weak self] _ in
            self?.schedulePeriodicCleanup()
        }
    }

    deinit {
        if let preferencesImportObserver {
            NotificationCenter.default.removeObserver(preferencesImportObserver)
        }
    }

    private static let fileSystemTypes: Set<String> = {
        if #available(macOS 13.0, *) {
            return [WKWebsiteDataTypeFileSystem]
        }
        return []
    }()

    static let cacheTypes: Set<String> = Set<String>([
        WKWebsiteDataTypeDiskCache,
        WKWebsiteDataTypeMemoryCache,
        WKWebsiteDataTypeOfflineWebApplicationCache,
        WKWebsiteDataTypeFetchCache,
        WKWebsiteDataTypeServiceWorkerRegistrations
    ]).union(fileSystemTypes)

    static let cookieTypes: Set<String> = [WKWebsiteDataTypeCookies]

    static let storageTypes: Set<String> = Set<String>([
        WKWebsiteDataTypeLocalStorage,
        WKWebsiteDataTypeSessionStorage,
        WKWebsiteDataTypeIndexedDBDatabases,
        WKWebsiteDataTypeWebSQLDatabases
    ]).union(fileSystemTypes)

    func clearCache(completion: (() -> Void)? = nil) {
        SpaceContext.makeWebsiteDataStore().removeData(ofTypes: Self.cacheTypes,
                                                modifiedSince: .distantPast) {
            DispatchQueue.main.async { completion?() }
        }
    }

    func clearAllWebsiteData(completion: (() -> Void)? = nil) {
        SpaceContext.makeWebsiteDataStore().removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast
        ) {
            DispatchQueue.main.async { completion?() }
        }
    }

    func fetchRecords(completion: @escaping ([WKWebsiteDataRecord]) -> Void) {
        SpaceContext.makeWebsiteDataStore().fetchDataRecords(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()
        ) { records in
            DispatchQueue.main.async {
                completion(records.sorted { $0.displayName < $1.displayName })
            }
        }
    }

    func remove(records: [WKWebsiteDataRecord], types: Set<String>,
                completion: (() -> Void)? = nil) {
        guard !records.isEmpty else {
            completion?()
            return
        }
        SpaceContext.makeWebsiteDataStore().removeData(ofTypes: types, for: records) {
            DispatchQueue.main.async { completion?() }
        }
    }

    func clearSite(_ host: String, types: Set<String>,
                   includeExternalPermissions: Bool = true,
                   completion: (() -> Void)? = nil) {
        fetchRecords { [weak self] records in
            let matched = records.filter { record in
                Self.host(host, matchesSite: record.displayName)
            }
            self?.remove(records: matched, types: types) {
                if includeExternalPermissions {
                    for rule in ExternalAppPolicy.shared.rules
                    where Self.host(host, matchesSite: rule.site) {
                        ExternalAppPolicy.shared.revoke(rule)
                    }
                    NotificationCenter.default.post(name: Self.sitePermissionsCleared,
                                                    object: nil, userInfo: ["host": host])
                }
                completion?()
            }
        }
    }

    /// 按完整 host 边界匹配，避免 `example.com` 误匹配 `evil-example.com`。
    /// 同时兼容 WebKit 将 `www.example.com` 归并为 `example.com` 记录的情况。
    private static func host(_ host: String, matchesSite site: String) -> Bool {
        let hostValue = normalizedHost(host)
        let siteValue = normalizedHost(site)
        guard !hostValue.isEmpty, !siteValue.isEmpty else { return false }
        return hostValue == siteValue
            || hostValue.hasSuffix("." + siteValue)
            || siteValue.hasSuffix("." + hostValue)
    }

    private static func normalizedHost(_ host: String) -> String {
        var value = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("www.") {
            value.removeFirst(4)
        }
        return value
    }

    // MARK: - 定期清理

    func schedulePeriodicCleanup() {
        periodicTimer?.invalidate()
        let days = Preferences.integer(.periodicCacheCleanupDays)
        guard days > 0 else { return }
        let check = { [weak self] in
            guard let self else { return }
            let last = SpaceContext.defaults.double(forKey: self.lastPeriodicCleanupKey)
            let due = last == 0 || Date().timeIntervalSince1970 - last >= TimeInterval(days * 86_400)
            guard due else { return }
            self.clearCache {
                SpaceContext.defaults.set(Date().timeIntervalSince1970,
                                          forKey: self.lastPeriodicCleanupKey)
            }
        }
        check()
        periodicTimer = Timer.scheduledTimer(withTimeInterval: 3_600, repeats: true) { _ in
            check()
        }
    }
}

final class WebsiteDataWindowController: NSWindowController, NSTableViewDataSource,
                                          NSTableViewDelegate {
    static let shared = WebsiteDataWindowController()

    private let tableView = NSTableView()
    private let typePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let statusLabel = NSTextField(labelWithString: "")
    private var records: [WKWebsiteDataRecord] = []

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 420),
                              styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = L("site_data.title")
        window.center()
        window.isReleasedWhenClosed = false
        super.init(window: window)
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        refresh()
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let column = NSTableColumn(identifier: .init("site"))
        column.title = L("site_data.site")
        column.width = 300
        let typesColumn = NSTableColumn(identifier: .init("types"))
        typesColumn.title = L("site_data.data_types")
        typesColumn.width = 240
        tableView.addTableColumn(column)
        tableView.addTableColumn(typesColumn)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 28
        scroll.documentView = tableView

        typePopup.addItems(withTitles: [
            L("site_data.types.all"), L("site_data.types.cache"),
            L("site_data.types.cookies"), L("site_data.types.storage")
        ])
        let refreshButton = NSButton(title: L("site_data.refresh"), target: self,
                                     action: #selector(refresh))
        let clearButton = NSButton(title: L("site_data.clear_selected"), target: self,
                                   action: #selector(clearSelected))
        let closeButton = NSButton(title: L("external.close"), target: self,
                                   action: #selector(closeWindow))
        statusLabel.font = Typography.caption()
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = L("site_data.size_unavailable")

        let bottom = NSStackView(views: [typePopup, refreshButton, clearButton, closeButton])
        bottom.spacing = 8
        let stack = NSStackView(views: [scroll, statusLabel, bottom])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 240),
            statusLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    @objc private func refresh() {
        statusLabel.stringValue = L("site_data.loading")
        PrivacyDataManager.shared.fetchRecords { [weak self] records in
            self?.records = records
            self?.tableView.reloadData()
            self?.statusLabel.stringValue = L("site_data.count", records.count)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { records.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?,
                   row: Int) -> NSView? {
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: "")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingTail
        if tableColumn?.identifier.rawValue == "site" {
            label.stringValue = records[row].displayName
        } else {
            label.stringValue = records[row].dataTypes.map(Self.typeName).sorted().joined(separator: ", ")
        }
        label.font = Typography.caption()
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    @objc private func clearSelected() {
        let row = tableView.selectedRow
        guard row >= 0 && row < records.count else { return }
        let record = records[row]
        let alert = NSAlert()
        alert.messageText = L("site_data.clear_confirm_title", record.displayName)
        alert.informativeText = L("site_data.clear_confirm_message")
        alert.addButton(withTitle: L("site_data.clear"))
        alert.addButton(withTitle: L("external.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let types: Set<String>
        switch typePopup.indexOfSelectedItem {
        case 1: types = PrivacyDataManager.cacheTypes
        case 2: types = PrivacyDataManager.cookieTypes
        case 3: types = PrivacyDataManager.storageTypes
        default: types = WKWebsiteDataStore.allWebsiteDataTypes()
        }
        PrivacyDataManager.shared.remove(records: [record], types: types) { [weak self] in
            ExternalAppPolicy.shared.rules.forEach { rule in
                if rule.site == record.displayName || rule.site.hasSuffix("." + record.displayName) {
                    ExternalAppPolicy.shared.revoke(rule)
                }
            }
            NotificationCenter.default.post(name: PrivacyDataManager.sitePermissionsCleared,
                                            object: nil, userInfo: ["host": record.displayName])
            self?.refresh()
        }
    }

    @objc private func closeWindow() { close() }

    private static func typeName(_ type: String) -> String {
        switch type {
        case WKWebsiteDataTypeCookies: return "Cookies"
        case WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache,
             WKWebsiteDataTypeOfflineWebApplicationCache: return L("site_data.type.cache")
        case WKWebsiteDataTypeLocalStorage, WKWebsiteDataTypeSessionStorage:
            return L("site_data.type.local_storage")
        case WKWebsiteDataTypeIndexedDBDatabases, WKWebsiteDataTypeWebSQLDatabases:
            return L("site_data.type.database")
        default: return L("site_data.type.other")
        }
    }
}

extension SettingsWindowController {
    @objc func manageWebsiteData() {
        WebsiteDataWindowController.shared.show()
    }
}
