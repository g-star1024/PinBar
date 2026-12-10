import AppKit

final class AISettingsViewController: NSViewController,
                                      NSTableViewDataSource,
                                      NSTableViewDelegate,
                                      NSTextFieldDelegate {

    var onProfilesChanged: (() -> Void)?

    private let configStore: AIConfigStore
    private let keychain: KeychainStoring
    private let client: AIClient

    private var profiles: [AIProviderProfile] = []
    private var editingID: UUID?
    private var draftID = UUID()
    private var isCreating = false
    private var isUpdatingSelection = false
    private var isPopulatingForm = false
    private var connectionToken: UUID?
    private var baseline: FormSnapshot?

    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(wrappingLabelWithString: "")
    private let providersScrollView = NSScrollView()
    private let tableView = NSTableView()
    private let addButton = NSButton(title: "", target: nil, action: nil)
    private let deleteButton = NSButton(title: "", target: nil, action: nil)

    private let formStack = NSStackView()
    private let formTitleLabel = NSTextField(labelWithString: "")
    private let nameField = NSTextField()
    private let kindPopup = NSPopUpButton()
    private let baseURLField = NSTextField()
    private let modelField = NSTextField()
    private let apiKeyField = NSSecureTextField()
    private let defaultButton = NSButton(checkboxWithTitle: "", target: nil, action: nil)

    private let connectionSpinner = NSProgressIndicator()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let testButton = NSButton(title: "", target: nil, action: nil)
    private let cancelButton = NSButton(title: "", target: nil, action: nil)
    private let saveButton = NSButton(title: "", target: nil, action: nil)

    private let emptyStateView = NSStackView()
    private let emptyTitleLabel = NSTextField(labelWithString: "")
    private let emptyMessageLabel = NSTextField(wrappingLabelWithString: "")
    private let emptyAddButton = NSButton(title: "", target: nil, action: nil)
    private let securityNoteLabel = NSTextField(wrappingLabelWithString: "")
    /// 访问窗右下角 AI 悬浮按钮开关
    private let floatingButtonToggle = NSButton(checkboxWithTitle: "", target: nil, action: nil)

    private enum StatusKind {
        case neutral
        case success
        case error
    }

    private struct FormSnapshot: Equatable {
        var name: String
        var kind: AIProviderKind
        var baseURL: String
        var model: String
        var isDefault: Bool
    }

    init(configStore: AIConfigStore, keychain: KeychainStoring, client: AIClient) {
        self.configStore = configStore
        self.keychain = keychain
        self.client = client
        super.init(nibName: nil, bundle: nil)
    }

    convenience init() {
        self.init(configStore: AIConfigStore(), keychain: KeychainStore(), client: AIClient())
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildInterface()
        loadProfiles()
    }

    // MARK: - Interface

    private func buildInterface() {
        titleLabel.stringValue = LT("AI", "settings.title")
        titleLabel.font = Typography.title()

        subtitleLabel.stringValue = LT("AI", "settings.subtitle")
        subtitleLabel.font = .systemFont(ofSize: NSFont.systemFontSize)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let headerStack = NSStackView(views: [titleLabel, subtitleLabel])
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 4
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerStack)

        // 单列布局：profile 列表在顶部占满宽度，表单在下方，适配设置中心窄宿主。
        buildProviderList()
        providersScrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(providersScrollView)

        let listButtons = NSStackView(views: [addButton, deleteButton])
        listButtons.orientation = .horizontal
        listButtons.spacing = 8
        listButtons.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(listButtons)

        buildForm()
        formStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(formStack)

        emptyStateView.orientation = .vertical
        emptyStateView.alignment = .centerX
        emptyStateView.spacing = 10
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        emptyTitleLabel.stringValue = LT("AI", "settings.empty_title")
        emptyTitleLabel.font = Typography.subhead(.bold)
        emptyMessageLabel.stringValue = LT("AI", "settings.empty_message")
        emptyMessageLabel.textColor = .secondaryLabelColor
        emptyMessageLabel.alignment = .center
        emptyMessageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        emptyAddButton.title = LT("AI", "settings.add")
        emptyAddButton.bezelStyle = .rounded
        emptyAddButton.target = self
        emptyAddButton.action = #selector(addProvider(_:))
        emptyStateView.addArrangedSubview(emptyTitleLabel)
        emptyStateView.addArrangedSubview(emptyMessageLabel)
        emptyStateView.addArrangedSubview(emptyAddButton)
        view.addSubview(emptyStateView)

        floatingButtonToggle.title = LT("AI", "settings.float_button")
        floatingButtonToggle.font = .systemFont(ofSize: Typography.emphasized)
        floatingButtonToggle.state = Preferences.aiFloatingButtonEnabled ? .on : .off
        floatingButtonToggle.target = self
        floatingButtonToggle.action = #selector(floatingButtonToggled(_:))
        floatingButtonToggle.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(floatingButtonToggle)

        securityNoteLabel.stringValue = LT("AI", "settings.security_note")
        securityNoteLabel.font = Typography.caption()
        securityNoteLabel.textColor = .secondaryLabelColor
        securityNoteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        securityNoteLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(securityNoteLabel)

        let contentMargin: CGFloat = 20
        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: view.topAnchor, constant: 18),
            headerStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: contentMargin),
            headerStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -contentMargin),

            providersScrollView.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 14),
            providersScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: contentMargin),
            providersScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -contentMargin),
            providersScrollView.heightAnchor.constraint(equalToConstant: 132),

            listButtons.topAnchor.constraint(equalTo: providersScrollView.bottomAnchor, constant: 8),
            listButtons.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: contentMargin),

            formStack.topAnchor.constraint(equalTo: listButtons.bottomAnchor, constant: 16),
            formStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: contentMargin),
            formStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -contentMargin),

            emptyStateView.topAnchor.constraint(equalTo: listButtons.bottomAnchor, constant: 28),
            emptyStateView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyStateView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: contentMargin),
            emptyStateView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -contentMargin),
            emptyMessageLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 360),

            floatingButtonToggle.topAnchor.constraint(greaterThanOrEqualTo: formStack.bottomAnchor,
                                                       constant: 14),
            floatingButtonToggle.leadingAnchor.constraint(equalTo: view.leadingAnchor,
                                                           constant: contentMargin),
            floatingButtonToggle.trailingAnchor.constraint(equalTo: view.trailingAnchor,
                                                           constant: -contentMargin),

            securityNoteLabel.topAnchor.constraint(equalTo: floatingButtonToggle.bottomAnchor,
                                                    constant: 10),
            securityNoteLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: contentMargin),
            securityNoteLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -contentMargin),
            securityNoteLabel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16)
        ])
    }

    @objc private func floatingButtonToggled(_ sender: NSButton) {
        Preferences.aiFloatingButtonEnabled = sender.state == .on
    }

    private func buildProviderList() {
        tableView.identifier = NSUserInterfaceItemIdentifier("AIProviderTable")
        tableView.dataSource = self
        tableView.delegate = self
        tableView.headerView = nil
        tableView.rowHeight = 44
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = true
        tableView.style = .sourceList
        tableView.backgroundColor = .clear
        tableView.setAccessibilityLabel(LT("AI", "settings.provider_list"))

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("AIProviderColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        providersScrollView.documentView = tableView
        providersScrollView.borderType = .noBorder
        providersScrollView.drawsBackground = false
        providersScrollView.hasVerticalScroller = true
        providersScrollView.autohidesScrollers = true
        providersScrollView.translatesAutoresizingMaskIntoConstraints = false

        addButton.title = LT("AI", "settings.add")
        addButton.bezelStyle = .rounded
        addButton.target = self
        addButton.action = #selector(addProvider(_:))

        deleteButton.title = LT("AI", "settings.delete")
        deleteButton.bezelStyle = .rounded
        deleteButton.target = self
        deleteButton.action = #selector(deleteProvider(_:))
        deleteButton.isEnabled = false
    }

    private func buildForm() {
        formStack.orientation = .vertical
        formStack.alignment = .leading
        formStack.spacing = 10

        formTitleLabel.stringValue = LT("AI", "settings.provider_details")
        formTitleLabel.font = Typography.emphasized(.bold)

        nameField.placeholderString = LT("AI", "settings.name_placeholder")
        nameField.delegate = self
        nameField.setAccessibilityLabel(LT("AI", "settings.name"))

        kindPopup.addItems(withTitles: AIProviderKind.allCases.map(\.displayName))
        kindPopup.target = self
        kindPopup.action = #selector(kindChanged(_:))
        kindPopup.setAccessibilityLabel(LT("AI", "settings.kind"))

        baseURLField.placeholderString = "https://api.example.com/v1"
        baseURLField.delegate = self
        baseURLField.setAccessibilityLabel(LT("AI", "settings.base_url"))

        modelField.placeholderString = LT("AI", "settings.model_placeholder")
        modelField.delegate = self
        modelField.setAccessibilityLabel(LT("AI", "settings.model"))

        apiKeyField.placeholderString = LT("AI", "settings.api_key_placeholder_new")
        apiKeyField.delegate = self
        apiKeyField.setAccessibilityLabel(LT("AI", "settings.api_key"))

        defaultButton.title = LT("AI", "settings.set_default")
        defaultButton.target = self
        defaultButton.action = #selector(formControlChanged(_:))

        // 单列：标签在输入框上方，窄宿主下不挤压、不横向溢出。
        let fieldsStack = NSStackView()
        fieldsStack.orientation = .vertical
        fieldsStack.alignment = .leading
        fieldsStack.spacing = 10
        fieldsStack.translatesAutoresizingMaskIntoConstraints = false
        fieldsStack.addArrangedSubview(makeFieldBlock("settings.name", control: nameField))
        fieldsStack.addArrangedSubview(makeFieldBlock("settings.kind", control: kindPopup))
        fieldsStack.addArrangedSubview(makeFieldBlock("settings.base_url", control: baseURLField))
        fieldsStack.addArrangedSubview(makeFieldBlock("settings.model", control: modelField))
        fieldsStack.addArrangedSubview(makeFieldBlock("settings.api_key", control: apiKeyField))
        let defaultRow = NSStackView(views: [defaultButton])
        defaultRow.orientation = .horizontal
        fieldsStack.addArrangedSubview(defaultRow)
        for arranged in fieldsStack.arrangedSubviews {
            arranged.leadingAnchor.constraint(equalTo: fieldsStack.leadingAnchor).isActive = true
            arranged.trailingAnchor.constraint(equalTo: fieldsStack.trailingAnchor).isActive = true
        }

        connectionSpinner.style = .spinning
        connectionSpinner.controlSize = .small
        connectionSpinner.isDisplayedWhenStopped = false
        connectionSpinner.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = Typography.caption()
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let statusRow = NSStackView(views: [connectionSpinner, statusLabel])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 6
        statusRow.translatesAutoresizingMaskIntoConstraints = false

        testButton.title = LT("AI", "settings.test")
        testButton.bezelStyle = .rounded
        testButton.target = self
        testButton.action = #selector(testConnection(_:))

        cancelButton.title = LT("AI", "settings.cancel")
        cancelButton.bezelStyle = .rounded
        cancelButton.target = self
        cancelButton.action = #selector(cancelDraft(_:))
        cancelButton.isHidden = true

        saveButton.title = LT("AI", "settings.save")
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        saveButton.target = self
        saveButton.action = #selector(saveProvider(_:))

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let buttonRow = NSStackView(views: [testButton, spacer, cancelButton, saveButton])
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.distribution = .fill
        buttonRow.spacing = 8
        buttonRow.translatesAutoresizingMaskIntoConstraints = false

        formStack.addArrangedSubview(formTitleLabel)
        formStack.addArrangedSubview(fieldsStack)
        formStack.addArrangedSubview(statusRow)
        formStack.addArrangedSubview(buttonRow)
        formStack.setCustomSpacing(14, after: formTitleLabel)
        formStack.setCustomSpacing(12, after: fieldsStack)

        for row in [fieldsStack, statusRow, buttonRow] {
            row.leadingAnchor.constraint(equalTo: formStack.leadingAnchor).isActive = true
            row.trailingAnchor.constraint(equalTo: formStack.trailingAnchor).isActive = true
        }
        statusRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
        buttonRow.heightAnchor.constraint(equalToConstant: 30).isActive = true
    }

    /// 标签在上、控件在下的单列字段块，控件占满整行。
    private func makeFieldBlock(_ labelKey: String, control: NSView) -> NSStackView {
        let block = NSStackView()
        block.orientation = .vertical
        block.alignment = .leading
        block.spacing = 4
        block.translatesAutoresizingMaskIntoConstraints = false
        block.addArrangedSubview(makeFieldLabel(labelKey))
        block.addArrangedSubview(control)
        control.leadingAnchor.constraint(equalTo: block.leadingAnchor).isActive = true
        control.trailingAnchor.constraint(equalTo: block.trailingAnchor).isActive = true
        return block
    }

    private func makeFieldLabel(_ key: String) -> NSTextField {
        let label = NSTextField(labelWithString: LT("AI", key))
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        label.textColor = .secondaryLabelColor
        return label
    }

    // MARK: - Loading and selection

    private func loadProfiles() {
        do {
            profiles = try configStore.load()
        } catch {
            profiles = []
            refreshList(selecting: nil)
            presentLoadError(error)
            return
        }
        refreshList(selecting: nil)
    }

    private func refreshList(selecting targetID: UUID?) {
        isUpdatingSelection = true
        tableView.reloadData()

        let target = targetID.flatMap { id in profiles.first(where: { $0.id == id }) }
            ?? profiles.first(where: \.isDefault)
            ?? profiles.first
        if let target, let row = profiles.firstIndex(where: { $0.id == target.id }) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
            tableView.deselectAll(nil)
        }
        isUpdatingSelection = false

        if let target {
            showProfile(target)
        } else {
            showEmptyState()
        }
    }

    private func showProfile(_ profile: AIProviderProfile) {
        editingID = profile.id
        isCreating = false
        emptyStateView.isHidden = true
        formStack.isHidden = false
        deleteButton.isEnabled = true
        cancelButton.isHidden = true

        populateForm(with: profile, isNew: false)
    }

    private func startNewDraft() {
        let kind = AIProviderKind.openAICompatible
        draftID = UUID()
        let profile = AIProviderProfile(
            id: draftID,
            name: "",
            kind: kind,
            baseURL: kind.defaultBaseURL,
            model: "",
            isDefault: profiles.isEmpty
        )
        editingID = nil
        isCreating = true
        isUpdatingSelection = true
        tableView.deselectAll(nil)
        isUpdatingSelection = false

        emptyStateView.isHidden = true
        formStack.isHidden = false
        deleteButton.isEnabled = false
        cancelButton.isHidden = false
        populateForm(with: profile, isNew: true)
        view.window?.makeFirstResponder(nameField)
    }

    private func showEmptyState() {
        editingID = nil
        isCreating = false
        baseline = nil
        formStack.isHidden = true
        emptyStateView.isHidden = false
        deleteButton.isEnabled = false
        cancelButton.isHidden = true
        resetConnectionUI(clearStatus: true)
    }

    private func populateForm(with profile: AIProviderProfile, isNew: Bool) {
        isPopulatingForm = true
        nameField.stringValue = profile.name
        kindPopup.selectItem(at: AIProviderKind.allCases.firstIndex(of: profile.kind) ?? 0)
        baseURLField.stringValue = profile.baseURL
        modelField.stringValue = profile.model
        apiKeyField.stringValue = ""
        defaultButton.state = profile.isDefault ? .on : .off
        defaultButton.isEnabled = !profile.isDefault
        apiKeyField.placeholderString = LT(
            "AI",
            isNew ? "settings.api_key_placeholder_new" : "settings.api_key_placeholder_existing"
        )
        isPopulatingForm = false

        baseline = FormSnapshot(
            name: profile.name,
            kind: profile.kind,
            baseURL: profile.baseURL,
            model: profile.model,
            isDefault: profile.isDefault
        )
        resetConnectionUI(clearStatus: true)
    }

    private func restoreTableSelection() {
        isUpdatingSelection = true
        if let editingID,
           let row = profiles.firstIndex(where: { $0.id == editingID }) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
            tableView.deselectAll(nil)
        }
        isUpdatingSelection = false
    }

    // MARK: - Actions

    @objc private func addProvider(_ sender: Any?) {
        confirmDiscardIfNeeded { [weak self] in
            self?.startNewDraft()
        }
    }

    @objc private func cancelDraft(_ sender: Any?) {
        confirmDiscardIfNeeded { [weak self] in
            self?.refreshList(selecting: nil)
        }
    }

    @objc private func kindChanged(_ sender: Any?) {
        guard !isPopulatingForm else { return }
        let index = kindPopup.indexOfSelectedItem
        guard AIProviderKind.allCases.indices.contains(index) else { return }
        let newKind = AIProviderKind.allCases[index]
        let trimmedBaseURL = baseURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchesAnotherDefault = AIProviderKind.allCases.contains { kind in
            kind != newKind && kind.defaultBaseURL == trimmedBaseURL
        }
        if trimmedBaseURL.isEmpty || matchesAnotherDefault {
            baseURLField.stringValue = newKind.defaultBaseURL
        }
        formDidChange()
    }

    @objc private func formControlChanged(_ sender: Any?) {
        formDidChange()
    }

    func controlTextDidChange(_ notification: Notification) {
        guard !isPopulatingForm else { return }
        formDidChange()
    }

    private func formDidChange() {
        if connectionToken != nil {
            resetConnectionUI(clearStatus: true)
        } else {
            connectionSpinner.stopAnimation(nil)
            testButton.isEnabled = true
            setStatus("", kind: .neutral)
        }
    }

    @objc private func saveProvider(_ sender: Any?) {
        guard let profile = validatedDraft() else { return }
        let enteredAPIKey = apiKeyField.stringValue

        do {
            let saved = try configStore.upsert(profile)
            profiles = configStore.profiles
            if !enteredAPIKey.isEmpty {
                do {
                    try keychain.setAPIKey(enteredAPIKey, for: saved.id)
                } catch {
                    refreshList(selecting: saved.id)
                    apiKeyField.stringValue = enteredAPIKey
                    setStatus(localizedMessage(for: error), kind: .error)
                    onProfilesChanged?()
                    return
                }
            }
            refreshList(selecting: saved.id)
            setStatus(LT("AI", "settings.saved"), kind: .success)
            onProfilesChanged?()
        } catch {
            _ = try? configStore.load()
            setStatus(localizedMessage(for: error), kind: .error)
        }
    }

    @objc private func testConnection(_ sender: Any?) {
        guard let profile = validatedDraft() else { return }
        let enteredAPIKey = apiKeyField.stringValue
        let apiKey: String?
        if !enteredAPIKey.isEmpty {
            apiKey = enteredAPIKey
        } else if let editingID {
            do {
                apiKey = try keychain.apiKey(for: editingID)
            } catch {
                setStatus(localizedMessage(for: error), kind: .error)
                return
            }
        } else {
            apiKey = nil
        }

        let token = UUID()
        connectionToken = token
        testButton.isEnabled = false
        connectionSpinner.startAnimation(nil)
        setStatus(LT("AI", "settings.testing"), kind: .neutral)

        client.testConnection(profile: profile, apiKey: apiKey) { [weak self] result in
            guard let self, self.connectionToken == token else { return }
            self.connectionToken = nil
            self.connectionSpinner.stopAnimation(nil)
            self.testButton.isEnabled = true
            switch result {
            case .success:
                self.setStatus(LT("AI", "settings.test_success"), kind: .success)
            case .failure(let error):
                self.setStatus(error.localizedDescription, kind: .error)
            }
        }
    }

    @objc private func deleteProvider(_ sender: Any?) {
        guard let editingID,
              let profile = profiles.first(where: { $0.id == editingID }) else { return }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = LT("AI", "settings.delete_title_format", profile.name)
        alert.informativeText = LT("AI", "settings.delete_message")
        alert.addButton(withTitle: LT("AI", "settings.cancel"))
        alert.addButton(withTitle: LT("AI", "settings.delete"))

        let confirm: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            guard response == .alertSecondButtonReturn else {
                self.restoreTableSelection()
                return
            }

            do {
                try self.keychain.deleteAPIKey(for: editingID)
                try self.configStore.remove(id: editingID)
                self.profiles = self.configStore.profiles
                self.refreshList(selecting: nil)
                self.onProfilesChanged?()
            } catch {
                self.profiles = (try? self.configStore.load()) ?? self.configStore.profiles
                self.refreshList(selecting: editingID)
                self.setStatus(self.localizedMessage(for: error), kind: .error)
            }
        }

        if let window = view.window {
            alert.beginSheetModal(for: window, completionHandler: confirm)
        } else {
            confirm(alert.runModal())
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdatingSelection else { return }
        let row = tableView.selectedRow
        guard row >= 0, profiles.indices.contains(row) else {
            restoreTableSelection()
            return
        }

        confirmDiscardIfNeeded { [weak self] in
            guard let self else { return }
            let selectedRow = self.tableView.selectedRow
            guard self.profiles.indices.contains(selectedRow) else { return }
            self.showProfile(self.profiles[selectedRow])
        }
    }

    // MARK: - Validation and status

    private func validatedDraft() -> AIProviderProfile? {
        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseURL = baseURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !name.isEmpty else {
            setStatus(LT("AI", "settings.validation_name"), kind: .error)
            view.window?.makeFirstResponder(nameField)
            return nil
        }
        guard !baseURL.isEmpty else {
            setStatus(LT("AI", "settings.validation_base_url"), kind: .error)
            view.window?.makeFirstResponder(baseURLField)
            return nil
        }
        guard !model.isEmpty else {
            setStatus(LT("AI", "settings.validation_model"), kind: .error)
            view.window?.makeFirstResponder(modelField)
            return nil
        }

        let kind = AIProviderKind.allCases[max(0, kindPopup.indexOfSelectedItem)]
        do {
            _ = try kind.endpointURL(baseURL: baseURL)
        } catch {
            setStatus(localizedMessage(for: error), kind: .error)
            view.window?.makeFirstResponder(baseURLField)
            return nil
        }

        let original = editingID.flatMap { id in profiles.first(where: { $0.id == id }) }
        return AIProviderProfile(
            id: original?.id ?? draftID,
            name: name,
            kind: kind,
            baseURL: baseURL,
            model: model,
            isDefault: defaultButton.state == .on,
            createdAt: original?.createdAt ?? Date(),
            updatedAt: original?.updatedAt ?? Date()
        )
    }

    private var isFormDirty: Bool {
        guard !formStack.isHidden, let baseline else { return false }
        let snapshot = FormSnapshot(
            name: nameField.stringValue,
            kind: AIProviderKind.allCases[max(0, kindPopup.indexOfSelectedItem)],
            baseURL: baseURLField.stringValue,
            model: modelField.stringValue,
            isDefault: defaultButton.state == .on
        )
        return snapshot != baseline || !apiKeyField.stringValue.isEmpty
    }

    private func confirmDiscardIfNeeded(proceed: @escaping () -> Void) {
        guard isFormDirty else {
            proceed()
            return
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = LT("AI", "settings.discard_title")
        alert.informativeText = LT("AI", "settings.discard_message")
        alert.addButton(withTitle: LT("AI", "settings.cancel"))
        alert.addButton(withTitle: LT("AI", "settings.discard"))

        let handleResponse: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            if response == .alertSecondButtonReturn {
                proceed()
            } else {
                self.restoreTableSelection()
            }
        }

        if let window = view.window {
            alert.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            handleResponse(alert.runModal())
        }
    }

    private func resetConnectionUI(clearStatus: Bool) {
        connectionToken = nil
        connectionSpinner.stopAnimation(nil)
        testButton.isEnabled = true
        if clearStatus {
            setStatus("", kind: .neutral)
        }
    }

    private func setStatus(_ text: String, kind: StatusKind) {
        statusLabel.stringValue = text
        switch kind {
        case .neutral:
            statusLabel.textColor = .secondaryLabelColor
        case .success:
            statusLabel.textColor = .systemGreen
        case .error:
            statusLabel.textColor = .systemRed
        }
    }

    private func localizedMessage(for error: Error) -> String {
        if let aiError = error as? AIError {
            return aiError.localizedDescription
        }
        return AIError.invalidRequest.localizedDescription
    }

    private func presentLoadError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = LT("AI", "settings.error_title")
        alert.informativeText = localizedMessage(for: error)
        alert.addButton(withTitle: LT("AI", "settings.ok"))
        if let window = view.window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    // MARK: - Table data source

    func numberOfRows(in tableView: NSTableView) -> Int {
        profiles.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard profiles.indices.contains(row) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("AIProviderCell")
        let cell: ProviderTableCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? ProviderTableCellView {
            cell = reused
        } else {
            cell = ProviderTableCellView(identifier: identifier)
        }
        let profile = profiles[row]
        cell.nameLabel.stringValue = profile.name
        cell.defaultLabel.stringValue = profile.isDefault ? LT("AI", "settings.default_badge") : ""
        return cell
    }
}

private final class ProviderTableCellView: NSTableCellView {
    let nameLabel = NSTextField(labelWithString: "")
    let defaultLabel = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        nameLabel.font = .systemFont(ofSize: NSFont.systemFontSize)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        defaultLabel.font = Typography.mini()
        defaultLabel.textColor = .secondaryLabelColor
        defaultLabel.setContentHuggingPriority(.required, for: .horizontal)

        addSubview(nameLabel)
        addSubview(defaultLabel)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        defaultLabel.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            nameLabel.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: defaultLabel.leadingAnchor, constant: -6),

            defaultLabel.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),
            defaultLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),

            nameLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -6)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
