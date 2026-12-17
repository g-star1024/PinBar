import AppKit

final class AIToolWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        AIToolWindowPresenter.dismiss(self)
    }

    override func performClose(_ sender: Any?) {
        if sheetParent != nil {
            AIToolWindowPresenter.dismiss(self)
        } else {
            super.performClose(sender)
        }
    }
}

enum AIToolWindowPresenter {
    @discardableResult
    static func present(_ controller: NSViewController,
                        title: String,
                        parent: NSWindow?) -> NSWindow {
        let window = AIToolWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .resizable]
        window.isReleasedWhenClosed = false
        window.title = title
        window.center()
        if let parent {
            parent.beginSheet(window) { _ in
                window.orderOut(nil)
            }
        } else {
            window.makeKeyAndOrderFront(nil)
        }
        return window
    }

    static func dismiss(_ window: NSWindow) {
        if let parent = window.sheetParent {
            parent.endSheet(window)
        } else {
            window.performClose(nil)
        }
    }

    static func dismiss(_ controller: NSViewController) {
        if let window = controller.view.window {
            dismiss(window)
        } else {
            controller.dismiss(nil)
        }
    }
}

final class AISettingsViewController: NSViewController,
                                      NSTableViewDataSource,
                                      NSTableViewDelegate,
                                      NSTextFieldDelegate {

    var onProfilesChanged: (() -> Void)?

    private let configStore: AIConfigStore
    private let keychain: KeychainStoring
    private let client: AISettingsTesting

    private var profiles: [AIProviderProfile] = []
    private var visibleProfiles: [AIProviderProfile] = []
    private var editingID: UUID?
    private var draftID = UUID()
    private var isCreating = false
    private var isUpdatingSelection = false
    private var isPopulatingForm = false
    private var connectionToken: UUID?
    private var baseline: FormSnapshot?

    let headerActions = NSStackView()
    private lazy var documentationButton = NSButton(
        title: aiSettingsText("settings.documentation", zh: "使用文档", en: "Documentation"),
        target: self,
        action: #selector(openDocumentation)
    )
    private let workspaceView = DynamicColorView()
    private let masterView = DynamicColorView()
    private let detailView = DynamicColorView()
    private let masterToolsView = NSView()
    private let searchField = PBPreviewSearchField()
    private let listEmptyLabel = NSTextField(wrappingLabelWithString: "")
    private let providersScrollView = NSScrollView()
    private let tableView = NSTableView()
    private let addButton = NSButton(title: "", target: nil, action: nil)
    private let deleteButton = NSButton(title: "", target: nil, action: nil)

    private let detailHeaderView = NSView()
    private let detailIconView = SettingsGradientIcon(size: 35, cornerRadius: 9)
    private let detailTitleLabel = NSTextField(labelWithString: "")
    private let detailMetaLabel = NSTextField(labelWithString: "")
    private let headerStatusDot = NSView()
    private let headerStatusLabel = NSTextField(labelWithString: "")
    private let bodyView = NSView()
    private let footerView = DynamicColorView()
    private let formScroll = NSScrollView()

    private let formStack = NSStackView()
    private let formTitleLabel = NSTextField(labelWithString: "")
    private let nameField = NSTextField()
    private let kindPopup = NSPopUpButton()
    private let baseURLField = NSTextField()
    private let modelField = NSTextField()
    private let apiKeyField = NSSecureTextField()
    private let apiKeyHintLabel = NSTextField(labelWithString: "")

    private let connectionSpinner = NSProgressIndicator()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let statusRow = NSStackView()
    private let testButton = NSButton(title: "", target: nil, action: nil)
    private let cancelButton = NSButton(title: "", target: nil, action: nil)
    private let saveButton = NSButton(title: "", target: nil, action: nil)

    private let emptyStateView = SettingsEmptyStateView(icon: "cpu", title: "", message: "")
    private let emptyAddButton = NSButton(title: "", target: nil, action: nil)
    private let securityNoteLabel = NSTextField(wrappingLabelWithString: "")
    /// 访问窗右下角 AI 悬浮按钮开关
    private let floatingButtonToggle = NSSwitch()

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

    init(configStore: AIConfigStore, keychain: KeychainStoring, client: AISettingsTesting) {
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
        buildProviderList()
        documentationButton.applySubtleStyle(font: .systemFont(ofSize: 11, weight: .semibold))
        headerActions.addArrangedSubview(documentationButton)
        headerActions.addArrangedSubview(deleteButton)
        headerActions.addArrangedSubview(addButton)
        headerActions.orientation = .horizontal
        headerActions.spacing = Spacing.s
        headerActions.translatesAutoresizingMaskIntoConstraints = false

        workspaceView.translatesAutoresizingMaskIntoConstraints = false
        PBWorkspaceChrome.apply(to: workspaceView)
        view.addSubview(workspaceView)

        masterView.translatesAutoresizingMaskIntoConstraints = false
        PBWorkspaceChrome.applyMaster(to: masterView)
        detailView.translatesAutoresizingMaskIntoConstraints = false
        PBWorkspaceChrome.applyDetail(to: detailView)
        workspaceView.addSubview(masterView)
        workspaceView.addSubview(detailView)

        buildMasterTools()
        buildDetailHeader()
        buildForm()
        buildFooter()

        formScroll.applyPreviewWorkspaceListChrome()
        formScroll.drawsBackground = false

        formScroll.translatesAutoresizingMaskIntoConstraints = false
        bodyView.addSubview(formScroll)

        let formDocument = FlippedPaneView()
        formDocument.translatesAutoresizingMaskIntoConstraints = false
        formStack.translatesAutoresizingMaskIntoConstraints = false
        formDocument.addSubview(formStack)
        formScroll.documentView = formDocument

        emptyStateView.isHidden = true
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        bodyView.addSubview(emptyStateView)

        floatingButtonToggle.controlSize = .small
        floatingButtonToggle.state = Preferences.aiFloatingButtonEnabled ? .on : .off
        floatingButtonToggle.target = self
        floatingButtonToggle.action = #selector(floatingButtonToggled(_:))
        floatingButtonToggle.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            workspaceView.topAnchor.constraint(equalTo: view.topAnchor),
            workspaceView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            workspaceView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            workspaceView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            masterView.topAnchor.constraint(equalTo: workspaceView.topAnchor),
            masterView.leadingAnchor.constraint(equalTo: workspaceView.leadingAnchor),
            masterView.widthAnchor.constraint(equalToConstant: SettingsMetrics.masterWidth),
            masterView.bottomAnchor.constraint(equalTo: workspaceView.bottomAnchor),

            detailView.topAnchor.constraint(equalTo: workspaceView.topAnchor),
            detailView.leadingAnchor.constraint(equalTo: masterView.trailingAnchor, constant: 1),
            detailView.trailingAnchor.constraint(equalTo: workspaceView.trailingAnchor),
            detailView.bottomAnchor.constraint(equalTo: workspaceView.bottomAnchor),

            formScroll.topAnchor.constraint(equalTo: bodyView.topAnchor),
            formScroll.leadingAnchor.constraint(equalTo: bodyView.leadingAnchor),
            formScroll.trailingAnchor.constraint(equalTo: bodyView.trailingAnchor),
            formScroll.bottomAnchor.constraint(equalTo: bodyView.bottomAnchor),

            formDocument.leadingAnchor.constraint(equalTo: formScroll.contentView.leadingAnchor),
            formDocument.topAnchor.constraint(equalTo: formScroll.contentView.topAnchor),
            formDocument.widthAnchor.constraint(equalTo: formScroll.widthAnchor),

            formStack.topAnchor.constraint(equalTo: formDocument.topAnchor, constant: 16),
            formStack.leadingAnchor.constraint(equalTo: formDocument.leadingAnchor, constant: 18),
            formStack.trailingAnchor.constraint(equalTo: formDocument.trailingAnchor, constant: -18),
            formStack.bottomAnchor.constraint(equalTo: formDocument.bottomAnchor, constant: -16),

            emptyStateView.centerXAnchor.constraint(equalTo: bodyView.centerXAnchor),
            emptyStateView.centerYAnchor.constraint(equalTo: bodyView.centerYAnchor),
            emptyStateView.leadingAnchor.constraint(greaterThanOrEqualTo: bodyView.leadingAnchor, constant: 24),
            emptyStateView.trailingAnchor.constraint(lessThanOrEqualTo: bodyView.trailingAnchor, constant: -24)
        ])

        let fillDocument = formDocument.heightAnchor.constraint(
            greaterThanOrEqualTo: formScroll.contentView.heightAnchor)
        fillDocument.priority = .defaultLow
        fillDocument.isActive = true

        emptyStateView.setActionButton(emptyAddButton)
        emptyAddButton.title = LT("AI", "settings.add")
        emptyAddButton.target = self
        emptyAddButton.action = #selector(addProvider(_:))
        emptyAddButton.applyPrimaryStyle()
        emptyStateView.setAndRender(icon: "cpu",
                                    title: LT("AI", "settings.empty_title"),
                                    message: LT("AI", "settings.empty_message"))
    }

    private func buildMasterTools() {
        masterToolsView.translatesAutoresizingMaskIntoConstraints = false
        masterView.addSubview(masterToolsView)

        searchField.placeholderString = aiSettingsText("settings.search_models", zh: "搜索模型", en: "Search models")
        searchField.setAccessibilityLabel(searchField.placeholderString)
        searchField.font = .systemFont(ofSize: 11)
        searchField.controlSize = .small
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.translatesAutoresizingMaskIntoConstraints = false
        masterToolsView.addSubview(searchField)

        let separator = makeAISeparator()
        masterToolsView.addSubview(separator)
        NSLayoutConstraint.activate([
            masterToolsView.topAnchor.constraint(equalTo: masterView.topAnchor),
            masterToolsView.leadingAnchor.constraint(equalTo: masterView.leadingAnchor),
            masterToolsView.trailingAnchor.constraint(equalTo: masterView.trailingAnchor),
            masterToolsView.heightAnchor.constraint(equalToConstant: 51),
            providersScrollView.topAnchor.constraint(equalTo: masterToolsView.bottomAnchor, constant: 7),

            searchField.topAnchor.constraint(equalTo: masterToolsView.topAnchor, constant: 10),
            searchField.leadingAnchor.constraint(equalTo: masterToolsView.leadingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: masterToolsView.trailingAnchor, constant: -10),
            searchField.heightAnchor.constraint(equalToConstant: 30),
            separator.leadingAnchor.constraint(equalTo: masterToolsView.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: masterToolsView.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: masterToolsView.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1)
        ])

        listEmptyLabel.font = Typography.micro()
        listEmptyLabel.textColor = .tertiaryLabelColor
        listEmptyLabel.alignment = .center
        listEmptyLabel.stringValue = LT("AI", "settings.empty_title")
        listEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        listEmptyLabel.isHidden = true
        masterView.addSubview(listEmptyLabel)
        NSLayoutConstraint.activate([
            listEmptyLabel.centerXAnchor.constraint(equalTo: masterView.centerXAnchor),
            listEmptyLabel.centerYAnchor.constraint(equalTo: masterView.centerYAnchor),
            listEmptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: masterView.leadingAnchor, constant: 18),
            listEmptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: masterView.trailingAnchor, constant: -18)
        ])
    }

    private func buildDetailHeader() {
        detailHeaderView.translatesAutoresizingMaskIntoConstraints = false
        detailView.addSubview(detailHeaderView)

        detailTitleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        detailTitleLabel.lineBreakMode = .byTruncatingTail
        detailTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailMetaLabel.font = .systemFont(ofSize: 10)
        detailMetaLabel.textColor = .secondaryLabelColor
        detailMetaLabel.lineBreakMode = .byTruncatingMiddle
        detailMetaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let titleStack = NSStackView(views: [detailTitleLabel, detailMetaLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 4
        titleStack.translatesAutoresizingMaskIntoConstraints = false
        detailHeaderView.addSubview(detailIconView)
        detailHeaderView.addSubview(titleStack)

        headerStatusDot.wantsLayer = true
        headerStatusDot.layer?.cornerRadius = 3
        headerStatusDot.translatesAutoresizingMaskIntoConstraints = false
        headerStatusDot.widthAnchor.constraint(equalToConstant: 6).isActive = true
        headerStatusDot.heightAnchor.constraint(equalToConstant: 6).isActive = true
        headerStatusLabel.font = .systemFont(ofSize: 10, weight: .medium)
        headerStatusLabel.lineBreakMode = .byTruncatingTail
        headerStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let statusStack = NSStackView(views: [headerStatusDot, headerStatusLabel])
        statusStack.orientation = .horizontal
        statusStack.alignment = .centerY
        statusStack.spacing = 5
        statusStack.translatesAutoresizingMaskIntoConstraints = false
        detailHeaderView.addSubview(statusStack)

        let separator = makeAISeparator()
        detailHeaderView.addSubview(separator)
        NSLayoutConstraint.activate([
            detailHeaderView.topAnchor.constraint(equalTo: detailView.topAnchor),
            detailHeaderView.leadingAnchor.constraint(equalTo: detailView.leadingAnchor),
            detailHeaderView.trailingAnchor.constraint(equalTo: detailView.trailingAnchor),
            detailHeaderView.heightAnchor.constraint(equalToConstant: 66),

            detailIconView.leadingAnchor.constraint(equalTo: detailHeaderView.leadingAnchor, constant: 18),
            detailIconView.centerYAnchor.constraint(equalTo: detailHeaderView.centerYAnchor),
            titleStack.leadingAnchor.constraint(equalTo: detailIconView.trailingAnchor, constant: 11),
            titleStack.centerYAnchor.constraint(equalTo: detailHeaderView.centerYAnchor),
            titleStack.trailingAnchor.constraint(lessThanOrEqualTo: statusStack.leadingAnchor, constant: -10),
            statusStack.trailingAnchor.constraint(equalTo: detailHeaderView.trailingAnchor, constant: -18),
            statusStack.centerYAnchor.constraint(equalTo: detailHeaderView.centerYAnchor),
            statusStack.widthAnchor.constraint(lessThanOrEqualToConstant: 150),

            separator.leadingAnchor.constraint(equalTo: detailHeaderView.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: detailHeaderView.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: detailHeaderView.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1)
        ])

        bodyView.translatesAutoresizingMaskIntoConstraints = false
        detailView.addSubview(bodyView)
        footerView.translatesAutoresizingMaskIntoConstraints = false
        footerView.dynamicBackgroundColor = PBPreviewAppearance.surfaceSubtle
        detailView.addSubview(footerView)
        let footerSeparator = makeAISeparator()
        footerView.addSubview(footerSeparator)
        NSLayoutConstraint.activate([
            bodyView.topAnchor.constraint(equalTo: detailHeaderView.bottomAnchor),
            bodyView.leadingAnchor.constraint(equalTo: detailView.leadingAnchor),
            bodyView.trailingAnchor.constraint(equalTo: detailView.trailingAnchor),

            footerView.topAnchor.constraint(equalTo: bodyView.bottomAnchor),
            footerView.leadingAnchor.constraint(equalTo: detailView.leadingAnchor),
            footerView.trailingAnchor.constraint(equalTo: detailView.trailingAnchor),
            footerView.bottomAnchor.constraint(equalTo: detailView.bottomAnchor),
            footerView.heightAnchor.constraint(equalToConstant: 52),
            footerSeparator.topAnchor.constraint(equalTo: footerView.topAnchor),
            footerSeparator.leadingAnchor.constraint(equalTo: footerView.leadingAnchor),
            footerSeparator.trailingAnchor.constraint(equalTo: footerView.trailingAnchor),
            footerSeparator.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    private func buildFooter() {
        testButton.title = LT("AI", "settings.test")
        testButton.target = self
        testButton.action = #selector(testConnection(_:))
        testButton.applySubtleStyle(font: .systemFont(ofSize: 11, weight: .semibold))

        cancelButton.title = LT("AI", "settings.cancel")
        cancelButton.target = self
        cancelButton.action = #selector(cancelDraft(_:))
        cancelButton.applySubtleStyle(font: .systemFont(ofSize: 11, weight: .semibold))

        saveButton.title = aiSettingsText("settings.save_changes", zh: "保存更改", en: "Save")
        saveButton.keyEquivalent = "\r"
        saveButton.target = self
        saveButton.action = #selector(saveProvider(_:))
        saveButton.applyPrimaryStyle(font: .systemFont(ofSize: 11, weight: .semibold))
        saveButton.setAccessibilityIdentifier("pinbar.ai.save")

        statusRow.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        statusRow.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setAccessibilityIdentifier("pinbar.ai.settings.connection_status")
        connectionSpinner.setAccessibilityIdentifier("pinbar.ai.settings.testing")
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [testButton, statusRow, spacer, cancelButton, saveButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        testButton.isHidden = true
        cancelButton.isHidden = true
        saveButton.isHidden = true
        statusRow.isHidden = true
        footerView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: footerView.leadingAnchor, constant: 18),
            row.trailingAnchor.constraint(equalTo: footerView.trailingAnchor, constant: -18),
            row.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
            row.heightAnchor.constraint(equalToConstant: 30)
        ])
    }

    @objc private func searchChanged(_ sender: NSSearchField) {
        updateVisibleProfiles()
        isUpdatingSelection = true
        tableView.reloadData()
        if let editingID, let row = visibleProfiles.firstIndex(where: { $0.id == editingID }) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
            tableView.deselectAll(nil)
        }
        isUpdatingSelection = false
        updateVisibleRowSelection()
        listEmptyLabel.isHidden = !visibleProfiles.isEmpty
        listEmptyLabel.stringValue = profiles.isEmpty
            ? aiSettingsText("settings.empty_title", zh: "尚未配置 AI 服务", en: "No AI providers configured")
            : aiSettingsText("settings.search_no_results", zh: "没有匹配的模型", en: "No matching models")
        tableView.isHidden = visibleProfiles.isEmpty
    }

    private func makeAISeparator() -> DynamicColorView {
        PBWorkspaceChrome.makeSeparator()
    }

    @objc private func floatingButtonToggled(_ sender: NSSwitch) {
        Preferences.aiFloatingButtonEnabled = sender.state == .on
    }

    private func buildProviderList() {
        tableView.identifier = NSUserInterfaceItemIdentifier("AIProviderTable")
        tableView.dataSource = self
        tableView.delegate = self
        tableView.headerView = nil
        tableView.rowHeight = 54
        tableView.intercellSpacing = NSSize(width: 0, height: 3)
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
        providersScrollView.verticalScroller?.controlSize = .small
        providersScrollView.translatesAutoresizingMaskIntoConstraints = false
        masterView.addSubview(providersScrollView)
        // masterToolsView 尚未创建；顶部约束在 buildMasterTools() 中激活。
        NSLayoutConstraint.activate([
            providersScrollView.leadingAnchor.constraint(equalTo: masterView.leadingAnchor, constant: 7),
            providersScrollView.trailingAnchor.constraint(equalTo: masterView.trailingAnchor, constant: -7),
            providersScrollView.bottomAnchor.constraint(equalTo: masterView.bottomAnchor, constant: -7)
        ])

        addButton.title = aiSettingsText("settings.add_model", zh: "添加模型", en: "Add Model")
        addButton.image = PBPreviewIcon.image("plus", size: 13)
        addButton.imagePosition = .imageLeading
        addButton.target = self
        addButton.action = #selector(addProvider(_:))
        addButton.applyPrimaryStyle(font: .systemFont(ofSize: 11, weight: .semibold))

        deleteButton.title = LT("AI", "settings.delete")
        deleteButton.target = self
        deleteButton.action = #selector(deleteProvider(_:))
        deleteButton.applyDangerStyle(font: .systemFont(ofSize: 11, weight: .semibold))
        deleteButton.isEnabled = false
    }

    private func buildForm() {
        formStack.orientation = .vertical
        formStack.alignment = .leading
        formStack.spacing = 0
        formStack.setAccessibilityIdentifier("pinbar.ai.settings.form_stack")

        formTitleLabel.stringValue = LT("AI", "settings.provider_details")
        formTitleLabel.font = .systemFont(ofSize: 10.5, weight: .semibold)
        formTitleLabel.textColor = .secondaryLabelColor

        styleField(nameField)
        styleField(baseURLField)
        styleField(modelField)
        styleField(apiKeyField)
        styleField(kindPopup, height: 28)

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

        let nameBlock = makeFieldBlock("settings.name", control: nameField)
        let kindBlock = makeFieldBlock("settings.kind", control: kindPopup)
        let topRow = NSStackView(views: [nameBlock, kindBlock])
        topRow.orientation = .horizontal
        topRow.alignment = .top
        topRow.distribution = .fillEqually
        topRow.spacing = 14
        topRow.translatesAutoresizingMaskIntoConstraints = false

        let urlBlock = makeFieldBlock("settings.base_url", control: baseURLField)
        let modelBlock = makeFieldBlock("settings.model", control: modelField)
        let keyBlock = makeFieldBlock("settings.api_key", control: apiKeyField)
        apiKeyHintLabel.font = .systemFont(ofSize: 9.5)
        apiKeyHintLabel.textColor = .tertiaryLabelColor
        apiKeyHintLabel.lineBreakMode = .byWordWrapping
        apiKeyHintLabel.maximumNumberOfLines = 0
        apiKeyHintLabel.cell?.wraps = true
        apiKeyHintLabel.preferredMaxLayoutWidth = 360
        apiKeyHintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        apiKeyHintLabel.translatesAutoresizingMaskIntoConstraints = false

        securityNoteLabel.stringValue = LT("AI", "settings.security_note")
        securityNoteLabel.font = .systemFont(ofSize: 10)
        securityNoteLabel.textColor = .secondaryLabelColor
        securityNoteLabel.maximumNumberOfLines = 0
        securityNoteLabel.cell?.wraps = true
        securityNoteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        securityNoteLabel.translatesAutoresizingMaskIntoConstraints = false
        let shield = NSImageView()
        shield.image = NSImage(systemSymbolName: "shield", accessibilityDescription: nil)
        shield.contentTintColor = ThemeManager.accent
        shield.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        shield.translatesAutoresizingMaskIntoConstraints = false
        shield.widthAnchor.constraint(equalToConstant: 14).isActive = true
        shield.heightAnchor.constraint(equalToConstant: 14).isActive = true
        let banner = DynamicColorView()
        banner.dynamicBackgroundColor = ThemeManager.accent.withDynamicAlphaComponent(0.09)
        banner.layer?.cornerRadius = 7
        banner.layer?.cornerCurve = .continuous
        banner.translatesAutoresizingMaskIntoConstraints = false
        banner.addSubview(shield)
        banner.addSubview(securityNoteLabel)
        NSLayoutConstraint.activate([
            shield.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 10),
            shield.topAnchor.constraint(equalTo: banner.topAnchor, constant: 10),
            securityNoteLabel.leadingAnchor.constraint(equalTo: shield.trailingAnchor, constant: 8),
            securityNoteLabel.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -10),
            securityNoteLabel.topAnchor.constraint(equalTo: banner.topAnchor, constant: 8),
            securityNoteLabel.bottomAnchor.constraint(equalTo: banner.bottomAnchor, constant: -8)
        ])

        let accessTitle = makeSectionLabel(aiSettingsText("settings.access_window", zh: "访问窗", en: "Access window"))
        let accessToggleTitle = makeFieldLabel(LT("AI", "settings.float_button"))
        let accessToggleHint = NSTextField(wrappingLabelWithString: aiSettingsText(
            "settings.float_button.hint",
            zh: "在网页右下角显示 AI 入口；关闭后仍可从菜单打开助手。",
            en: "Show the AI entry at the bottom-right of web pages. The assistant remains available from the menu when off."
        ))
        accessToggleHint.font = .systemFont(ofSize: 9.5)
        accessToggleHint.textColor = .secondaryLabelColor
        accessToggleHint.translatesAutoresizingMaskIntoConstraints = false
        let accessText = NSStackView(views: [accessToggleTitle, accessToggleHint])
        accessText.orientation = .vertical
        accessText.alignment = .leading
        accessText.spacing = 3
        let accessControlRow = NSStackView(views: [accessText, floatingButtonToggle])
        accessControlRow.orientation = .horizontal
        accessControlRow.alignment = .centerY
        accessControlRow.spacing = 12
        accessControlRow.translatesAutoresizingMaskIntoConstraints = false
        accessText.setContentHuggingPriority(.defaultLow, for: .horizontal)
        floatingButtonToggle.setContentHuggingPriority(.required, for: .horizontal)
        floatingButtonToggle.setAccessibilityLabel(accessToggleTitle.stringValue)

        let auditTitle = makeSectionLabel(L("ai.browser.audit.title"))
        let auditHint = NSTextField(wrappingLabelWithString: L("ai.browser.audit.hint"))
        auditHint.font = .systemFont(ofSize: 9.5)
        auditHint.textColor = .secondaryLabelColor
        let auditButton = NSButton(title: L("ai.browser.audit.view"), target: self,
                                   action: #selector(showBrowserAudit))
        auditButton.bezelStyle = .rounded
        let knowledgeButton = NSButton(title: L("ai.knowledge.settings.open"), target: self,
                                       action: #selector(openKnowledgeSettings))
        knowledgeButton.bezelStyle = .rounded
        let recipeButton = NSButton(title: L("ai.recipe.settings.open"), target: self,
                                    action: #selector(openRecipes))
        recipeButton.setAccessibilityIdentifier("ai.recipes.open")
        recipeButton.bezelStyle = .rounded
        let routingButton = NSButton(title: L("ai.routing.settings.open"), target: self,
                                     action: #selector(openRouting))
        routingButton.bezelStyle = .rounded
        let clearAuditButton = NSButton(title: L("ai.browser.audit.clear"), target: self,
                                        action: #selector(clearBrowserAudit))
        clearAuditButton.bezelStyle = .rounded
        let auditButtons = NSStackView(views: [auditButton, knowledgeButton, recipeButton,
                                               routingButton, clearAuditButton])
        auditButtons.spacing = 6
        let auditRow = NSStackView(views: [auditHint, auditButtons])
        auditRow.alignment = .centerY
        auditRow.spacing = 10

        connectionSpinner.style = .spinning
        connectionSpinner.controlSize = .small
        connectionSpinner.isDisplayedWhenStopped = false
        connectionSpinner.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .systemFont(ofSize: 10)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 1
        statusLabel.cell?.wraps = false
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        statusRow.addArrangedSubview(connectionSpinner)
        statusRow.addArrangedSubview(statusLabel)
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 6
        statusRow.translatesAutoresizingMaskIntoConstraints = false

        let rows: [NSView] = [banner, formTitleLabel, topRow, urlBlock, modelBlock,
                              keyBlock, apiKeyHintLabel, accessTitle, accessControlRow,
                              auditTitle, auditRow]
        for row in rows {
            row.translatesAutoresizingMaskIntoConstraints = false
            formStack.addArrangedSubview(row)
            row.leadingAnchor.constraint(equalTo: formStack.leadingAnchor).isActive = true
            row.trailingAnchor.constraint(equalTo: formStack.trailingAnchor).isActive = true
        }
        formStack.setCustomSpacing(15, after: banner)
        formStack.setCustomSpacing(8, after: formTitleLabel)
        formStack.setCustomSpacing(13, after: topRow)
        formStack.setCustomSpacing(13, after: urlBlock)
        formStack.setCustomSpacing(13, after: modelBlock)
        formStack.setCustomSpacing(5, after: keyBlock)
        formStack.setCustomSpacing(16, after: apiKeyHintLabel)
        formStack.setCustomSpacing(7, after: accessTitle)
        formStack.setCustomSpacing(10, after: accessControlRow)
        formStack.setCustomSpacing(7, after: auditTitle)
        formStack.setCustomSpacing(14, after: auditRow)
    }

    @objc private func showBrowserAudit() {
        let events = AIBrowserAuditStore.shared.events().prefix(20)
        let alert = NSAlert()
        alert.messageText = L("ai.browser.audit.title")
        alert.informativeText = events.isEmpty
            ? L("ai.browser.audit.empty")
            : events.map { event in
                let date = DateFormatter.localizedString(from: event.date, dateStyle: .short, timeStyle: .medium)
                return "[\(date)] \(event.action) · \(event.domain) · \(event.outcome)\n\(event.detail)"
            }.joined(separator: "\n\n")
        alert.addButton(withTitle: L("ai.browser.audit.close"))
        if let window = view.window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    @objc private func openKnowledgeSettings() {
        let controller = KnowledgeSettingsViewController()
        AIToolWindowPresenter.present(controller,
                                      title: L("ai.knowledge.settings.title"),
                                      parent: view.window)
    }

    @objc private func openRecipes() {
        let controller = RecipeSettingsViewController()
        controller.onReplay = { recipe in
            AIAssistantWindowController.shared.showAgentRecipe(recipe)
        }
        AIToolWindowPresenter.present(controller,
                                      title: L("ai.recipe.settings.title"),
                                      parent: view.window)
    }

    @objc private func openRouting() {
        let controller = ModelRoutingViewController(profiles: configStore.profiles)
        AIToolWindowPresenter.present(controller,
                                      title: L("ai.routing.settings.title"),
                                      parent: view.window)
    }

    @objc private func clearBrowserAudit() {
        AIBrowserAuditStore.shared.clear()
        statusLabel.stringValue = L("ai.browser.audit.cleared")
    }

    private func styleField(_ field: NSView, height: CGFloat = 30) {
        if let control = field as? NSControl {
            control.font = .systemFont(ofSize: 11)
            control.controlSize = .small
        }
        field.translatesAutoresizingMaskIntoConstraints = false
        field.heightAnchor.constraint(equalToConstant: height).isActive = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        PBWorkspaceChrome.applyFormControl(field)
    }

    private func makeFieldBlock(_ labelKey: String, control: NSView) -> NSStackView {
        let block = NSStackView()
        block.orientation = .vertical
        block.alignment = .leading
        block.spacing = 5
        block.translatesAutoresizingMaskIntoConstraints = false
        block.addArrangedSubview(makeFieldLabel(labelKey))
        block.addArrangedSubview(control)
        control.leadingAnchor.constraint(equalTo: block.leadingAnchor).isActive = true
        control.trailingAnchor.constraint(equalTo: block.trailingAnchor).isActive = true
        return block
    }

    private func makeFieldLabel(_ key: String) -> NSTextField {
        makeSectionLabel(LT("AI", key))
    }

    private func makeSectionLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 10.5, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentHuggingPriority(.required, for: .vertical)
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
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        updateVisibleProfiles()
        var target = targetID.flatMap { id in profiles.first(where: { $0.id == id }) }
            ?? profiles.first(where: \.isDefault)
            ?? profiles.first
        if let selected = target, !visibleProfiles.contains(where: { $0.id == selected.id }), !query.isEmpty {
            searchField.stringValue = ""
            updateVisibleProfiles()
        }

        isUpdatingSelection = true
        tableView.reloadData()
        if let selected = target,
           let row = visibleProfiles.firstIndex(where: { $0.id == selected.id }) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
            tableView.deselectAll(nil)
            target = nil
        }
        isUpdatingSelection = false
        updateVisibleRowSelection()
        listEmptyLabel.isHidden = !profiles.isEmpty
        tableView.isHidden = visibleProfiles.isEmpty

        if let selected = target {
            showProfile(selected)
        } else {
            showEmptyState()
        }
    }

    private func updateVisibleProfiles() {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            visibleProfiles = profiles
            return
        }
        visibleProfiles = profiles.filter { profile in
            profile.name.localizedCaseInsensitiveContains(query)
            || profile.model.localizedCaseInsensitiveContains(query)
            || profile.baseURL.localizedCaseInsensitiveContains(query)
            || profile.kind.displayName.localizedCaseInsensitiveContains(query)
        }
    }

    private func showProfile(_ profile: AIProviderProfile) {
        editingID = profile.id
        isCreating = false
        emptyStateView.isHidden = true
        formScroll.isHidden = false
        formStack.isHidden = false
        deleteButton.isEnabled = true
        cancelButton.isHidden = false
        testButton.isHidden = false
        saveButton.isHidden = false
        updateDetailHeader(name: profile.name.isEmpty ? profile.model : profile.name,
                           meta: profile.kind.displayName,
                           isDefault: profile.isDefault)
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
        searchField.stringValue = ""
        updateVisibleProfiles()
        isUpdatingSelection = true
        tableView.reloadData()
        tableView.deselectAll(nil)
        isUpdatingSelection = false
        updateVisibleRowSelection()

        emptyStateView.isHidden = true
        formScroll.isHidden = false
        formStack.isHidden = false
        deleteButton.isEnabled = false
        cancelButton.isHidden = false
        testButton.isHidden = false
        saveButton.isHidden = false
        updateDetailHeader(name: LT("AI", "settings.add"),
                           meta: kind.displayName,
                           isDefault: profiles.isEmpty)
        populateForm(with: profile, isNew: true)
        view.window?.makeFirstResponder(nameField)
    }

    private func showEmptyState() {
        editingID = nil
        isCreating = false
        baseline = nil
        formStack.isHidden = true
        formScroll.isHidden = true
        emptyStateView.isHidden = false
        deleteButton.isEnabled = false
        cancelButton.isHidden = true
        testButton.isHidden = true
        saveButton.isHidden = true
        statusRow.isHidden = true
        updateDetailHeader(name: LT("AI", "settings.empty_title"), meta: "", isDefault: false)
        resetConnectionUI(clearStatus: true)
    }

    private func updateDetailHeader(name: String, meta: String, isDefault: Bool) {
        detailTitleLabel.stringValue = name
        detailMetaLabel.stringValue = meta
        detailIconView.configure(title: name, key: editingID?.uuidString ?? draftID.uuidString,
                                 symbol: "sparkles")
        if isDefault {
            updateHeaderStatus(LT("AI", "settings.default_badge"), kind: .neutral)
            headerStatusDot.layer?.backgroundColor = NSColor.systemOrange.cgColor
        } else {
            updateHeaderStatus(aiSettingsText("settings.not_tested", zh: "未测试", en: "Not tested"), kind: .neutral)
        }
    }

    private func updateHeaderStatus(_ text: String, kind: StatusKind) {
        headerStatusLabel.stringValue = text
        headerStatusLabel.isHidden = text.isEmpty
        headerStatusDot.isHidden = text.isEmpty
        let color: NSColor
        switch kind {
        case .neutral: color = .tertiaryLabelColor
        case .success: color = .systemGreen
        case .error: color = .systemRed
        }
        headerStatusLabel.textColor = color
        headerStatusDot.layer?.backgroundColor = color.cgColor
    }

    private func populateForm(with profile: AIProviderProfile, isNew: Bool) {
        isPopulatingForm = true
        nameField.stringValue = profile.name
        kindPopup.selectItem(at: AIProviderKind.allCases.firstIndex(of: profile.kind) ?? 0)
        baseURLField.stringValue = profile.baseURL
        modelField.stringValue = profile.model
        apiKeyField.stringValue = ""
        let keyPlaceholder = LT(
            "AI",
            isNew ? "settings.api_key_placeholder_new" : "settings.api_key_placeholder_existing"
        )
        apiKeyField.placeholderString = isNew ? keyPlaceholder : "••••••••••••"
        apiKeyHintLabel.stringValue = keyPlaceholder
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
           let row = visibleProfiles.firstIndex(where: { $0.id == editingID }) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
            tableView.deselectAll(nil)
        }
        isUpdatingSelection = false
    }

    // MARK: - Actions

    @objc private func openDocumentation() {
        if let url = URL(string: "https://github.com/g-star1024/PinBar/blob/main/README.md") {
            NSWorkspace.shared.open(url)
        }
    }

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
            setStatus(isFormDirty
                      ? LT("AI", "settings.unsaved_changes")
                      : LT("AI", "settings.all_changes_saved"),
                      kind: .neutral)
            let original = editingID.flatMap { id in profiles.first(where: { $0.id == id }) }
            updateHeaderStatus(original?.isDefault == true
                               ? LT("AI", "settings.default_badge")
                               : aiSettingsText("settings.not_tested", zh: "未测试", en: "Not tested"),
                               kind: .neutral)
            if original?.isDefault == true {
                headerStatusDot.layer?.backgroundColor = NSColor.systemOrange.cgColor
            }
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
        updateHeaderStatus(aiSettingsText("settings.testing_short", zh: "正在测试", en: "Testing"), kind: .neutral)

        client.testConnection(profile: profile, apiKey: apiKey) { [weak self] result in
            guard let self, self.connectionToken == token else { return }
            self.connectionToken = nil
            self.connectionSpinner.stopAnimation(nil)
            self.testButton.isEnabled = true
            switch result {
            case .success:
                self.setStatus(LT("AI", "settings.test_success"), kind: .success)
                self.updateHeaderStatus(aiSettingsText("settings.connected", zh: "连接正常", en: "Connected"), kind: .success)
            case .failure(let error):
                self.setStatus(error.localizedDescription, kind: .error)
                self.updateHeaderStatus(aiSettingsText("settings.connection_failed", zh: "连接失败", en: "Connection failed"), kind: .error)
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
        guard row >= 0, visibleProfiles.indices.contains(row) else {
            restoreTableSelection()
            return
        }

        confirmDiscardIfNeeded { [weak self] in
            guard let self else { return }
            let selectedRow = self.tableView.selectedRow
            guard self.visibleProfiles.indices.contains(selectedRow) else { return }
            self.showProfile(self.visibleProfiles[selectedRow])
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
            setStatus(isFormDirty
                      ? LT("AI", "settings.unsaved_changes")
                      : LT("AI", "settings.all_changes_saved"),
                      kind: .neutral)
        }
    }

    private func setStatus(_ text: String, kind: StatusKind) {
        statusLabel.stringValue = text
        statusLabel.toolTip = text
        statusRow.isHidden = text.isEmpty || formStack.isHidden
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

    private func updateVisibleRowSelection() {
        for row in 0..<visibleProfiles.count {
            guard let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false)
                as? ProviderTableCellView else { continue }
            cell.setRowSelected(row == tableView.selectedRow)
        }
    }

    // MARK: - Table data source

    func numberOfRows(in tableView: NSTableView) -> Int {
        visibleProfiles.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard visibleProfiles.indices.contains(row) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("AIProviderCell")
        let cell: ProviderTableCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? ProviderTableCellView {
            cell = reused
        } else {
            cell = ProviderTableCellView(frame: .zero)
            cell.identifier = identifier
        }
        let profile = visibleProfiles[row]
        cell.configure(profile: profile,
                       row: row,
                       subtitle: [profile.model,
                                  profile.isDefault ? LT("AI", "settings.default_badge") : nil]
                           .compactMap { $0 }.joined(separator: " · "),
                       selected: tableView.selectedRow == row,
                       target: self,
                       starAction: #selector(defaultStarClicked(_:)))
        return cell
    }

    @objc private func defaultStarClicked(_ sender: NSButton) {
        let row = sender.tag
        guard visibleProfiles.indices.contains(row), !visibleProfiles[row].isDefault else { return }
        let id = visibleProfiles[row].id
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
    private let iconView = SettingsGradientIcon(size: 30)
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

        kindBadge.isHidden = true
        let titleRow = NSStackView(views: [nameLabel])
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


/// 本次只允许修改控制器文件；新增的视觉文案在 strings 尚未同步时提供双语兜底。
private func aiSettingsText(_ key: String, zh: String, en: String) -> String {
    let value = LT("AI", key)
    guard value == key else { return value }
    let language = Bundle.main.preferredLocalizations.first ?? Locale.preferredLanguages.first ?? "en"
    return language.hasPrefix("zh") ? zh : en
}
