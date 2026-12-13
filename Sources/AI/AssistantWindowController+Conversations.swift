import Cocoa

// MARK: - 侧栏构建 + 会话列表数据源 / 搜索 / 重命名 / 删除

extension AIAssistantWindowController {

    func buildSidebar() {
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        // 玻璃精修：侧栏用系统侧栏材质，与内容区形成分层
        sidebar.material = Glass.sidebar
        sidebar.blendingMode = .behindWindow
        sidebar.state = .active
        chatPage.addSubview(sidebar)

        sidebarSeparator.dynamicBackgroundColor = .separatorColor
        sidebarSeparator.translatesAutoresizingMaskIntoConstraints = false
        chatPage.addSubview(sidebarSeparator)

        conversationsLabel.font = Typography.emphasized(.bold)
        conversationsLabel.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(conversationsLabel)

        newConversationButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        newConversationButton.title = ""
        newConversationButton.imagePosition = .imageOnly
        newConversationButton.image = newConversationButton.image?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        newConversationButton.toolTip = LT("Assistant", "assistant.conversations.new")
        newConversationButton.target = self
        newConversationButton.action = #selector(newConversationClicked)
        newConversationButton.applyPrimaryStyle(font: .systemFont(ofSize: Typography.emphasized, weight: .semibold))
        newConversationButton.title = ""
        newConversationButton.imagePosition = .imageOnly
        newConversationButton.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(newConversationButton)

        // 删除操作已下沉到每个会话行，底部不再保留孤悬的删除按钮。
        deleteConversationButton.isHidden = true

        searchField.placeholderString = LT("Assistant", "assistant.conversations.search_placeholder")
        searchField.font = Typography.caption()
        searchField.bezelStyle = .roundedBezel
        searchField.focusRingType = .none
        searchField.wantsLayer = true
        searchField.layer?.cornerRadius = 8
        searchField.controlSize = .small
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.target = self
        searchField.action = #selector(searchTextChanged)
        sidebar.addSubview(searchField)

        tableView.style = .plain
        tableView.selectionHighlightStyle = .none
        tableView.headerView = nil
        tableView.rowHeight = 52
        tableView.intercellSpacing = NSSize(width: 0, height: 3)
        tableView.allowsEmptySelection = true
        tableView.backgroundColor = .clear
        tableView.dataSource = self
        tableView.delegate = self
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("conversation"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        let listScroll = NSScrollView()
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.borderType = .noBorder
        listScroll.documentView = tableView
        sidebar.addSubview(listScroll)

        conversationsEmptyLabel.font = .systemFont(ofSize: Typography.body)
        conversationsEmptyLabel.textColor = .secondaryLabelColor
        conversationsEmptyLabel.alignment = .center
        conversationsEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(conversationsEmptyLabel)

        let sidebarFooter = DynamicColorView()
        sidebarFooter.dynamicBackgroundColor = NSColor.labelColor.withDynamicAlphaComponent(0.035)
        sidebarFooter.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(sidebarFooter)
        sidebarModelIcon.configure(title: "AI", key: "model", symbol: "cpu")
        sidebarModelIcon.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(sidebarModelIcon)
        sidebarModelLabel.font = .systemFont(ofSize: Typography.caption, weight: .medium)
        sidebarModelLabel.lineBreakMode = .byTruncatingTail
        sidebarModelLabel.translatesAutoresizingMaskIntoConstraints = false
        sidebarModelKindLabel.font = .systemFont(ofSize: Typography.micro)
        sidebarModelKindLabel.textColor = .tertiaryLabelColor
        sidebarModelKindLabel.lineBreakMode = .byTruncatingTail
        sidebarModelKindLabel.translatesAutoresizingMaskIntoConstraints = false
        let modelStack = NSStackView(views: [sidebarModelLabel, sidebarModelKindLabel])
        modelStack.orientation = .vertical
        modelStack.alignment = .leading
        modelStack.spacing = 1
        modelStack.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(modelStack)

        NSLayoutConstraint.activate([
            sidebar.topAnchor.constraint(equalTo: chatPage.topAnchor),
            sidebar.leadingAnchor.constraint(equalTo: chatPage.leadingAnchor),
            sidebar.bottomAnchor.constraint(equalTo: chatPage.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 240),
            sidebarSeparator.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            sidebarSeparator.topAnchor.constraint(equalTo: sidebar.topAnchor),
            sidebarSeparator.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            sidebarSeparator.widthAnchor.constraint(equalToConstant: 1),

            conversationsLabel.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: Spacing.l),
            conversationsLabel.centerYAnchor.constraint(equalTo: newConversationButton.centerYAnchor),
            newConversationButton.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -Spacing.m),
            newConversationButton.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: Spacing.m),
            newConversationButton.widthAnchor.constraint(equalToConstant: 28),
            newConversationButton.heightAnchor.constraint(equalToConstant: 26),

            searchField.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: Spacing.s),
            searchField.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -Spacing.s),
            searchField.topAnchor.constraint(equalTo: newConversationButton.bottomAnchor, constant: Spacing.s),
            searchField.heightAnchor.constraint(equalToConstant: 26),

            listScroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: Spacing.s),
            listScroll.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 6),
            listScroll.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -6),
            listScroll.bottomAnchor.constraint(equalTo: sidebarFooter.topAnchor),

            sidebarFooter.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            sidebarFooter.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            sidebarFooter.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            sidebarFooter.heightAnchor.constraint(equalToConstant: 49),
            sidebarModelIcon.leadingAnchor.constraint(equalTo: sidebarFooter.leadingAnchor, constant: 12),
            sidebarModelIcon.centerYAnchor.constraint(equalTo: sidebarFooter.centerYAnchor),
            modelStack.leadingAnchor.constraint(equalTo: sidebarModelIcon.trailingAnchor, constant: 8),
            modelStack.trailingAnchor.constraint(lessThanOrEqualTo: sidebarFooter.trailingAnchor, constant: -10),
            modelStack.centerYAnchor.constraint(equalTo: sidebarFooter.centerYAnchor),

            conversationsEmptyLabel.centerXAnchor.constraint(equalTo: sidebar.centerXAnchor),
            conversationsEmptyLabel.topAnchor.constraint(equalTo: listScroll.topAnchor, constant: Spacing.xl),
            conversationsEmptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: sidebar.leadingAnchor, constant: Spacing.l),
            conversationsEmptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: sidebar.trailingAnchor, constant: -Spacing.l)
        ])
    }

    // MARK: NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        displayedSummaries.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < displayedSummaries.count else { return nil }
        let summary = displayedSummaries[row]

        let identifier = ConversationRowView.reuseID
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? ConversationRowView)
            ?? ConversationRowView(frame: .zero)
        cell.configure(summary: summary,
                       row: row,
                       selected: tableView.selectedRow == row,
                       target: self,
                       deleteAction: #selector(deleteRowConversationClicked(_:)))
        return cell
    }

    @objc private func deleteRowConversationClicked(_ sender: NSButton) {
        guard displayedSummaries.indices.contains(sender.tag) else { return }
        beginDeleteConversation(id: displayedSummaries[sender.tag].id)
    }

    private func updateVisibleConversationSelection() {
        for row in 0..<displayedSummaries.count {
            (tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ConversationRowView)?
                .setRowSelected(tableView.selectedRow == row)
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateVisibleConversationSelection()
        guard !isUpdatingTableSelection else { return }
        let row = tableView.selectedRow
        guard row >= 0, row < displayedSummaries.count else { return }
        let id = displayedSummaries[row].id
        guard id != currentConversationID else { return }
        currentConversationID = id
        renderConversation(id: id)
        updateControls()
    }

    /// 右键菜单：重命名 / 删除。
    func tableView(_ tableView: NSTableView, menuForTableColumn column: Int, row: Int) -> NSMenu? {
        guard row >= 0, row < displayedSummaries.count else { return nil }
        let summary = displayedSummaries[row]
        let menu = NSMenu()
        let renameItem = NSMenuItem(title: LT("Assistant", "assistant.conversations.rename"),
                                    action: #selector(renameMenuItemClicked(_:)),
                                    keyEquivalent: "")
        renameItem.target = self
        renameItem.representedObject = summary.id
        menu.addItem(renameItem)
        let deleteItem = NSMenuItem(title: LT("Assistant", "assistant.conversations.delete"),
                                    action: #selector(deleteMenuItemClicked(_:)),
                                    keyEquivalent: "")
        deleteItem.target = self
        deleteItem.representedObject = summary.id
        menu.addItem(deleteItem)
        return menu
    }

    // MARK: 数据加载与搜索

    func loadConversations() {
        summaries = (try? conversationStore.list()) ?? []
        applySearchFilter()

        isUpdatingTableSelection = true
        tableView.reloadData()
        if let current = currentConversationID,
           let row = displayedSummaries.firstIndex(where: { $0.id == current }) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else if displayedSummaries.isEmpty {
            currentConversationID = nil
        } else if let first = displayedSummaries.first,
                  summaries.contains(where: { $0.id == currentConversationID }) == false {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            currentConversationID = first.id
            // 自动选中首个会话时同步渲染消息，否则打开助手后内容区空白。
            renderConversation(id: first.id)
        }
        isUpdatingTableSelection = false

        updateEmptyLabel()
        if currentConversationID == nil {
            renderTranscript(conversation: nil)
        }
        updateControls()
    }

    func updateEmptyLabel() {
        if summaries.isEmpty {
            conversationsEmptyLabel.stringValue = LT("Assistant", "assistant.conversations.empty")
            conversationsEmptyLabel.isHidden = false
        } else if displayedSummaries.isEmpty {
            conversationsEmptyLabel.stringValue = LT("Assistant", "assistant.conversations.search_empty")
            conversationsEmptyLabel.isHidden = false
        } else {
            conversationsEmptyLabel.isHidden = true
        }
    }

    /// 搜索框输入：按标题包含匹配，空串恢复全量。
    @objc func searchTextChanged() {
        applySearchFilter()
        isUpdatingTableSelection = true
        tableView.reloadData()
        isUpdatingTableSelection = false
        if let current = currentConversationID,
           let row = displayedSummaries.firstIndex(where: { $0.id == current }) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        updateEmptyLabel()
    }

    func applySearchFilter() {
        let keyword = searchField.stringValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        filteredSummaries = keyword.isEmpty ? nil :
            summaries.filter { $0.title.lowercased().contains(keyword) }
    }

    @objc func renameMenuItemClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              var conversation = try? conversationStore.load(id: id),
              let window else { return }
        let alert = NSAlert()
        alert.messageText = LT("Assistant", "assistant.conversations.rename_title")
        alert.informativeText = LT("Assistant", "assistant.conversations.rename_message")
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        input.stringValue = conversation.title
        alert.accessoryView = input
        alert.addButton(withTitle: LT("Assistant", "assistant.conversations.rename_confirm"))
        alert.addButton(withTitle: LT("Assistant", "assistant.conversations.rename_cancel"))
        alert.window.initialFirstResponder = input
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            let newTitle = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !newTitle.isEmpty else { return }
            conversation.title = newTitle
            _ = try? self?.conversationStore.save(conversation)
            self?.loadConversations()
        }
    }

    @objc func deleteMenuItemClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        beginDeleteConversation(id: id)
    }

    func renderConversation(id: UUID) {
        let conversation = try? conversationStore.load(id: id)
        renderTranscript(conversation: conversation)
    }
}

/// 会话行：双行标题/时间，accent 淡底选中；删除按钮仅在行内显示。
private final class ConversationRowView: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("ConversationRowView")

    private let rowBackground = SettingsRowBackground()
    private let titleLabel = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")
    private let deleteButton = NSButton()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseID
        titleLabel.font = .systemFont(ofSize: Typography.caption + 0.5, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        timeLabel.font = .systemFont(ofSize: Typography.micro)
        timeLabel.textColor = .tertiaryLabelColor

        deleteButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
        deleteButton.isBordered = false
        deleteButton.bezelStyle = .inline
        deleteButton.contentTintColor = .tertiaryLabelColor
        deleteButton.toolTip = LT("Assistant", "assistant.conversations.delete")
        deleteButton.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [titleLabel, timeLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
        rowBackground.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rowBackground)
        addSubview(stack)
        addSubview(deleteButton)

        NSLayoutConstraint.activate([
            rowBackground.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            rowBackground.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            rowBackground.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            rowBackground.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            stack.leadingAnchor.constraint(equalTo: rowBackground.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: deleteButton.leadingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            timeLabel.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            deleteButton.trailingAnchor.constraint(equalTo: rowBackground.trailingAnchor, constant: -7),
            deleteButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 24),
            deleteButton.heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(summary: ConversationSummary, row: Int, selected: Bool,
                   target: AnyObject, deleteAction: Selector) {
        titleLabel.stringValue = summary.title.isEmpty
            ? LT("Assistant", "assistant.conversations.untitled") : summary.title
        timeLabel.stringValue = RelativeDateTimeFormatter().localizedString(
            for: summary.updatedAt, relativeTo: Date())
        rowBackground.isRowSelected = selected
        titleLabel.textColor = selected ? ThemeManager.accent : .labelColor
        deleteButton.tag = row
        deleteButton.target = target
        deleteButton.action = deleteAction
    }

    func setRowSelected(_ selected: Bool) {
        rowBackground.isRowSelected = selected
        titleLabel.textColor = selected ? ThemeManager.accent : .labelColor
    }
}
