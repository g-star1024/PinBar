import Cocoa

/// 脚本管理弹层：展示当前页 URL 规则命中的脚本，并可停用/启用库脚本。
/// 列表数据由 ScriptOverlayListModel 纯逻辑构建，视图层只负责渲染与开关转发。
final class ScriptOverlayViewController: NSViewController {
    /// 由 BVC 注入，返回当前 WebView 的 URL（WebView 重建后仍可拿到新实例）。
    var currentURLProvider: (() -> URL?)?

    private let backgroundView = NSVisualEffectView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let closeButton = NSButton()
    private let searchField = NSSearchField()
    private let statsLabel = NSTextField(labelWithString: "")
    private let emptyLabel = NSTextField(labelWithString: "")
    private let scrollView = NSScrollView()
    private let listContainer = NSView()
    private let rowHeight: CGFloat = 52

    private var model = ScriptOverlayListModel(entries: [])
    private var rowViews: [UUID: ScriptOverlayRowView] = [:]
    private var configObserver: NSObjectProtocol?

    private let cardWidth: CGFloat = 320
    private let cardHeight: CGFloat = 440

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: cardWidth, height: cardHeight))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        lockCardWidth()
        setupBackground()
        setupHeader()
        setupSearch()
        setupStats()
        setupList()
        setupEmptyState()
        observeConfigChanges()
    }

    /// NSPopover 会按 Auto Layout 拟合尺寸拉伸内容视图，长脚本名的
    /// intrinsic size 可把弹窗撑到近屏幕宽。用 required 宽度锁强制 fitting
    /// 宽度收敛到卡片宽，内部长文案由 label 截断承载，只允许纵向滚动。
    private func lockCardWidth() {
        let widthConstraint = view.widthAnchor.constraint(equalToConstant: cardWidth)
        widthConstraint.priority = .required
        widthConstraint.isActive = true
        view.setContentHuggingPriority(.required, for: .horizontal)
        view.setContentCompressionResistancePriority(.required, for: .horizontal)
        preferredContentSize = NSSize(width: cardWidth, height: cardHeight)
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        // popover 首次定宽后 clipView 才有正确宽度，补一次行布局。
        view.layoutSubtreeIfNeeded()
        if !model.entries.isEmpty { rebuildRows() }
    }

    private func setupBackground() {
        backgroundView.material = Glass.popover
        backgroundView.blendingMode = .behindWindow
        backgroundView.state = .active
        backgroundView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(backgroundView)
        NSLayoutConstraint.activate([
            backgroundView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backgroundView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            backgroundView.topAnchor.constraint(equalTo: view.topAnchor),
            backgroundView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func setupHeader() {
        titleLabel.stringValue = L("script.overlay.title")
        titleLabel.font = Typography.subhead()
        titleLabel.textColor = .labelColor

        closeButton.bezelStyle = .rounded
        closeButton.title = ""
        closeButton.image = NSImage(named: NSImage.stopProgressTemplateName)
        closeButton.isBordered = false
        closeButton.target = self
        closeButton.action = #selector(closeSelf)
        closeButton.toolTip = L("script.overlay.close")

        let header = NSStackView(views: [titleLabel, closeButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Spacing.m),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Spacing.s),
            header.topAnchor.constraint(equalTo: view.topAnchor, constant: Spacing.s),
            closeButton.widthAnchor.constraint(equalToConstant: 20),
            closeButton.heightAnchor.constraint(equalToConstant: 20)
        ])
    }

    private func setupSearch() {
        searchField.placeholderString = L("script.overlay.search.placeholder")
        searchField.font = Typography.body()
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(searchField)
        NSLayoutConstraint.activate([
            searchField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Spacing.m),
            searchField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Spacing.m),
            searchField.topAnchor.constraint(equalTo: view.topAnchor, constant: 40),
            searchField.heightAnchor.constraint(equalToConstant: 26)
        ])
    }

    private func setupStats() {
        statsLabel.font = Typography.caption()
        statsLabel.textColor = .secondaryLabelColor
        statsLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statsLabel)
        NSLayoutConstraint.activate([
            statsLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Spacing.m),
            statsLabel.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: Spacing.s)
        ])
    }

    private func setupList() {
        // documentView 使用手动 frame 布局，避免 NSScrollView 文档视图上
        // 多重 Auto Layout 约束冲突导致的运行时崩溃。
        listContainer.autoresizingMask = .width
        listContainer.translatesAutoresizingMaskIntoConstraints = true

        scrollView.documentView = listContainer
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Spacing.xs),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Spacing.xs),
            scrollView.topAnchor.constraint(equalTo: statsLabel.bottomAnchor, constant: Spacing.xs),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -Spacing.s)
        ])
    }

    private func setupEmptyState() {
        emptyLabel.stringValue = L("script.overlay.empty")
        emptyLabel.font = Typography.body()
        emptyLabel.textColor = .tertiaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.85)
        ])
    }

    private func observeConfigChanges() {
        configObserver = NotificationCenter.default.addObserver(
            forName: ScriptStore.configChangedNotification,
            object: nil, queue: .main) { [weak self] _ in
                // 启停脚本会触发 WebView 重建；弹层存活期间用新数据刷新自身。
                self?.reload()
            }
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
    }

    /// 每次弹层展示或配置变化时重建模型并重排行。
    func reload() {
        let url = currentURLProvider?()
        let toggleableIDs = Set(ScriptStore.shared.scripts.map(\.id))
        let allScripts = ScriptStore.shared.scriptsForInjection
        model = ScriptOverlayListModel.build(
            from: allScripts, url: url, toggleableIDs: toggleableIDs)
        statsLabel.stringValue = L("script.overlay.stats",
                                   model.runningCount, model.totalCount)
        rebuildRows()
    }

    private func rebuildRows() {
        listContainer.subviews.forEach { $0.removeFromSuperview() }
        rowViews.removeAll(keepingCapacity: true)

        let visible = model.applyingSearch(searchField.stringValue)
        emptyLabel.isHidden = !visible.isEmpty
        scrollView.isHidden = visible.isEmpty

        let width = scrollView.contentView.bounds.width
        for (index, entry) in visible.enumerated() {
            let row = ScriptOverlayRowView(entry: entry)
            row.autoresizingMask = .width
            row.frame = NSRect(x: 0,
                               y: CGFloat(index) * rowHeight,
                               width: width,
                               height: rowHeight)
            row.onToggle = { [weak self] enabled in
                self?.handleToggle(entryID: entry.id, enabled: enabled)
            }
            listContainer.addSubview(row)
            rowViews[entry.id] = row
        }
        let contentHeight = CGFloat(visible.count) * rowHeight
        listContainer.frame = NSRect(x: 0, y: 0, width: max(width, cardWidth - 16), height: contentHeight)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // 窗口宽度变化或首次布局时，让行跟随 clipView 宽度并保持 documentView 高度。
        let width = scrollView.contentView.bounds.width
        guard width > 0 else { return }
        for (index, row) in listContainer.subviews.enumerated() {
            row.frame = NSRect(x: 0, y: CGFloat(index) * rowHeight,
                               width: width, height: rowHeight)
        }
        listContainer.frame.size.width = width
    }

    private func handleToggle(entryID: UUID, enabled: Bool) {
        // 仅库脚本可持久化；setEnabled 会 post 通知触发 WebView 重建与自动刷新。
        ScriptStore.shared.setEnabled(enabled, for: [entryID])
        if let index = model.entries.firstIndex(where: { $0.id == entryID }) {
            let updated = ScriptOverlayEntry(
                id: model.entries[index].id,
                name: model.entries[index].name,
                detail: model.entries[index].detail,
                source: model.entries[index].source,
                enabled: enabled,
                canToggle: model.entries[index].canToggle)
            var entries = model.entries
            entries[index] = updated
            model = ScriptOverlayListModel(entries: entries)
            statsLabel.stringValue = L("script.overlay.stats",
                                       model.runningCount, model.totalCount)
        }
    }

    @objc private func closeSelf() {
        view.window?.performClose(nil)
    }
}

extension ScriptOverlayViewController: NSSearchFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        rebuildRows()
    }
}
