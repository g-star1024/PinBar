import Cocoa

/// 107 项目录的本机实验启用界面。
/// 勾选只影响当前用户自己的机器，不改变发布/再分发门禁。
@MainActor
final class CLIExperimentalSettingsViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSWindowDelegate {
    private let access: CLIExperimentalAccess
    private var entries: [CLIAnythingCatalogEntry] = []
    private var visible: [CLIAnythingCatalogEntry] = []
    private let searchField = NSSearchField()
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let enableButton = NSButton(title: "", target: nil, action: nil)
    private let executableButton = NSButton(title: "", target: nil, action: nil)
    private let closeButton = NSButton(title: "", target: nil, action: nil)
    private let statusLabel = NSTextField(wrappingLabelWithString: "")

    init(access: CLIExperimentalAccess = CLIExperimentalAccess()) {
        self.access = access
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 860, height: 560))
        view.wantsLayer = true
        view.setAccessibilityIdentifier("cli.experimental.manager")

        let title = NSTextField(labelWithString: LT("CLI", "settings.manager.title"))
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        let subtitle = NSTextField(wrappingLabelWithString: LT("CLI", "settings.manager.subtitle"))
        subtitle.font = .systemFont(ofSize: 11)
        subtitle.textColor = .secondaryLabelColor

        searchField.placeholderString = LT("CLI", "settings.manager.search")
        searchField.setAccessibilityIdentifier("cli.experimental.search")
        searchField.setAccessibilityLabel(LT("CLI", "settings.manager.search"))
        searchField.target = self
        searchField.action = #selector(searchChanged)
        searchField.delegate = self

        let header = NSStackView(views: [title, NSView(), searchField])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 12

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("CLIEntry"))
        column.width = 330
        tableView.addTableColumn(column)
        let statusColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("CLIStatus"))
        statusColumn.width = 190
        tableView.addTableColumn(statusColumn)
        tableView.headerView = nil
        tableView.style = .inset
        tableView.rowHeight = 48
        tableView.dataSource = self
        tableView.delegate = self
        tableView.setAccessibilityLabel(LT("CLI", "settings.manager.table"))
        tableView.setAccessibilityIdentifier("cli.experimental.entries")
        tableView.allowsMultipleSelection = false
        tableView.target = self
        tableView.doubleAction = #selector(toggleSelected)
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder

        detailLabel.font = .systemFont(ofSize: 10.5)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.maximumNumberOfLines = 5
        enableButton.bezelStyle = .rounded
        enableButton.setAccessibilityIdentifier("cli.experimental.enable")
        enableButton.target = self
        enableButton.action = #selector(toggleSelected)
        executableButton.bezelStyle = .rounded
        executableButton.target = self
        executableButton.action = #selector(chooseExecutable)
        closeButton.title = LT("CLI", "settings.manager.close")
        closeButton.bezelStyle = .rounded
        closeButton.setAccessibilityIdentifier("cli.experimental.close")
        closeButton.target = self
        closeButton.action = #selector(closeManager)
        statusLabel.font = .systemFont(ofSize: 10)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 3

        let actions = NSStackView(views: [enableButton, executableButton, statusLabel, NSView(), closeButton])
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.spacing = 10

        let stack = NSStackView(views: [header, subtitle, scrollView, detailLabel, actions])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16),
            header.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            subtitle.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            subtitle.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            scrollView.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 260),
            detailLabel.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            actions.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            actions.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            searchField.widthAnchor.constraint(equalToConstant: 230)
        ])
        entries = CLIAnythingCatalog.entries
        reload()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.title = LT("CLI", "settings.manager.title")
        view.window?.delegate = self
        view.window?.setContentSize(NSSize(width: 860, height: 560))
        view.window?.makeFirstResponder(tableView)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if let parent = sender.sheetParent {
            parent.endSheet(sender)
            return false
        }
        return true
    }

    @objc private func closeManager() {
        guard let window = view.window else { return }
        if let parent = window.sheetParent {
            parent.endSheet(window)
        } else {
            window.close()
        }
    }

    @objc private func searchChanged() { reload() }

    func control(_ control: NSControl,
                 textView: NSTextView,
                 doCommandBy commandSelector: Selector) -> Bool {
        guard control === searchField,
              commandSelector == #selector(NSResponder.moveDown(_:)),
              !visible.isEmpty else { return false }
        let row = max(0, tableView.selectedRow)
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
        view.window?.makeFirstResponder(tableView)
        return true
    }

    func reload() {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        visible = entries.filter { entry in
            guard !query.isEmpty else { return true }
            return entry.id.lowercased().contains(query)
                || entry.displayName.lowercased().contains(query)
                || entry.name.lowercased().contains(query)
        }
        tableView.reloadData()
        updateSelection()
    }

    private func selectedEntry() -> CLIAnythingCatalogEntry? {
        let row = tableView.selectedRow
        guard row >= 0, row < visible.count else { return nil }
        return visible[row]
    }

    func numberOfRows(in tableView: NSTableView) -> Int { visible.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = visible[row]
        let identifier = tableColumn?.identifier.rawValue == "CLIStatus"
            ? NSUserInterfaceItemIdentifier("CLIStatusCell")
            : NSUserInterfaceItemIdentifier("CLIEntryCell")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView
            ?? NSTableCellView()
        cell.identifier = identifier
        cell.subviews.forEach { $0.removeFromSuperview() }
        if identifier.rawValue == "CLIEntryCell" {
            let name = NSTextField(labelWithString: entry.displayName)
            name.font = .systemFont(ofSize: 12, weight: .medium)
            let id = NSTextField(labelWithString: entry.id)
            id.font = .monospacedSystemFont(ofSize: 9, weight: .regular)
            id.textColor = .secondaryLabelColor
            let stack = NSStackView(views: [name, id])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 2
            stack.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        } else {
            let status = NSTextField(wrappingLabelWithString: statusText(entry))
            status.font = .systemFont(ofSize: 10)
            status.textColor = entry.distributionExcluded ? .systemRed : .secondaryLabelColor
            status.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(status)
            NSLayoutConstraint.activate([
                status.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                status.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                status.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateSelection() }

    private func statusText(_ entry: CLIAnythingCatalogEntry) -> String {
        if !CLIExperimentalAccess.isUserSelectable(entry) {
            return LT("CLI", "settings.status.excluded")
        }
        if access.isEnabled(for: entry) {
            return access.executablePath(for: entry) == nil
                ? LT("CLI", "settings.status.enabled_bundled")
                : LT("CLI", "settings.status.enabled_external")
        }
        if access.executablePath(for: entry) != nil {
            return LT("CLI", "settings.status.path_selected")
        }
        return CLIExperimentalAccess.hasBundledExecutionCandidate(entry)
            ? LT("CLI", "settings.status.bundled_ready")
            : LT("CLI", "settings.status.disabled")
    }

    private func updateSelection() {
        guard let entry = selectedEntry() else {
            detailLabel.stringValue = LT("CLI", "settings.manager.select_hint")
            enableButton.isEnabled = false
            executableButton.isEnabled = false
            statusLabel.stringValue = ""
            return
        }
        let excluded = !CLIExperimentalAccess.isUserSelectable(entry)
        let enabled = access.isEnabled(for: entry)
        enableButton.title = enabled ? LT("CLI", "settings.disable") : LT("CLI", "settings.enable")
        enableButton.isEnabled = !excluded
        executableButton.title = access.executablePath(for: entry) == nil
            ? LT("CLI", "settings.choose_executable")
            : LT("CLI", "settings.clear_executable")
        executableButton.isEnabled = !excluded
        var details = [entry.notes.joined(separator: "\n")]
        if excluded {
            details.append(entry.distributionExclusionReason ?? LT("CLI", "settings.excluded_detail"))
        } else {
            details.append(LT("CLI", "settings.local_only_warning"))
            if let path = access.executablePath(for: entry) {
                details.append(path)
            }
        }
        detailLabel.stringValue = details.filter { !$0.isEmpty }.joined(separator: "\n\n")
        statusLabel.stringValue = LT("CLI", "settings.release_unchanged")
    }

    @objc private func toggleSelected() {
        guard let entry = selectedEntry(), CLIExperimentalAccess.isUserSelectable(entry) else { return }
        if access.isEnabled(for: entry) {
            access.setEnabled(false, for: entry)
            reload()
            return
        }
        // 没有随包可执行副本时，必须先选择用户自己安装的绝对路径。
        if !CLIExperimentalAccess.hasBundledExecutionCandidate(entry)
            && access.executablePath(for: entry) == nil {
            chooseExecutable()
            return
        }
        confirmEnable(entry)
    }

    private func confirmEnable(_ entry: CLIAnythingCatalogEntry) {
        let alert = NSAlert()
        alert.messageText = LT("CLI", "settings.enable_confirm_title", entry.displayName)
        alert.informativeText = LT("CLI", "settings.enable_confirm_message")
        alert.alertStyle = .warning
        alert.addButton(withTitle: LT("CLI", "settings.enable_confirm"))
        alert.addButton(withTitle: LT("CLI", "cancel"))
        alert.beginSheetModal(for: view.window!) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.access.setEnabled(true, for: entry)
            self?.reload()
        }
    }

    @objc private func chooseExecutable() {
        guard let entry = selectedEntry(), CLIExperimentalAccess.isUserSelectable(entry) else { return }
        if access.executablePath(for: entry) != nil {
            access.setExecutablePath(nil, for: entry)
            access.setEnabled(false, for: entry)
            reload()
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = LT("CLI", "settings.executable_panel", entry.displayName)
        panel.beginSheetModal(for: view.window!) { [weak self] response in
            guard response == .OK, let url = panel.url,
                  let self,
                  let executable = CLIExperimentalAccess.validatedUserExecutable(at: url.path) else { return }
            self.access.setExecutablePath(executable.path, for: entry)
            self.confirmEnable(entry)
        }
    }
}
