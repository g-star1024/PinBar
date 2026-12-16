import AppKit

/// “空间与备份”设置页的空间与工作区部分。
/// 备份 UI 由 `BackupSettingsSection` 组合，避免本控制器继续膨胀。
final class SpacesSettingsPane: NSObject {
    private let registry: SpaceRegistry
    private let workspaceStore: WorkspaceStore
    private let stack = NSStackView()
    private var spacePopup: NSPopUpButton!
    private var workspacePopup: NSPopUpButton!
    private var workspaceIndexLabel: NSTextField!
    private var reloadWorkspaceButton: NSButton!
    private var statusLabel: NSTextField!
    private var selectedSpaceID: String?

    init(registry: SpaceRegistry) {
        self.registry = registry
        workspaceStore = .shared
        super.init()
        registry.requestCurrentSpaceIfNeeded(SpaceContext.spaceID)
    }

    func makeView() -> NSView {
        spacePopup = NSPopUpButton()
        spacePopup.target = self
        spacePopup.action = #selector(spaceSelectionChanged)
        let addSpace = button("space.create", "新建空间", "New Space", #selector(createSpace))
        let renameSpace = button("space.rename", "重命名", "Rename", #selector(renameSpace))
        let switchSpace = button("space.switch", "切换并重启", "Switch & Restart", #selector(switchSpace))
        let deleteSpace = button("space.delete", "删除", "Delete", #selector(deleteSpace))
        let retryCleanup = button("space.delete.retry", "重试清理", "Retry Cleanup", #selector(retryPendingDeletion))
        let spaceActions = PreviewForm.horizontal([addSpace, renameSpace, switchSpace, deleteSpace, retryCleanup], spacing: 7)

        workspacePopup = NSPopUpButton()
        workspacePopup.target = self
        let saveWorkspace = button("workspace.save", "保存当前为工作区", "Save Current", #selector(saveWorkspace))
        let updateWorkspace = button("workspace.update", "更新", "Update", #selector(updateWorkspace))
        let restoreWorkspace = button("workspace.restore", "恢复", "Restore", #selector(restoreWorkspace))
        let renameWorkspace = button("workspace.rename", "重命名", "Rename", #selector(renameWorkspace))
        let deleteWorkspace = button("workspace.delete", "删除", "Delete", #selector(deleteWorkspace))
        reloadWorkspaceButton = button("workspace.reload", "重新读取索引", "Reload Index", #selector(reloadWorkspaceIndex))
        reloadWorkspaceButton.isHidden = true
        let workspaceActions = PreviewForm.horizontal([saveWorkspace, updateWorkspace, restoreWorkspace, renameWorkspace, deleteWorkspace, reloadWorkspaceButton], spacing: 7)
        workspaceIndexLabel = NSTextField(wrappingLabelWithString: "")
        workspaceIndexLabel.font = .systemFont(ofSize: 11)
        workspaceIndexLabel.textColor = .systemRed
        workspaceIndexLabel.preferredMaxLayoutWidth = 580
        workspaceIndexLabel.isHidden = true

        statusLabel = NSTextField(wrappingLabelWithString: "")
        statusLabel.font = .systemFont(ofSize: 10.5)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.preferredMaxLayoutWidth = 580

        let websiteDataHint: String
        if SpaceContext.supportsIsolatedWebsiteDataStore {
            websiteDataHint = PreviewCopy.t("space.current.hint", "完整隔离偏好、书签、站点数据、脚本、AI/MCP、技能和会话；切换后自动重启", "Isolates preferences, bookmarks, site data, scripts, AI/MCP, skills and sessions; switching restarts PinBar")
        } else {
            websiteDataHint = PreviewCopy.t("space.current.shared_website_data_warning", "偏好、书签、脚本、AI/MCP、技能和会话按空间隔离；但 macOS 11–13 无法使用独立 WKWebsiteDataStore，Cookie、localStorage、IndexedDB 与缓存可能在空间之间共享。请勿把这些空间当作不同账号的强隔离环境。", "Preferences, bookmarks, scripts, AI/MCP, skills and sessions are separate. On macOS 11–13, independent WKWebsiteDataStore pools are unavailable: cookies, localStorage, IndexedDB and caches may be shared across spaces. Do not treat them as strongly isolated accounts.")
        }

        let spaceSection = PreviewForm.section(
            PreviewCopy.t("space.section", "配置空间", "Configuration Spaces"),
            rows: [
                PreviewForm.row(
                    title: PreviewCopy.t("space.current", "当前空间", "Current Space"),
                    hint: websiteDataHint,
                    control: PreviewForm.selectBox(for: spacePopup, width: 210)
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("space.actions", "空间管理", "Manage Spaces"),
                    hint: PreviewCopy.t("space.actions.hint", "默认空间不可删除；当前空间需先切换后删除", "The default space cannot be deleted; switch away before deleting the current one"),
                    control: spaceActions
                )
            ]
        )

        let workspaceSection = PreviewForm.section(
            PreviewCopy.t("workspace.section", "本地工作区", "Local Workspaces"),
            rows: [
                PreviewForm.row(
                    title: PreviewCopy.t("workspace.saved", "已保存工作区", "Saved Workspaces"),
                    hint: PreviewCopy.t("workspace.saved.hint", "保存标签、当前标签、面板尺寸和站点覆盖；恢复不会删除其他资产", "Stores tabs, active tab, panel size and site overrides; restoring never removes other assets"),
                    control: PreviewForm.selectBox(for: workspacePopup, width: 210)
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("workspace.actions", "工作区操作", "Workspace Actions"),
                    hint: PreviewCopy.t("workspace.actions.hint", "无效 URL 会在恢复报告中列出，不会执行其中的指令", "Invalid URLs are listed in the restore report and their instructions are never executed"),
                    control: workspaceActions
                )
            ]
        )

        let backup = BackupSettingsSection(registry: registry).makeView()
        let content = NSStackView(views: [spaceSection, workspaceSection, workspaceIndexLabel, statusLabel, backup])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 18
        content.translatesAutoresizingMaskIntoConstraints = false
        for view in [spaceSection, workspaceSection, workspaceIndexLabel, statusLabel].compactMap({ $0 }) + [backup] {
            let width = view.widthAnchor.constraint(equalTo: content.widthAnchor)
            width.priority = .init(999)
            width.isActive = true
        }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = content
        content.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor, constant: 18).isActive = true
        content.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor, constant: -18).isActive = true
        content.topAnchor.constraint(equalTo: scroll.contentView.topAnchor, constant: 4).isActive = true
        let width = content.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor, constant: -36)
        width.priority = .init(999)
        width.isActive = true
        // 让 documentView 按内容的 fitting 高度扩展，而不是被压缩到 clip 高度；
        // 否则高备份表单会与 section 标题重叠，滚动视图也没有可滚动范围。
        let bottom = content.bottomAnchor.constraint(greaterThanOrEqualTo: backup.bottomAnchor, constant: 24)
        bottom.priority = .required
        bottom.isActive = true
        refresh()
        return scroll
    }


    private func button(_ key: String, _ zh: String, _ en: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: PreviewCopy.t(key, zh, en), target: self, action: action)
        button.applySubtleStyle()
        return button
    }

    private func refresh() {
        spacePopup.removeAllItems()
        for space in registry.spaces.sorted(by: { $0.createdAt < $1.createdAt }) {
            let current = space.id == registry.currentSpaceID ? " · \(PreviewCopy.t("space.current.badge", "当前", "Current"))" : ""
            spacePopup.addItem(withTitle: space.name + current)
            spacePopup.lastItem?.representedObject = space.id
        }
        if registry.pendingDeletions.contains(where: { $0.keychainCleanupPending }) {
            for pending in registry.pendingDeletions where !registry.spaces.contains(where: { $0.id == pending.space.id }) {
                spacePopup.addItem(withTitle: pending.space.name + " · " + PreviewCopy.t("space.delete.pending", "待清理", "Cleanup Pending"))
                spacePopup.lastItem?.representedObject = pending.space.id
            }
        }
        let selected = selectedSpaceID ?? registry.currentSpaceID
        if let item = spacePopup.itemArray.first(where: { ($0.representedObject as? String) == selected }) {
            spacePopup.select(item)
        }
        workspacePopup.removeAllItems()
        if let indexError = workspaceStore.indexError {
            workspacePopup.addItem(withTitle: PreviewCopy.t(
                "workspace.index.damaged", "工作区索引损坏，已禁止覆盖", "Workspace index damaged; writes are blocked"
            ))
            workspacePopup.isEnabled = false
            reloadWorkspaceButton.isHidden = false
            workspaceIndexLabel.isHidden = false
            workspaceIndexLabel.stringValue = indexError.localizedDescription + " "
                + PreviewCopy.t("workspace.index.reload_hint",
                                "请先备份并修复或恢复 workspaces.json，再点“重新读取索引”。",
                                "Back up and repair or restore workspaces.json, then click Reload Index.")
            return
        }
        reloadWorkspaceButton.isHidden = true
        workspaceIndexLabel.isHidden = true
        workspaceIndexLabel.stringValue = ""
        for workspace in workspaceStore.workspaces {
            workspacePopup.addItem(withTitle: workspace.name)
            workspacePopup.lastItem?.representedObject = workspace.id
        }
        if workspacePopup.numberOfItems == 0 {
            workspacePopup.addItem(withTitle: PreviewCopy.t("workspace.empty", "暂无已保存工作区", "No saved workspaces"))
            workspacePopup.isEnabled = false
        } else {
            workspacePopup.isEnabled = true
        }
    }

    @objc private func spaceSelectionChanged() {
        selectedSpaceID = spacePopup.selectedItem?.representedObject as? String
    }

    @objc private func createSpace() {
        guard let name = askText(title: PreviewCopy.t("space.create.title", "新建配置空间", "New Space"),
                                 prompt: PreviewCopy.t("space.name", "空间名称", "Space name"),
                                 defaultValue: "") else { return }
        do {
            let space = try registry.createSpace(name: name)
            selectedSpaceID = space.id
            refresh()
            setStatus(PreviewCopy.t("space.created", "空间已创建。选择后可切换并重启。", "Space created. Select it to switch and restart."))
        } catch { setStatus(error.localizedDescription) }
    }

    @objc private func renameSpace() {
        let id = selectedSpaceID ?? registry.currentSpaceID
        guard let current = registry.space(id: id),
              let name = askText(title: PreviewCopy.t("space.rename.title", "重命名空间", "Rename Space"),
                                 prompt: PreviewCopy.t("space.name", "空间名称", "Space name"),
                                 defaultValue: current.name) else { return }
        do { try registry.renameSpace(id: id, to: name); refresh() }
        catch { setStatus(error.localizedDescription) }
    }

    @objc private func switchSpace() {
        guard let id = selectedSpaceID else { return }
        guard id != registry.currentSpaceID else { return }
        let alert = NSAlert()
        alert.messageText = PreviewCopy.t("space.switch.confirm_title", "切换空间并重启 PinBar？", "Switch space and restart PinBar?")
        var message = PreviewCopy.t("space.switch.confirm_message", "重启会关闭当前网页、脚本和 MCP 连接。请先保存正在编辑的内容。", "Restarting closes current webpages, scripts and MCP connections. Save edits first.")
        if !SpaceContext.supportsIsolatedWebsiteDataStore {
            message += "\n\n" + PreviewCopy.t("space.switch.shared_website_data_warning", "当前系统为 macOS 11–13：Cookie、登录状态、localStorage 与缓存可能继续与其他空间共享，切换空间不等于退出网站账号。", "On macOS 11–13, cookies, sign-in state, localStorage and caches may remain shared with other spaces. Switching spaces does not sign you out of websites.")
        }
        alert.informativeText = message
        alert.addButton(withTitle: PreviewCopy.t("space.switch", "切换并重启", "Switch & Restart"))
        alert.addButton(withTitle: PreviewCopy.t("cancel", "取消", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try registry.requestSwitch(to: id)
            UserDefaults.standard.set(id, forKey: SpaceContext.currentSpaceIDKey)
            restartApplication()
        } catch { setStatus(error.localizedDescription) }
    }

    @objc private func deleteSpace() {
        guard let id = selectedSpaceID, id != SpaceID.defaultSpaceID else {
            setStatus(PreviewCopy.t("space.default.protected", "默认空间不可删除。", "The default space cannot be deleted."))
            return
        }
        guard id != registry.currentSpaceID else {
            setStatus(PreviewCopy.t("space.current.protected", "请先切换到其他空间，再删除当前空间。", "Switch to another space before deleting the current one."))
            return
        }
        let alert = NSAlert()
        alert.messageText = PreviewCopy.t("space.delete.title", "删除这个空间？", "Delete this space?")
        alert.informativeText = PreviewCopy.t("space.delete.message", "空间中的偏好、脚本和配置将被删除。网站数据可一并删除；此操作不可撤销。", "Preferences, scripts and configuration will be deleted. Website data can also be removed. This cannot be undone.")
        alert.addButton(withTitle: PreviewCopy.t("space.delete.confirm", "删除空间及网站数据", "Delete Space & Website Data"))
        alert.addButton(withTitle: PreviewCopy.t("space.delete.keep_browsing", "删除配置但保留目录", "Delete Configuration, Keep Directory"))
        alert.addButton(withTitle: PreviewCopy.t("cancel", "取消", "Cancel"))
        let response = alert.runModal()
        guard response != .alertThirdButtonReturn else { return }
        if response == .alertFirstButtonReturn {
            if #available(macOS 14.0, *) {
                Task {
                    do {
                        try await registry.deleteWebsiteData(for: id)
                        let result = try registry.deleteSpace(id: id, deleteBrowsingData: true)
                        await MainActor.run { reportDeletion(result, preserved: false) }
                    } catch {
                        await MainActor.run { setStatus(error.localizedDescription) }
                    }
                }
            } else {
                // 旧系统没有按 identifier 清除 WKWebsiteDataStore 的 API；不能假装网站数据已删除。
                // 与“保留目录”一样删除 registry 记录并移出活动命名空间，同时明确保留其目录。
                do {
                    let result = try registry.deleteSpace(id: id, deleteBrowsingData: false)
                    reportDeletion(result, preserved: true)
                } catch { setStatus(error.localizedDescription) }
            }
        } else if response == .alertSecondButtonReturn {
            do {
                let result = try registry.deleteSpace(id: id, deleteBrowsingData: false)
                reportDeletion(result, preserved: true)
            } catch { setStatus(error.localizedDescription) }
        }
    }

    @objc private func retryPendingDeletion() {
        guard let id = selectedSpaceID,
              let pending = registry.pendingDeletions.first(where: { $0.space.id == id }) else {
            setStatus(PreviewCopy.t("space.delete.no_pending", "没有需要重试的删除清理。", "There is no pending deletion cleanup."))
            return
        }
        do {
            let result = try registry.deleteSpace(id: id,
                                                  deleteBrowsingData: !pending.preserveDirectory)
            if result.pending {
                setStatus(result.errorDescription ?? PreviewCopy.t("space.delete.pending_status", "部分删除未完成，请重试清理。", "Deletion is incomplete. Retry cleanup."))
            } else {
                selectedSpaceID = nil
                setStatus(PreviewCopy.t("space.delete.complete", "空间目录与凭据已清理。", "Space directory and credentials are fully removed."))
            }
            refresh()
        } catch {
            setStatus(error.localizedDescription)
        }
    }

    private func reportDeletion(_ result: SpaceRegistry.DeletionResult, preserved: Bool) {
        if result.pending {
            setStatus(result.errorDescription ?? PreviewCopy.t("space.delete.pending_status", "部分删除未完成，请重试清理。", "Deletion is incomplete. Retry cleanup."))
            selectedSpaceID = result.spaceID
        } else if preserved {
            setStatus(PreviewCopy.t("space.website_data.old_os_done", "配置空间已删除；网站数据目录已保留/移出活动命名空间。", "Configuration space deleted; its website data directory was preserved or moved out of the active namespace."))
            selectedSpaceID = nil
        } else {
            selectedSpaceID = nil
        }
        refresh()
    }

    @objc private func reloadWorkspaceIndex() {
        workspaceStore.reload()
        refresh()
        if workspaceStore.indexError == nil {
            setStatus(PreviewCopy.t("workspace.index.reloaded", "工作区索引已重新读取。", "Workspace index reloaded."))
        }
    }

    @objc private func saveWorkspace() {
        guard let name = askText(title: PreviewCopy.t("workspace.save.title", "保存工作区", "Save Workspace"),
                                 prompt: PreviewCopy.t("workspace.name", "工作区名称", "Workspace name"),
                                 defaultValue: "") else { return }
        do {
            let workspace = try PanelManager.shared.mainPanel.browser.currentWorkspaceSnapshot(name: name)
            try workspaceStore.create(name: name, tabs: workspace.tabs,
                                      activeTabIndex: workspace.activeTabIndex,
                                      panelWidth: workspace.panelWidth,
                                      panelHeight: workspace.panelHeight,
                                      siteOverrides: workspace.siteOverrides,
                                      moduleToggles: workspace.moduleToggles)
            refresh()
        } catch { setStatus(error.localizedDescription) }
    }

    @objc private func updateWorkspace() {
        guard let id = workspacePopup.selectedItem?.representedObject as? UUID,
              let old = workspaceStore.workspace(id: id),
              let current = try? PanelManager.shared.mainPanel.browser.currentWorkspaceSnapshot(name: old.name) else { return }
        var updated = old
        updated.tabs = current.tabs
        updated.activeTabIndex = current.activeTabIndex
        updated.panelWidth = current.panelWidth
        updated.panelHeight = current.panelHeight
        updated.siteOverrides = current.siteOverrides
        updated.moduleToggles = current.moduleToggles
        do { try workspaceStore.update(updated); refresh() } catch { setStatus(error.localizedDescription) }
    }

    @objc private func restoreWorkspace() {
        guard let id = workspacePopup.selectedItem?.representedObject as? UUID,
              let workspace = workspaceStore.workspace(id: id) else { return }
        let report = PanelManager.shared.mainPanel.browser.restoreWorkspace(workspace)
        if report.invalidURLs.isEmpty {
            setStatus(PreviewCopy.t("workspace.restored", "已恢复 \(report.restoredTabCount) 个标签。", "Restored \(report.restoredTabCount) tabs."))
        } else {
            setStatus(PreviewCopy.t("workspace.restored.partial", "已恢复 \(report.restoredTabCount) 个标签；无效 URL：", "Restored \(report.restoredTabCount) tabs; invalid URLs:") + " " + report.invalidURLs.joined(separator: ", "))
        }
        PanelManager.shared.applyPanelSize()
    }

    @objc private func renameWorkspace() {
        guard let id = workspacePopup.selectedItem?.representedObject as? UUID,
              let workspace = workspaceStore.workspace(id: id) else { return }
        guard let name = askText(title: PreviewCopy.t("workspace.rename.title", "重命名工作区", "Rename Workspace"),
                                 prompt: PreviewCopy.t("workspace.name", "工作区名称", "Workspace name"),
                                 defaultValue: workspace.name) else { return }
        do { try workspaceStore.rename(id: id, to: name); refresh() }
        catch { setStatus(error.localizedDescription) }
    }

    @objc private func deleteWorkspace() {
        guard let id = workspacePopup.selectedItem?.representedObject as? UUID else { return }
        do { try workspaceStore.delete(id: id); refresh() }
        catch { setStatus(error.localizedDescription) }
    }

    private func workspaceID() -> UUID? { workspacePopup.selectedItem?.representedObject as? UUID }

    private func askText(title: String, prompt: String, defaultValue: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = prompt
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = defaultValue
        PBTextFieldCellGeometry.install(on: field)
        alert.accessoryView = field
        alert.addButton(withTitle: PreviewCopy.t("save", "保存", "Save"))
        alert.addButton(withTitle: PreviewCopy.t("cancel", "取消", "Cancel"))
        alert.window.initialFirstResponder = field
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    private func setStatus(_ text: String) { statusLabel.stringValue = text }

    private func restartApplication() {
        let configuration = URLSessionConfiguration.default
        configuration.httpShouldSetCookies = false
        let bundleURL = Bundle.main.bundleURL
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.6; open \"$1\"", "pinbar-restart", bundleURL.path]
        try? task.run()
        NSApp.terminate(nil)
    }
}

private extension SpaceRegistry {
    func requestCurrentSpaceIfNeeded(_ id: String) {
        guard space(id: id) != nil, currentSpaceID != id else { return }
        try? requestSwitch(to: id)
    }
}
