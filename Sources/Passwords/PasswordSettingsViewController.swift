import AppKit
import LocalAuthentication

/// 密码管理器设置页。所有密码操作通过全局 vault；该控制器不把明文写入 UserDefaults。
final class PasswordSettingsViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let vault: PasswordVaultStore
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let masterField = NSSecureTextField()
    private let confirmField = NSSecureTextField()
    private let recoveryField = NSSecureTextField()
    private let touchIDSwitch = NSSwitch()
    private let autofillSwitch = NSSwitch()
    private let autoSaveSwitch = NSSwitch()
    private let searchField = NSSearchField()
    private let tableView = NSTableView()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private let unlockButton = NSButton()
    private let biometricUnlockButton = NSButton()
    private let setupButton = NSButton()
    private let addButton = NSButton()
    private let lockButton = NSButton()
    private let exportButton = NSButton()
    private let importButton = NSButton()
    private let browserImportButton = NSButton()
    private let recoveryRow = NSStackView()
    private let confirmRow = NSStackView()
    private let preferencesStack = NSStackView()
    private var entries: [PasswordEntry] = []
    private var clipboardClearWork: DispatchWorkItem?
    private var clipboardPassword: String?
    private var clipboardChangeCount = 0
    private var lockObserver: NSObjectProtocol?
    private var searchTopToPreferences: NSLayoutConstraint?
    private var searchTopToAuthentication: NSLayoutConstraint?

    init(vault: PasswordVaultStore = .shared) {
        self.vault = vault
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let lockObserver { NotificationCenter.default.removeObserver(lockObserver) }
    }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 660, height: 520))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        statusLabel.font = Typography.caption()
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)

        masterField.placeholderString = LT("Passwords", "master.placeholder")
        confirmField.placeholderString = LT("Passwords", "master.confirm")
        recoveryField.placeholderString = LT("Passwords", "recovery.placeholder")
        masterField.setAccessibilityIdentifier("pinbar.passwords.master")
        confirmField.setAccessibilityIdentifier("pinbar.passwords.confirm")
        recoveryField.setAccessibilityIdentifier("pinbar.passwords.recovery")
        setupButton.setAccessibilityIdentifier("pinbar.passwords.setup")
        unlockButton.setAccessibilityIdentifier("pinbar.passwords.unlock")
        [masterField, confirmField, recoveryField].forEach {
            // 必须保留 NSSecureTextFieldCell，并复制 placeholder、bezel、
            // editable/selectable 等配置；直接换成空白 cell 会让输入框看似消失。
            PBTextFieldCellGeometry.install(on: $0)
            $0.translatesAutoresizingMaskIntoConstraints = false
            $0.font = .systemFont(ofSize: 12)
            $0.controlSize = .small
            $0.heightAnchor.constraint(equalToConstant: 24).isActive = true
        }
        [masterField, confirmField].forEach {
            $0.widthAnchor.constraint(equalToConstant: 210).isActive = true
        }
        recoveryField.widthAnchor.constraint(equalToConstant: 280).isActive = true

        setupButton.title = LT("Passwords", "action.setup")
        setupButton.target = self
        setupButton.action = #selector(setupVault)
        setupButton.bezelStyle = .rounded
        unlockButton.title = LT("Passwords", "action.unlock")
        unlockButton.target = self
        unlockButton.action = #selector(unlockWithPassword)
        unlockButton.bezelStyle = .rounded
        biometricUnlockButton.title = LT("Passwords", "action.touchid_unlock")
        biometricUnlockButton.target = self
        biometricUnlockButton.action = #selector(unlockWithTouchID)
        biometricUnlockButton.bezelStyle = .rounded
        touchIDSwitch.target = self
        touchIDSwitch.action = #selector(toggleTouchID)
        autofillSwitch.target = self
        autofillSwitch.action = #selector(toggleAutofill)
        autoSaveSwitch.target = self
        autoSaveSwitch.action = #selector(toggleAutoSave)

        searchField.placeholderString = LT("Passwords", "search.placeholder")
        searchField.target = self
        searchField.action = #selector(searchChanged)
        searchField.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("entry"))
        column.title = LT("Passwords", "list.site")
        column.width = 360
        tableView.addTableColumn(column)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.headerView = nil
        tableView.rowHeight = 48
        tableView.target = self
        tableView.doubleAction = #selector(editSelected)
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.setAccessibilityIdentifier("pinbar.passwords.table")

        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel.font = Typography.body()
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        addButton.title = LT("Passwords", "action.add")
        addButton.target = self
        addButton.action = #selector(addEntry)
        lockButton.title = LT("Passwords", "action.lock")
        lockButton.target = self
        lockButton.action = #selector(lockVault)
        exportButton.title = LT("Passwords", "action.export")
        exportButton.target = self
        exportButton.action = #selector(exportEncryptedBackup)
        importButton.title = LT("Passwords", "action.import")
        importButton.target = self
        importButton.action = #selector(importEncryptedBackup)
        browserImportButton.title = LT("Passwords", "action.import_browser")
        browserImportButton.target = self
        browserImportButton.action = #selector(importBrowserPasswords)
        browserImportButton.setAccessibilityIdentifier("pinbar.passwords.import_browser")
        [addButton, lockButton, exportButton, importButton, browserImportButton].forEach {
            $0.bezelStyle = .rounded
            $0.translatesAutoresizingMaskIntoConstraints = false
        }

        let masterRow = NSStackView(views: [masterField, setupButton, unlockButton, biometricUnlockButton])
        masterRow.orientation = .horizontal
        masterRow.alignment = .centerY
        masterRow.spacing = 8
        masterRow.translatesAutoresizingMaskIntoConstraints = false
        recoveryRow.addArrangedSubview(recoveryField)
        recoveryRow.addArrangedSubview(NSTextField(labelWithString: LT("Passwords", "recovery.hint")))
        recoveryRow.orientation = .horizontal
        recoveryRow.spacing = 8
        recoveryRow.translatesAutoresizingMaskIntoConstraints = false
        confirmRow.addArrangedSubview(confirmField)
        confirmRow.addArrangedSubview(NSTextField(labelWithString: LT("Passwords", "master.confirm_hint")))
        confirmRow.orientation = .horizontal
        confirmRow.spacing = 8
        confirmRow.translatesAutoresizingMaskIntoConstraints = false
        let authStack = NSStackView(views: [masterRow, confirmRow, recoveryRow])
        authStack.orientation = .vertical
        authStack.alignment = .leading
        authStack.spacing = 8
        authStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(authStack)

        let touchLabel = NSTextField(wrappingLabelWithString: LT("Passwords", "touchid.toggle"))
        let autofillLabel = NSTextField(wrappingLabelWithString: LT("Passwords", "autofill.toggle"))
        let autoSaveLabel = NSTextField(wrappingLabelWithString: LT("Passwords", "autosave.toggle"))
        let touchRow = NSStackView(views: [touchIDSwitch, touchLabel])
        let autofillRow = NSStackView(views: [autofillSwitch, autofillLabel])
        let autoSaveRow = NSStackView(views: [autoSaveSwitch, autoSaveLabel])
        preferencesStack.addArrangedSubview(touchRow)
        preferencesStack.addArrangedSubview(autofillRow)
        preferencesStack.addArrangedSubview(autoSaveRow)
        preferencesStack.orientation = .vertical
        preferencesStack.alignment = .leading
        preferencesStack.spacing = 7
        preferencesStack.translatesAutoresizingMaskIntoConstraints = false
        touchRow.translatesAutoresizingMaskIntoConstraints = false
        autofillRow.translatesAutoresizingMaskIntoConstraints = false
        autoSaveRow.translatesAutoresizingMaskIntoConstraints = false
        touchLabel.maximumNumberOfLines = 2
        autofillLabel.maximumNumberOfLines = 3
        autoSaveLabel.maximumNumberOfLines = 3
        touchLabel.font = .systemFont(ofSize: 11)
        autofillLabel.font = .systemFont(ofSize: 11)
        autoSaveLabel.font = .systemFont(ofSize: 11)
        view.addSubview(preferencesStack)

        let actionStack = NSStackView(views: [addButton, browserImportButton, lockButton, exportButton, importButton])
        actionStack.orientation = .horizontal
        actionStack.spacing = 8
        actionStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(actionStack)
        view.addSubview(searchField)
        view.addSubview(scroll)
        view.addSubview(emptyLabel)

        masterField.setAccessibilityLabel(LT("Passwords", "master.placeholder"))
        confirmField.setAccessibilityLabel(LT("Passwords", "master.confirm"))
        recoveryField.setAccessibilityLabel(LT("Passwords", "recovery.placeholder"))
        searchField.setAccessibilityLabel(LT("Passwords", "search.placeholder"))
        tableView.setAccessibilityLabel(LT("Passwords", "list.site"))
        touchIDSwitch.setAccessibilityLabel(LT("Passwords", "touchid.toggle"))
        autofillSwitch.setAccessibilityLabel(LT("Passwords", "autofill.toggle"))
        autoSaveSwitch.setAccessibilityLabel(LT("Passwords", "autosave.toggle"))
        autoSaveSwitch.setAccessibilityIdentifier("pinbar.passwords.autosave")

        lockObserver = NotificationCenter.default.addObserver(
            forName: PasswordVaultStore.didLockNotification,
            object: vault, queue: .main
        ) { [weak self] _ in
            // 与密码协调器相同：在 MainActor 上同步处理，避免 lock() 返回后
            // 旧条目或剪贴板状态还留在可见 UI 中。
            MainActor.assumeIsolated { self?.handleVaultLock() }
        }

        searchTopToPreferences = searchField.topAnchor.constraint(
            equalTo: preferencesStack.bottomAnchor, constant: 12)
        searchTopToAuthentication = searchField.topAnchor.constraint(
            equalTo: authStack.bottomAnchor, constant: 16)
        searchTopToPreferences?.isActive = true
        NSLayoutConstraint.activate([
            statusLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),

            authStack.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 12),
            authStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            authStack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -4),
            preferencesStack.topAnchor.constraint(equalTo: authStack.bottomAnchor, constant: 10),
            preferencesStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            preferencesStack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -4),

            searchField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            searchField.widthAnchor.constraint(equalToConstant: 250),
            actionStack.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            actionStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            actionStack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -4),

            scroll.topAnchor.constraint(equalTo: actionStack.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16),
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -40)
        ])
        refresh()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        refresh()
    }

    private func refresh() {
        let state = vault.state
        let setup = state == .notSetup
        let locked = state == .locked
        masterField.isHidden = state == .unlocked
        masterField.isEnabled = state != .unlocked
        confirmRow.isHidden = !setup
        confirmField.isHidden = !setup
        confirmField.isEnabled = setup
        recoveryRow.isHidden = !locked
        recoveryField.isHidden = !locked
        recoveryField.isEnabled = locked
        setupButton.isHidden = !setup
        unlockButton.isHidden = !locked
        biometricUnlockButton.isHidden = !locked || !PasswordVaultKeychain.biometricsAvailable
        if !PasswordVaultKeychain.biometricsAvailable {
            biometricUnlockButton.isHidden = true
        }
        preferencesStack(isHidden: state != .unlocked)
        searchField.isEnabled = state == .unlocked
        addButton.isEnabled = state == .unlocked
        exportButton.isEnabled = state == .unlocked
        importButton.isEnabled = state == .unlocked
        browserImportButton.isEnabled = state == .unlocked
        lockButton.isEnabled = state == .unlocked
        touchIDSwitch.isEnabled = state == .unlocked && PasswordVaultKeychain.biometricsAvailable
        touchIDSwitch.state = vault.hasBiometricUnlock() ? .on : .off
        autofillSwitch.state = Preferences.bool(.passwordAutofillEnabled) ? .on : .off
        autoSaveSwitch.state = Preferences.bool(.passwordAutoSaveEnabled) ? .on : .off
        autoSaveSwitch.isEnabled = state == .unlocked && Preferences.bool(.passwordAutofillEnabled)
        entries = filteredEntries
        tableView.reloadData()
        let count = vault.entries.count
        statusLabel.stringValue = stateText(count: count)
        emptyLabel.isHidden = !entries.isEmpty
        emptyLabel.stringValue = emptyText
        masterField.stringValue = ""
        confirmField.stringValue = ""
        recoveryField.stringValue = ""
    }

    private func preferencesStack(isHidden: Bool) {
        preferencesStack.isHidden = isHidden
        searchTopToPreferences?.isActive = !isHidden
        searchTopToAuthentication?.isActive = isHidden
    }

    private func handleVaultLock() {
        clipboardClearWork?.cancel()
        clipboardClearWork = nil
        clipboardPassword = nil
        entries.removeAll()
        tableView.reloadData()
        refresh()
    }

    private var filteredEntries: [PasswordEntry] {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return vault.entries.sorted { $0.title < $1.title } }
        return vault.entries.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || $0.username.localizedCaseInsensitiveContains(query)
                || $0.website.localizedCaseInsensitiveContains(query)
        }.sorted { $0.title < $1.title }
    }

    private var emptyText: String {
        switch vault.state {
        case .notSetup: return LT("Passwords", "empty.setup")
        case .locked: return LT("Passwords", "empty.locked")
        case .unlocked:
            return searchField.stringValue.isEmpty
                ? LT("Passwords", "empty.entries")
                : LT("Passwords", "empty.search")
        }
    }

    private func stateText(count: Int) -> String {
        switch vault.state {
        case .notSetup: return LT("Passwords", "state.not_setup")
        case .locked: return LT("Passwords", "state.locked")
        case .unlocked: return LT("Passwords", "state.unlocked", count)
        }
    }

    @objc private func setupVault() {
        guard masterField.stringValue == confirmField.stringValue else {
            showError(PasswordVaultError.invalidPassword)
            return
        }
        do {
            let recovery = try vault.setup(masterPassword: masterField.stringValue)
            if !Preferences.bool(.passwordAutofillEnabled) {
                // 首次创建只开启“保存时询问”；不会静默保存或自动提交。
                Preferences.set(true, for: .passwordAutofillEnabled)
            }
            presentRecoveryKey(recovery)
            refresh()
        } catch { showError(error) }
    }

    @objc private func unlockWithPassword() {
        do {
            if !recoveryField.stringValue.isEmpty {
                try vault.unlock(recoveryKey: recoveryField.stringValue)
            } else {
                try vault.unlock(masterPassword: masterField.stringValue)
            }
            refresh()
        } catch { showError(error) }
    }

    @objc private func unlockWithTouchID() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.vault.unlockWithBiometrics()
                self.refresh()
            } catch {
                if Self.isAuthenticationCancellation(error) {
                    // 系统认证取消/失败后提供设备密码回退，不绕过 Keychain。
                    do {
                        try await self.vault.unlockWithDevicePasswordFallback()
                        self.refresh()
                    } catch { self.showError(error) }
                    return
                }
                self.showError(error)
            }
        }
    }

    private static func isAuthenticationCancellation(_ error: Error) -> Bool {
        if case PasswordVaultError.biometricsFailed = error { return true }
        if let vaultError = error as? PasswordVaultError,
           case .keychain(let status) = vaultError,
           status == errSecUserCanceled || status == errSecAuthFailed {
            return true
        }
        let nsError = error as NSError
        return nsError.domain == LAError.errorDomain
            && [LAError.userCancel.rawValue, LAError.appCancel.rawValue,
                LAError.authenticationFailed.rawValue, LAError.userFallback.rawValue]
                .contains(nsError.code)
    }

    @objc private func toggleTouchID() {
        do {
            try vault.setBiometricsEnabled(touchIDSwitch.state == .on)
            statusLabel.stringValue = LT("Passwords", "touchid.updated")
        } catch {
            touchIDSwitch.state = vault.hasBiometricUnlock() ? .on : .off
            showError(error)
        }
    }

    @objc private func toggleAutofill() {
        let enabled = autofillSwitch.state == .on
        Preferences.set(enabled, for: .passwordAutofillEnabled)
        if !enabled {
            Preferences.set(false, for: .passwordAutoSaveEnabled)
            autoSaveSwitch.state = .off
        }
        refresh()
    }

    @objc private func toggleAutoSave() {
        let enabled = autoSaveSwitch.state == .on
        if enabled && !Preferences.bool(.passwordAutofillEnabled) {
            Preferences.set(true, for: .passwordAutofillEnabled)
        }
        Preferences.set(enabled, for: .passwordAutoSaveEnabled)
        refresh()
    }

    @objc private func lockVault() {
        vault.lock()
        refresh()
    }

    @objc private func searchChanged() {
        entries = filteredEntries
        tableView.reloadData()
        emptyLabel.isHidden = !entries.isEmpty
        emptyLabel.stringValue = emptyText
    }

    @objc private func addEntry() {
        presentEditor(nil)
    }

    @objc private func editSelected() {
        let row = tableView.selectedRow
        guard entries.indices.contains(row) else { return }
        presentEditor(entries[row])
    }

    @objc private func copyPassword(_ sender: NSButton) {
        let row = sender.tag
        guard vault.state == .unlocked, entries.indices.contains(row) else {
            handleVaultLock()
            return
        }
        let password = entries[row].password
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(password, forType: .string)
        clipboardChangeCount = pasteboard.changeCount
        clipboardPassword = password
        clipboardClearWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let current = NSPasteboard.general
            // 只清理本次写入且之后未被其他 App 替换的剪贴板内容。
            if current.changeCount == self.clipboardChangeCount,
               current.string(forType: .string) == self.clipboardPassword {
                current.clearContents()
            }
            self.clipboardPassword = nil
            self.clipboardClearWork = nil
        }
        clipboardClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
        statusLabel.stringValue = LT("Passwords", "copied")
    }

    private func presentEditor(_ entry: PasswordEntry?) {
        let alert = NSAlert()
        alert.messageText = entry == nil ? LT("Passwords", "editor.add_title") : LT("Passwords", "editor.edit_title")
        alert.addButton(withTitle: LT("Passwords", "action.save"))
        alert.addButton(withTitle: LT("Passwords", "action.cancel"))
        if entry != nil {
            alert.addButton(withTitle: LT("Passwords", "action.delete"))
        }
        let fields = PasswordEntryEditor(entry: entry)
        alert.accessoryView = fields
        let response = alert.runModal()
        guard vault.state == .unlocked else {
            handleVaultLock()
            return
        }
        if response == .alertThirdButtonReturn, let entry {
            let confirm = NSAlert()
            confirm.messageText = LT("Passwords", "delete.confirm", entry.title)
            confirm.addButton(withTitle: LT("Passwords", "action.delete"))
            confirm.addButton(withTitle: LT("Passwords", "action.cancel"))
            guard confirm.runModal() == .alertFirstButtonReturn else { return }
            do { try vault.delete(id: entry.id); refresh() } catch { showError(error) }
            return
        }
        guard response == .alertFirstButtonReturn else { return }
        let value = fields.makeEntry(existing: entry)
        do {
            if let entry {
                var updated = value
                updated.id = entry.id
                try vault.update(updated)
            } else {
                try vault.add(value)
            }
            refresh()
        } catch { showError(error) }
    }

    private func presentRecoveryKey(_ key: String) {
        let alert = NSAlert()
        alert.messageText = LT("Passwords", "recovery.title")
        alert.informativeText = LT("Passwords", "recovery.message", key)
        alert.addButton(withTitle: LT("Passwords", "recovery.saved"))
        alert.runModal()
    }

    @objc private func exportEncryptedBackup() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "PinBar-Passwords-\(Self.dateStamp()).pbbc"
        panel.allowedFileTypes = ["pbbc"]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let password = askBackupPassword(export: true) else { return }
        do {
            let data = try vault.makeEncryptedBackup(password: password)
            try data.write(to: url, options: .completeFileProtectionUnlessOpen)
            statusLabel.stringValue = LT("Passwords", "export.done")
        } catch { showError(error) }
    }

    @objc private func importEncryptedBackup() {
        let panel = NSOpenPanel()
        panel.allowedFileTypes = ["pbbc"]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let password = askBackupPassword(export: false) else { return }
        do {
            let data = try Data(contentsOf: url)
            try vault.restoreEncryptedBackup(data, password: password)
            refresh()
        } catch { showError(error) }
    }

    @objc private func importBrowserPasswords() {
        let panel = NSOpenPanel()
        panel.allowedFileTypes = ["csv"]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = LT("Passwords", "import_browser.panel_message")
        panel.prompt = LT("Passwords", "import_browser.choose")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let file = try BrowserPasswordCSVImporter.parse(Data(contentsOf: url))
            let result = try vault.importBrowserPasswords(file)
            refresh()

            let alert = NSAlert()
            alert.messageText = LT("Passwords", "import_browser.result_title")
            alert.informativeText = LT("Passwords", "import_browser.result_message",
                                       result.added, result.duplicates, result.invalid)
            alert.alertStyle = result.added == 0 && result.invalid > 0 ? .warning : .informational
            alert.addButton(withTitle: LT("Passwords", "action.continue"))
            alert.runModal()
        } catch {
            showError(error)
        }
    }

    private func askBackupPassword(export: Bool) -> String? {
        let alert = NSAlert()
        alert.messageText = LT("Passwords", export ? "backup.export_password" : "backup.import_password")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: LT("Passwords", "action.continue"))
        alert.addButton(withTitle: LT("Passwords", "action.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    private func showError(_ error: Error) {
        statusLabel.stringValue = error.localizedDescription
        statusLabel.textColor = .systemRed
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            self?.statusLabel.textColor = .secondaryLabelColor
        }
    }

    private static func dateStamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard entries.indices.contains(row) else { return nil }
        let entry = entries[row]
        let cell = NSTableCellView()
        let title = NSTextField(labelWithString: entry.title.isEmpty ? entry.website : entry.title)
        title.font = .systemFont(ofSize: 13, weight: .medium)
        let detail = NSTextField(labelWithString: entry.username + " · " + entry.website)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        [title, detail].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            $0.lineBreakMode = .byTruncatingTail
            cell.addSubview($0)
        }
        let copy = NSButton(title: LT("Passwords", "action.copy"), target: self,
                            action: #selector(copyPassword(_:)))
        copy.tag = row
        copy.bezelStyle = .inline
        copy.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(copy)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            title.topAnchor.constraint(equalTo: cell.topAnchor, constant: 5),
            title.trailingAnchor.constraint(lessThanOrEqualTo: copy.leadingAnchor, constant: -8),
            detail.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            detail.trailingAnchor.constraint(lessThanOrEqualTo: copy.leadingAnchor, constant: -8),
            copy.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            copy.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }
}

private final class PasswordEntryEditor: NSView {
    private let titleField = NSTextField()
    private let usernameField = NSTextField()
    private let passwordField = NSSecureTextField()
    private let websiteField = NSTextField()
    private let notesField = NSTextField()

    init(entry: PasswordEntry?) {
        super.init(frame: NSRect(x: 0, y: 0, width: 360, height: 164))
        let rows: [(String, NSTextField)] = [
            (LT("Passwords", "field.title"), titleField),
            (LT("Passwords", "field.username"), usernameField),
            (LT("Passwords", "field.password"), passwordField),
            (LT("Passwords", "field.website"), websiteField),
            (LT("Passwords", "field.notes"), notesField)
        ]
        var previous: NSView?
        for (label, field) in rows {
            let text = NSTextField(labelWithString: label)
            text.font = .systemFont(ofSize: 12)
            field.cell = field is NSSecureTextField
                ? PBVerticallyCenteredSecureTextFieldCell()
                : PBVerticallyCenteredTextFieldCell()
            field.translatesAutoresizingMaskIntoConstraints = false
            text.translatesAutoresizingMaskIntoConstraints = false
            addSubview(text)
            addSubview(field)
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo: leadingAnchor),
                text.widthAnchor.constraint(equalToConstant: 82),
                text.centerYAnchor.constraint(equalTo: field.centerYAnchor),
                field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 90),
                field.trailingAnchor.constraint(equalTo: trailingAnchor),
                field.heightAnchor.constraint(equalToConstant: 24)
            ])
            if let previous {
                field.topAnchor.constraint(equalTo: previous.bottomAnchor, constant: 8).isActive = true
            } else {
                field.topAnchor.constraint(equalTo: topAnchor, constant: 4).isActive = true
            }
            previous = field
        }
        titleField.stringValue = entry?.title ?? ""
        usernameField.stringValue = entry?.username ?? ""
        passwordField.stringValue = entry?.password ?? ""
        websiteField.stringValue = entry?.website ?? ""
        notesField.stringValue = entry?.notes ?? ""
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func makeEntry(existing: PasswordEntry?) -> PasswordEntry {
        PasswordEntry(id: existing?.id ?? UUID(),
                      title: titleField.stringValue,
                      username: usernameField.stringValue,
                      password: passwordField.stringValue,
                      website: websiteField.stringValue,
                      notes: notesField.stringValue,
                      createdAt: existing?.createdAt ?? Date(),
                      updatedAt: Date())
    }
}
