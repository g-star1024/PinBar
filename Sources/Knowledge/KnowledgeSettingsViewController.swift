import AppKit
import UniformTypeIdentifiers

final class KnowledgeSettingsViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let historyToggle = NSSwitch()
    private let conversationsToggle = NSSwitch()
    private let excludedField = NSTextField()
    private let memoryInput = NSTextField()
    private let tableView = NSTableView()
    private var memories: [AIMemory] = []
    private let statusLabel = NSTextField(labelWithString: "")

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 680))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L("ai.knowledge.settings.title")
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        let contentScroll = NSScrollView()
        contentScroll.documentView = stack
        contentScroll.hasVerticalScroller = true
        contentScroll.drawsBackground = false
        contentScroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(contentScroll)

        let footer = NSStackView()
        footer.orientation = .horizontal
        footer.spacing = 8
        footer.translatesAutoresizingMaskIntoConstraints = false
        let close = NSButton(title: L("ai.recipe.close"), target: self,
                             action: #selector(closeToolWindow))
        close.keyEquivalent = "\u{1b}"
        close.setAccessibilityIdentifier("ai.knowledge.close")
        footer.addArrangedSubview(close)
        view.addSubview(footer)

        NSLayoutConstraint.activate([
            contentScroll.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),
            contentScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            contentScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            contentScroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -12),
            stack.widthAnchor.constraint(equalTo: contentScroll.contentView.widthAnchor),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            footer.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16),
            footer.heightAnchor.constraint(equalToConstant: 24)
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

        stack.addArrangedSubview(label(L("ai.knowledge.sync.title"), bold: true))
        stack.addArrangedSubview(label(L("ai.knowledge.sync.hint"), secondary: true))
        let exportSync = NSButton(title: L("ai.knowledge.sync.export"), target: self,
                                  action: #selector(exportSyncPackage))
        let importSync = NSButton(title: L("ai.knowledge.sync.import"), target: self,
                                  action: #selector(importSyncPackage))
        stack.addArrangedSubview(row(exportSync, importSync))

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

    @objc private func closeToolWindow() {
        AIToolWindowPresenter.dismiss(self)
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

    @objc private func exportSyncPackage() {
        guard let password = requestExportPassword() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "pbksync") ?? .data]
        panel.nameFieldStringValue = "PinBar-Knowledge-\(Self.fileDateStamp()).pbksync"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let package = try KnowledgeSync.exportPackage(password: password)
            try package.write(to: url, options: .atomic)
            statusLabel.stringValue = L("ai.knowledge.sync.exported")
        } catch {
            showSyncError(error)
        }
    }

    @objc private func importSyncPackage() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "pbksync") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let package: Data
        do {
            package = try Data(contentsOf: url)
        } catch {
            showSyncMessage(L("ai.knowledge.sync.file_read_failed"))
            return
        }
        guard let password = requestImportPassword() else { return }
        do {
            let summary = try KnowledgeSync.importPackage(package, password: password)
            reloadMemories()
            statusLabel.stringValue = String(format: L("ai.knowledge.sync.imported"),
                                             summary.totalChanges)
        } catch {
            showSyncError(error)
        }
    }

    private func requestExportPassword() -> String? {
        while true {
            let passwordField = secureField(placeholder: L("ai.knowledge.sync.password"))
            let confirmationField = secureField(placeholder: L("ai.knowledge.sync.confirm_password"))
            let fields = NSStackView(views: [passwordField, confirmationField])
            fields.orientation = .vertical
            fields.spacing = 8
            fields.alignment = .leading

            let alert = NSAlert()
            alert.messageText = L("ai.knowledge.sync.export_password_title")
            alert.informativeText = L("ai.knowledge.sync.export_password_message")
            alert.addButton(withTitle: L("ai.knowledge.sync.export"))
            alert.addButton(withTitle: L("ai.knowledge.sync.cancel"))
            alert.accessoryView = fields
            guard alert.runModal() == .alertFirstButtonReturn else { return nil }

            let password = passwordField.stringValue
            guard password.count >= KnowledgeSync.minimumPasswordLength else {
                showSyncMessage(L("ai.knowledge.sync.password_short"))
                continue
            }
            guard password == confirmationField.stringValue else {
                showSyncMessage(L("ai.knowledge.sync.password_mismatch"))
                continue
            }
            return password
        }
    }

    private func requestImportPassword() -> String? {
        let passwordField = secureField(placeholder: L("ai.knowledge.sync.password"))
        let alert = NSAlert()
        alert.messageText = L("ai.knowledge.sync.import_password_title")
        alert.informativeText = L("ai.knowledge.sync.import_password_message")
        alert.addButton(withTitle: L("ai.knowledge.sync.import"))
        alert.addButton(withTitle: L("ai.knowledge.sync.cancel"))
        alert.accessoryView = passwordField
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        guard !passwordField.stringValue.isEmpty else {
            showSyncMessage(L("ai.knowledge.sync.password_required"))
            return nil
        }
        return passwordField.stringValue
    }

    private func secureField(placeholder: String) -> NSSecureTextField {
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = placeholder
        return field
    }

    private func showSyncError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = L("ai.knowledge.sync.failed")
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: L("common.ok"))
        alert.runModal()
    }

    private func showSyncMessage(_ message: String) {
        let alert = NSAlert()
        alert.messageText = L("ai.knowledge.sync.title")
        alert.informativeText = message
        alert.addButton(withTitle: L("common.ok"))
        alert.runModal()
    }

    private static func fileDateStamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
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
