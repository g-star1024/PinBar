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
        newConversationButton.imagePosition = .imageOnly
        newConversationButton.toolTip = LT("Assistant", "assistant.conversations.new")
        newConversationButton.target = self
        newConversationButton.action = #selector(newConversationClicked)
        newConversationButton.applyPrimaryStyle(font: .systemFont(ofSize: Typography.emphasized, weight: .semibold))
        newConversationButton.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(newConversationButton)

        deleteConversationButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "trash.fill", accessibilityDescription: nil)
        deleteConversationButton.imagePosition = .imageOnly
        deleteConversationButton.toolTip = LT("Assistant", "assistant.conversations.delete")
        deleteConversationButton.target = self
        deleteConversationButton.action = #selector(deleteConversationClicked)
        deleteConversationButton.applySubtleStyle(font: .systemFont(ofSize: Typography.emphasized, weight: .medium))
        deleteConversationButton.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(deleteConversationButton)

        searchField.placeholderString = LT("Assistant", "assistant.conversations.search_placeholder")
        searchField.font = Typography.caption()
        searchField.bezelStyle = .roundedBezel
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.target = self
        searchField.action = #selector(searchTextChanged)
        sidebar.addSubview(searchField)

        tableView.style = .inset
        tableView.headerView = nil
        tableView.rowHeight = 46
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
            newConversationButton.trailingAnchor.constraint(equalTo: deleteConversationButton.leadingAnchor, constant: -Spacing.xs),
            deleteConversationButton.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -Spacing.m),
            newConversationButton.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: Spacing.m),
            newConversationButton.widthAnchor.constraint(equalToConstant: 28),
            newConversationButton.heightAnchor.constraint(equalToConstant: 24),
            deleteConversationButton.widthAnchor.constraint(equalToConstant: 28),
            deleteConversationButton.heightAnchor.constraint(equalToConstant: 24),

            searchField.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: Spacing.s),
            searchField.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -Spacing.s),
            searchField.topAnchor.constraint(equalTo: newConversationButton.bottomAnchor, constant: Spacing.s),
            searchField.heightAnchor.constraint(equalToConstant: 26),

            listScroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: Spacing.s),
            listScroll.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            listScroll.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            listScroll.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),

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

        let cell = NSTableCellView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false

        let title = summary.title.isEmpty
            ? LT("Assistant", "assistant.conversations.untitled")
            : summary.title
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: Typography.emphasized)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let timeLabel = NSTextField(labelWithString: relativeFormatter.localizedString(
            for: summary.updatedAt, relativeTo: Date()))
        timeLabel.font = .systemFont(ofSize: Typography.caption)
        timeLabel.textColor = .secondaryLabelColor

        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(timeLabel)
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Spacing.xs),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -Spacing.xs),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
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
