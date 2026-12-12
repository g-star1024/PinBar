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

    private let pageHeader = SettingsPageHeader(icon: "cpu", title: "", subtitle: "")
    /// provider 列表卡片（列表滚动区嵌入其中）
    private let listCard = SettingsCard(insets: NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6))
    private var listHeightConstraint: NSLayoutConstraint?
    /// 表单卡片（表单/空态/悬浮开关/安全说明都装在这里）
    private let formCard = SettingsCard()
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

    private let connectionSpinner = NSProgressIndicator()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let testButton = NSButton(title: "", target: nil, action: nil)
    private let cancelButton = NSButton(title: "", target: nil, action: nil)
    private let saveButton = NSButton(title: "", target: nil, action: nil)

    private let emptyStateView = SettingsEmptyStateView(icon: "cpu", title: "", message: "")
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
        // 必须用 flipped 根视图：settings 内容宿主是 flipped 文档视图，
        // 普通 NSView 装进去后内部布局会上下镜像（曾把页头排到页面底部）。
        view = FlippedPaneView(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildInterface()
        loadProfiles()
    }

    // MARK: - Interface

    private func buildInterface() {
        pageHeader.setAndRender(icon: "cpu",
                                title: LT("AI", "settings.title"),
                                subtitle: LT("AI", "settings.subtitle"))
        view.addSubview(pageHeader)

        // 单列布局：provider 列表卡片在顶部，表单卡片在下方，适配设置中心窄宿主。
        buildProviderList()   // 滚动区已嵌入 listCard
        view.addSubview(listCard)

        let listButtons = NSStackView(views: [deleteButton, addButton])
        listButtons.orientation = .horizontal
        listButtons.spacing = Spacing.s
        listButtons.translatesAutoresizingMaskIntoConstraints = false
        pageHeader.addTrailingView(listButtons)

        buildForm()
        formStack.translatesAutoresizingMaskIntoConstraints = false
        formCard.addSubview(formStack)
        emptyStateView.isHidden = true
        formCard.addSubview(emptyStateView)

        // 修复：formCard 必须挂进视图树，否则跨卡约束激活会抛
        // 「no common ancestor」异常（此前被 AppKit 吞掉，表现为 pane 内容不切换）。
        view.addSubview(formCard)

        floatingButtonToggle.title = LT("AI", "settings.float_button")
        floatingButtonToggle.font = .systemFont(ofSize: Typography.emphasized)
        floatingButtonToggle.state = Preferences.aiFloatingButtonEnabled ? .on : .off
        floatingButtonToggle.target = self
        floatingButtonToggle.action = #selector(floatingButtonToggled(_:))
        floatingButtonToggle.translatesAutoresizingMaskIntoConstraints = false
        formCard.addSubview(floatingButtonToggle)

        securityNoteLabel.stringValue = LT("AI", "settings.security_note")
        securityNoteLabel.font = Typography.caption()
        securityNoteLabel.textColor = .secondaryLabelColor
        securityNoteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        securityNoteLabel.translatesAutoresizingMaskIntoConstraints = false
        formCard.addSubview(securityNoteLabel)

        let margin: CGFloat = 20
        let cardInset = formCard.insets
        listHeightConstraint = listCard.heightAnchor.constraint(equalToConstant: 190)
        listHeightConstraint?.isActive = true
        NSLayoutConstraint.activate([
            pageHeader.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),
            pageHeader.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: margin),
            pageHeader.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -margin),

            listCard.topAnchor.constraint(equalTo: pageHeader.bottomAnchor, constant: Spacing.l),
            listCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: margin),
            listCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -margin),

            providersScrollView.topAnchor.constraint(equalTo: listCard.topAnchor, constant: 6),
            providersScrollView.bottomAnchor.constraint(equalTo: listCard.bottomAnchor, constant: -6),
            providersScrollView.leadingAnchor.constraint(equalTo: listCard.leadingAnchor, constant: 6),
            providersScrollView.trailingAnchor.constraint(equalTo: listCard.trailingAnchor, constant: -6),

            formCard.topAnchor.constraint(equalTo: listCard.bottomAnchor, constant: Spacing.m),
            formCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: margin),
            formCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -margin),
            // 垂直链必须闭合到 pane 底部，否则 header/listCard/formCard 高度悬空，
            // 求解器给出不可预测的布局（曾把 header 撑到 514pt 把卡片挤出窗外）。
            formCard.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            formStack.topAnchor.constraint(equalTo: formCard.topAnchor, constant: cardInset.top),
            formStack.leadingAnchor.constraint(equalTo: formCard.leadingAnchor, constant: cardInset.left),
            formStack.trailingAnchor.constraint(equalTo: formCard.trailingAnchor, constant: -cardInset.right),

            emptyStateView.topAnchor.constraint(equalTo: formCard.topAnchor, constant: cardInset.top),
            emptyStateView.leadingAnchor.constraint(equalTo: formCard.leadingAnchor, constant: cardInset.left),
            emptyStateView.trailingAnchor.constraint(equalTo: formCard.trailingAnchor, constant: -cardInset.right),

            securityNoteLabel.bottomAnchor.constraint(equalTo: formCard.bottomAnchor, constant: -cardInset.bottom),
            securityNoteLabel.leadingAnchor.constraint(equalTo: formCard.leadingAnchor, constant: cardInset.left),
            securityNoteLabel.trailingAnchor.constraint(equalTo: formCard.trailingAnchor, constant: -cardInset.right),

            // 等式锚定：若用 ≥ 下界，formStack 与底部行之间的间隙无上界，
            // formCard 高度歧义会把整条垂直链拉出窗外。
            floatingButtonToggle.topAnchor.constraint(equalTo: formStack.bottomAnchor,
                                                      constant: Spacing.l),
            floatingButtonToggle.bottomAnchor.constraint(equalTo: securityNoteLabel.topAnchor,
                                                         constant: -Spacing.s),
            floatingButtonToggle.leadingAnchor.constraint(equalTo: formCard.leadingAnchor,
                                                          constant: cardInset.left),
            floatingButtonToggle.trailingAnchor.constraint(equalTo: formCard.trailingAnchor,
                                                            constant: -cardInset.right)
        ])

        emptyStateView.setActionButton(emptyAddButton)
        emptyAddButton.title = LT("AI", "settings.add")
        emptyAddButton.target = self
        emptyAddButton.action = #selector(addProvider(_:))
        emptyAddButton.applyPrimaryStyle()
        emptyStateView.setAndRender(icon: "cpu",
                                    title: LT("AI", "settings.empty_title"),
                                    message: LT("AI", "settings.empty_message"))

        // 表单卡至少占一段可视高度，避免空态被压扁
        formCard.heightAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
    }

    @objc private func floatingButtonToggled(_ sender: NSButton) {
        Preferences.aiFloatingButtonEnabled = sender.state == .on
    }

    private func buildProviderList() {
        tableView.identifier = NSUserInterfaceItemIdentifier("AIProviderTable")
        tableView.dataSource = self
        tableView.delegate = self
        tableView.headerView = nil
        tableView.rowHeight = 58
        tableView.intercellSpacing = NSSize(width: 0, height: 4)
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = true
        tableView.style = .plain
        tableView.selectionHighlightStyle = .none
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
        listCard.addSubview(providersScrollView)

        addButton.title = LT("AI", "settings.add")
        addButton.target = self
        addButton.action = #selector(addProvider(_:))
        addButton.applyPrimaryStyle()

        deleteButton.title = LT("AI", "settings.delete")
        deleteButton.target = self
        deleteButton.action = #selector(deleteProvider(_:))
        deleteButton.applyDangerStyle()
        deleteButton.isEnabled = false
    }

    private func buildForm() {
        formStack.orientation = .vertical
        formStack.alignment = .leading
        formStack.spacing = 10

        formTitleLabel.stringValue = LT("AI", "settings.provider_details")
        formTitleLabel.font = Typography.subhead(.bold)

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
        testButton.target = self
        testButton.action = #selector(testConnection(_:))
        testButton.applySubtleStyle()

        cancelButton.title = LT("AI", "settings.cancel")
        cancelButton.target = self
        cancelButton.action = #selector(cancelDraft(_:))
        cancelButton.isHidden = true
        cancelButton.applySubtleStyle()

        saveButton.title = LT("AI", "settings.save")
        saveButton.keyEquivalent = "\r"
        saveButton.target = self
        saveButton.action = #selector(saveProvider(_:))
        saveButton.applyPrimaryStyle()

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
        label.font = .systemFont(ofSize: Typography.body, weight: .medium)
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
        updateListCardHeight()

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
        updateVisibleRowSelection()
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
            // 默认状态只由列表星标修改；保存草稿不能重置全局默认服务。
            isDefault: original?.isDefault ?? profiles.isEmpty,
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
            isDefault: baseline.isDefault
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

    private func updateListCardHeight() {
        listHeightConstraint?.constant = min(190, max(76, CGFloat(profiles.count) * 62 + 12))
    }

    private func updateVisibleRowSelection() {
        for row in 0..<profiles.count {
            guard let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false)
                as? ProviderTableCellView else { continue }
            cell.setRowSelected(row == tableView.selectedRow)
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
            cell = ProviderTableCellView(frame: .zero)
            cell.identifier = identifier
        }
        let profile = profiles[row]
        cell.configure(profile: profile,
                       row: row,
                       subtitle: profile.baseURL,
                       selected: tableView.selectedRow == row,
                       target: self,
                       starAction: #selector(defaultStarClicked(_:)))
        return cell
    }

    @objc private func defaultStarClicked(_ sender: NSButton) {
        let row = sender.tag
        guard profiles.indices.contains(row), !profiles[row].isDefault else { return }
        let id = profiles[row].id
        // 切换默认值不应丢弃正在编辑的其他字段：有未保存修改时先确认。
        confirmDiscardIfNeeded { [weak self] in
            guard let self else { return }
            do {
                try self.configStore.setDefault(id: id)
                self.profiles = self.configStore.profiles
                self.refreshList(selecting: self.editingID ?? id)
                self.onProfilesChanged?()
            } catch {
                self.setStatus(self.localizedMessage(for: error), kind: .error)
            }
        }
    }
}

private final class ProviderTableCellView: NSTableCellView {
    private let rowBackground = SettingsRowBackground()
    private let iconView = SettingsGradientIcon(size: 34)
    private let nameLabel = NSTextField(labelWithString: "")
    private let kindBadge = SettingsBadge(text: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let starButton = NSButton()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        nameLabel.font = Typography.emphasized(.semibold)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.font = Typography.caption()
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        starButton.isBordered = false
        starButton.bezelStyle = .inline
        starButton.toolTip = LT("AI", "settings.set_default")
        starButton.translatesAutoresizingMaskIntoConstraints = false

        let titleRow = NSStackView(views: [nameLabel, kindBadge])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 7
        titleRow.translatesAutoresizingMaskIntoConstraints = false

        let textStack = NSStackView(views: [titleRow, subtitleLabel])
        textStack.orientation = .vertical
        textRowSetup(textStack)

        rowBackground.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rowBackground)
        addSubview(iconView)
        addSubview(textStack)
        addSubview(starButton)

        NSLayoutConstraint.activate([
            rowBackground.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            rowBackground.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            rowBackground.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            rowBackground.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),

            iconView.leadingAnchor.constraint(equalTo: rowBackground.leadingAnchor, constant: 10),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: starButton.leadingAnchor, constant: -8),
            titleRow.leadingAnchor.constraint(equalTo: textStack.leadingAnchor),
            titleRow.trailingAnchor.constraint(equalTo: textStack.trailingAnchor),
            subtitleLabel.leadingAnchor.constraint(equalTo: textStack.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(equalTo: textStack.trailingAnchor),

            starButton.trailingAnchor.constraint(equalTo: rowBackground.trailingAnchor, constant: -10),
            starButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            starButton.widthAnchor.constraint(equalToConstant: 28),
            starButton.heightAnchor.constraint(equalToConstant: 28)
        ])
    }

    private func textRowSetup(_ stack: NSStackView) {
        stack.alignment = .leading
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(profile: AIProviderProfile,
                   row: Int,
                   subtitle: String,
                   selected: Bool,
                   target: AnyObject,
                   starAction: Selector) {
        nameLabel.stringValue = profile.name.isEmpty ? profile.model : profile.name
        kindBadge.stringValue = profile.kind.displayName
        kindBadge.apply(tone: profile.kind == .openAICompatible ? .accent : .neutral)
        subtitleLabel.stringValue = subtitle
        iconView.configure(title: profile.name.isEmpty ? profile.model : profile.name,
                           key: profile.id.uuidString)
        rowBackground.isRowSelected = selected

        let symbol = profile.isDefault ? "star.fill" : "star"
        starButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        starButton.contentTintColor = profile.isDefault ? .systemOrange : .tertiaryLabelColor
        starButton.isEnabled = !profile.isDefault
        starButton.target = target
        starButton.action = starAction
        starButton.tag = row
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        rowBackground.isRowSelected = false
    }

    func setRowSelected(_ selected: Bool) {
        rowBackground.isRowSelected = selected
    }
}
