import Cocoa

/// 用户脚本编辑器（对标 MenubarX EditScriptViewController）：
/// 左侧脚本列表（新建 / URL 安装 / 删除 / 全部更新），右侧名称/启用/注入时机/
/// 站点匹配/JS/CSS 编辑区，保存即写回 ScriptStore 并通知 WebView 重建。
final class ScriptEditorWindowController: NSWindowController {

    static let shared = ScriptEditorWindowController()

    private var listTable: NSTableView!
    private var nameField: NSTextField!
    private var sourceField: NSTextField!
    private var enabledSwitch: NSSwitch!
    private var runAtPopup: NSPopUpButton!
    private var matchField: NSTextField!
    private var jsText: NSTextView!
    private var cssText: NSTextView!
    private var statusLabel: NSTextField!
    private var installField: NSTextField!
    private var selectedID: UUID?

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = L("script.title")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        buildUI()
        reloadList(selecting: ScriptStore.shared.scripts.first?.id)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showEditor() {
        guard let window else { return }
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - UI

    private func buildUI() {
        guard let window else { return }
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 780, height: 560))
        window.contentView = root

        // ---- 左列：列表 + 工具条 ----
        let table = NSTableView()
        table.headerView = nil
        table.rowHeight = 30
        table.intercellSpacing = NSSize(width: 0, height: 2)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.width = 200
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        table.allowsEmptySelection = true

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        listTable = table

        let newButton = NSButton(title: L("script.new"), target: self, action: #selector(newScript))
        newButton.bezelStyle = .rounded
        let installFieldLocal = NSTextField()
        installFieldLocal.placeholderString = L("script.url.placeholder")
        installFieldLocal.font = .systemFont(ofSize: 11)
        installField = installFieldLocal
        let installButton = NSButton(title: L("script.install"), target: self,
                                     action: #selector(installFromURL))
        installButton.bezelStyle = .rounded
        let deleteButton = NSButton(title: L("script.delete"), target: self,
                                    action: #selector(deleteScript))
        deleteButton.bezelStyle = .rounded
        let updateButton = NSButton(title: L("script.update_all"), target: self,
                                    action: #selector(updateAll))
        updateButton.bezelStyle = .rounded

        let installRow = NSStackView(views: [installFieldLocal, installButton])
        installRow.orientation = .horizontal
        installRow.spacing = 4
        installFieldLocal.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let toolRow = NSStackView(views: [newButton, deleteButton, updateButton])
        toolRow.orientation = .horizontal
        toolRow.spacing = 6

        let leftColumn = NSStackView(views: [scroll, installRow, toolRow])
        leftColumn.orientation = .vertical
        leftColumn.spacing = 8
        leftColumn.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(leftColumn)

        // ---- 右列：编辑区 ----
        nameField = NSTextField()
        nameField.placeholderString = L("script.name")
        sourceField = NSTextField()
        sourceField.placeholderString = L("script.source")
        enabledSwitch = NSSwitch()
        enabledSwitch.target = self
        enabledSwitch.action = #selector(enabledChanged)
        let enabledLabel = NSTextField(labelWithString: L("script.enabled"))
        enabledLabel.font = .systemFont(ofSize: 11)

        runAtPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        runAtPopup.addItems(withTitles: [L("script.runat.end"), L("script.runat.start")])
        runAtPopup.target = self
        runAtPopup.action = #selector(runAtChanged)

        let metaRow = NSStackView(views: [nameField, enabledLabel, enabledSwitch, runAtPopup])
        metaRow.orientation = .horizontal
        metaRow.spacing = 8
        nameField.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let matchHint = NSTextField(labelWithString: L("script.match.hint"))
        matchHint.font = .systemFont(ofSize: 10)
        matchHint.textColor = .tertiaryLabelColor
        matchField = NSTextField()
        matchField.placeholderString = "*://example.com/*"
        let matchLabel = NSTextField(labelWithString: L("script.match"))

        let jsLabel = sectionLabel(L("script.js"))
        let (jsScroll, jsView) = makeTextView()
        jsText = jsView
        let cssLabel = sectionLabel(L("script.css"))
        let (cssScroll, cssView) = makeTextView()
        cssText = cssView

        statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = .systemFont(ofSize: 10.5)
        statusLabel.textColor = .secondaryLabelColor

        let saveButton = NSButton(title: L("script.save"), target: self, action: #selector(saveScript))
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "s"
        saveButton.keyEquivalentModifierMask = .command

        let bottomRow = NSStackView(views: [statusLabel, NSView(), saveButton])
        bottomRow.orientation = .horizontal
        bottomRow.spacing = 8
        bottomRow.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let editColumn = NSStackView(views: [metaRow, sourceField,
                                             matchLabel, matchField, matchHint,
                                             jsLabel, jsScroll,
                                             cssLabel, cssScroll])
        editColumn.orientation = .vertical
        editColumn.spacing = 6
        editColumn.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(editColumn)
        root.addSubview(bottomRow)

        NSLayoutConstraint.activate([
            leftColumn.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            leftColumn.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            leftColumn.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            leftColumn.widthAnchor.constraint(equalToConstant: 240),

            scroll.heightAnchor.constraint(equalTo: leftColumn.heightAnchor, multiplier: 0.62),

            editColumn.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            editColumn.leadingAnchor.constraint(equalTo: leftColumn.trailingAnchor, constant: 16),
            editColumn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            editColumn.bottomAnchor.constraint(equalTo: bottomRow.topAnchor, constant: -8),

            bottomRow.leadingAnchor.constraint(equalTo: editColumn.leadingAnchor),
            bottomRow.trailingAnchor.constraint(equalTo: editColumn.trailingAnchor),
            bottomRow.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),

            jsScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 130),
            cssScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 90)
        ])
        loadSelection()
    }

    private func sectionLabel(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: 11, weight: .semibold)
        l.textColor = .secondaryLabelColor
        return l
    }

    private func makeTextView() -> (NSScrollView, NSTextView) {
        let view = NSTextView()
        view.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        view.isRichText = false
        view.allowsUndo = true
        view.autoresizingMask = [.width]
        view.isHorizontallyResizable = false
        view.textContainer?.widthTracksTextView = true
        let scroll = NSScrollView()
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        return (scroll, view)
    }

    // MARK: - 数据

    private func reloadList(selecting id: UUID?) {
        listTable.reloadData()
        if let id, let index = ScriptStore.shared.scripts.firstIndex(where: { $0.id == id }) {
            let indexSet = IndexSet([index])
            listTable.selectRowIndexes(indexSet, byExtendingSelection: false)
            selectedID = id
        } else {
            selectedID = nil
        }
        loadSelection()
    }

    private func loadSelection() {
        guard let id = selectedID,
              let script = ScriptStore.shared.scripts.first(where: { $0.id == id }) else {
            nameField.stringValue = ""
            sourceField.stringValue = ""
            matchField.stringValue = ""
            jsText.string = ""
            cssText.string = ""
            enabledSwitch.state = .off
            runAtPopup.selectItem(at: 0)
            setFieldsEnabled(false)
            return
        }
        setFieldsEnabled(true)
        nameField.stringValue = script.name
        sourceField.stringValue = script.sourceURL ?? ""
        matchField.stringValue = script.matchPatterns.joined(separator: ", ")
        jsText.string = script.js
        cssText.string = script.css
        enabledSwitch.state = script.enabled ? .on : .off
        runAtPopup.selectItem(at: script.runAtStart ? 1 : 0)
    }

    private func setFieldsEnabled(_ on: Bool) {
        [nameField, sourceField, matchField, runAtPopup].forEach { $0.isEnabled = on }
        enabledSwitch.isEnabled = on
        jsText.isEditable = on
        cssText.isEditable = on
    }

    @objc private func newScript() {
        let script = UserScript(name: "新脚本")
        ScriptStore.shared.upsert(script)
        reloadList(selecting: script.id)
    }

    @objc private func installFromURL() {
        let urlString = installField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !urlString.isEmpty else { return }
        statusLabel.stringValue = L("script.installing")
        ScriptStore.shared.install(from: urlString) { [weak self] script, error in
            if let script {
                self?.statusLabel.stringValue = L("script.installed_ok")
                self?.installField.stringValue = ""
                self?.reloadList(selecting: script.id)
            } else {
                self?.statusLabel.stringValue = error ?? "error"
            }
        }
    }

    @objc private func deleteScript() {
        guard let id = selectedID else { return }
        ScriptStore.shared.remove(id)
        reloadList(selecting: nil)
        statusLabel.stringValue = L("script.deleted")
    }

    @objc private func updateAll() {
        statusLabel.stringValue = L("script.updating")
        ScriptStore.shared.updateAll { [weak self] count, failed in
            if failed > 0 {
                self?.statusLabel.stringValue = L("script.update_partial")
                    .replacingOccurrences(of: "%d", with: "\(count)")
                    .replacingOccurrences(of: "%f", with: "\(failed)")
            } else if count > 0 {
                self?.statusLabel.stringValue = L("script.updated_ok").replacingOccurrences(
                    of: "%d", with: "\(count)")
            } else {
                self?.statusLabel.stringValue = L("script.no_updates")
            }
            self?.reloadList(selecting: self?.selectedID)
        }
    }

    @objc private func enabledChanged() {
        statusLabel.stringValue = ""
    }

    @objc private func runAtChanged() {
        statusLabel.stringValue = ""
    }

    @objc private func saveScript() {
        guard let id = selectedID,
              let index = ScriptStore.shared.scripts.firstIndex(where: { $0.id == id }) else { return }
        var script = ScriptStore.shared.scripts[index]
        script.name = nameField.stringValue.isEmpty ? "Script" : nameField.stringValue
        script.sourceURL = sourceField.stringValue.isEmpty ? nil : sourceField.stringValue
        script.enabled = enabledSwitch.state == .on
        script.runAtStart = runAtPopup.indexOfSelectedItem == 1
        script.matchPatterns = matchField.stringValue
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        script.js = jsText.string
        script.css = cssText.string
        ScriptStore.shared.upsert(script)
        listTable.reloadData()
        statusLabel.stringValue = L("script.saved")
        NotificationCenter.default.post(name: .pinbarWebConfigChanged, object: nil)
    }
}

extension ScriptEditorWindowController: NSTableViewDataSource, NSTableViewDelegate {

    func numberOfRows(in tableView: NSTableView) -> Int {
        ScriptStore.shared.scripts.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let script = ScriptStore.shared.scripts[row]
        let cell = NSTableCellView()
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.backgroundColor = script.enabled
            ? NSColor.systemGreen.cgColor : NSColor.tertiaryLabelColor.cgColor
        dot.layer?.cornerRadius = 3
        dot.translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: script.name)
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(dot)
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            dot.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
            label.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = listTable.selectedRow
        selectedID = row >= 0 && row < ScriptStore.shared.scripts.count
            ? ScriptStore.shared.scripts[row].id : nil
        loadSelection()
    }
}
