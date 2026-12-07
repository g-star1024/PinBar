import Cocoa

/// 外部 App / URI Scheme 授权。按“来源站点 + 协议”持久化允许记录；
/// 拒绝仅对本次生效，避免网页通过反复拒绝形成难以理解的黑名单。
final class ExternalAppPolicy {
    static let shared = ExternalAppPolicy()
    static let permissionsChanged = Notification.Name("pinbarExternalAppPermissionsChanged")

    struct Rule: Codable, Equatable {
        let site: String
        let scheme: String
    }

    static let storageKeyForBackup = "externalAppAuthorizations"
    private let storageKey = ExternalAppPolicy.storageKeyForBackup
    private let defaults: UserDefaults
    private(set) var rules: [Rule] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
        NotificationCenter.default.addObserver(
            forName: .pinbarPreferencesDidImport, object: nil, queue: .main
        ) { [weak self] _ in
            self?.load()
            NotificationCenter.default.post(name: Self.permissionsChanged, object: nil)
        }
    }

    func isExternalScheme(_ scheme: String?) -> Bool {
        guard let scheme = scheme?.lowercased(), !scheme.isEmpty else { return false }
        let handledInternally: Set<String> = [
            "http", "https", "about", "blob", "data", "file", "javascript"
        ]
        return !handledInternally.contains(scheme)
    }

    func isAllowed(site: String?, scheme: String?) -> Bool {
        guard let site = Self.normalizedSite(site), let scheme = normalizedScheme(scheme) else {
            return false
        }
        return rules.contains { $0.site == site && $0.scheme == scheme }
    }

    /// 已授权直接回调；否则显示原生确认框。completion 始终在主线程执行。
    func requestPermission(url: URL, sourceSite: String?,
                           completion: @escaping (Bool) -> Void) {
        let scheme = normalizedScheme(url.scheme) ?? "unknown"
        let site = Self.normalizedSite(sourceSite)
        if isAllowed(site: site, scheme: scheme) {
            completion(true)
            return
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("external.open_title", scheme)
        alert.informativeText = L("external.open_message", site ?? L("external.unknown_site"),
                                  url.absoluteString)
        alert.addButton(withTitle: L("external.allow_once"))
        alert.addButton(withTitle: L("external.always_allow_site"))
        alert.addButton(withTitle: L("external.deny"))
        let response = alert.runModal()

        switch response {
        case .alertFirstButtonReturn:
            completion(true)
        case .alertSecondButtonReturn:
            if let site {
                allow(site: site, scheme: scheme)
            }
            completion(true)
        default:
            completion(false)
        }
    }

    func allow(site: String, scheme: String) {
        guard let site = Self.normalizedSite(site), let scheme = normalizedScheme(scheme) else { return }
        let rule = Rule(site: site, scheme: scheme)
        guard !rules.contains(rule) else { return }
        rules.append(rule)
        save()
    }

    func revoke(_ rule: Rule) {
        rules.removeAll { $0 == rule }
        save()
    }

    func revokeAll() {
        rules.removeAll()
        save()
    }

    static func normalizedSite(_ site: String?) -> String? {
        guard let site = site?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !site.isEmpty else { return nil }
        return site.hasPrefix("www.") ? String(site.dropFirst(4)) : site
    }

    private func normalizedScheme(_ scheme: String?) -> String? {
        guard let scheme = scheme?.lowercased(), !scheme.isEmpty else { return nil }
        return scheme
    }

    private func load() {
        rules = []
        guard let data = defaults.data(forKey: storageKey) else { return }
        let decoded: [Rule]
        do {
            decoded = try JSONDecoder().decode([Rule].self, from: data)
        } catch {
            return
        }
        var uniqueRules: [Rule] = []
        for rule in decoded where !uniqueRules.contains(rule) {
            uniqueRules.append(rule)
        }
        rules = uniqueRules.sorted { lhs, rhs in
            if lhs.site == rhs.site { return lhs.scheme < rhs.scheme }
            return lhs.site < rhs.site
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(rules) {
            defaults.set(data, forKey: storageKey)
        }
        NotificationCenter.default.post(name: Self.permissionsChanged, object: nil)
    }
}

/// 设置页中的授权管理：查看站点与协议/权限、撤销单条或全部。
final class ExternalAppAuthorizationWindowController: NSWindowController,
                                                       NSTableViewDataSource,
                                                       NSTableViewDelegate {
    static let shared = ExternalAppAuthorizationWindowController()

    private enum Row {
        case externalApp(ExternalAppPolicy.Rule)
        case website(WebsitePermissionRule)

        var site: String {
            switch self {
            case .externalApp(let rule): return rule.site
            case .website(let rule): return rule.site
            }
        }

        var permission: String {
            switch self {
            case .externalApp(let rule): return rule.scheme
            case .website(let rule): return rule.kind.displayName
            }
        }
    }

    private let tableView = NSTableView()
    private var rows: [Row] = []

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 400),
                              styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = L("external.manager_title")
        window.center()
        window.isReleasedWhenClosed = false
        super.init(window: window)
        buildUI()
        let reload: (Notification) -> Void = { [weak self] _ in self?.reload() }
        NotificationCenter.default.addObserver(
            forName: ExternalAppPolicy.permissionsChanged, object: nil, queue: .main,
            using: reload)
        NotificationCenter.default.addObserver(
            forName: WebsitePermissionPolicy.permissionsChanged, object: nil, queue: .main,
            using: reload)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        reload()
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        tableView.usesAutomaticRowHeights = false
        tableView.rowHeight = 28
        tableView.dataSource = self
        tableView.delegate = self
        let siteColumn = NSTableColumn(identifier: .init("site"))
        siteColumn.title = L("external.site")
        siteColumn.width = 330
        let kindColumn = NSTableColumn(identifier: .init("kind"))
        kindColumn.title = L("external.permission")
        kindColumn.width = 170
        tableView.addTableColumn(siteColumn)
        tableView.addTableColumn(kindColumn)
        scroll.documentView = tableView

        let note = NSTextField(wrappingLabelWithString: L("website_permission.manager_note"))
        note.font = .systemFont(ofSize: 10.5)
        note.textColor = .secondaryLabelColor
        note.translatesAutoresizingMaskIntoConstraints = false
        note.maximumNumberOfLines = 2

        let removeButton = NSButton(title: L("external.revoke_selected"),
                                    target: self, action: #selector(removeSelected))
        let removeAllButton = NSButton(title: L("external.revoke_all"),
                                       target: self, action: #selector(removeAll))
        let closeButton = NSButton(title: L("external.close"),
                                   target: self, action: #selector(closeWindow))
        let footer = NSStackView(views: [removeButton, removeAllButton, closeButton])
        footer.orientation = .horizontal
        footer.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(scroll)
        content.addSubview(note)
        content.addSubview(footer)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            note.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10),
            note.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            note.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            footer.topAnchor.constraint(equalTo: note.bottomAnchor, constant: 10),
            footer.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: 16),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16)
        ])
    }

    private func reload() {
        rows = ExternalAppPolicy.shared.rules.map(Row.externalApp)
        rows.append(contentsOf: WebsitePermissionPolicy.shared.rules.map(Row.website))
        rows.sort { $0.site == $1.site ? $0.permission < $1.permission : $0.site < $1.site }
        tableView.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?,
                   row: Int) -> NSView? {
        let identifier = tableColumn?.identifier.rawValue ?? "site"
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: identifier == "site"
                                ? rows[row].site : rows[row].permission)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingTail
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    @objc private func removeSelected() {
        let row = tableView.selectedRow
        guard row >= 0 && row < rows.count else { return }
        switch rows[row] {
        case .externalApp(let rule): ExternalAppPolicy.shared.revoke(rule)
        case .website(let rule): WebsitePermissionPolicy.shared.revoke(rule)
        }
    }

    @objc private func removeAll() {
        guard !rows.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = L("external.revoke_all_confirm_title")
        alert.informativeText = L("external.revoke_all_confirm_message")
        alert.addButton(withTitle: L("external.revoke_all"))
        alert.addButton(withTitle: L("external.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        ExternalAppPolicy.shared.revokeAll()
        WebsitePermissionPolicy.shared.revokeAll()
    }

    @objc private func closeWindow() { close() }
}

extension SettingsWindowController {
    @objc func manageExternalAppPermissions() {
        ExternalAppAuthorizationWindowController.shared.show()
    }
}
