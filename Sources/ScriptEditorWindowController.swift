import Cocoa

/// 用户脚本编辑器（对标 MenubarX EditScriptViewController）：
/// 左侧脚本列表（新建 / URL 安装 / 删除 / 全部更新），右侧名称/启用/注入时机/
/// 站点匹配/JS/CSS 编辑区，保存即写回 ScriptStore 并通知 WebView 重建。
final class ScriptEditorWindowController: NSWindowController {

    static let shared = ScriptEditorWindowController()

    private let editorRootView = NSView(frame: NSRect(x: 0, y: 0, width: 780, height: 560))
    private var listTable: NSTableView!
    private var nameField: NSTextField!
    private var sourceField: NSTextField!
    private var runAtPopup: NSPopUpButton!
    private var matchField: NSTextField!
    private var jsText: NSTextView!
    private var cssText: NSTextView!
    private var statusLabel: NSTextField!
    private var installField: NSTextField!
    private var metadataButton: NSButton!
    private var saveButton: NSButton!
    private var deleteButton: NSButton!
    private var selectionLabel: NSTextField!
    private var codeTabs: SettingsSegmentedControl!
    private var jsScrollView: NSScrollView!
    private var cssScrollView: NSScrollView!
    private var selectedID: UUID?
    private var loadedDraft: Draft?
    private var isProgrammaticSelection = false
    private var isConfirmingDiscardChanges = false
    private var closeConfirmationGranted = false
    private var zipImportWindow: ScriptZipImportWindowController?
    private var metadataWindow: ScriptMetadataWindowController?

    private struct Draft: Equatable {
        var name: String
        var sourceURL: String
        var matchPatterns: String
        var js: String
        var css: String
        var enabled: Bool
        var runAtStart: Bool

        init(script: UserScript) {
            name = script.name
            sourceURL = script.sourceURL ?? ""
            matchPatterns = script.matchPatterns.joined(separator: ", ")
            js = script.js
            css = script.css
            enabled = script.enabled
            runAtStart = script.runAtStart
        }
    }

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = L("script.title")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        buildUI()
        reloadList(selecting: ScriptStore.shared.scripts.first?.id)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showEditor() {
        SettingsWindowController.shared.showScripts()
    }

    /// 设置中心复用同一份脚本管理界面与控制器。
    var settingsContentView: NSView {
        editorRootView
    }

    func prepareForSettingsDisplay(shouldReload: Bool) {
        guard shouldReload, listTable != nil else { return }
        if isDirty {
            refreshTableKeepingSelection()
        } else {
            reloadList(selectingIDs: selectedScriptIDs)
        }
    }

    func confirmBeforeSettingsClose() -> Bool {
        confirmDiscardChanges()
    }

    // MARK: - UI

    private func buildUI() {
        guard let window else { return }
        let root = editorRootView
        window.contentView = root

        // ---- 顶部工具条：URL 安装与全部管理动作 ----
        let table = NSTableView()
        table.headerView = nil
        table.rowHeight = 56
        table.intercellSpacing = NSSize(width: 0, height: 3)
        table.selectionHighlightStyle = .none
        table.style = .plain
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.width = 260
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = true
        listTable = table

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let listCard = SettingsCard()
        listCard.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(listCard)
        listCard.addSubview(scroll)

        let newButton = NSButton(title: L("script.new"), target: self, action: #selector(newScript))
        newButton.applySubtleStyle(font: .systemFont(ofSize: Typography.caption + 0.5, weight: .medium))
        let installFieldLocal = NSTextField()
        installFieldLocal.placeholderString = L("script.url.placeholder")
        installFieldLocal.font = Typography.caption()
        installFieldLocal.controlSize = .small
        installField = installFieldLocal
        let installButton = NSButton(title: L("script.install"), target: self,
                                     action: #selector(installFromURL))
        installButton.applyPrimaryStyle(font: .systemFont(ofSize: Typography.caption + 0.5, weight: .semibold))
        let delete = NSButton(title: L("script.delete_selected"), target: self,
                              action: #selector(deleteScript))
        delete.applyDangerStyle(font: .systemFont(ofSize: Typography.caption + 0.5, weight: .medium))
        delete.isEnabled = false
        deleteButton = delete
        let updateButton = NSButton(title: L("script.update_all"), target: self,
                                    action: #selector(updateAll))
        updateButton.applySubtleStyle(font: .systemFont(ofSize: Typography.caption + 0.5, weight: .medium))
        let zipButton = NSButton(title: scriptLocalized("script.zip.button", fallback: "导入 ZIP"),
                                 target: self, action: #selector(importZIP))
        zipButton.applySubtleStyle(font: .systemFont(ofSize: Typography.caption + 0.5, weight: .medium))

        let selection = NSTextField(labelWithString: "")
        selection.font = Typography.caption()
        selection.textColor = .tertiaryLabelColor
        selection.lineBreakMode = .byTruncatingTail
        selectionLabel = selection

        let toolbar = NSStackView(views: [installFieldLocal, installButton, newButton,
                                          zipButton, updateButton, delete])
        toolbar.orientation = .horizontal
        toolbar.spacing = 7
        toolbar.alignment = .centerY
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        installFieldLocal.setContentHuggingPriority(.defaultLow, for: .horizontal)
        installFieldLocal.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        installFieldLocal.widthAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true
        root.addSubview(toolbar)

        // ---- 右列：编辑区 ----
        nameField = NSTextField()
        nameField.placeholderString = L("script.name")
        sourceField = NSTextField()
        sourceField.placeholderString = L("script.source")
        runAtPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        runAtPopup.addItems(withTitles: [L("script.runat.end"), L("script.runat.start")])
        runAtPopup.target = self
        runAtPopup.action = #selector(runAtChanged)
        matchField = NSTextField()
        matchField.placeholderString = L("script.match") + " · *://example.com/*"

        let metaRow = NSStackView(views: [nameField, matchField, runAtPopup])
        metaRow.orientation = .horizontal
        metaRow.spacing = 8
        metaRow.alignment = .centerY
        nameField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        matchField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        runAtPopup.setContentHuggingPriority(.required, for: .horizontal)
        runAtPopup.setContentCompressionResistancePriority(.required, for: .horizontal)
        nameField.widthAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true
        matchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        runAtPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 104).isActive = true

        sourceField.placeholderString = L("script.source")
        sourceField.font = Typography.caption()

        let (jsScroll, jsView) = makeTextView()
        jsText = jsView
        jsScrollView = jsScroll
        let (cssScroll, cssView) = makeTextView()
        cssText = cssView
        cssScrollView = cssScroll
        cssScroll.isHidden = true

        let codeBox = DynamicColorView()
        codeBox.wantsLayer = true
        codeBox.layer?.cornerRadius = Radius.settingsRow
        codeBox.layer?.cornerCurve = .continuous
        codeBox.dynamicBackgroundColor = NSColor.labelColor.withDynamicAlphaComponent(0.045)
        codeBox.translatesAutoresizingMaskIntoConstraints = false
        codeBox.addSubview(jsScroll)
        codeBox.addSubview(cssScroll)

        codeTabs = SettingsSegmentedControl(items: [L("script.js"), L("script.css")])
        codeTabs.onChange = { [weak self] index in
            self?.jsScrollView.isHidden = index != 0
            self?.cssScrollView.isHidden = index != 1
            if index == 0 { self?.jsText.window?.makeFirstResponder(self?.jsText) }
            else { self?.cssText.window?.makeFirstResponder(self?.cssText) }
        }

        statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = Typography.micro()
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail

        let save = NSButton(title: L("script.save"), target: self, action: #selector(saveScript))
        save.applyPrimaryStyle(font: .systemFont(ofSize: Typography.caption + 0.5, weight: .semibold))
        save.keyEquivalent = "s"
        save.keyEquivalentModifierMask = .command
        saveButton = save

        let metadata = NSButton(title: scriptLocalized("script.metadata.button", fallback: "元数据与权限"),
                                target: self, action: #selector(editMetadata))
        metadata.applySubtleStyle(font: .systemFont(ofSize: Typography.caption + 0.5, weight: .medium))
        metadataButton = metadata

        let bottomRow = NSStackView(views: [selectionLabel, statusLabel, NSView(), metadata, save])
        bottomRow.orientation = .horizontal
        bottomRow.spacing = 8
        bottomRow.alignment = .centerY
        bottomRow.translatesAutoresizingMaskIntoConstraints = false
        selectionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let editorCard = SettingsCard()
        editorCard.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(editorCard)
        let sourceRow = NSStackView(views: [sourceField])
        sourceRow.orientation = .horizontal
        let editColumn = NSStackView(views: [metaRow, sourceRow, codeTabs, codeBox, bottomRow])
        editColumn.orientation = .vertical
        editColumn.spacing = 10
        editColumn.alignment = .leading
        editColumn.translatesAutoresizingMaskIntoConstraints = false
        editorCard.addSubview(editColumn)

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            toolbar.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -16),
            installFieldLocal.widthAnchor.constraint(greaterThanOrEqualToConstant: 160),

            listCard.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 12),
            listCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            listCard.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            listCard.widthAnchor.constraint(equalToConstant: 280),
            scroll.topAnchor.constraint(equalTo: listCard.topAnchor, constant: 7),
            scroll.leadingAnchor.constraint(equalTo: listCard.leadingAnchor, constant: 7),
            scroll.trailingAnchor.constraint(equalTo: listCard.trailingAnchor, constant: -7),
            scroll.bottomAnchor.constraint(equalTo: listCard.bottomAnchor, constant: -7),

            editorCard.topAnchor.constraint(equalTo: listCard.topAnchor),
            editorCard.leadingAnchor.constraint(equalTo: listCard.trailingAnchor, constant: 14),
            editorCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            editorCard.bottomAnchor.constraint(equalTo: listCard.bottomAnchor),
            editColumn.topAnchor.constraint(equalTo: editorCard.topAnchor, constant: 14),
            editColumn.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor, constant: 16),
            editColumn.trailingAnchor.constraint(equalTo: editorCard.trailingAnchor, constant: -16),
            editColumn.bottomAnchor.constraint(equalTo: editorCard.bottomAnchor, constant: -13),

            metaRow.leadingAnchor.constraint(equalTo: editColumn.leadingAnchor),
            metaRow.trailingAnchor.constraint(equalTo: editColumn.trailingAnchor),
            sourceRow.leadingAnchor.constraint(equalTo: editColumn.leadingAnchor),
            sourceRow.trailingAnchor.constraint(equalTo: editColumn.trailingAnchor),
            sourceField.widthAnchor.constraint(equalTo: sourceRow.widthAnchor),
            codeBox.leadingAnchor.constraint(equalTo: editColumn.leadingAnchor),
            codeBox.trailingAnchor.constraint(equalTo: editColumn.trailingAnchor),
            bottomRow.leadingAnchor.constraint(equalTo: editColumn.leadingAnchor),
            bottomRow.trailingAnchor.constraint(equalTo: editColumn.trailingAnchor),

            jsScroll.topAnchor.constraint(equalTo: codeBox.topAnchor, constant: 10),
            jsScroll.leadingAnchor.constraint(equalTo: codeBox.leadingAnchor, constant: 12),
            jsScroll.trailingAnchor.constraint(equalTo: codeBox.trailingAnchor, constant: -12),
            jsScroll.bottomAnchor.constraint(equalTo: codeBox.bottomAnchor, constant: -10),
            cssScroll.topAnchor.constraint(equalTo: jsScroll.topAnchor),
            cssScroll.leadingAnchor.constraint(equalTo: jsScroll.leadingAnchor),
            cssScroll.trailingAnchor.constraint(equalTo: jsScroll.trailingAnchor),
            cssScroll.bottomAnchor.constraint(equalTo: jsScroll.bottomAnchor)
        ])
        codeBox.setContentHuggingPriority(.defaultLow, for: .vertical)
        codeBox.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        loadSelection()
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
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        return (scroll, view)
    }

    // MARK: - 数据

    private var selectedScriptIDs: Set<UUID> {
        guard listTable != nil else { return [] }
        let scripts = ScriptStore.shared.scripts
        var ids = Set<UUID>()
        for row in listTable.selectedRowIndexes where row >= 0 && row < scripts.count {
            ids.insert(scripts[row].id)
        }
        return ids
    }

    @discardableResult
    private func reloadList(selecting id: UUID?) -> Bool {
        reloadList(selectingIDs: id.map { [$0] } ?? [])
    }

    @discardableResult
    private func reloadList(selectingIDs ids: Set<UUID>, confirmsDiscardChanges: Bool = true) -> Bool {
        if confirmsDiscardChanges {
            guard confirmDiscardChanges() else {
                refreshTableKeepingSelection()
                return false
            }
        }
        isProgrammaticSelection = true
        listTable.reloadData()
        restoreSelection(ids)
        loadSelection()
        DispatchQueue.main.async { [weak self] in
            self?.isProgrammaticSelection = false
        }
        return true
    }

    private func refreshTableKeepingSelection() {
        let ids = selectedScriptIDs
        isProgrammaticSelection = true
        listTable.reloadData()
        restoreSelection(ids)
        DispatchQueue.main.async { [weak self] in
            self?.isProgrammaticSelection = false
        }
    }

    private func restoreSelection(_ ids: Set<UUID>) {
        let scripts = ScriptStore.shared.scripts
        var indexes = IndexSet()
        for (index, script) in scripts.enumerated() where ids.contains(script.id) {
            indexes.insert(index)
        }
        if indexes.isEmpty {
            listTable.deselectAll(nil)
        } else {
            listTable.selectRowIndexes(indexes, byExtendingSelection: false)
        }
        selectedID = indexes.count == 1 ? scripts[indexes.first!].id : nil
        updateSelectionState()
    }

    private func updateSelectionState() {
        let count = selectedScriptIDs.count
        let hasSelection = count > 0
        deleteButton.isEnabled = hasSelection
        selectionLabel.stringValue = L("script.selected_count", count)
    }

    private func updateVisibleRowSelection() {
        for row in 0..<ScriptStore.shared.scripts.count {
            (listTable.view(atColumn: 0, row: row, makeIfNecessary: false) as? ScriptRowView)?
                .setRowSelected(listTable.selectedRowIndexes.contains(row))
        }
    }

    private func loadSelection() {
        defer { updateSelectionState() }
        guard let id = selectedID,
              let script = ScriptStore.shared.scripts.first(where: { $0.id == id }) else {
            nameField.stringValue = ""
            sourceField.stringValue = ""
            matchField.stringValue = ""
            jsText.string = ""
            cssText.string = ""
            runAtPopup.selectItem(at: 0)
            loadedDraft = nil
            setFieldsEnabled(false)
            return
        }
        setFieldsEnabled(true)
        nameField.stringValue = script.name
        sourceField.stringValue = script.sourceURL ?? ""
        matchField.stringValue = script.matchPatterns.joined(separator: ", ")
        jsText.string = script.js
        cssText.string = script.css
        runAtPopup.selectItem(at: script.runAtStart ? 1 : 0)
        loadedDraft = Draft(script: script)
    }

    private func setFieldsEnabled(_ on: Bool) {
        [nameField, sourceField, matchField, runAtPopup].forEach { $0.isEnabled = on }
        codeTabs.isEnabled = on
        metadataButton.isEnabled = on
        saveButton.isEnabled = on
        jsText.isEditable = on
        cssText.isEditable = on
    }

    private func currentFieldsDraft() -> Draft? {
        guard let loadedDraft else { return nil }
        var current = loadedDraft
        current.name = nameField.stringValue
        current.sourceURL = sourceField.stringValue
        current.matchPatterns = matchField.stringValue
        current.js = jsText.string
        current.css = cssText.string
        if let selectedID,
           let script = ScriptStore.shared.scripts.first(where: { $0.id == selectedID }) {
            current.enabled = script.enabled
        }
        current.runAtStart = runAtPopup.indexOfSelectedItem == 1
        return current
    }

    private var isDirty: Bool {
        guard let loadedDraft, let selectedID,
              ScriptStore.shared.scripts.contains(where: { $0.id == selectedID }),
              let current = currentFieldsDraft() else { return false }
        return current != loadedDraft
    }

    /// 返回 false 表示用户取消导航或操作。
    @discardableResult
    private func confirmDiscardChanges() -> Bool {
        guard isDirty else { return true }
        guard !isConfirmingDiscardChanges else { return false }
        isConfirmingDiscardChanges = true
        defer { isConfirmingDiscardChanges = false }

        let alert = NSAlert()
        alert.messageText = scriptLocalized("script.unsaved.title", fallback: "当前脚本有未保存的修改")
        alert.informativeText = scriptLocalized("script.unsaved.message", fallback: "是否先保存修改，再继续切换或导入？")
        alert.addButton(withTitle: scriptLocalized("script.unsaved.save", fallback: "保存并继续"))
        alert.addButton(withTitle: scriptLocalized("script.unsaved.discard", fallback: "不保存"))
        alert.addButton(withTitle: scriptLocalized("script.unsaved.cancel", fallback: "取消"))
        let response: NSApplication.ModalResponse
        if let hostWindow = editorRootView.window, hostWindow.isVisible {
            alert.beginSheetModal(for: hostWindow) { modalResponse in
                NSApp.stopModal(withCode: modalResponse)
            }
            response = NSApp.runModal(for: hostWindow)
        } else {
            response = alert.runModal()
        }
        switch response {
        case .alertFirstButtonReturn:
            guard persistCurrentScript() != nil else { return false }
            statusLabel.stringValue = L("script.saved")
            return true
        case .alertSecondButtonReturn:
            // 立即恢复持久化内容，避免后续操作取消后，界面残留却被误判为干净。
            loadSelection()
            return true
        default:
            return false
        }
    }

    @objc private func newScript() {
        guard confirmDiscardChanges() else { return }
        let script = UserScript(name: scriptLocalized("script.new.defaultName", fallback: "新脚本"))
        ScriptStore.shared.upsert(script)
        reloadList(selecting: script.id)
    }

    @objc private func installFromURL() {
        guard confirmDiscardChanges() else { return }
        let urlString = installField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !urlString.isEmpty else { return }
        statusLabel.stringValue = L("script.installing")
        ScriptStore.shared.install(from: urlString) { [weak self] script, error in
            if let script {
                self?.statusLabel.stringValue = L("script.installed_ok")
                self?.installField.stringValue = ""
                self?.reloadList(selecting: script.id)
                if let warning = error {
                    let alert = NSAlert()
                    alert.messageText = scriptLocalized("script.install.warningsTitle", fallback: "脚本已保存，但部分依赖下载失败")
                    alert.informativeText = warning
                    alert.addButton(withTitle: scriptLocalized("script.ok", fallback: "好"))
                    alert.runModal()
                }
            } else {
                self?.statusLabel.stringValue = error ?? "error"
            }
        }
    }

    private func confirmedSelectedIDs() -> Set<UUID>? {
        guard confirmDiscardChanges() else { return nil }
        let ids = selectedScriptIDs
        return ids.isEmpty ? nil : ids
    }

    /// 行内开关即时启停，不影响当前文本编辑草稿，也不触发切换确认。
    @objc private func scriptSwitchChanged(_ sender: NSSwitch) {
        let scripts = ScriptStore.shared.scripts
        guard scripts.indices.contains(sender.tag) else { return }
        let id = scripts[sender.tag].id
        let enabled = sender.state == .on
        ScriptStore.shared.setEnabled(enabled, for: [id])
        if selectedID == id {
            loadedDraft?.enabled = enabled
            if let index = scripts.firstIndex(where: { $0.id == id }) {
                listTable.reloadData(forRowIndexes: IndexSet(integer: index), columnIndexes: [0])
                updateVisibleRowSelection()
            }
        }
        statusLabel.stringValue = enabled ? L("script.enabled_count", 1) : L("script.disabled_count", 1)
    }

    @objc private func deleteScript() {
        guard let ids = confirmedSelectedIDs() else { return }
        let count = ids.count
        if count > 1 {
            let alert = NSAlert()
            alert.messageText = L("script.delete_selected.confirm_title", count)
            alert.informativeText = L("script.delete_selected.confirm_message")
            alert.addButton(withTitle: L("script.delete_selected.confirm"))
            alert.addButton(withTitle: L("script.unsaved.cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        ScriptStore.shared.remove(ids)
        reloadList(selectingIDs: [], confirmsDiscardChanges: false)
        statusLabel.stringValue = count == 1
            ? L("script.deleted")
            : L("script.deleted_count", count)
    }

    @objc private func updateAll() {
        guard confirmDiscardChanges() else { return }
        let selectedIDs = selectedScriptIDs
        statusLabel.stringValue = L("script.updating")
        ScriptStore.shared.updateAllDetailed { [weak self] count, failed, warnings in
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
            self?.reloadList(selectingIDs: selectedIDs)
            guard !warnings.isEmpty else { return }
            let alert = NSAlert()
            alert.messageText = scriptLocalized("script.update.warningsTitle", fallback: "部分依赖未能更新")
            alert.informativeText = warnings.joined(separator: "\n")
            alert.addButton(withTitle: scriptLocalized("script.ok", fallback: "好"))
            alert.runModal()
        }
    }

    @objc private func runAtChanged() {
        statusLabel.stringValue = ""
    }

    @objc private func saveScript() {
        guard persistCurrentScript() != nil else { return }
        statusLabel.stringValue = L("script.saved")
    }

    @discardableResult
    private func persistCurrentScript() -> UserScript? {
        guard let id = selectedID,
              let index = ScriptStore.shared.scripts.firstIndex(where: { $0.id == id }) else { return nil }
        var script = ScriptStore.shared.scripts[index]
        script.name = nameField.stringValue.isEmpty ? "Script" : nameField.stringValue
        nameField.stringValue = script.name
        script.sourceURL = sourceField.stringValue.isEmpty ? nil : sourceField.stringValue
        // 启停由列表行内开关即时持久化；保存文本时沿用最新状态。
        script.enabled = ScriptStore.shared.scripts[index].enabled
        script.runAtStart = runAtPopup.indexOfSelectedItem == 1
        script.matchPatterns = matchField.stringValue
            .components(separatedBy: CharacterSet(charactersIn: ",\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        script.js = jsText.string
        script.css = cssText.string
        ScriptStore.shared.upsert(script)
        loadedDraft = Draft(script: script)
        if let cell = listTable.view(atColumn: 0, row: index, makeIfNecessary: false) as? ScriptRowView {
            cell.configure(script: script, row: index,
                           selected: listTable.selectedRowIndexes.contains(index),
                           target: self, toggleAction: #selector(scriptSwitchChanged(_:)))
        }
        return script
    }

    @objc private func editMetadata() {
        if isDirty {
            guard persistCurrentScript() != nil else { return }
            statusLabel.stringValue = L("script.saved")
        }
        guard let id = selectedID,
              let script = ScriptStore.shared.scripts.first(where: { $0.id == id }) else { return }
        let controller = ScriptMetadataWindowController(script: script)
        controller.onSave = { [weak self] updated in
            guard let self,
                  let index = ScriptStore.shared.scripts.firstIndex(where: { $0.id == updated.id }) else { return }
            var current = ScriptStore.shared.scripts[index]
            // 元数据窗口只合并它负责的字段，不能覆盖主编辑器里的脚本内容和站点配置。
            current.version = updated.version
            current.description = updated.description
            current.updateURL = updated.updateURL
            current.downloadURL = updated.downloadURL
            current.includePatterns = updated.includePatterns
            current.excludeMatchPatterns = updated.excludeMatchPatterns
            current.excludePatterns = updated.excludePatterns
            current.connect = updated.connect
            current.grant = updated.grant
            current.noframes = updated.noframes
            current.updatedAt = updated.updatedAt ?? Date()
            ScriptStore.shared.upsert(current)
            self.reloadList(selecting: updated.id)
            self.statusLabel.stringValue = scriptLocalized("script.metadata.saved", fallback: "元数据与权限已保存")
        }
        metadataWindow = controller
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - ZIP 导入

    @objc private func importZIP() {
        guard confirmDiscardChanges() else { return }
        guard let hostWindow = editorRootView.window ?? window else { return }
        let panel = NSOpenPanel()
        panel.allowedFileTypes = ["zip"]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = scriptLocalized("script.zip.openMessage", fallback: "选择 Tampermonkey / ScriptCat 脚本 ZIP 备份")
        panel.beginSheetModal(for: hostWindow) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            do {
                let controller = try ScriptZipImportWindowController(archiveURL: url)
                controller.onImport = { [weak self] entries, mode in
                    self?.finishZIPImport(entries, mode: mode) ?? false
                }
                self.zipImportWindow = controller
                controller.showWindow(nil)
                NSApp.activate(ignoringOtherApps: true)
            } catch {
                self.showZIPImportError(error)
            }
        }
    }

    private func showZIPImportError(_ error: Error) {
        let detail = error.localizedDescription
        let alert = NSAlert()
        alert.messageText = scriptLocalized("script.zip.openFailed", fallback: "无法导入 ZIP")
        alert.addButton(withTitle: scriptLocalized("script.ok", fallback: "好"))

        if detail.count > 240 || detail.contains("\n") {
            alert.informativeText = scriptLocalized("script.zip.errorDetails", fallback: "详细信息如下。")

            let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 180))
            scrollView.hasVerticalScroller = true
            scrollView.hasHorizontalScroller = false
            scrollView.autohidesScrollers = true
            scrollView.borderType = .bezelBorder

            let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 178))
            textView.isEditable = false
            textView.isSelectable = true
            textView.isRichText = false
            textView.drawsBackground = false
            textView.font = .monospacedSystemFont(ofSize: Typography.caption, weight: .regular)
            textView.textContainerInset = NSSize(width: 6, height: 6)
            textView.isVerticallyResizable = true
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            textView.textContainer?.widthTracksTextView = true
            textView.textContainer?.containerSize = NSSize(
                width: 500, height: CGFloat.greatestFiniteMagnitude)
            textView.string = detail
            scrollView.documentView = textView
            alert.accessoryView = scrollView
        } else {
            alert.informativeText = detail
        }
        alert.runModal()
    }

    private func finishZIPImport(_ entries: [ScriptZipEntry], mode: ScriptZipConflictMode) -> Bool {
        // 选择 ZIP 与冲突处理期间，主编辑器仍可能产生未保存修改；替换列表前重新确认。
        guard confirmDiscardChanges() else { return false }
        var scripts = ScriptStore.shared.scripts
        var lastImportedID: UUID?
        var inserted = 0
        var replaced = 0
        var skipped = 0
        var replacedIDs = Set<UUID>()

        for entry in entries {
            entry.refreshConflict()
            let conflictIndex = entry.conflictID.flatMap { id in
                scripts.firstIndex(where: { $0.id == id })
            }
            if conflictIndex != nil, mode == .skip {
                skipped += 1
                continue
            }

            var imported = entry.script
            imported.enabled = false
            if let index = conflictIndex, mode == .replace,
               !replacedIDs.contains(scripts[index].id) {
                let old = scripts[index]
                imported.id = old.id
                imported.installedAt = old.installedAt
                if imported.sourceURL == nil { imported.sourceURL = old.sourceURL }
                if imported.updateURL == nil { imported.updateURL = old.updateURL }
                if imported.downloadURL == nil { imported.downloadURL = old.downloadURL }
                scripts[index] = imported
                replacedIDs.insert(old.id)
                lastImportedID = imported.id
                replaced += 1
            } else {
                if conflictIndex != nil { imported.id = UUID() }
                scripts.append(imported)
                lastImportedID = imported.id
                inserted += 1
            }
        }

        if inserted + replaced > 0 {
            ScriptStore.shared.replaceScripts(scripts)
            reloadList(selecting: lastImportedID)
        }
        statusLabel.stringValue = scriptLocalizedFormat(
            "script.zip.importResult",
            fallback: "ZIP 导入：新增 %d，替换 %d，跳过 %d；新导入脚本默认停用",
            inserted, replaced, skipped)
        return true
    }
}

extension ScriptEditorWindowController: NSWindowDelegate {
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !closeConfirmationGranted else { return true }
        guard confirmDiscardChanges() else { return false }
        closeConfirmationGranted = true
        return true
    }

    func windowWillClose(_ notification: Notification) {
        if closeConfirmationGranted {
            closeConfirmationGranted = false
            return
        }
        // 少数关闭路径会绕过 windowShouldClose；这里仍给一次取消机会。
        guard isDirty else { return }
        if confirmDiscardChanges() {
            closeConfirmationGranted = true
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.showEditor()
            }
        }
    }
}

extension ScriptEditorWindowController: NSTableViewDataSource, NSTableViewDelegate {

    func numberOfRows(in tableView: NSTableView) -> Int {
        ScriptStore.shared.scripts.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let scripts = ScriptStore.shared.scripts
        guard scripts.indices.contains(row) else { return nil }
        let identifier = ScriptRowView.reuseID
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? ScriptRowView)
            ?? ScriptRowView(frame: .zero)
        cell.configure(script: scripts[row], row: row,
                       selected: tableView.selectedRowIndexes.contains(row),
                       target: self, toggleAction: #selector(scriptSwitchChanged(_:)))
        return cell
    }

    func tableView(_ tableView: NSTableView,
                   selectionIndexesForProposedSelection proposedSelectionIndexes: IndexSet) -> IndexSet {
        guard !isProgrammaticSelection else { return proposedSelectionIndexes }
        guard proposedSelectionIndexes != tableView.selectedRowIndexes else {
            return proposedSelectionIndexes
        }
        guard confirmDiscardChanges() else { return tableView.selectedRowIndexes }
        return proposedSelectionIndexes
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateVisibleRowSelection()
        guard !isProgrammaticSelection else { return }
        let ids = selectedScriptIDs
        let newID = ids.count == 1 ? ids.first : nil
        if newID != selectedID {
            selectedID = newID
            loadSelection()
        } else {
            updateSelectionState()
        }
    }
}

/// 脚本行：渐变图标、名称、版本/更新时间与行内开关。
private final class ScriptRowView: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("ScriptRowView")

    private let rowBackground = SettingsRowBackground()
    private let iconView = SettingsGradientIcon(size: 28, cornerRadius: 8)
    private let nameLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let toggle = NSSwitch()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseID
        nameLabel.font = Typography.caption(.semibold)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.font = Typography.micro()
        detailLabel.textColor = .tertiaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        toggle.controlSize = .small
        toggle.translatesAutoresizingMaskIntoConstraints = false

        let textStack = NSStackView(views: [nameLabel, detailLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 3
        textStack.translatesAutoresizingMaskIntoConstraints = false
        rowBackground.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rowBackground)
        addSubview(iconView)
        addSubview(textStack)
        addSubview(toggle)

        NSLayoutConstraint.activate([
            rowBackground.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            rowBackground.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            rowBackground.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            rowBackground.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            iconView.leadingAnchor.constraint(equalTo: rowBackground.leadingAnchor, constant: 9),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 9),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -8),
            nameLabel.leadingAnchor.constraint(equalTo: textStack.leadingAnchor),
            nameLabel.trailingAnchor.constraint(equalTo: textStack.trailingAnchor),
            detailLabel.leadingAnchor.constraint(equalTo: textStack.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: textStack.trailingAnchor),
            toggle.trailingAnchor.constraint(equalTo: rowBackground.trailingAnchor, constant: -9),
            toggle.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(script: UserScript, row: Int, selected: Bool,
                   target: AnyObject, toggleAction: Selector) {
        nameLabel.stringValue = script.name
        var parts: [String] = []
        if let version = script.version, !version.isEmpty { parts.append("v\(version)") }
        if !script.enabled {
            parts.append(L("script.disabled"))
        } else if let updated = script.updatedAt {
            parts.append(RelativeDateTimeFormatter().localizedString(for: updated, relativeTo: Date()))
        }
        detailLabel.stringValue = parts.joined(separator: " · ")
        iconView.configure(title: script.name, key: script.id.uuidString, symbol: "chevron.left.forwardslash.chevron.right")
        rowBackground.isRowSelected = selected
        toggle.state = script.enabled ? .on : .off
        toggle.tag = row
        toggle.target = target
        toggle.action = toggleAction
    }

    func setRowSelected(_ selected: Bool) {
        rowBackground.isRowSelected = selected
    }
}
