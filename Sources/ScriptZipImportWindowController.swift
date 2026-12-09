import AppKit

final class ScriptZipImportWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    /// 返回 false 表示主编辑器取消了导入确认，复核窗口应保持打开。
    var onImport: (([ScriptZipEntry], ScriptZipConflictMode) -> Bool)?

    private var entries: [ScriptZipEntry]
    private let archiveURL: URL
    private let tableView = NSTableView()
    private let selectAllButton = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let countLabel = NSTextField(labelWithString: "")
    private let conflictPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let importButton = NSButton(title: "", target: nil, action: nil)

    init(archiveURL: URL) throws {
        self.archiveURL = archiveURL
        self.entries = try ScriptZipImporter.scan(archiveURL: archiveURL)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 540),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = scriptLocalized("script.zip.title", fallback: "导入脚本 ZIP")
        window.minSize = NSSize(width: 720, height: 440)
        super.init(window: window)
        window.center()
        setupUI()
        updateSelectionState()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        guard let content = window?.contentView else { return }

        let titleLabel = NSTextField(labelWithString: archiveURL.lastPathComponent)
        titleLabel.font = .boldSystemFont(ofSize: 14)
        titleLabel.lineBreakMode = .byTruncatingMiddle

        let warningLabel = NSTextField(wrappingLabelWithString: scriptLocalized(
            "script.zip.warning",
            fallback: "仅导入源码与基础元数据，不恢复 GM 存储、订阅或管理器设置。导入后默认停用；含 @require、XHR 或 @connect 的脚本请先审查权限。"))
        warningLabel.font = .systemFont(ofSize: 11)
        warningLabel.textColor = .secondaryLabelColor
        warningLabel.maximumNumberOfLines = 3

        selectAllButton.title = scriptLocalized("script.zip.selectAll", fallback: "全选")
        selectAllButton.target = self
        selectAllButton.action = #selector(toggleSelectAll(_:))
        selectAllButton.allowsMixedState = true

        countLabel.font = .systemFont(ofSize: 11)
        countLabel.textColor = .secondaryLabelColor

        let toolbar = NSStackView(views: [selectAllButton, countLabel])
        toolbar.orientation = .horizontal
        toolbar.spacing = 12
        toolbar.alignment = .centerY

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.documentView = tableView
        tableView.dataSource = self
        tableView.delegate = self
        tableView.headerView = nil
        tableView.rowHeight = 68
        tableView.selectionHighlightStyle = .none
        tableView.allowsMultipleSelection = false
        tableView.backgroundColor = .clear
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("script"))
        column.width = 780
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        let conflictLabel = NSTextField(labelWithString: scriptLocalized("script.zip.conflict", fallback: "重名冲突："))
        conflictLabel.font = .systemFont(ofSize: 11)
        conflictPopup.addItems(withTitles: [
            scriptLocalized("script.zip.conflict.skip", fallback: "跳过"),
            scriptLocalized("script.zip.conflict.replace", fallback: "替换原脚本"),
            scriptLocalized("script.zip.conflict.duplicate", fallback: "保留两者")
        ])
        conflictPopup.selectItem(at: 0)
        conflictPopup.font = .systemFont(ofSize: 11)

        let cancelButton = NSButton(title: scriptLocalized("script.cancel", fallback: "取消"),
                                    target: self, action: #selector(cancelImport))
        cancelButton.keyEquivalent = "\u{1b}"
        importButton.title = scriptLocalized("script.zip.import", fallback: "导入所选")
        importButton.target = self
        importButton.action = #selector(importSelected)
        importButton.keyEquivalent = "\r"
        importButton.bezelStyle = .rounded

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bottomBar = NSStackView(views: [conflictLabel, conflictPopup, spacer, cancelButton, importButton])
        bottomBar.orientation = .horizontal
        bottomBar.spacing = 10
        bottomBar.alignment = .centerY
        bottomBar.setHuggingPriority(.defaultHigh, for: .vertical)

        [titleLabel, warningLabel, toolbar, scrollView, bottomBar].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview($0)
        }
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            titleLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            titleLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),

            warningLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8),
            warningLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            warningLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),

            toolbar.topAnchor.constraint(equalTo: warningLabel.bottomAnchor, constant: 10),
            toolbar.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),

            bottomBar.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 12),
            bottomBar.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16)
        ])
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        entries.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("zipScriptCell")
        let cell: ScriptZipTableRow
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? ScriptZipTableRow {
            cell = reused
        } else {
            cell = ScriptZipTableRow(identifier: identifier)
        }
        let entry = entries[row]
        cell.checkbox.state = entry.selected ? .on : .off
        cell.checkbox.tag = row
        cell.checkbox.target = self
        cell.checkbox.action = #selector(selectionChanged(_:))
        cell.nameLabel.stringValue = entry.displayName
        cell.versionLabel.stringValue = "v\(entry.versionText)"
        cell.matchLabel.stringValue = entry.matchText
        cell.permissionLabel.stringValue = entry.permissionText
        cell.sourceLabel.stringValue = entry.sourcePath
        cell.conflictLabel.isHidden = entry.conflictID == nil
        return cell
    }

    @objc private func selectionChanged(_ sender: NSButton) {
        guard entries.indices.contains(sender.tag) else { return }
        entries[sender.tag].selected = sender.state == .on
        updateSelectionState()
    }

    @objc private func toggleSelectAll(_ sender: NSButton) {
        let selected = sender.state != .off
        for index in entries.indices { entries[index].selected = selected }
        tableView.reloadData()
        updateSelectionState()
    }

    private func updateSelectionState() {
        let selectedCount = entries.filter(\.selected).count
        countLabel.stringValue = scriptLocalizedFormat(
            "script.zip.selectedCount", fallback: "已选 %d / %d", selectedCount, entries.count)
        importButton.isEnabled = selectedCount > 0
        if selectedCount == entries.count {
            selectAllButton.state = .on
        } else if selectedCount == 0 {
            selectAllButton.state = .off
        } else {
            selectAllButton.state = .mixed
        }
    }

    @objc private func cancelImport() {
        window?.close()
    }

    @objc private func importSelected() {
        let selected = entries.filter(\.selected)
        guard !selected.isEmpty else { return }
        let mode = ScriptZipConflictMode(rawValue: conflictPopup.indexOfSelectedItem) ?? .skip
        guard onImport?(selected, mode) ?? true else { return }
        window?.close()
    }
}

private final class ScriptZipTableRow: NSTableCellView {
    let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let nameLabel = NSTextField(labelWithString: "")
    let versionLabel = NSTextField(labelWithString: "")
    let conflictLabel = NSTextField(labelWithString: "")
    let matchLabel = NSTextField(labelWithString: "")
    let permissionLabel = NSTextField(labelWithString: "")
    let sourceLabel = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: NSRect(x: 0, y: 0, width: 780, height: 68))
        self.identifier = identifier

        nameLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        nameLabel.lineBreakMode = .byTruncatingTail
        versionLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        versionLabel.textColor = .secondaryLabelColor
        conflictLabel.font = .systemFont(ofSize: 10, weight: .medium)
        conflictLabel.textColor = .systemOrange
        conflictLabel.stringValue = scriptLocalized("script.zip.conflictDetected", fallback: "与现有脚本重名或来源相同")

        let nameStack = NSStackView(views: [nameLabel, versionLabel, conflictLabel])
        nameStack.orientation = .vertical
        nameStack.alignment = .leading
        nameStack.spacing = 2

        matchLabel.font = .systemFont(ofSize: 10)
        matchLabel.textColor = .secondaryLabelColor
        permissionLabel.font = .systemFont(ofSize: 10)
        permissionLabel.textColor = .secondaryLabelColor
        sourceLabel.font = .systemFont(ofSize: 10)
        sourceLabel.textColor = .tertiaryLabelColor
        sourceLabel.lineBreakMode = .byTruncatingMiddle

        [matchLabel, permissionLabel, sourceLabel].forEach {
            $0.maximumNumberOfLines = 3
            $0.lineBreakMode = .byTruncatingTail
        }
        matchLabel.widthAnchor.constraint(equalToConstant: 210).isActive = true
        permissionLabel.widthAnchor.constraint(equalToConstant: 205).isActive = true
        nameStack.widthAnchor.constraint(equalToConstant: 175).isActive = true

        let stack = NSStackView(views: [checkbox, nameStack, matchLabel, permissionLabel, sourceLabel])
        stack.orientation = .horizontal
        stack.alignment = .top
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
