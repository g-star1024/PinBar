import AppKit
import LocalAuthentication

/// 密码管理器设置页。锁定时只展示名称、站点和账号；秘密字段始终来自已解锁的 vault entries。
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
    private let advancedButton = NSButton()
    private let exportButton = NSButton()
    private let importButton = NSButton()
    private let browserImportButton = NSButton()
    private let recoveryToggleButton = NSButton()
    private let authCard = DynamicColorView()
    private let authTitle = NSTextField(labelWithString: "")
    private let authHint = NSTextField(wrappingLabelWithString: "")
    private let masterRow = NSStackView()
    private let confirmRow = NSStackView()
    private let secondaryAuthRow = NSStackView()
    private var tableTopToAuth: NSLayoutConstraint?
    private var tableTopToToolbar: NSLayoutConstraint?
    private var advancedPopover: NSPopover?
    private var rows: [PasswordCatalogEntry] = []
    private var recoveryMode = false
    private var clipboardClearWork: DispatchWorkItem?
    private var clipboardPassword: String?
    private var clipboardChangeCount = 0
    private var lockObserver: NSObjectProtocol?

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
        configureFields()
        configureButtons()
        configureTable()
        configureAuthentication()
        configureLayout()
        configureAdvancedPopover()
        configureAccessibility()

        lockObserver = NotificationCenter.default.addObserver(
            forName: PasswordVaultStore.didLockNotification,
            object: vault, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleVaultLock() }
        }
        refresh()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        refresh()
    }

    private func configureFields() {
        statusLabel.font = Typography.caption()
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        masterField.placeholderString = LT("Passwords", "master.placeholder")
        confirmField.placeholderString = LT("Passwords", "master.confirm")
        recoveryField.placeholderString = LT("Passwords", "recovery.placeholder")
        masterField.setAccessibilityIdentifier("pinbar.passwords.master")
        confirmField.setAccessibilityIdentifier("pinbar.passwords.confirm")
        recoveryField.setAccessibilityIdentifier("pinbar.passwords.recovery")
        [masterField, confirmField, recoveryField].forEach {
            // 保留 NSSecureTextFieldCell 的密码编辑能力和垂直居中几何。
            PBTextFieldCellGeometry.install(on: $0)
            $0.translatesAutoresizingMaskIntoConstraints = false
            $0.font = .systemFont(ofSize: 12)
            $0.controlSize = .small
            $0.heightAnchor.constraint(equalToConstant: 24).isActive = true
            $0.target = self
            $0.action = #selector(fieldSubmitted(_:))
        }
        [masterField, confirmField].forEach {
            $0.widthAnchor.constraint(equalToConstant: 210).isActive = true
        }
        recoveryField.widthAnchor.constraint(equalToConstant: 280).isActive = true

        searchField.placeholderString = LT("Passwords", "search.placeholder")
        searchField.target = self
        searchField.action = #selector(searchChanged)
        searchField.sendsSearchStringImmediately = true
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    private func configureButtons() {
        setupButton.title = LT("Passwords", "action.setup")
        setupButton.target = self
        setupButton.action = #selector(setupVault)
        setupButton.setAccessibilityIdentifier("pinbar.passwords.setup")

        unlockButton.title = LT("Passwords", "action.unlock")
        unlockButton.target = self
        unlockButton.action = #selector(unlockWithPassword)
        unlockButton.setAccessibilityIdentifier("pinbar.passwords.unlock")

        biometricUnlockButton.title = LT("Passwords", "action.touchid_unlock")
        biometricUnlockButton.target = self
        biometricUnlockButton.action = #selector(unlockWithTouchID)

        recoveryToggleButton.title = LT("Passwords", "action.use_recovery")
        recoveryToggleButton.target = self
        recoveryToggleButton.action = #selector(toggleRecoveryMode)
        recoveryToggleButton.bezelStyle = .inline

        addButton.title = LT("Passwords", "action.add")
        addButton.target = self
        addButton.action = #selector(addEntry)
        addButton.setAccessibilityIdentifier("pinbar.passwords.add")

        lockButton.image = NSImage(systemSymbolName: "lock", accessibilityDescription: LT("Passwords", "action.lock"))
        lockButton.toolTip = LT("Passwords", "action.lock")
        lockButton.setAccessibilityLabel(LT("Passwords", "action.lock"))
        lockButton.target = self
        lockButton.action = #selector(lockVault)
        lockButton.imagePosition = .imageOnly

        advancedButton.image = NSImage(systemSymbolName: "gearshape",
                                       accessibilityDescription: LT("Passwords", "action.advanced"))
        advancedButton.toolTip = LT("Passwords", "action.advanced")
        advancedButton.setAccessibilityLabel(LT("Passwords", "action.advanced"))
        advancedButton.target = self
        advancedButton.action = #selector(showAdvancedSettings)
        advancedButton.imagePosition = .imageOnly
        advancedButton.setAccessibilityIdentifier("pinbar.passwords.advanced")

        exportButton.title = LT("Passwords", "action.export")
        exportButton.target = self
        exportButton.action = #selector(exportEncryptedBackup)
        exportButton.setAccessibilityIdentifier("pinbar.passwords.export")

        importButton.title = LT("Passwords", "action.import")
        importButton.target = self
        importButton.action = #selector(importEncryptedBackup)
        importButton.setAccessibilityIdentifier("pinbar.passwords.import")

        browserImportButton.title = LT("Passwords", "action.import_browser")
        browserImportButton.target = self
        browserImportButton.action = #selector(importBrowserPasswords)
        browserImportButton.setAccessibilityIdentifier("pinbar.passwords.import_browser")

        [setupButton, unlockButton, biometricUnlockButton, addButton, lockButton,
         advancedButton, exportButton, importButton, browserImportButton].forEach {
            $0.bezelStyle = .rounded
            $0.translatesAutoresizingMaskIntoConstraints = false
        }

        touchIDSwitch.target = self
        touchIDSwitch.action = #selector(toggleTouchID)
        autofillSwitch.target = self
        autofillSwitch.action = #selector(toggleAutofill)
        autoSaveSwitch.target = self
        autoSaveSwitch.action = #selector(toggleAutoSave)
    }

    private func configureTable() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("entry"))
        column.title = LT("Passwords", "list.site")
        column.width = 500
        tableView.addTableColumn(column)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.headerView = nil
        tableView.rowHeight = 52
        tableView.target = self
        tableView.doubleAction = #selector(editSelected)
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.setAccessibilityIdentifier("pinbar.passwords.table")
        tableView.setAccessibilityLabel(LT("Passwords", "list.site"))

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel.font = Typography.body()
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.maximumNumberOfLines = 3
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
    }

    private let scrollView = NSScrollView()

    private func configureAuthentication() {
        authCard.dynamicBackgroundColor = .controlBackgroundColor
        authCard.dynamicBorderColor = .separatorColor
        authCard.wantsLayer = true
        authCard.layer?.cornerRadius = 10
        authCard.layer?.borderWidth = 1
        authCard.translatesAutoresizingMaskIntoConstraints = false

        authTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        authHint.font = .systemFont(ofSize: 11)
        authHint.textColor = .secondaryLabelColor
        authHint.maximumNumberOfLines = 2
        authHint.lineBreakMode = .byTruncatingTail
        authHint.translatesAutoresizingMaskIntoConstraints = false

        masterRow.orientation = .horizontal
        masterRow.alignment = .centerY
        masterRow.spacing = 8
        masterRow.addArrangedSubview(masterField)
        masterRow.addArrangedSubview(recoveryField)
        masterRow.addArrangedSubview(setupButton)
        masterRow.addArrangedSubview(unlockButton)

        let confirmHint = NSTextField(labelWithString: LT("Passwords", "master.confirm_hint"))
        confirmHint.font = .systemFont(ofSize: 11)
        confirmHint.textColor = .secondaryLabelColor
        confirmRow.orientation = .horizontal
        confirmRow.alignment = .centerY
        confirmRow.spacing = 8
        confirmRow.addArrangedSubview(confirmField)
        confirmRow.addArrangedSubview(confirmHint)

        secondaryAuthRow.orientation = .horizontal
        secondaryAuthRow.alignment = .centerY
        secondaryAuthRow.spacing = 12
        secondaryAuthRow.addArrangedSubview(biometricUnlockButton)
        secondaryAuthRow.addArrangedSubview(recoveryToggleButton)

        let authStack = NSStackView(views: [authTitle, authHint, masterRow, confirmRow, secondaryAuthRow])
        authStack.orientation = .vertical
        authStack.alignment = .leading
        authStack.spacing = 9
        authStack.translatesAutoresizingMaskIntoConstraints = false
        authCard.addSubview(authStack)

        [authTitle, authHint, masterRow, confirmRow, secondaryAuthRow].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            $0.widthAnchor.constraint(equalTo: authStack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            authStack.topAnchor.constraint(equalTo: authCard.topAnchor, constant: 13),
            authStack.leadingAnchor.constraint(equalTo: authCard.leadingAnchor, constant: 14),
            authStack.trailingAnchor.constraint(equalTo: authCard.trailingAnchor, constant: -14),
            authStack.bottomAnchor.constraint(equalTo: authCard.bottomAnchor, constant: -13)
        ])
    }

    private func configureLayout() {
        let toolbar = NSStackView(views: [searchField, addButton, lockButton, advancedButton])
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 8
        toolbar.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(toolbar)
        view.addSubview(authCard)
        view.addSubview(scrollView)
        view.addSubview(emptyLabel)
        view.addSubview(statusLabel)

        tableTopToAuth = scrollView.topAnchor.constraint(equalTo: authCard.bottomAnchor, constant: 12)
        tableTopToToolbar = scrollView.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 12)
        tableTopToToolbar?.isActive = true

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            toolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            toolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 160),

            authCard.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 12),
            authCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            authCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),

            tableTopToAuth!,
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            scrollView.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -8),
            scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 150),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: scrollView.widthAnchor, constant: -40),

            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
            statusLabel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -4)
        ])
    }

    private func configureAdvancedPopover() {
        let title = NSTextField(labelWithString: LT("Passwords", "advanced.title"))
        title.font = .systemFont(ofSize: 13, weight: .semibold)

        let touchRow = preferenceRow(title: LT("Passwords", "touchid.toggle.short"),
                                     hint: LT("Passwords", "touchid.hint"),
                                     control: touchIDSwitch)
        let autofillRow = preferenceRow(title: LT("Passwords", "autofill.toggle.short"),
                                        hint: LT("Passwords", "autofill.hint"),
                                        control: autofillSwitch)
        let autoSaveRow = preferenceRow(title: LT("Passwords", "autosave.toggle.short"),
                                        hint: LT("Passwords", "autosave.hint"),
                                        control: autoSaveSwitch)

        let backupTitle = NSTextField(labelWithString: LT("Passwords", "advanced.backup"))
        backupTitle.font = .systemFont(ofSize: 12, weight: .medium)
        let backupActions = NSStackView(views: [exportButton, importButton])
        backupActions.orientation = .horizontal
        backupActions.spacing = 8
        let note = NSTextField(wrappingLabelWithString: LT("Passwords", "advanced.privacy_note"))
        note.font = .systemFont(ofSize: 10.5)
        note.textColor = .secondaryLabelColor
        note.maximumNumberOfLines = 3
        note.preferredMaxLayoutWidth = 330

        let stack = NSStackView(views: [title, touchRow, autofillRow, autoSaveRow, backupTitle,
                                        browserImportButton, backupActions, note])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 11
        stack.setCustomSpacing(5, after: backupTitle)

        let contentView = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 360))
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)
        ])
        contentView.layoutSubtreeIfNeeded()
        let height = ceil(stack.fittingSize.height + 32)
        contentView.frame.size.height = max(220, min(470, height))

        let controller = NSViewController()
        controller.view = contentView
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.contentSize = contentView.frame.size
        advancedPopover = popover
    }

    private func preferenceRow(title: String, hint: String, control: NSControl) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        let hintLabel = NSTextField(wrappingLabelWithString: hint)
        hintLabel.font = .systemFont(ofSize: 10.5)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.maximumNumberOfLines = 3
        hintLabel.preferredMaxLayoutWidth = 300
        let textStack = NSStackView(views: [titleLabel, hintLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 3
        let row = NSStackView(views: [textStack, control])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        textStack.widthAnchor.constraint(lessThanOrEqualToConstant: 310).isActive = true
        return row
    }

    private func configureAccessibility() {
        masterField.setAccessibilityLabel(LT("Passwords", "master.placeholder"))
        confirmField.setAccessibilityLabel(LT("Passwords", "master.confirm"))
        recoveryField.setAccessibilityLabel(LT("Passwords", "recovery.placeholder"))
        searchField.setAccessibilityLabel(LT("Passwords", "search.placeholder"))
        searchField.setAccessibilityIdentifier("pinbar.passwords.search")
        lockButton.setAccessibilityIdentifier("pinbar.passwords.lock")
        recoveryToggleButton.setAccessibilityIdentifier("pinbar.passwords.recovery_toggle")
        touchIDSwitch.setAccessibilityLabel(LT("Passwords", "touchid.toggle.short"))
        autofillSwitch.setAccessibilityLabel(LT("Passwords", "autofill.toggle.short"))
        autoSaveSwitch.setAccessibilityLabel(LT("Passwords", "autosave.toggle.short"))
        autoSaveSwitch.setAccessibilityIdentifier("pinbar.passwords.autosave")
    }

    private func refresh() {
        let state = vault.state
        let setup = state == .notSetup
        let locked = state == .locked
        let unlocked = state == .unlocked
        let showRecovery = locked && recoveryMode

        authCard.isHidden = unlocked
        authTitle.stringValue = setup
            ? LT("Passwords", "auth.setup_title")
            : LT("Passwords", "auth.locked_title")
        authHint.stringValue = setup
            ? LT("Passwords", "auth.setup_hint")
            : (showRecovery ? LT("Passwords", "recovery.hint") : LT("Passwords", "auth.locked_hint"))

        masterField.isHidden = showRecovery
        masterField.isEnabled = !unlocked
        recoveryField.isHidden = !showRecovery
        recoveryField.isEnabled = showRecovery
        confirmRow.isHidden = !setup
        confirmField.isEnabled = setup
        setupButton.isHidden = !setup
        unlockButton.isHidden = !locked
        biometricUnlockButton.isHidden = !locked || !PasswordVaultKeychain.biometricsAvailable
        secondaryAuthRow.isHidden = !locked
        recoveryToggleButton.title = showRecovery
            ? LT("Passwords", "action.use_master")
            : LT("Passwords", "action.use_recovery")

        searchField.isEnabled = !setup
        addButton.isEnabled = unlocked
        lockButton.isHidden = !unlocked
        exportButton.isEnabled = unlocked
        importButton.isEnabled = unlocked
        browserImportButton.isEnabled = unlocked
        touchIDSwitch.isEnabled = unlocked && PasswordVaultKeychain.biometricsAvailable
        touchIDSwitch.state = vault.hasBiometricUnlock() ? .on : .off
        autofillSwitch.state = Preferences.bool(.passwordAutofillEnabled) ? .on : .off
        autoSaveSwitch.state = Preferences.bool(.passwordAutoSaveEnabled) ? .on : .off
        autoSaveSwitch.isEnabled = unlocked && Preferences.bool(.passwordAutofillEnabled)

        tableTopToAuth?.isActive = !unlocked
        tableTopToToolbar?.isActive = unlocked
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = stateText

        masterField.stringValue = ""
        confirmField.stringValue = ""
        recoveryField.stringValue = ""
        reloadRows()
    }

    private func handleVaultLock() {
        clipboardClearWork?.cancel()
        clipboardClearWork = nil
        clipboardPassword = nil
        recoveryMode = false
        advancedPopover?.performClose(nil)
        refresh()
    }

    private var searchQuery: String {
        searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredCatalog: [PasswordCatalogEntry] {
        let source = vault.state == .unlocked
            ? vault.entries.map(PasswordCatalogEntry.init)
            : vault.catalog
        let query = searchQuery
        guard !query.isEmpty else {
            return source.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        return source.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || $0.username.localizedCaseInsensitiveContains(query)
                || $0.website.localizedCaseInsensitiveContains(query)
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private func reloadRows() {
        rows = filteredCatalog
        tableView.reloadData()
        emptyLabel.isHidden = !rows.isEmpty
        emptyLabel.stringValue = emptyText
    }

    private var showsLegacyCatalogMessage: Bool {
        vault.state == .locked && vault.needsCatalogMigration && vault.catalog.isEmpty
    }

    private var emptyText: String {
        if showsLegacyCatalogMessage {
            return LT("Passwords", "empty.locked_legacy")
        }
        if !searchQuery.isEmpty {
            return LT("Passwords", "empty.search")
        }
        switch vault.state {
        case .notSetup: return LT("Passwords", "empty.setup")
        case .locked: return LT("Passwords", "empty.locked")
        case .unlocked: return LT("Passwords", "empty.entries")
        }
    }

    private var stateText: String {
        switch vault.state {
        case .notSetup:
            return LT("Passwords", "state.not_setup")
        case .locked:
            if showsLegacyCatalogMessage {
                return LT("Passwords", "state.locked_legacy")
            }
            return LT("Passwords", "state.locked_count", vault.catalog.count)
        case .unlocked:
            return LT("Passwords", "state.unlocked", vault.entries.count)
        }
    }

    @objc private func fieldSubmitted(_ sender: NSSecureTextField) {
        if sender == confirmField {
            setupVault()
        } else if sender == masterField || sender == recoveryField {
            unlockWithPassword()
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
                Preferences.set(true, for: .passwordAutofillEnabled)
            }
            recoveryMode = false
            refresh()
            presentRecoveryKey(recovery)
        } catch { showError(error) }
    }

    @objc private func unlockWithPassword() {
        do {
            if recoveryMode || !recoveryField.stringValue.isEmpty {
                try vault.unlock(recoveryKey: recoveryField.stringValue)
            } else {
                try vault.unlock(masterPassword: masterField.stringValue)
            }
            recoveryMode = false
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

    @objc private func toggleRecoveryMode() {
        recoveryMode.toggle()
        masterField.stringValue = ""
        recoveryField.stringValue = ""
        refresh()
        view.window?.makeFirstResponder(recoveryMode ? recoveryField : masterField)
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
        reloadRows()
    }

    @objc private func showAdvancedSettings(_ sender: NSButton) {
        guard let popover = advancedPopover else { return }
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }

    @objc private func addEntry() {
        guard requireUnlocked() else { return }
        presentEditor(nil)
    }

    @objc private func editSelected() {
        let row = tableView.selectedRow >= 0 ? tableView.selectedRow : tableView.clickedRow
        guard requireUnlocked(), let entry = entry(at: row) else { return }
        presentEditor(entry)
    }

    @objc private func copyPassword(_ sender: NSButton) {
        guard requireUnlocked(), let entry = entry(at: sender.tag) else { return }
        copyToClipboard(entry.password)
    }

    @objc private func revealPassword(_ sender: NSButton) {
        guard requireUnlocked(), let entry = entry(at: sender.tag) else { return }
        let alert = NSAlert()
        alert.messageText = entry.title.isEmpty ? entry.website : entry.title
        let details = [entry.username, entry.website].filter { !$0.isEmpty }.joined(separator: " · ")
        alert.informativeText = details
        let passwordLabel = NSTextField(wrappingLabelWithString: entry.password)
        passwordLabel.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        passwordLabel.isSelectable = true
        passwordLabel.preferredMaxLayoutWidth = 340
        passwordLabel.setAccessibilityLabel(LT("Passwords", "field.password"))
        alert.accessoryView = passwordLabel
        alert.addButton(withTitle: LT("Passwords", "action.copy"))
        alert.addButton(withTitle: LT("Passwords", "action.done"))
        if alert.runModal() == .alertFirstButtonReturn {
            copyToClipboard(entry.password)
        }
    }

    private func entry(at row: Int) -> PasswordEntry? {
        guard vault.state == .unlocked, rows.indices.contains(row) else { return nil }
        return vault.entries.first { $0.id == rows[row].id }
    }

    private func requireUnlocked() -> Bool {
        guard vault.state == .unlocked else {
            if vault.state == .locked {
                view.window?.makeFirstResponder(recoveryMode ? recoveryField : masterField)
            }
            showError(PasswordVaultError.locked)
            return false
        }
        return true
    }

    private func copyToClipboard(_ password: String) {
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
        advancedPopover?.performClose(nil)
        guard requireUnlocked() else { return }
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
        advancedPopover?.performClose(nil)
        guard requireUnlocked() else { return }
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
        advancedPopover?.performClose(nil)
        guard requireUnlocked() else { return }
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

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let entry = rows[row]
        let cell = NSTableCellView()
        let titleText = entry.title.isEmpty ? entry.website : entry.title
        let title = NSTextField(labelWithString: titleText.isEmpty ? LT("Passwords", "list.untitled") : titleText)
        title.font = .systemFont(ofSize: 13, weight: .medium)
        let details = [entry.username, entry.website].filter { !$0.isEmpty }.joined(separator: " · ")
        let detail = NSTextField(labelWithString: details.isEmpty ? LT("Passwords", "list.no_details") : details)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        [title, detail].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            $0.lineBreakMode = .byTruncatingTail
            cell.addSubview($0)
        }

        let reveal = NSButton(title: LT("Passwords", "action.view"), target: self,
                             action: #selector(revealPassword(_:)))
        reveal.tag = row
        reveal.setAccessibilityIdentifier("pinbar.passwords.view")
        let copy = NSButton(title: LT("Passwords", "action.copy_short"), target: self,
                            action: #selector(copyPassword(_:)))
        copy.tag = row
        copy.setAccessibilityIdentifier("pinbar.passwords.copy")
        [reveal, copy].forEach {
            $0.bezelStyle = .inline
            $0.controlSize = .small
            $0.isHidden = vault.state != .unlocked
        }

        let locked = NSTextField(labelWithString: LT("Passwords", "row.locked"))
        locked.font = .systemFont(ofSize: 10.5)
        locked.textColor = .secondaryLabelColor
        locked.translatesAutoresizingMaskIntoConstraints = false
        locked.isHidden = vault.state == .unlocked

        let actions = NSStackView(views: [reveal, copy, locked])
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.spacing = 8
        actions.translatesAutoresizingMaskIntoConstraints = false
        actions.setContentCompressionResistancePriority(.required, for: .horizontal)
        cell.addSubview(actions)

        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10),
            title.topAnchor.constraint(equalTo: cell.topAnchor, constant: 7),
            detail.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 3),

            actions.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -12),
            actions.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -10),
            detail.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -10)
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
