import AppKit

/// “空间与备份”中的真实本地/WebDAV 备份界面。
/// 无参数 init 是既有 SpacesSettingsPane 的组合契约。
final class BackupSettingsSection: NSObject {
    private let vault: BackupVault
    private let registry: SpaceRegistry?

    private var passwordField: NSSecureTextField!
    private var localSchedulePopup: NSPopUpButton!
    private var retentionField: NSTextField!
    private var localPopup: NSPopUpButton!
    private var localStatusLabel: NSTextField!
    private var localDetailLabel: NSTextField!

    private var webdavURLField: NSTextField!
    private var webdavAccountField: NSTextField!
    private var webdavDirectoryField: NSTextField!
    private var webdavPasswordField: NSSecureTextField!
    private var cloudSchedulePopup: NSPopUpButton!
    private var remoteSpacePopup: NSPopUpButton!
    private var remotePopup: NSPopUpButton!
    private var uploadCloudButton: NSButton!
    private var deleteRemoteButton: NSButton!
    private var cloudStatusLabel: NSTextField!
    private var cloudDetailLabel: NSTextField!

    private var snapshots: [BackupVault.Snapshot] = []
    private var remoteSnapshots: [BackupVault.WebDAVRemoteSnapshot] = []
    private var isBusy = false
    private var remoteRequestGeneration = 0
    private var remoteListTask: Task<Void, Never>?

    deinit {
        remoteListTask?.cancel()
    }

    convenience override init() {
        self.init(vault: BackupVault())
    }

    convenience init(registry: SpaceRegistry) {
        self.init(vault: BackupVault(), registry: registry)
    }

    init(vault: BackupVault, registry: SpaceRegistry? = nil) {
        self.vault = vault
        self.registry = registry ?? (try? SpaceRegistry())
        super.init()
    }

    func makeView() -> NSView {
        passwordField = makeSecureField(
            placeholder: PreviewCopy.t("backup.password.placeholder", "备份密码（不会保存）", "Backup password (not saved)"),
            width: 250
        )
        localPopup = NSPopUpButton()
        localPopup.target = self
        localPopup.action = #selector(localSelectionChanged)
        localSchedulePopup = makePopup([
            PreviewCopy.t("backup.schedule.off", "关闭", "Off"),
            PreviewCopy.t("backup.schedule.daily", "每日", "Daily"),
            PreviewCopy.t("backup.schedule.weekly", "每周", "Weekly")
        ])
        retentionField = makeTextField(placeholder: "7", value: "7", width: 54)
        localStatusLabel = makeStatusLabel()
        localDetailLabel = makeStatusLabel()

        webdavURLField = makeTextField(
            placeholder: "https://dav.example.com/remote.php/dav/files/me",
            value: "",
            width: 280
        )
        webdavAccountField = makeTextField(placeholder: "WebDAV account", value: "", width: 210)
        webdavDirectoryField = makeTextField(placeholder: "PinBar/Backups", value: "", width: 210)
        webdavPasswordField = makeSecureField(
            placeholder: PreviewCopy.t("backup.webdav.password.placeholder", "留空使用 Keychain 中密码", "Leave empty to use Keychain"),
            width: 250
        )
        cloudSchedulePopup = makePopup([
            PreviewCopy.t("backup.schedule.off", "关闭", "Off"),
            PreviewCopy.t("backup.schedule.daily", "每日", "Daily"),
            PreviewCopy.t("backup.schedule.weekly", "每周", "Weekly")
        ])
        remotePopup = NSPopUpButton()
        cloudStatusLabel = makeStatusLabel()
        cloudDetailLabel = makeStatusLabel()

        let createButton = button("backup.local.create", "立即加密备份", "Create", #selector(createLocal))
        let verifyButton = button("backup.local.verify", "校验", "Verify", #selector(verifyLocal))
        let deleteButton = button("backup.local.delete", "删除", "Delete", #selector(deleteLocal))
        let restoreButton = button("backup.local.restore", "覆盖恢复并重启", "Restore & Restart", #selector(restoreLocal))
        let mergeButton = button("backup.local.merge", "合并为新空间", "Merge as New Space", #selector(mergeLocal))
        let refreshButton = button("backup.local.refresh", "刷新列表", "Refresh", #selector(refreshLocal))

        let saveLocalPlan = button("backup.local.plan.save", "保存计划", "Save Schedule", #selector(saveLocalPlan))
        let localActions = PreviewForm.horizontal([createButton, verifyButton, deleteButton, refreshButton], spacing: 7)
        let restoreActions = PreviewForm.horizontal([restoreButton, mergeButton], spacing: 7)
        let retentionControl = PreviewForm.horizontal([
            PreviewForm.inputBox(for: retentionField, width: 54),
            label(PreviewCopy.t("backup.retention.unit", "份（含恢复前快照）", "copies (incl. pre-restore)")),
            saveLocalPlan
        ], spacing: 7)

        let localSection = PreviewForm.section(
            PreviewCopy.t("backup.local.section", "本地加密快照", "Local Encrypted Snapshots"),
            rows: [
                PreviewForm.row(
                    title: PreviewCopy.t("backup.password", "备份密码", "Backup Password"),
                    hint: PreviewCopy.t("backup.password.hint", "用于 AES-256-GCM 加密和 PBKDF2 600,000 次迭代；忘记密码无法恢复，密码不会保存。", "Used for AES-256-GCM and 600,000 PBKDF2 iterations; it is never stored and cannot be recovered."),
                    control: PreviewForm.inputBox(for: passwordField, width: 250)
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("backup.local.selected", "本地版本", "Local Snapshots"),
                    hint: PreviewCopy.t("backup.local.selected.hint", "sidecar 只保存空间、时间、revision、类别与摘要；秘密和文件内容仅在加密包内。", "Sidecars contain identity and hashes only; private files stay inside the encrypted archive."),
                    control: PreviewForm.selectBox(for: localPopup, width: 250)
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("backup.local.actions", "快照操作", "Snapshot Actions"),
                    hint: PreviewCopy.t("backup.local.actions.hint", "恢复前自动创建安全快照；跨空间备份只能合并为新空间。", "A safety snapshot is created before overwrite restore; cross-space archives must be merged as a new space."),
                    control: localActions
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("backup.restore.actions", "恢复方式", "Restore"),
                    control: restoreActions
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("backup.schedule", "自动计划与保留", "Schedule & Retention"),
                    hint: PreviewCopy.t("backup.schedule.hint", "App 运行期间按计划提醒（设置页关闭也会提醒）；到点需输入备份密码，不会保存密码或无人值守执行。", "Reminds while the app is running, even when this section is closed, and asks for the backup password when due; no unattended encryption."),
                    control: PreviewForm.horizontal([localSchedulePopup, retentionControl], spacing: 8)
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("backup.status", "最近状态", "Recent Status"),
                    control: vertical([localStatusLabel, localDetailLabel], width: 390)
                )
            ]
        )

        let saveCloud = button("backup.webdav.save", "保存配置", "Save Config", #selector(saveWebDAV))
        let clearCloudPassword = button("backup.webdav.password.clear", "清除密码", "Clear Password", #selector(clearWebDAVPassword))
        let testCloud = button("backup.webdav.test", "连接测试", "Test", #selector(testConnection))
        uploadCloudButton = button("backup.webdav.upload", "上传当前版本", "Upload", #selector(uploadCurrent))
        remoteSpacePopup = NSPopUpButton()
        remoteSpacePopup.target = self
        remoteSpacePopup.action = #selector(remoteSpaceChanged)
        let listedSpaces = (registry?.spaces ?? []).sorted { $0.createdAt < $1.createdAt }
        for space in listedSpaces {
            let isCurrent = space.id == vault.spaceID
            let badge = isCurrent
                ? " · " + PreviewCopy.t("space.current.badge", "当前", "Current") : ""
            remoteSpacePopup.addItem(withTitle: space.name + badge)
            remoteSpacePopup.lastItem?.representedObject = space.id
        }
        if remoteSpacePopup.numberOfItems == 0 {
            remoteSpacePopup.addItem(withTitle: vault.spaceID)
            remoteSpacePopup.lastItem?.representedObject = vault.spaceID
        }

        let listCloud = button("backup.webdav.list", "刷新远端版本", "List", #selector(refreshRemote))
        let downloadCloud = button("backup.webdav.download", "下载到本地", "Download", #selector(downloadSelected))
        deleteRemoteButton = button("backup.webdav.delete", "删除远端", "Delete", #selector(deleteRemote))
        let saveCloudPlan = button("backup.cloud.plan.save", "保存计划", "Save Schedule", #selector(saveCloudPlan))

        let cloudSection = PreviewForm.section(
            PreviewCopy.t("backup.webdav.section", "WebDAV 版本备份", "WebDAV Versioned Backups"),
            rows: [
                PreviewForm.row(
                    title: PreviewCopy.t("backup.webdav.url", "服务器 URL", "Server URL"),
                    hint: PreviewCopy.t("backup.webdav.url.hint", "不要把账号或密码放进 URL；建议 HTTPS。", "Do not embed credentials in the URL; HTTPS is recommended."),
                    control: PreviewForm.inputBox(for: webdavURLField, width: 280)
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("backup.webdav.account", "账号 / 目录", "Account / Directory"),
                    control: PreviewForm.horizontal([
                        PreviewForm.inputBox(for: webdavAccountField, width: 150),
                        PreviewForm.inputBox(for: webdavDirectoryField, width: 150)
                    ], spacing: 7)
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("backup.webdav.password", "WebDAV 密码", "WebDAV Password"),
                    hint: PreviewCopy.t("backup.webdav.password.hint", "独立 Keychain service，按空间区分；不复用 MCP server secret，也不进入备份。", "Stored in a separate per-space Keychain account, never in MCP secrets or backups."),
                    control: PreviewForm.horizontal([
                        PreviewForm.inputBox(for: webdavPasswordField, width: 190),
                        saveCloud,
                        clearCloudPassword
                    ], spacing: 7)
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("backup.webdav.connection", "连接与上传", "Connection & Upload"),
                    control: PreviewForm.horizontal([testCloud, uploadCloudButton, saveCloudPlan], spacing: 7)
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("backup.webdav.versions", "远端版本", "Remote Versions"),
                    hint: PreviewCopy.t("backup.webdav.versions.hint", "上传前检查 manifest；远端更新或分叉时不会静默覆盖。", "The manifest is checked before upload; newer or diverged remotes are never overwritten silently."),
                    control: PreviewForm.horizontal([
                        PreviewForm.selectBox(for: remoteSpacePopup, width: 142),
                        PreviewForm.selectBox(for: remotePopup, width: 238)
                    ], spacing: 6)
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("backup.webdav.actions", "版本操作", "Version Actions"),
                    control: PreviewForm.horizontal([listCloud, downloadCloud, deleteRemoteButton], spacing: 7)
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("backup.cloud.schedule", "上传计划", "Upload Schedule"),
                    hint: PreviewCopy.t("backup.cloud.schedule.hint", "到点仍需确认备份密码和本地版本；没有可用本地快照时会记录失败。", "When due, backup password and local snapshot selection are required; missing local snapshots are recorded as failure."),
                    control: cloudSchedulePopup
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("backup.cloud.status", "最近成功 / 失败", "Latest Result"),
                    control: vertical([cloudStatusLabel, cloudDetailLabel], width: 390)
                )
            ]
        )

        let footer = NSTextField(wrappingLabelWithString: PreviewCopy.t(
            "backup.footer",
            "仅备份明确列出的配置、用户技能和工作区；不包含 Cookie、网站存储、GM storage、AI API Key、MCP secret/token、代理密码或 WebDAV 密码。恢复当前空间后应立即重启，避免旧的内存单例回写。",
            "Only explicit configuration, user skills and workspaces are included. Cookies, website storage, GM storage, AI API keys, MCP secrets/tokens, proxy passwords and WebDAV passwords are excluded. Restart immediately after an overwrite restore so stale in-memory stores cannot write back."
        ))
        footer.font = .systemFont(ofSize: 10.5)
        footer.textColor = .secondaryLabelColor
        footer.preferredMaxLayoutWidth = 820

        let root = NSStackView(views: [localSection, cloudSection, footer])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 18
        root.translatesAutoresizingMaskIntoConstraints = false
        for view in [localSection, cloudSection, footer] {
            view.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        }

        if let currentItem = remoteSpacePopup.itemArray.first(where: {
            ($0.representedObject as? String) == vault.spaceID
        }) {
            remoteSpacePopup.select(currentItem)
        }
        uploadCloudButton.isEnabled = true
        deleteRemoteButton.isEnabled = true
        loadConfigurationIntoForm()
        refreshLocal()
        if !vault.loadWebDAVConfiguration().baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            refreshRemote()
        } else {
            remotePopup.addItem(withTitle: "配置服务器后可读取远端版本")
            remotePopup.isEnabled = false
            setCloudDetail("尚未配置 WebDAV；本地加密备份仍可使用。")
        }
        refreshStatus()
        NotificationCenter.default.addObserver(
            forName: BackupScheduleCoordinator.statusDidChange,
            object: nil, queue: .main
        ) { [weak self] _ in self?.refreshStatus() }
        return root
    }

    // MARK: - Local actions

    @objc private func createLocal() {
        guard let password = requirePassword() else { return }
        runLocal(
            busy: PreviewCopy.t("backup.busy.create", "正在导出并加密…", "Exporting and encrypting…"),
            operation: { try self.vault.createSnapshot(password: password) },
            completion: { [weak self] snapshot in
                self?.passwordField.stringValue = ""
                self?.vault.recordSuccess(forCloud: false)
                self?.reloadLocalSnapshots(select: snapshot.id)
                self?.refreshStatus()
                self?.setLocalDetail("已创建 \(snapshot.id.prefix(8))，\(snapshot.categories.count) 类资产。")
            }
        )
    }

    @objc private func verifyLocal() {
        guard let snapshot = selectedSnapshot() else { return }
        let password = passwordField.stringValue.isEmpty ? nil : passwordField.stringValue
        runLocal(
            busy: "正在校验…",
            operation: { try self.vault.verify(snapshot, password: password) },
            completion: { [weak self] result in
                self?.vault.recordSuccess(forCloud: false)
                self?.refreshStatus()
                self?.setLocalDetail("校验通过：\(result.archiveBytes) 字节，\(result.assetCount) 个加密资产。")
            }
        )
    }

    @objc private func deleteLocal() {
        guard let snapshot = selectedSnapshot(),
              confirm(title: "删除这个本地快照？", message: "将删除加密 archive 和 sidecar：\(snapshot.id.prefix(8))。此操作不可撤销。", primary: "删除") else { return }
        runLocal(
            busy: "正在删除…",
            operation: { try self.vault.delete(snapshot) },
            completion: { [weak self] _ in
                self?.refreshLocal()
                self?.setLocalDetail("快照已删除。")
            }
        )
    }

    @objc private func restoreLocal() {
        guard let snapshot = selectedSnapshot(), let password = requirePassword() else { return }
        do {
            let preview = try vault.restorePreview(snapshot, password: password)
            guard preview.canOverwriteCurrentSpace else {
                setLocalDetail(preview.warnings.joined(separator: "\n"))
                showAlert(title: "不能覆盖当前空间", message: "该快照属于其他空间，请使用“合并为新空间”。")
                return
            }
        } catch {
            present(error)
            return
        }
        guard confirm(
            title: "覆盖恢复并重启？",
            message: "将先创建恢复前安全快照，再替换当前空间的核心配置、AI/MCP 非敏感配置、技能和工作区。恢复后必须重启；Keychain 中的秘密不会被恢复。",
            primary: "恢复并重启"
        ) else { return }

        runRestoreOnMain(
            busy: "正在创建安全快照并恢复…",
            operation: { try self.vault.restore(snapshot, password: password) },
            completion: { [weak self] result in
                guard let self else { return }
                self.passwordField.stringValue = ""
                self.refreshLocal()
                self.refreshStatus()
                let warnings = result.warnings.isEmpty ? "" : "\n\n警告：\(result.warnings.joined(separator: "\n"))"
                let report = "成功恢复 \(result.restoredCount) 项，跳过 \(result.skippedCount) 项"
                self.setLocalDetail(report)
                let alert = NSAlert()
                alert.messageText = "恢复已提交，需要重启"
                alert.informativeText = "\(report)。\n恢复前快照：\(result.safetySnapshot?.id.prefix(8) ?? "未创建")。\(warnings)\n\n现在重启 PinBar？"
                alert.addButton(withTitle: "立即重启")
                alert.addButton(withTitle: "稍后手动重启")
                if alert.runModal() == .alertFirstButtonReturn {
                    self.restartApplication()
                } else {
                    self.setLocalDetail("重启标记已设置。请尽快手动退出并重新打开 PinBar，避免旧内存数据回写。")
                }
            }
        )
    }

    @objc private func mergeLocal() {
        guard let snapshot = selectedSnapshot(), let password = requirePassword() else { return }
        let name = askText(
            title: "合并为新空间",
            prompt: "新空间名称；不会切换当前空间。",
            defaultValue: "Restored \(Self.dateStamp(snapshot.createdAt))"
        )
        guard let name else { return }
        runLocal(
            busy: "正在创建新空间并导入…",
            operation: { try self.vault.mergeAsNewSpace(snapshot, password: password, name: name) },
            completion: { [weak self] spaceID in
                self?.passwordField.stringValue = ""
                self?.setLocalDetail("已合并到新空间 \(spaceID)。在空间列表中选择它并重启；当前空间未改变。")
            }
        )
    }

    @objc private func refreshLocal() {
        reloadLocalSnapshots(select: nil)
    }

    private func reloadLocalSnapshots(select preferredID: String?) {
        guard let localPopup else { return }
        let selectedID = preferredID
            ?? (localPopup.selectedItem?.representedObject as? String)
            ?? snapshots.first?.id
        snapshots = (try? vault.listSnapshots()) ?? []
        localPopup.removeAllItems()
        for snapshot in snapshots {
            let title = "\(Self.dateFormatter.string(from: snapshot.createdAt)) · r\(snapshot.revision) · \(Self.byteString(snapshot.manifest.byteCount))"
            localPopup.addItem(withTitle: title)
            localPopup.lastItem?.representedObject = snapshot.id
        }
        if snapshots.isEmpty {
            localPopup.addItem(withTitle: "暂无本地快照")
            localPopup.isEnabled = false
        } else {
            localPopup.isEnabled = true
            if let item = localPopup.itemArray.first(where: { ($0.representedObject as? String) == selectedID }) {
                localPopup.select(item)
            }
        }
        localSelectionChanged()
    }

    @objc private func localSelectionChanged() {
        guard let snapshot = selectedSnapshot() else { return }
        localDetailLabel.stringValue = "空间 \(snapshot.manifest.spaceID) · SHA-256 \(snapshot.manifest.sha256.prefix(16))… · \(snapshot.categories.joined(separator: ", "))"
    }

    @objc private func saveLocalPlan() {
        let schedule = BackupVault.Schedule.allCases[max(0, localSchedulePopup.indexOfSelectedItem)]
        let retention = Int(retentionField.stringValue) ?? 0
        guard retention > 0 else {
            present(BackupVault.VaultError.invalidRetention)
            return
        }
        var cloud = vault.loadWebDAVConfiguration()
        cloud.retentionCount = retention
        do {
            try vault.saveWebDAVConfiguration(cloud)
            let protected = Set((try? vault.listSnapshots())?
                .filter { $0.manifest.kind == .preRestore }
                .map(\.manifest.id) ?? [])
            _ = try? vault.applyRetention(keeping: retention, excluding: protected)
            reloadLocalSnapshots(select: nil)
            vault.localSchedule = schedule
            if let interval = schedule.interval {
                let next = vault.status(forCloud: false).lastSuccessAt.map { $0.addingTimeInterval(interval) }
                    ?? Date().addingTimeInterval(interval)
                vault.setNextScheduledDate(next, cloud: false)
            } else {
                vault.setNextScheduledDate(nil, cloud: false)
            }
            refreshStatus()
            setLocalDetail("计划已保存；不会保存备份密码。")
        } catch { present(error) }
    }

    // MARK: - WebDAV actions

    @objc private func saveWebDAV() {
        var configuration = vault.loadWebDAVConfiguration()
        configuration.baseURL = webdavURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        configuration.username = webdavAccountField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        configuration.directory = webdavDirectoryField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        configuration.retentionCount = max(1, Int(retentionField.stringValue) ?? configuration.retentionCount)
        do {
            try vault.saveWebDAVConfiguration(configuration)
            if !webdavPasswordField.stringValue.isEmpty {
                try vault.saveWebDAVPassword(webdavPasswordField.stringValue)
                webdavPasswordField.stringValue = ""
            }
            refreshStatus()
            setCloudDetail("WebDAV 配置已保存；密码仅写入独立 Keychain。")
        } catch { present(error) }
    }

    @objc private func clearWebDAVPassword() {
        do {
            try vault.saveWebDAVPassword(nil)
            webdavPasswordField.stringValue = ""
            setCloudDetail("Keychain 中的 WebDAV 密码已清除。")
        } catch { present(error) }
    }

    @objc private func testConnection() {
        saveVisibleWebDAVIfNeeded()
        let enteredPassword = webdavPasswordField.stringValue
        runAsync(
            busy: "正在测试 WebDAV…",
            operation: { try await self.vault.testWebDAVConnection(password: enteredPassword.isEmpty ? nil : enteredPassword) },
            completion: { [weak self] _ in
                self?.vault.recordSuccess(forCloud: true)
                self?.refreshStatus()
                self?.setCloudDetail("连接成功，PROPFIND 已返回备份目录。")
            }
        )
    }

    @objc private func remoteSpaceChanged() {
        let selected = remoteSpacePopup.selectedItem?.representedObject as? String ?? vault.spaceID
        remoteRequestGeneration &+= 1
        remoteListTask?.cancel()
        vault.remoteSpaceIDOverride = selected == vault.spaceID ? nil : selected
        uploadCloudButton.isEnabled = vault.remoteSpaceIDOverride == nil
        deleteRemoteButton.isEnabled = vault.remoteSpaceIDOverride == nil
        remoteSnapshots = []
        remotePopup.removeAllItems()
        remotePopup.addItem(withTitle: PreviewCopy.t("backup.remote.loading", "点击刷新获取版本", "Refresh to load versions"))
        remotePopup.isEnabled = false
        cloudDetailLabel.stringValue = selected == vault.spaceID
            ? PreviewCopy.t("backup.remote.currentSpace", "正在浏览当前空间的远端版本。", "Browsing remote versions for the current space.")
            : PreviewCopy.t("backup.remote.otherSpace", "正在只读浏览其他空间；下载后请使用“合并为新空间”，上传仍只属于当前空间。", "Read-only browsing of another space. After download, merge as a new space; uploads remain in the current space.")
        refreshRemote()
    }

    @objc private func refreshRemote() {
        guard remotePopup != nil else { return }
        let password = webdavPasswordField.stringValue
        let selectedSpaceID = remoteSpacePopup.selectedItem?.representedObject as? String ?? vault.spaceID
        remoteRequestGeneration &+= 1
        let generation = remoteRequestGeneration
        remoteListTask?.cancel()
        setCloudDetail("正在读取远端版本…")
        remoteListTask = Task { [weak self, vault] in
            do {
                let remotes = try await vault.listRemoteSnapshots(
                    password: password.isEmpty ? nil : password,
                    expectedSpaceID: selectedSpaceID
                )
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self,
                          generation == self.remoteRequestGeneration,
                          self.selectedRemoteSpaceID == selectedSpaceID else { return }
                    self.remoteSnapshots = remotes
                    self.remotePopup.removeAllItems()
                    for remote in remotes {
                        let revision = remote.revision.map { "r\($0)" } ?? remote.fileName
                        let size = remote.size.map { Self.byteString($0) } ?? ""
                        self.remotePopup.addItem(withTitle: "\(revision) · \(size)")
                        self.remotePopup.lastItem?.representedObject = remote.path
                    }
                    if remotes.isEmpty {
                        self.remotePopup.addItem(withTitle: "远端暂无加密档案")
                        self.remotePopup.isEnabled = false
                    } else {
                        self.remotePopup.isEnabled = true
                    }
                    self.setCloudDetail("读取到 \(remotes.count) 个远端 archive。")
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self,
                          generation == self.remoteRequestGeneration,
                          self.selectedRemoteSpaceID == selectedSpaceID else { return }
                    // 自动/手动刷新列表失败只显示在页面状态区，避免阻塞设置窗口。
                    self.vault.recordFailure(forCloud: true, message: error.localizedDescription)
                    self.refreshStatus()
                    self.setCloudDetail("读取远端失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private var selectedRemoteSpaceID: String? {
        remoteSpacePopup?.selectedItem?.representedObject as? String
    }

#if DEBUG
    func testing_selectRemoteSpace(id: String) {
        guard let item = remoteSpacePopup.itemArray.first(where: {
            ($0.representedObject as? String) == id
        }) else { return }
        remoteSpacePopup.select(item)
        remoteSpaceChanged()
    }

    func testing_waitForRemoteListGeneration() async {
        await remoteListTask?.value
    }

    var testing_remoteSnapshotPaths: [String] {
        remoteSnapshots.map(\.path)
    }
#endif

    @objc private func uploadCurrent() {
        guard let snapshot = selectedSnapshot() else {
            present(BackupVault.VaultError.noSnapshots)
            return
        }
        guard let password = requirePassword() else { return }
        upload(snapshot: snapshot, password: password, resolution: nil)
    }

    private func upload(snapshot: BackupVault.Snapshot,
                        password: String,
                        resolution: BackupVault.ConflictResolution?) {
        runAsync(
            busy: resolution == nil ? "正在检查远端 manifest…" : "正在处理冲突并上传…",
            operation: { try await self.vault.upload(snapshot, password: password, resolution: resolution) },
            completion: { [weak self] result in
                guard let self else { return }
                self.passwordField.stringValue = ""
                self.vault.recordSuccess(forCloud: true)
                self.refreshStatus()
                switch result {
                case .uploaded(let manifest):
                    self.setCloudDetail("上传完成，revision \(manifest.revision)。")
                case .skippedIdentical(let manifest):
                    self.setCloudDetail("远端内容相同，未重复上传（revision \(manifest.revision)）。")
                case .keptBoth(let manifest):
                    self.setCloudDetail("已保留为独立冲突系列 \(manifest.archiveID)，原远端未覆盖。")
                case .downloadedRemote(let downloaded):
                    self.setCloudDetail("已下载远端 revision \(downloaded.revision) 到本地，请校验后再恢复。")
                    self.reloadLocalSnapshots(select: downloaded.id)
                }
                self.refreshRemote()
            },
            failure: { [weak self] error in
                if case BackupVault.VaultError.uploadConflict(let decision, let remote) = error {
                    self?.presentConflict(decision: decision, remote: remote, snapshot: snapshot, password: password)
                } else {
                    self?.vault.recordFailure(forCloud: true, message: error.localizedDescription)
                    self?.refreshStatus()
                    self?.present(error)
                }
            }
        )
    }

    private func presentConflict(decision: PBCloudUploadDecision,
                                 remote: PBCloudArchiveManifest?,
                                 snapshot: BackupVault.Snapshot,
                                 password: String) {
        let alert = NSAlert()
        alert.messageText = "远端备份存在冲突"
        let reason: String
        switch decision {
        case .remoteNewer: reason = "远端 revision 比本地新。"
        case .conflict(let conflict): reason = "冲突原因：\(conflict.rawValue)。"
        default: reason = "远端状态已变化。"
        }
        alert.informativeText = reason + " 远端 r\(remote?.revision ?? 0)，本地 r\(snapshot.revision)。请选择保留两者、下载远端，或明确覆盖远端；不会自动合并加密内容。"
        alert.addButton(withTitle: "保留两者")
        alert.addButton(withTitle: "下载远端")
        alert.addButton(withTitle: "仍上传本地")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            upload(snapshot: snapshot, password: password, resolution: .keepBoth)
        case .alertSecondButtonReturn:
            upload(snapshot: snapshot, password: password, resolution: .downloadRemote)
        default:
            upload(snapshot: snapshot, password: password, resolution: .overwriteLocal)
        }
    }

    @objc private func downloadSelected() {
        guard let remote = selectedRemote(),
              let selectedSpaceID = selectedRemoteSpaceID,
              let password = requirePassword() else { return }
        runAsync(
            busy: "正在下载并校验远端档案…",
            operation: {
                try await self.vault.downloadRemote(remote,
                                                    password: password,
                                                    expectedSpaceID: selectedSpaceID)
            },
            completion: { [weak self] snapshot in
                self?.passwordField.stringValue = ""
                self?.vault.recordSuccess(forCloud: true)
                self?.refreshStatus()
                self?.reloadLocalSnapshots(select: snapshot.id)
                self?.setCloudDetail("已下载并校验到本地：\(snapshot.id.prefix(8))。")
            }
        )
    }

    @objc private func deleteRemote() {
        guard let remote = selectedRemote(),
              let selectedSpaceID = selectedRemoteSpaceID,
              selectedSpaceID == vault.spaceID,
              confirm(title: "删除远端版本？", message: "将删除空间 \(selectedSpaceID) 的 \(remote.fileName) 及其本地 sidecar 副本。若它是当前 manifest 指向的版本，manifest 也会被移除。", primary: "删除远端") else { return }
        runAsync(
            busy: "正在删除远端…",
            operation: {
                try await self.vault.deleteRemote(remote, expectedSpaceID: selectedSpaceID)
            },
            completion: { [weak self] _ in
                self?.refreshRemote()
                self?.setCloudDetail("远端版本已删除。")
            }
        )
    }

    @objc private func saveCloudPlan() {
        var configuration = vault.loadWebDAVConfiguration()
        configuration.schedule = BackupVault.Schedule.allCases[max(0, cloudSchedulePopup.indexOfSelectedItem)]
        do {
            try vault.saveWebDAVConfiguration(configuration)
            if let interval = configuration.schedule.interval {
                let next = vault.status(forCloud: true).lastSuccessAt.map { $0.addingTimeInterval(interval) }
                    ?? Date().addingTimeInterval(interval)
                vault.setNextScheduledDate(next, cloud: true)
            } else {
                vault.setNextScheduledDate(nil, cloud: true)
            }
            refreshStatus()
            setCloudDetail("上传计划已保存；到点需要确认备份密码。")
        } catch { present(error) }
    }

    // MARK: - Scheduling / status

    // 计划检查由 App 生命周期内的 BackupScheduleCoordinator 负责；本视图只展示状态。
    @objc private func refreshStatus() {
        guard localStatusLabel != nil else { return }
        let local = vault.status(forCloud: false)
        let cloud = vault.status(forCloud: true)
        localStatusLabel.stringValue = Self.statusText(local, prefix: "本地")
        cloudStatusLabel.stringValue = Self.statusText(cloud, prefix: "WebDAV")
        if let failure = local.lastFailureMessage {
            localDetailLabel.stringValue = "最近失败：\(failure)"
        }
        if let failure = cloud.lastFailureMessage {
            cloudDetailLabel.stringValue = "最近失败：\(failure)"
        }
    }

    private static func statusText(_ status: BackupVault.OperationStatus, prefix: String) -> String {
        var parts: [String] = []
        if let success = status.lastSuccessAt {
            parts.append("成功 \(dateFormatter.string(from: success))")
        } else {
            parts.append("尚无成功记录")
        }
        if let failure = status.lastFailureAt {
            parts.append("失败 \(dateFormatter.string(from: failure))")
        }
        if let next = status.nextScheduledAt {
            parts.append("下次预计 \(dateFormatter.string(from: next))（需确认密码）")
        }
        return prefix + "：" + parts.joined(separator: " · ")
    }

    private func loadConfigurationIntoForm() {
        let configuration = vault.loadWebDAVConfiguration()
        webdavURLField.stringValue = configuration.baseURL
        webdavAccountField.stringValue = configuration.username
        webdavDirectoryField.stringValue = configuration.directory
        retentionField.stringValue = String(configuration.retentionCount)
        cloudSchedulePopup.selectItem(at: BackupVault.Schedule.allCases.firstIndex(of: configuration.schedule) ?? 0)
        localSchedulePopup.selectItem(at: BackupVault.Schedule.allCases.firstIndex(of: vault.localSchedule) ?? 0)
        if webdavDirectoryField.stringValue.isEmpty {
            webdavDirectoryField.stringValue = "PinBar/Backups"
        }
    }

    // MARK: - Helpers

    private func selectedSnapshot() -> BackupVault.Snapshot? {
        guard let id = localPopup?.selectedItem?.representedObject as? String else { return nil }
        return snapshots.first { $0.id == id }
    }

    private func selectedRemote() -> BackupVault.WebDAVRemoteSnapshot? {
        guard let path = remotePopup?.selectedItem?.representedObject as? String else { return nil }
        return remoteSnapshots.first { $0.path == path }
    }

    private func requirePassword() -> String? {
        let value = passwordField.stringValue
        guard !value.isEmpty else {
            present(BackupVault.VaultError.invalidPassword)
            return nil
        }
        return value
    }

    private func saveVisibleWebDAVIfNeeded() {
        guard !webdavURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var configuration = vault.loadWebDAVConfiguration()
        configuration.baseURL = webdavURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        configuration.username = webdavAccountField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        configuration.directory = webdavDirectoryField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        try? vault.saveWebDAVConfiguration(configuration)
        if !webdavPasswordField.stringValue.isEmpty {
            try? vault.saveWebDAVPassword(webdavPasswordField.stringValue)
        }
    }

    private func runLocal<T>(busy: String,
                             operation: @escaping () throws -> T,
                             completion: @escaping (T) -> Void) {
        guard !isBusy else { return }
        isBusy = true
        setLocalDetail(busy)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let value = try operation()
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isBusy = false
                    completion(value)
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isBusy = false
                    self.vault.recordFailure(forCloud: false, message: error.localizedDescription)
                    self.refreshStatus()
                    self.present(error)
                }
            }
        }
    }

    /// 覆盖恢复会同步操作 BackupManager、广告存储、脚本和技能等主线程单例，
    /// 因此不能放在 runLocal 的后台队列；密码学与文件 IO 仍保持同步短任务，
    /// 恢复期间显示阻塞窗口由调用方的 isBusy 状态反馈。
    private func runRestoreOnMain<T>(busy: String,
                                     operation: () throws -> T,
                                     completion: @escaping (T) -> Void) {
        guard !isBusy else { return }
        isBusy = true
        setLocalDetail(busy)
        do {
            let value = try operation()
            isBusy = false
            completion(value)
        } catch {
            isBusy = false
            vault.recordFailure(forCloud: false, message: error.localizedDescription)
            refreshStatus()
            present(error)
        }
    }

    private func runAsync<T>(busy: String,
                             operation: @escaping () async throws -> T,
                             completion: @escaping (T) -> Void,
                             failure: ((Error) -> Void)? = nil) {
        guard !isBusy else { return }
        isBusy = true
        setCloudDetail(busy)
        Task { [weak self] in
            do {
                let value = try await operation()
                await MainActor.run {
                    guard let self else { return }
                    self.isBusy = false
                    completion(value)
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.isBusy = false
                    if let failure {
                        failure(error)
                    } else {
                        self.vault.recordFailure(forCloud: true, message: error.localizedDescription)
                        self.refreshStatus()
                        self.present(error)
                    }
                }
            }
        }
    }

    private func button(_ key: String, _ zh: String, _ en: String, _ action: Selector) -> NSButton {
        PreviewForm.button(PreviewCopy.t(key, zh, en), target: self, action: action)
    }

    private func makePopup(_ titles: [String]) -> NSPopUpButton {
        let popup = NSPopUpButton()
        popup.addItems(withTitles: titles)
        return popup
    }

    private func makeTextField(placeholder: String, value: String, width: CGFloat) -> NSTextField {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: width, height: 24))
        field.placeholderString = placeholder
        field.stringValue = value
        PBTextFieldCellGeometry.install(on: field)
        return field
    }

    private func makeSecureField(placeholder: String, width: CGFloat) -> NSSecureTextField {
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: width, height: 24))
        field.placeholderString = placeholder
        PBTextFieldCellGeometry.install(on: field)
        return field
    }

    private func makeStatusLabel() -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: "")
        label.font = .systemFont(ofSize: 10.5)
        label.textColor = .secondaryLabelColor
        label.preferredMaxLayoutWidth = 380
        return label
    }

    private func label(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 10.5)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func vertical(_ views: [NSView], width: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalToConstant: width).isActive = true
        for view in views { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return stack
    }

    private func setLocalDetail(_ text: String) {
        localDetailLabel?.stringValue = text
    }

    private func setCloudDetail(_ text: String) {
        cloudDetailLabel?.stringValue = text
    }

    private func present(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "备份操作失败"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private func confirm(title: String, message: String, primary: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: primary)
        alert.addButton(withTitle: PreviewCopy.t("cancel", "取消", "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func askText(title: String, prompt: String, defaultValue: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = prompt
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = defaultValue
        PBTextFieldCellGeometry.install(on: field)
        alert.accessoryView = field
        alert.addButton(withTitle: "继续")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    private func restartApplication() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.6; open \"$1\"", "pinbar-backup-restart", Bundle.main.bundleURL.path]
        try? task.run()
        NSApp.terminate(nil)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    private static func dateStamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private static func byteString(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// App 生命周期内的计划提醒器。备份加密密码不会持久化，因此到点必须由用户输入；
/// 取消或失败会安排重试，不会伪造成功状态，也不会自动解决云端冲突。
final class BackupScheduleCoordinator: NSObject {
    static let statusDidChange = Notification.Name("pinbar.backup.statusDidChange")
    static let shared = BackupScheduleCoordinator()

    private var timer: Timer?
    private var isPromptVisible = false
    private var isRunning = false
    private let vault = BackupVault()

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            self?.checkSchedule()
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func checkSchedule() {
        guard !isPromptVisible, !isRunning else { return }
        let now = Date()
        let local = vault.status(forCloud: false)
        let cloud = vault.status(forCloud: true)
        let localDue = local.nextScheduledAt.map { $0 <= now } ?? false
        let cloudDue = cloud.nextScheduledAt.map { $0 <= now } ?? false
        guard localDue || cloudDue else { return }

        isPromptVisible = true
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "计划备份需要确认密码"
        alert.informativeText = "PinBar 不会保存备份密码。输入密码以执行本次计划；取消则 15 分钟后再次提醒。"
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        PBTextFieldCellGeometry.install(on: field)
        alert.accessoryView = field
        alert.addButton(withTitle: "执行")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        let response = alert.runModal()
        isPromptVisible = false

        guard response == .alertFirstButtonReturn, !field.stringValue.isEmpty else {
            postpone(localDue: localDue, cloudDue: cloudDue)
            return
        }
        let password = field.stringValue
        field.stringValue = ""
        isRunning = true
        if localDue { vault.recordAttempt(forCloud: false) }
        if cloudDue { vault.recordAttempt(forCloud: true) }
        if localDue {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let self else { return }
                do {
                    let snapshot = try self.vault.createSnapshot(password: password, kind: .scheduled)
                    self.vault.recordSuccess(forCloud: false)
                    self.completeScheduled(forCloud: false, success: true)
                    self.notifyChanged()
                    if cloudDue {
                        Task { await self.uploadScheduled(snapshot: snapshot, password: password) }
                    } else {
                        Task { @MainActor in self.isRunning = false }
                    }
                } catch {
                    self.vault.recordFailure(forCloud: false, message: error.localizedDescription)
                    self.completeScheduled(forCloud: false, success: false)
                    if cloudDue {
                        self.vault.recordFailure(forCloud: true, message: "本地快照未完成，云端计划未执行：\(error.localizedDescription)")
                        self.completeScheduled(forCloud: true, success: false)
                    }
                    self.notifyChanged()
                    Task { @MainActor in self.isRunning = false }
                }
            }
        } else {
            Task { [weak self] in
                guard let self else { return }
                defer { Task { @MainActor in self.isRunning = false } }
                do {
                    guard let snapshot = try self.vault.latestSnapshot() else {
                        self.vault.recordFailure(forCloud: true, message: "计划上传时没有本地快照")
                        self.completeScheduled(forCloud: true, success: false)
                        self.notifyChanged()
                        return
                    }
                    _ = try await self.vault.upload(snapshot, password: password, resolution: nil)
                    self.vault.recordSuccess(forCloud: true)
                    self.completeScheduled(forCloud: true, success: true)
                    self.notifyChanged()
                } catch {
                    self.vault.recordFailure(forCloud: true, message: error.localizedDescription)
                    self.completeScheduled(forCloud: true, success: false)
                    self.notifyChanged()
                }
            }
        }
    }

    private func uploadScheduled(snapshot: BackupVault.Snapshot, password: String) async {
        defer { Task { @MainActor in self.isRunning = false } }
        do {
            _ = try await vault.upload(snapshot, password: password, resolution: nil)
            vault.recordSuccess(forCloud: true)
            completeScheduled(forCloud: true, success: true)
        } catch {
            // 冲突必须由用户在设置页明确选择，不能在计划任务中静默覆盖。
            vault.recordFailure(forCloud: true, message: error.localizedDescription)
            completeScheduled(forCloud: true, success: false)
        }
        notifyChanged()
    }

    private func completeScheduled(forCloud cloud: Bool, success: Bool) {
        let schedule = cloud
            ? vault.loadWebDAVConfiguration().schedule
            : vault.localSchedule
        // 成功后进入下一个 daily/weekly 周期；失败/冲突 15 分钟后提醒，避免每分钟弹窗。
        let next = schedule.nextScheduledDate(after: Date(), succeeded: success)
        vault.setNextScheduledDate(next, cloud: cloud)
    }

    private func postpone(localDue: Bool, cloudDue: Bool) {
        let next = Date().addingTimeInterval(15 * 60)
        if localDue { vault.setNextScheduledDate(next, cloud: false) }
        if cloudDue { vault.setNextScheduledDate(next, cloud: true) }
        notifyChanged()
    }

    private func notifyChanged() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.statusDidChange, object: nil)
        }
    }
}


/// 自签名 WebDAV 证书的明确信任决定。指纹按“主机 + 叶子证书 SHA-256”保存，
/// 证书更换后必须重新确认；该例外不进入备份，也不是密码或 secret。
enum PBWebDAVTrustPrompt {
    private static let storageKey = "pinbar.webdav.trustedCertificates.v1"
    private static let lock = NSLock()
    private static var sessionApprovals: Set<String> = []

    static func evaluate(_ trust: SecTrust, host: String) -> Bool {
        if SecTrustEvaluateWithError(trust, nil) { return true }
        guard let fingerprint = leafFingerprint(trust) else { return false }
        let key = "\(host.lowercased())|\(fingerprint)"
        if isTrusted(key) { return true }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return false }

        var approved = false
        let show = {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "WebDAV 服务器证书不受信任"
            alert.informativeText = "主机：\(host)\n叶子证书 SHA-256：\(fingerprint)\n\n仅在确认这是你的 NAS 且指纹无误时继续。证书更换后会再次询问。"
            alert.addButton(withTitle: "始终信任此证书")
            alert.addButton(withTitle: "仅本次信任")
            alert.addButton(withTitle: "取消")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                savePersistent(key)
                approved = true
            case .alertSecondButtonReturn:
                lock.lock(); sessionApprovals.insert(key); lock.unlock()
                approved = true
            default:
                approved = false
            }
        }
        if Thread.isMainThread { show() } else { DispatchQueue.main.sync(execute: show) }
        return approved
    }

    private static func leafFingerprint(_ trust: SecTrust) -> String? {
        let certificate: SecCertificate?
        if #available(macOS 12.0, *) {
            certificate = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
        } else {
            certificate = SecTrustGetCertificateAtIndex(trust, 0)
        }
        guard let certificate else { return nil }
        let data = SecCertificateCopyData(certificate) as Data
        return PBCloudArchiveHashing.sha256Hex(data)
    }

    private static func isTrusted(_ key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if sessionApprovals.contains(key) { return true }
        return (SpaceContext.defaults.stringArray(forKey: storageKey) ?? []).contains(key)
    }

    private static func savePersistent(_ key: String) {
        lock.lock(); defer { lock.unlock() }
        var values = SpaceContext.defaults.stringArray(forKey: storageKey) ?? []
        if !values.contains(key) { values.append(key) }
        SpaceContext.defaults.set(values, forKey: storageKey)
    }
}
