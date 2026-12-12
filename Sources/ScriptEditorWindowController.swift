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
    private var enabledSwitch: NSSwitch!
    private var runAtPopup: NSPopUpButton!
    private var matchField: NSTextField!
    private var jsText: NSTextView!
    private var cssText: NSTextView!
    private var statusLabel: NSTextField!
    private var installField: NSTextField!
    private var metadataButton: NSButton!
    private var saveButton: NSButton!
    private var deleteButton: NSButton!
    private var enableSelectedButton: NSButton!
    private var disableSelectedButton: NSButton!
    private var selectionLabel: NSTextField!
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

        // ---- 左列：列表 + 工具条 ----
        let table = NSTableView()
        table.headerView = nil
        table.rowHeight = 32
        table.intercellSpacing = NSSize(width: 0, height: 2)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.width = 200
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = true

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = Radius.control + 2
        scroll.layer?.cornerCurve = .continuous
        scroll.layer?.borderWidth = 1
        scroll.layer?.borderColor = NSColor.separatorColor.withDynamicAlphaComponent(0.45)
            .resolvedCGColor(for: NSApp.effectiveAppearance)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        listTable = table

        let newButton = NSButton(title: L("script.new"), target: self, action: #selector(newScript))
        newButton.applySubtleStyle(font: .systemFont(ofSize: Typography.body, weight: .medium))
        let installFieldLocal = NSTextField()
        installFieldLocal.placeholderString = L("script.url.placeholder")
        installFieldLocal.font = Typography.caption()
        installField = installFieldLocal
        let installButton = NSButton(title: L("script.install"), target: self,
                                     action: #selector(installFromURL))
        installButton.applySubtleStyle(font: .systemFont(ofSize: Typography.body, weight: .medium))
        let delete = NSButton(title: L("script.delete_selected"), target: self,
                              action: #selector(deleteScript))
        delete.applyDangerStyle(font: .systemFont(ofSize: Typography.body, weight: .medium))
        delete.isEnabled = false
        deleteButton = delete
        let updateButton = NSButton(title: L("script.update_all"), target: self,
                                    action: #selector(updateAll))
        updateButton.applySubtleStyle(font: .systemFont(ofSize: Typography.body, weight: .medium))
        let enableSelected = NSButton(title: L("script.enable_selected"), target: self,
                                      action: #selector(enableSelectedScripts))
        enableSelected.applySubtleStyle(font: .systemFont(ofSize: Typography.body, weight: .medium))
        enableSelected.isEnabled = false
        enableSelectedButton = enableSelected
        let disableSelected = NSButton(title: L("script.disable_selected"), target: self,
                                       action: #selector(disableSelectedScripts))
        disableSelected.applySubtleStyle(font: .systemFont(ofSize: Typography.body, weight: .medium))
        disableSelected.isEnabled = false
        disableSelectedButton = disableSelected
        let zipButton = NSButton(title: scriptLocalized("script.zip.button", fallback: "导入 ZIP"),
                                 target: self, action: #selector(importZIP))
        zipButton.applySubtleStyle(font: .systemFont(ofSize: Typography.body, weight: .medium))

        let installRow = NSStackView(views: [installFieldLocal, installButton])
        installRow.orientation = .horizontal
        installRow.spacing = 4
        installFieldLocal.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let toolRow = NSStackView(views: [newButton, deleteButton, updateButton])
        toolRow.orientation = .horizontal
        toolRow.spacing = 6
        let batchRow = NSStackView(views: [enableSelectedButton, disableSelectedButton])
        batchRow.orientation = .horizontal
        batchRow.spacing = 6
        batchRow.distribution = .fillEqually
        let selection = NSTextField(labelWithString: "")
        selection.font = Typography.caption()
        selection.textColor = .secondaryLabelColor
        selection.lineBreakMode = .byTruncatingTail
        selectionLabel = selection
        let archiveRow = NSStackView(views: [zipButton])
        archiveRow.orientation = .horizontal
        archiveRow.spacing = 6

        let leftColumn = NSStackView(views: [scroll, installRow, toolRow, batchRow, selectionLabel, archiveRow])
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
        enabledLabel.font = Typography.caption()

        runAtPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        runAtPopup.addItems(withTitles: [L("script.runat.end"), L("script.runat.start")])
        runAtPopup.target = self
        runAtPopup.action = #selector(runAtChanged)

        let metaRow = NSStackView(views: [nameField, enabledLabel, enabledSwitch])
        metaRow.orientation = .horizontal
        metaRow.spacing = 8
        nameField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let sourceRow = NSStackView(views: [sourceField, runAtPopup])
        sourceRow.orientation = .horizontal
        sourceRow.spacing = 8
        sourceField.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let matchHint = NSTextField(labelWithString: L("script.match.hint"))
        matchHint.font = Typography.mini()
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
        statusLabel.font = Typography.micro()
        statusLabel.textColor = .secondaryLabelColor

        let save = NSButton(title: L("script.save"), target: self, action: #selector(saveScript))
        save.applyPrimaryStyle(font: .systemFont(ofSize: Typography.body, weight: .semibold))
        save.keyEquivalent = "s"
        save.keyEquivalentModifierMask = .command
        saveButton = save

        let metadata = NSButton(title: scriptLocalized("script.metadata.button", fallback: "元数据与权限"),
                                target: self, action: #selector(editMetadata))
        metadata.applySubtleStyle(font: .systemFont(ofSize: Typography.body, weight: .medium))
        metadataButton = metadata

        let bottomRow = NSStackView(views: [statusLabel, NSView(), metadata, saveButton])
        bottomRow.orientation = .horizontal
        bottomRow.spacing = 8
        bottomRow.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let editColumn = NSStackView(views: [metaRow, sourceRow,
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
        l.font = Typography.caption(.semibold)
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
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = Radius.control + 2
        scroll.layer?.cornerCurve = .continuous
        scroll.layer?.borderWidth = 1
        scroll.layer?.borderColor = NSColor.separatorColor.withDynamicAlphaComponent(0.45)
            .resolvedCGColor(for: NSApp.effectiveAppearance)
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
        enableSelectedButton.isEnabled = hasSelection
        disableSelectedButton.isEnabled = hasSelection
        selectionLabel.stringValue = L("script.selected_count", count)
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
            enabledSwitch.state = .off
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
        enabledSwitch.state = script.enabled ? .on : .off
        runAtPopup.selectItem(at: script.runAtStart ? 1 : 0)
        loadedDraft = Draft(script: script)
    }

    private func setFieldsEnabled(_ on: Bool) {
        [nameField, sourceField, matchField, runAtPopup].forEach { $0.isEnabled = on }
        enabledSwitch.isEnabled = on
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
        current.enabled = enabledSwitch.state == .on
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

    @objc private func enableSelectedScripts() {
        setSelectedEnabled(true)
    }

    @objc private func disableSelectedScripts() {
        setSelectedEnabled(false)
    }

    private func setSelectedEnabled(_ enabled: Bool) {
        guard let ids = confirmedSelectedIDs() else { return }
        ScriptStore.shared.setEnabled(enabled, for: ids)
        reloadList(selectingIDs: ids, confirmsDiscardChanges: false)
        statusLabel.stringValue = enabled
            ? L("script.enabled_count", ids.count)
            : L("script.disabled_count", ids.count)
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

    @objc private func enabledChanged() {
        statusLabel.stringValue = ""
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
        script.enabled = enabledSwitch.state == .on
        script.runAtStart = runAtPopup.indexOfSelectedItem == 1
        script.matchPatterns = matchField.stringValue
            .components(separatedBy: CharacterSet(charactersIn: ",\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        script.js = jsText.string
        script.css = cssText.string
        ScriptStore.shared.upsert(script)
        loadedDraft = Draft(script: script)
        if let cell = listTable.view(atColumn: 0, row: index, makeIfNecessary: false) as? NSTableCellView {
            cell.textField?.stringValue = script.name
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
        let script = ScriptStore.shared.scripts[row]
        let cell = NSTableCellView()
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.backgroundColor = script.enabled
            ? NSColor.systemGreen.cgColor : NSColor.tertiaryLabelColor.cgColor
        dot.layer?.cornerRadius = 3
        dot.translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: script.name)
        label.font = Typography.body()
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.textField = label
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
