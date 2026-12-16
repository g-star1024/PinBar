import Cocoa

/// 外部 App / URI Scheme 授权。新的“始终允许”按协议全局生效；
/// 旧版本保存的“来源站点 + 协议”规则继续有效。拒绝仅对本次生效。
final class ExternalAppPolicy {
    static let shared = ExternalAppPolicy()
    static let permissionsChanged = Notification.Name("pinbarExternalAppPermissionsChanged")
    static let allSites = "*"

    struct Rule: Codable, Equatable {
        let site: String
        let scheme: String
    }

    static let storageKeyForBackup = "externalAppAuthorizations"
    private let storageKey = ExternalAppPolicy.storageKeyForBackup
    private let defaults: UserDefaults
    private(set) var rules: [Rule] = []

    init(defaults: UserDefaults = SpaceContext.defaults) {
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
        guard let scheme = normalizedScheme(scheme) else { return false }
        if rules.contains(where: { $0.site == Self.allSites && $0.scheme == scheme }) {
            return true
        }
        guard let site = Self.normalizedSite(site) else { return false }
        return rules.contains { $0.site == site && $0.scheme == scheme }
    }

    /// 已授权直接回调；否则显示居中确认框。completion 始终在主线程执行。
    func requestPermission(url: URL, sourceSite: String?,
                           presentingWindow: NSWindow? = nil,
                           presentingView: NSView? = nil,
                           completion: @escaping (Bool) -> Void) {
        if Self.isWebURL(url) {
            NSWorkspace.shared.open(url)
            completion(true)
            return
        }
        let scheme = normalizedScheme(url.scheme) ?? "unknown"
        let site = Self.normalizedSite(sourceSite)
        if isAllowed(site: site, scheme: scheme) {
            completion(true)
            return
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("external.open_title", scheme)
        alert.informativeText = L("external.open_message", site ?? L("external.unknown_site"),
                                  url.absoluteString)
        alert.addButton(withTitle: L("external.allow_once"))
        alert.addButton(withTitle: L("external.always_allow"))
        alert.addButton(withTitle: L("external.deny"))
        presentAlert(alert, for: presentingWindow, in: presentingView) { response in
            switch response {
            case .alertFirstButtonReturn:
                completion(true)
            case .alertSecondButtonReturn:
                self.allowAlways(scheme: scheme)
                completion(true)
            default:
                completion(false)
            }
        }
    }

    /// 网页地址交给默认浏览器；自定义协议没有 App 时也显式交给默认浏览器，
    /// 避免 LaunchServices 弹出“选择应用”或含义不清的系统错误。
    func open(url: URL, presentingWindow: NSWindow?, presentingView: NSView? = nil) {
        if Self.isWebURL(url) {
            NSWorkspace.shared.open(url)
            return
        }
        if NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.open(url, configuration: configuration) { [weak self] _, error in
                guard let error else { return }
                self?.openInDefaultBrowser(
                    url,
                    fallbackMessage: L("external.open_error_message", error.localizedDescription),
                    presentingWindow: presentingWindow,
                    presentingView: presentingView
                )
            }
            return
        }
        openInDefaultBrowser(
            url,
            fallbackMessage: L("external.no_handler_message", url.scheme ?? ""),
            presentingWindow: presentingWindow,
            presentingView: presentingView
        )
    }

    private static func isWebURL(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    private func openInDefaultBrowser(_ url: URL, fallbackMessage: String,
                                      presentingWindow: NSWindow?, presentingView: NSView?) {
        let browserURL = NSWorkspace.shared.urlForApplication(
            toOpen: URL(string: "https://pinbar.invalid/")!
        )
        guard let browserURL else {
            DispatchQueue.main.async {
                self.showOpenFailure(message: fallbackMessage,
                                     presentingWindow: presentingWindow,
                                     presentingView: presentingView)
            }
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(
            [url], withApplicationAt: browserURL, configuration: configuration
        ) { [weak self] _, error in
            guard let error else { return }
            DispatchQueue.main.async {
                self?.showOpenFailure(
                    message: L("external.open_error_message", error.localizedDescription),
                    presentingWindow: presentingWindow,
                    presentingView: presentingView
                )
            }
        }
    }

    private func showOpenFailure(message: String,
                                 presentingWindow: NSWindow?,
                                 presentingView: NSView?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("external.open_failed_title")
        alert.informativeText = message
        alert.addButton(withTitle: L("external.close"))
        presentAlert(alert, for: presentingWindow, in: presentingView) { _ in }
    }

    private func presentAlert(_ alert: NSAlert, for window: NSWindow?, in view: NSView?,
                              completion: @escaping (NSApplication.ModalResponse) -> Void) {
        NSApp.activate(ignoringOtherApps: true)
        if let view, view.window != nil {
            PageAlertOverlayView.show(alert: alert, in: view) { index in
                let response = NSApplication.ModalResponse(
                    rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + index)
                completion(response)
            }
            return
        }
        guard let window, window.isVisible else {
            completion(alert.runModal())
            return
        }
        alert.beginSheetModal(for: window, completionHandler: completion)
    }

    func allowAlways(scheme: String) {
        guard let scheme = normalizedScheme(scheme) else { return }
        let rule = Rule(site: Self.allSites, scheme: scheme)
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

/// 覆盖在网页区域内的确认框，避免 NSPopover 的 sheet 出现在窗口顶部或屏幕其他位置。
private final class PageAlertOverlayView: NSView {
    private let choose: (Int) -> Void
    private let card = NSVisualEffectView()
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private var buttons: [NSButton] = []

    private weak var previousFirstResponder: NSResponder?

    static func show(alert: NSAlert, in host: NSView, choose: @escaping (Int) -> Void) {
        let overlay = PageAlertOverlayView(alert: alert, choose: choose)
        overlay.previousFirstResponder = host.window?.firstResponder

        // WKWebView 会遮蔽其子视图的无障碍元素，键盘事件也可能继续交给网页。
        // 覆盖层作为 webView 的兄弟视图添加到父容器，并与网页区域对齐。
        if let container = host.superview {
            overlay.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(overlay, positioned: .above, relativeTo: host)
            NSLayoutConstraint.activate([
                overlay.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                overlay.trailingAnchor.constraint(equalTo: host.trailingAnchor),
                overlay.topAnchor.constraint(equalTo: host.topAnchor),
                overlay.bottomAnchor.constraint(equalTo: host.bottomAnchor)
            ])
        } else {
            overlay.autoresizingMask = [.width, .height]
            overlay.frame = host.bounds
            host.addSubview(overlay)
        }
        overlay.needsLayout = true
        DispatchQueue.main.async { [weak overlay] in
            guard let overlay, overlay.window != nil else { return }
            overlay.window?.makeFirstResponder(overlay.buttons.first)
        }
    }

    override func layout() {
        super.layout()
        let cardWidth = min(400, max(0, bounds.width - 32))
        guard cardWidth > 0 else { return }

        // 全部使用明确 frame，避免固定宽度或 stack view 的固有宽度反向影响
        // WKWebView / NSPopover，也保证窄面板中标题、URL 和按钮不会溢出卡片。
        let titleWidth = max(0, cardWidth - 78)
        title.preferredMaxLayoutWidth = titleWidth
        let titleFit = title.sizeThatFits(NSSize(width: titleWidth, height: 44))
        let titleHeight = min(40, ceil(titleFit.height))
        let headerHeight = max(28, titleHeight)

        let messageWidth = max(0, cardWidth - 40)
        message.preferredMaxLayoutWidth = messageWidth
        let messageFit = message.sizeThatFits(
            NSSize(width: messageWidth, height: max(0, bounds.height - 160)))
        let messageHeight = ceil(messageFit.height)

        let buttonHeight: CGFloat = 28
        let buttonSpacing: CGFloat = 8
        let buttonWidths = buttons.map { button -> CGFloat in
            // 与共享胶囊的左右 14pt 留白保持一致。
            let textWidth = button.sizeThatFits(
                NSSize(width: 1000, height: buttonHeight)).width
            return ceil(max(button.fittingSize.width, textWidth + 28))
        }
        let horizontalButtonsWidth = buttonWidths.reduce(0, +)
            + CGFloat(max(0, buttons.count - 1)) * buttonSpacing
        let useHorizontalButtons = horizontalButtonsWidth <= cardWidth - 36
        let buttonsHeight = useHorizontalButtons
            ? buttonHeight
            : CGFloat(buttons.count) * buttonHeight
                + CGFloat(max(0, buttons.count - 1)) * buttonSpacing

        let cardHeight = 20 + headerHeight + 12 + messageHeight + 18
            + buttonsHeight + 18
        card.frame = NSRect(
            x: floor((bounds.width - cardWidth) / 2),
            y: floor((bounds.height - cardHeight) / 2),
            width: cardWidth,
            height: cardHeight
        )

        let headerTop = cardHeight - 20
        icon.frame = NSRect(x: 20, y: headerTop - 28, width: 28, height: 28)
        title.frame = NSRect(
            x: 58,
            y: headerTop - (headerHeight + titleHeight) / 2,
            width: titleWidth,
            height: titleHeight
        )

        let messageTop = headerTop - headerHeight - 12
        message.frame = NSRect(
            x: 20, y: messageTop - messageHeight,
            width: messageWidth, height: messageHeight
        )

        let buttonsTop = messageTop - messageHeight - 18
        if useHorizontalButtons {
            var x = cardWidth - 18 - horizontalButtonsWidth
            for (index, button) in buttons.enumerated() {
                let width = buttonWidths[index]
                button.frame = NSRect(x: x, y: buttonsTop - buttonHeight,
                                      width: width, height: buttonHeight)
                x += width + buttonSpacing
            }
        } else {
            for (index, button) in buttons.enumerated() {
                let y = buttonsTop - buttonHeight
                    - CGFloat(index) * (buttonHeight + buttonSpacing)
                button.frame = NSRect(x: 18, y: y,
                                      width: cardWidth - 36, height: buttonHeight)
            }
        }
    }

    private init(alert: NSAlert, choose: @escaping (Int) -> Void) {
        self.choose = choose
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.16).cgColor

        card.material = Glass.popover
        card.blendingMode = .withinWindow
        card.state = .active
        card.wantsLayer = true
        card.layer?.cornerRadius = Radius.card
        card.layer?.masksToBounds = true
        card.layer?.borderWidth = 0.5
        card.layer?.borderColor = NSColor.separatorColor.cgColor
        addSubview(card)

        icon.image = NSApp.applicationIconImage
        card.addSubview(icon)

        title.stringValue = alert.messageText
        title.font = Typography.subhead()
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 2
        card.addSubview(title)

        message.stringValue = alert.informativeText
        message.font = Typography.body()
        message.textColor = .secondaryLabelColor
        message.maximumNumberOfLines = 12
        message.lineBreakMode = .byCharWrapping
        card.addSubview(message)

        buttons = alert.buttons.enumerated().map { index, source -> NSButton in
            let button = NSButton(title: source.title, target: nil, action: nil)
            button.tag = index
            button.target = self
            button.action = #selector(buttonClicked(_:))
            button.controlSize = .small
            if index == 0 {
                button.applyPrimaryStyle(font: Typography.body())
                button.keyEquivalent = "\r"
            } else {
                button.applySubtleStyle(font: Typography.body())
            }
            card.addSubview(button)
            return button
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func buttonClicked(_ sender: NSButton) {
        let index = sender.tag
        let window = self.window
        let previousFirstResponder = self.previousFirstResponder
        removeFromSuperview()
        if let previousFirstResponder {
            window?.makeFirstResponder(previousFirstResponder)
        }
        choose(index)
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
            case .externalApp(let rule):
                return rule.site == ExternalAppPolicy.allSites
                    ? L("external.all_sites") : rule.site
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
        note.font = Typography.micro()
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
