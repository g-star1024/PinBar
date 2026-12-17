import AppKit

final class KnowledgeSettingsViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let historyToggle = NSSwitch()
    private let conversationsToggle = NSSwitch()
    private let excludedField = NSTextField()
    private let memoryInput = NSTextField()
    private let tableView = NSTableView()
    private var memories: [AIMemory] = []
    private let statusLabel = NSTextField(labelWithString: "")

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L("ai.knowledge.settings.title")
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20)
        ])

        stack.addArrangedSubview(label(L("ai.knowledge.settings.hint"), secondary: true))
        historyToggle.state = Preferences.aiKnowledgeHistoryEnabled ? .on : .off
        historyToggle.target = self
        historyToggle.action = #selector(historyChanged)
        stack.addArrangedSubview(row(label(L("ai.knowledge.settings.history")), historyToggle))

        excludedField.stringValue = Preferences.aiKnowledgeExcludedHosts.joined(separator: ", ")
        excludedField.placeholderString = "bank.example.com, private.example"
        excludedField.target = self
        excludedField.action = #selector(excludedChanged)
        excludedField.widthAnchor.constraint(greaterThanOrEqualToConstant: 380).isActive = true
        stack.addArrangedSubview(row(label(L("ai.knowledge.settings.excluded")), excludedField))

        conversationsToggle.state = Preferences.bool(.aiKnowledgeIncludeConversations) ? .on : .off
        conversationsToggle.target = self
        conversationsToggle.action = #selector(conversationsChanged)
        stack.addArrangedSubview(row(label(L("ai.knowledge.settings.conversations")), conversationsToggle))

        let rebuild = NSButton(title: L("ai.knowledge.settings.rebuild"), target: self, action: #selector(rebuildIndex))
        let clearHistory = NSButton(title: L("ai.knowledge.settings.clear_history"), target: self, action: #selector(clearHistory))
        let clearAll = NSButton(title: L("ai.knowledge.settings.clear_all"), target: self, action: #selector(clearAll))
        stack.addArrangedSubview(row(rebuild, clearHistory, clearAll))

        stack.addArrangedSubview(label(L("ai.knowledge.memory.title"), bold: true))
        stack.addArrangedSubview(label(L("ai.knowledge.memory.hint"), secondary: true))
        memoryInput.placeholderString = L("ai.knowledge.memory.placeholder")
        memoryInput.widthAnchor.constraint(greaterThanOrEqualToConstant: 380).isActive = true
        let add = NSButton(title: L("ai.knowledge.memory.add"), target: self, action: #selector(addMemory))
        stack.addArrangedSubview(row(memoryInput, add))

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("memory"))
        column.width = 500
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 42
        tableView.usesAutomaticRowHeights = false
        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.widthAnchor.constraint(equalToConstant: 580).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 180).isActive = true
        stack.addArrangedSubview(scroll)

        let clearMemory = NSButton(title: L("ai.knowledge.memory.clear"), target: self, action: #selector(clearMemory))
        stack.addArrangedSubview(clearMemory)
        statusLabel.font = .systemFont(ofSize: 10)
        statusLabel.textColor = .secondaryLabelColor
        stack.addArrangedSubview(statusLabel)
        reloadMemories()
    }

    private func reloadMemories() {
        memories = AIMemoryStore.shared.all()
        tableView.reloadData()
        statusLabel.stringValue = String(format: L("ai.knowledge.memory.count"), memories.count)
    }

    private func label(_ text: String, secondary: Bool = false, bold: Bool = false) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = bold ? .boldSystemFont(ofSize: 13) : .systemFont(ofSize: 11)
        field.textColor = secondary ? .secondaryLabelColor : .labelColor
        field.preferredMaxLayoutWidth = 570
        return field
    }

    private func row(_ views: NSView...) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        return stack
    }

    func numberOfRows(in tableView: NSTableView) -> Int { memories.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("memory-cell")
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView(frame: NSRect(x: 0, y: 0, width: 560, height: 40))
            cell.identifier = identifier
            let text = NSTextField(wrappingLabelWithString: "")
            text.font = .systemFont(ofSize: 11)
            text.lineBreakMode = .byTruncatingTail
            text.maximumNumberOfLines = 2
            text.translatesAutoresizingMaskIntoConstraints = false
            let delete = NSButton(title: L("ai.knowledge.memory.delete"), target: self,
                                  action: #selector(deleteMemory(_:)))
            delete.bezelStyle = .inline
            delete.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(text)
            cell.addSubview(delete)
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                text.trailingAnchor.constraint(equalTo: delete.leadingAnchor, constant: -8),
                delete.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                delete.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                delete.widthAnchor.constraint(equalToConstant: 54)
            ])
            cell.textField = text
        }
        cell.textField?.stringValue = memories[row].content
        if let button = cell.subviews.compactMap({ $0 as? NSButton }).first {
            button.tag = row
        }
        return cell
    }

    @objc private func historyChanged() {
        Preferences.aiKnowledgeHistoryEnabled = historyToggle.state == .on
    }

    @objc private func excludedChanged() {
        Preferences.aiKnowledgeExcludedHosts = excludedField.stringValue
            .split { $0 == "," || $0 == "\n" }.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    @objc private func conversationsChanged() {
        Preferences.set(conversationsToggle.state == .on, for: .aiKnowledgeIncludeConversations)
    }

    @objc private func rebuildIndex() {
        KnowledgeIndexBuilder.shared.rebuildAll(conversationStore: ConversationStore())
        statusLabel.stringValue = L("ai.knowledge.settings.rebuilt")
    }

    @objc private func clearHistory() {
        KnowledgeIndexStore.shared.clear(source: .visit)
        statusLabel.stringValue = L("ai.knowledge.settings.history_cleared")
    }

    @objc private func clearAll() {
        KnowledgeIndexStore.shared.clear()
        statusLabel.stringValue = L("ai.knowledge.settings.all_cleared")
    }

    @objc private func addMemory() {
        do {
            _ = try AIMemoryStore.shared.add(content: memoryInput.stringValue)
            memoryInput.stringValue = ""
            reloadMemories()
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
    }

    @objc private func deleteMemory(_ sender: NSButton) {
        guard memories.indices.contains(sender.tag) else { return }
        try? AIMemoryStore.shared.delete(id: memories[sender.tag].id)
        reloadMemories()
    }

    @objc private func clearMemory() {
        try? AIMemoryStore.shared.clear()
        reloadMemories()
    }
}
