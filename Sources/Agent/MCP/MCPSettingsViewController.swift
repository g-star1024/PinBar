import AppKit

/// MCP 设置页：MCPManager 在设置窗口中的 UI 接入点。
///
/// - 列表展示 servers（名称、transport、enabled、连接状态）；
/// - 新增/编辑/删除（编辑字段：名称、transport、command/args、environment、URL、enabled），
///   删除有确认弹窗；
/// - 连接/断开按钮与工具列表刷新展示；
/// - 线程约定：MCPManager 的全部方法都是阻塞 IO（文件/子进程/网络），统一放到
///   `workQueue` 后台队列执行，UI 只在主线程刷新；错误用 MCPError 的本地化描述展示；
/// - 文案一律 LT("MCP", ...)。
final class MCPSettingsViewController: NSViewController,
                                        NSTableViewDataSource,
                                        NSTableViewDelegate {

    /// 配置发生变化（保存/删除）后通知宿主（例如启动时批量连接）。
    var onConfigChanged: (() -> Void)?

    private let manager: MCPManager
    private let workQueue = DispatchQueue(label: "com.pinbar.settings.mcp", qos: .userInitiated)

    private var servers: [MCPServerConfig] = []
    private var visibleServers: [MCPServerConfig] = []
    private var toolsByServerID: [UUID: [MCPTool]] = [:]
    private var selectedServerID: UUID?
    private var isCreating = false
    private var isUpdatingSelection = false
    private var isBusy = false

    // MARK: - 视图

    let headerActions = NSStackView()
    private let workspaceView = DynamicColorView()
    private let masterView = DynamicColorView()
    private let detailView = DynamicColorView()
    private let masterToolsView = NSView()
    private let searchField = PBPreviewSearchField()
    private let detailHeaderView = NSView()
    private let detailIconView = SettingsGradientIcon(size: 35, cornerRadius: 9)
    private let detailTitleLabel = NSTextField(labelWithString: "")
    private let detailMetaLabel = NSTextField(labelWithString: "")
    private let headerStatusDot = NSView()
    private let headerStatusLabel = NSTextField(labelWithString: "")
    private let bodyView = NSView()
    private let footerView = DynamicColorView()
    private let detailScroll = NSScrollView()
    private let formStack = NSStackView()
    private let detailEmptyLabel = NSTextField(wrappingLabelWithString: "")
    private let toolsSection = SettingsSectionLabel(title: "")
    private let tableView = NSTableView()
    private let addButton = NSButton(title: "", target: nil, action: nil)
    private let rescanButton = NSButton(title: "", target: nil, action: nil)
    private let deleteButton = NSButton(title: "", target: nil, action: nil)
    private let listEmptyLabel = NSTextField(wrappingLabelWithString: "")
    private let emptyAddButton = NSButton(title: "", target: nil, action: nil)

    private let formTitleLabel = NSTextField(labelWithString: "")
    private let nameField = NSTextField()
    private let transportPopup = NSPopUpButton()
    private let commandField = NSTextField()
    private let argsField = NSTextField()
    private let environmentScroll = NSScrollView()
    private let environmentTextView = NSTextView(frame: .zero)
    private let environmentHintLabel = NSTextField(wrappingLabelWithString: "")
    private var commandBlock: NSStackView?
    private var argsBlock: NSStackView?
    private var environmentBlock: NSStackView?
    private var urlBlock: NSStackView?
    private let urlField = NSTextField()
    private let urlHintLabel = NSTextField(wrappingLabelWithString: "")
    private let authModePopup = NSPopUpButton()
    private let bearerTokenField = NSSecureTextField()
    private let customHeadersTextView = NSTextView(frame: .zero)
    private let secretHeadersTextView = NSTextView(frame: .zero)
    private let oauthClientIDField = NSTextField()
    private let oauthClientSecretField = NSSecureTextField()
    private let oauthAuthorizationField = NSTextField()
    private let oauthTokenField = NSTextField()
    private let oauthRegistrationField = NSTextField()
    private let oauthScopesField = NSTextField()
    private var authModeBlock: NSStackView?
    private var bearerBlock: NSStackView?
    private var customHeadersBlock: NSStackView?
    private var secretHeadersBlock: NSStackView?
    private var oauthClientBlock: NSStackView?
    private var oauthEndpointsBlock: NSStackView?
    private var oauthScopesBlock: NSStackView?
    private var oauthActionsBlock: NSStackView?
    private let oauthAuthorizeButton = NSButton(title: "", target: nil, action: nil)
    private let clearCredentialsButton = NSButton(title: "", target: nil, action: nil)
    private var originalSecretHeaderNames: [String] = []
    private var environmentValuesToPersist: [String: String] = [:]
    private let enabledCheckbox = NSSwitch()

    private let saveButton = NSButton(title: "", target: nil, action: nil)
    private let cancelButton = NSButton(title: "", target: nil, action: nil)
    private let connectButton = NSButton(title: "", target: nil, action: nil)
    private let disconnectButton = NSButton(title: "", target: nil, action: nil)
    private let refreshToolsButton = NSButton(title: "", target: nil, action: nil)

    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let toolsTextView = NSTextView(frame: .zero)

    private enum StatusKind {
        case neutral
        case success
        case error
    }

    // MARK: - 生命周期

    init(manager: MCPManager) {
        self.manager = manager
        super.init(nibName: nil, bundle: nil)
    }

    convenience init() {
        self.init(manager: .shared)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = FlippedPaneView(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildInterface()
        refreshServers(selecting: nil)
    }

    // MARK: - 界面构建

    private func buildInterface() {
        addButton.title = LT("MCP", "mcp.add")
        addButton.setAccessibilityIdentifier("pinbar.mcp.add")
        addButton.target = self
        addButton.action = #selector(addClicked)
        addButton.applyPrimaryStyle(font: .systemFont(ofSize: 11, weight: .semibold))
        rescanButton.title = mcpSettingsText("mcp.rescan", zh: "重新扫描", en: "Rescan")
        rescanButton.image = PBPreviewIcon.image("refresh", size: 13)
        rescanButton.imagePosition = .imageLeading
        rescanButton.target = self
        rescanButton.action = #selector(rescanClicked)
        rescanButton.applySubtleStyle(font: .systemFont(ofSize: 11, weight: .semibold))
        deleteButton.target = self
        deleteButton.action = #selector(deleteClicked)
        deleteButton.applyDangerStyle(font: .systemFont(ofSize: 11, weight: .semibold))
        headerActions.addArrangedSubview(rescanButton)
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
        buildServerList()
        buildDetailChrome()
        buildForm()
        buildFooter()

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
            detailView.bottomAnchor.constraint(equalTo: workspaceView.bottomAnchor)
        ])

        configureFormFields()
        setStatus("", kind: .neutral)
        updateDetailHeader()
    }

    private func buildMasterTools() {
        masterToolsView.translatesAutoresizingMaskIntoConstraints = false
        masterView.addSubview(masterToolsView)
        searchField.placeholderString = mcpSettingsText("mcp.search_servers", zh: "搜索服务器", en: "Search servers")
        searchField.setAccessibilityLabel(searchField.placeholderString)
        searchField.font = .systemFont(ofSize: 11)
        searchField.controlSize = .small
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.translatesAutoresizingMaskIntoConstraints = false
        masterToolsView.addSubview(searchField)
        let separator = makeMCPSeparator()
        masterToolsView.addSubview(separator)
        NSLayoutConstraint.activate([
            masterToolsView.topAnchor.constraint(equalTo: masterView.topAnchor),
            masterToolsView.leadingAnchor.constraint(equalTo: masterView.leadingAnchor),
            masterToolsView.trailingAnchor.constraint(equalTo: masterView.trailingAnchor),
            masterToolsView.heightAnchor.constraint(equalToConstant: 51),
            searchField.topAnchor.constraint(equalTo: masterToolsView.topAnchor, constant: 10),
            searchField.leadingAnchor.constraint(equalTo: masterToolsView.leadingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: masterToolsView.trailingAnchor, constant: -10),
            searchField.heightAnchor.constraint(equalToConstant: 30),
            separator.leadingAnchor.constraint(equalTo: masterToolsView.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: masterToolsView.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: masterToolsView.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    private func buildServerList() {
        tableView.style = .plain
        tableView.selectionHighlightStyle = .none
        tableView.headerView = nil
        tableView.rowHeight = 54
        tableView.intercellSpacing = NSSize(width: 0, height: 3)
        tableView.allowsEmptySelection = true
        tableView.backgroundColor = .clear
        tableView.dataSource = self
        tableView.delegate = self
        tableView.setAccessibilityLabel(LT("MCP", "mcp.title"))
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("server"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        let listScroll = NSScrollView()

        listScroll.applyPreviewWorkspaceListChrome()



        listScroll.documentView = tableView
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        masterView.addSubview(listScroll)

        listEmptyLabel.stringValue = LT("MCP", "mcp.list.empty.short")
        listEmptyLabel.font = .systemFont(ofSize: 10.5)
        listEmptyLabel.textColor = .tertiaryLabelColor
        listEmptyLabel.alignment = .center
        listEmptyLabel.preferredMaxLayoutWidth = 180
        listEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        listEmptyLabel.isHidden = true
        masterView.addSubview(listEmptyLabel)

        NSLayoutConstraint.activate([
            listScroll.topAnchor.constraint(equalTo: masterToolsView.bottomAnchor, constant: 7),
            listScroll.leadingAnchor.constraint(equalTo: masterView.leadingAnchor, constant: 7),
            listScroll.trailingAnchor.constraint(equalTo: masterView.trailingAnchor, constant: -7),
            listScroll.bottomAnchor.constraint(equalTo: masterView.bottomAnchor, constant: -7),
            listEmptyLabel.centerXAnchor.constraint(equalTo: masterView.centerXAnchor),
            listEmptyLabel.centerYAnchor.constraint(equalTo: masterView.centerYAnchor),
            listEmptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: masterView.leadingAnchor, constant: 20),
            listEmptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: masterView.trailingAnchor, constant: -20)
        ])
    }

    private func buildDetailChrome() {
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
        headerStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let statusStack = NSStackView(views: [headerStatusDot, headerStatusLabel])
        statusStack.orientation = .horizontal
        statusStack.alignment = .centerY
        statusStack.spacing = 5
        statusStack.translatesAutoresizingMaskIntoConstraints = false
        detailHeaderView.addSubview(statusStack)

        enabledCheckbox.controlSize = .small
        enabledCheckbox.setAccessibilityIdentifier("pinbar.mcp.detail.enabled")
        enabledCheckbox.setAccessibilityLabel(LT("MCP", "mcp.form.enabled"))
        enabledCheckbox.translatesAutoresizingMaskIntoConstraints = false
        enabledCheckbox.isHidden = true
        detailHeaderView.addSubview(enabledCheckbox)
        let separator = makeMCPSeparator()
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
            titleStack.trailingAnchor.constraint(lessThanOrEqualTo: statusStack.leadingAnchor, constant: -8),
            statusStack.trailingAnchor.constraint(equalTo: enabledCheckbox.leadingAnchor, constant: -10),
            statusStack.centerYAnchor.constraint(equalTo: detailHeaderView.centerYAnchor),
            enabledCheckbox.trailingAnchor.constraint(equalTo: detailHeaderView.trailingAnchor, constant: -18),
            enabledCheckbox.centerYAnchor.constraint(equalTo: detailHeaderView.centerYAnchor),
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
        let footerSeparator = makeMCPSeparator()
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

        detailScroll.drawsBackground = false
        detailScroll.hasVerticalScroller = true
        detailScroll.autohidesScrollers = true
        detailScroll.verticalScroller?.controlSize = .small
        detailScroll.borderType = .noBorder
        detailScroll.translatesAutoresizingMaskIntoConstraints = false
        bodyView.addSubview(detailScroll)
        let document = FlippedDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        detailScroll.documentView = document
        formStack.orientation = .vertical
        formStack.alignment = .leading
        formStack.spacing = 0
        formStack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(formStack)
        NSLayoutConstraint.activate([
            detailScroll.topAnchor.constraint(equalTo: bodyView.topAnchor),
            detailScroll.leadingAnchor.constraint(equalTo: bodyView.leadingAnchor),
            detailScroll.trailingAnchor.constraint(equalTo: bodyView.trailingAnchor),
            detailScroll.bottomAnchor.constraint(equalTo: bodyView.bottomAnchor),
            document.leadingAnchor.constraint(equalTo: detailScroll.contentView.leadingAnchor),
            document.topAnchor.constraint(equalTo: detailScroll.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: detailScroll.widthAnchor),
            formStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 16),
            formStack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 18),
            formStack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -18),
            formStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -28)
        ])
        let fill = document.heightAnchor.constraint(greaterThanOrEqualTo: detailScroll.contentView.heightAnchor)
        fill.priority = .defaultLow
        fill.isActive = true

        detailEmptyLabel.font = .systemFont(ofSize: 11)
        detailEmptyLabel.textColor = .secondaryLabelColor
        detailEmptyLabel.alignment = .center
        detailEmptyLabel.stringValue = LT("MCP", "mcp.list.empty")
        detailEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        detailEmptyLabel.isHidden = true
        bodyView.addSubview(detailEmptyLabel)

        emptyAddButton.title = LT("MCP", "mcp.add")
        emptyAddButton.target = self
        emptyAddButton.action = #selector(addClicked)
        emptyAddButton.applyPrimaryStyle(font: .systemFont(ofSize: 11, weight: .semibold))
        emptyAddButton.isHidden = true
        bodyView.addSubview(emptyAddButton)
        NSLayoutConstraint.activate([
            detailEmptyLabel.centerXAnchor.constraint(equalTo: bodyView.centerXAnchor),
            detailEmptyLabel.centerYAnchor.constraint(equalTo: bodyView.centerYAnchor, constant: -24),
            detailEmptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: bodyView.leadingAnchor, constant: 28),
            detailEmptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: bodyView.trailingAnchor, constant: -28),
            emptyAddButton.topAnchor.constraint(equalTo: detailEmptyLabel.bottomAnchor, constant: 16),
            emptyAddButton.centerXAnchor.constraint(equalTo: bodyView.centerXAnchor)
        ])
    }

    private func buildForm() {
        formTitleLabel.stringValue = mcpSettingsText("mcp.section.startup", zh: "启动配置", en: "Startup configuration")
        formTitleLabel.font = .systemFont(ofSize: 10.5, weight: .semibold)
        formTitleLabel.textColor = .secondaryLabelColor

        styleMCPField(nameField)
        styleMCPField(transportPopup)
        styleMCPField(commandField)
        styleMCPField(argsField)
        styleMCPField(urlField)
        styleMCPField(authModePopup)
        styleMCPField(bearerTokenField)
        styleMCPField(oauthClientIDField)
        styleMCPField(oauthClientSecretField)
        styleMCPField(oauthAuthorizationField)
        styleMCPField(oauthTokenField)
        styleMCPField(oauthRegistrationField)
        styleMCPField(oauthScopesField)
        authModePopup.setAccessibilityLabel(LT("MCP", "auth.mode"))
        bearerTokenField.setAccessibilityLabel(LT("MCP", "auth.bearer"))
        oauthClientIDField.setAccessibilityLabel(LT("MCP", "auth.oauth.client_id_placeholder"))
        oauthClientSecretField.setAccessibilityLabel(LT("MCP", "auth.oauth.client_secret_placeholder"))
        oauthAuthorizationField.setAccessibilityLabel(LT("MCP", "auth.oauth.authorization_endpoint"))
        oauthTokenField.setAccessibilityLabel(LT("MCP", "auth.oauth.token_endpoint"))
        oauthRegistrationField.setAccessibilityLabel(LT("MCP", "auth.oauth.registration_endpoint"))
        oauthScopesField.setAccessibilityLabel(LT("MCP", "auth.oauth.scopes"))
        oauthAuthorizeButton.identifier = NSUserInterfaceItemIdentifier("pinbar.mcp.oauth.authorize")
        oauthAuthorizeButton.setAccessibilityIdentifier("pinbar.mcp.oauth.authorize")
        clearCredentialsButton.setAccessibilityIdentifier("pinbar.mcp.auth.clear")

        let nameBlock = makeFieldBlock(LT("MCP", "mcp.form.name"), control: nameField)
        let transportBlock = makeFieldBlock(LT("MCP", "mcp.form.transport"), control: transportPopup)
        let topRow = NSStackView(views: [nameBlock, transportBlock])
        topRow.orientation = .horizontal
        topRow.alignment = .top
        topRow.distribution = .fillEqually
        topRow.spacing = 14
        topRow.translatesAutoresizingMaskIntoConstraints = false

        commandBlock = makeFieldBlock(LT("MCP", "mcp.form.command"), control: commandField)
        argsBlock = makeFieldBlock(LT("MCP", "mcp.form.arguments"), control: argsField)

        environmentTextView.isEditable = true
        environmentTextView.isRichText = false
        environmentTextView.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        environmentTextView.autoresizingMask = [.width]
        environmentTextView.isVerticallyResizable = true
        environmentTextView.isHorizontallyResizable = false
        environmentTextView.textContainer?.widthTracksTextView = true
        environmentScroll.hasVerticalScroller = true
        environmentScroll.borderType = .noBorder
        environmentScroll.drawsBackground = false
        environmentScroll.wantsLayer = true
        environmentScroll.layer?.cornerRadius = 8
        environmentScroll.layer?.cornerCurve = .continuous
        environmentScroll.layer?.borderWidth = 1
        environmentScroll.layer?.borderColor = PBPreviewAppearance.line.cgColor
        environmentScroll.layer?.backgroundColor = NSColor(white: 0.075, alpha: 1).cgColor
        environmentTextView.backgroundColor = .clear
        environmentTextView.textColor = NSColor(white: 0.88, alpha: 1)
        environmentScroll.contentView.backgroundColor = .clear
        environmentScroll.documentView = environmentTextView
        environmentScroll.translatesAutoresizingMaskIntoConstraints = false
        environmentScroll.heightAnchor.constraint(equalToConstant: 54).isActive = true
        environmentHintLabel.stringValue = LT("MCP", "auth.environment.hint")
        environmentHintLabel.font = .systemFont(ofSize: 9.5)
        environmentHintLabel.textColor = .tertiaryLabelColor
        environmentHintLabel.maximumNumberOfLines = 0
        environmentHintLabel.cell?.wraps = true
        environmentBlock = makeFieldBlock(LT("MCP", "mcp.form.environment"),
                                          control: environmentScroll,
                                          hint: environmentHintLabel)

        urlHintLabel.stringValue = LT("MCP", "mcp.form.url_hint")
        urlHintLabel.font = .systemFont(ofSize: 9.5)
        urlHintLabel.textColor = .tertiaryLabelColor
        urlHintLabel.maximumNumberOfLines = 0
        urlHintLabel.cell?.wraps = true
        urlBlock = makeFieldBlock(LT("MCP", "mcp.form.url"), control: urlField, hint: urlHintLabel)

        authModePopup.addItems(withTitles: [
            LT("MCP", "auth.mode.none"),
            LT("MCP", "auth.mode.bearer"),
            LT("MCP", "auth.mode.headers"),
            LT("MCP", "auth.mode.oauth")
        ])
        authModePopup.target = self
        authModePopup.action = #selector(authModeChanged)
        authModeBlock = makeFieldBlock(LT("MCP", "auth.mode"), control: authModePopup)
        bearerTokenField.placeholderString = LT("MCP", "auth.bearer.placeholder")
        let bearerHint = makeHintLabel(LT("MCP", "auth.bearer.hint"))
        bearerBlock = makeFieldBlock(LT("MCP", "auth.bearer"),
                                     control: bearerTokenField, hint: bearerHint)

        configureHeaderTextView(customHeadersTextView)
        let customScroll = makeScroll(for: customHeadersTextView, height: 48)
        let customHint = makeHintLabel(LT("MCP", "auth.headers.hint"))
        customHeadersBlock = makeFieldBlock(LT("MCP", "auth.headers"),
                                            control: customScroll, hint: customHint)
        configureHeaderTextView(secretHeadersTextView)
        let secretScroll = makeScroll(for: secretHeadersTextView, height: 58)
        let secretHint = makeHintLabel(LT("MCP", "auth.secret_headers.hint"))
        secretHeadersBlock = makeFieldBlock(LT("MCP", "auth.secret_headers"),
                                            control: secretScroll, hint: secretHint)

        oauthClientIDField.placeholderString = LT("MCP", "auth.oauth.client_id_placeholder")
        oauthClientSecretField.placeholderString = LT("MCP", "auth.oauth.client_secret_placeholder")
        let oauthClientRow = NSStackView(views: [oauthClientIDField, oauthClientSecretField])
        oauthClientRow.orientation = .horizontal
        oauthClientRow.alignment = .top
        oauthClientRow.distribution = .fillEqually
        oauthClientRow.spacing = 12
        oauthClientRow.translatesAutoresizingMaskIntoConstraints = false
        oauthClientBlock = makeFieldBlock(LT("MCP", "auth.oauth.client"),
                                          control: oauthClientRow,
                                          hint: makeHintLabel(LT("MCP", "auth.oauth.client_hint")))
        oauthAuthorizationField.placeholderString = "https://issuer.example/authorize"
        oauthTokenField.placeholderString = "https://issuer.example/token"
        oauthRegistrationField.placeholderString = "https://issuer.example/register"
        let endpointRows = NSStackView(views: [
            makeLabeledControl(LT("MCP", "auth.oauth.authorization_endpoint"), control: oauthAuthorizationField),
            makeLabeledControl(LT("MCP", "auth.oauth.token_endpoint"), control: oauthTokenField),
            makeLabeledControl(LT("MCP", "auth.oauth.registration_endpoint"), control: oauthRegistrationField)
        ])
        endpointRows.orientation = .vertical
        endpointRows.alignment = .leading
        endpointRows.spacing = 8
        endpointRows.translatesAutoresizingMaskIntoConstraints = false
        for row in endpointRows.arrangedSubviews {
            row.leadingAnchor.constraint(equalTo: endpointRows.leadingAnchor).isActive = true
            row.trailingAnchor.constraint(equalTo: endpointRows.trailingAnchor).isActive = true
        }
        oauthEndpointsBlock = makeFieldBlock(LT("MCP", "auth.oauth.endpoints"),
                                             control: endpointRows,
                                             hint: makeHintLabel(LT("MCP", "auth.oauth.endpoints_hint")))
        oauthScopesField.placeholderString = "mcp:read mcp:write"
        oauthScopesBlock = makeFieldBlock(LT("MCP", "auth.oauth.scopes"),
                                          control: oauthScopesField,
                                          hint: makeHintLabel(LT("MCP", "auth.oauth.scopes_hint")))
        oauthAuthorizeButton.applySubtleStyle(font: .systemFont(ofSize: 10.5, weight: .semibold))
        oauthAuthorizeButton.title = LT("MCP", "auth.oauth.authorize")
        oauthAuthorizeButton.target = self
        oauthAuthorizeButton.action = #selector(authorizeOAuthClicked)
        clearCredentialsButton.applyDangerStyle(font: .systemFont(ofSize: 10.5, weight: .semibold))
        clearCredentialsButton.title = LT("MCP", "auth.clear")
        clearCredentialsButton.target = self
        clearCredentialsButton.action = #selector(clearCredentialsClicked)
        let authButtons = NSStackView(views: [oauthAuthorizeButton, clearCredentialsButton])
        authButtons.orientation = .horizontal
        authButtons.spacing = 8
        authButtons.translatesAutoresizingMaskIntoConstraints = false
        oauthActionsBlock = makeFieldBlock("", control: authButtons)

        statusLabel.font = .systemFont(ofSize: 10)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 0
        statusLabel.cell?.wraps = true
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        toolsSection.label.font = .systemFont(ofSize: 10.5, weight: .semibold)
        toolsSection.label.textColor = .secondaryLabelColor
        refreshToolsButton.applySubtleStyle(font: .systemFont(ofSize: 10.5, weight: .semibold))
        refreshToolsButton.title = LT("MCP", "mcp.refresh_tools")
        refreshToolsButton.target = self
        refreshToolsButton.action = #selector(refreshToolsClicked)
        refreshToolsButton.translatesAutoresizingMaskIntoConstraints = false
        let toolsSpacer = NSView()
        toolsSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let toolsHeader = NSStackView(views: [toolsSection, toolsSpacer, disconnectButton, refreshToolsButton])
        toolsHeader.orientation = .horizontal
        toolsHeader.alignment = .centerY
        toolsHeader.spacing = 8
        toolsHeader.translatesAutoresizingMaskIntoConstraints = false

        toolsTextView.isEditable = false
        toolsTextView.isSelectable = true
        toolsTextView.isRichText = false
        toolsTextView.drawsBackground = false
        toolsTextView.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        toolsTextView.textColor = .secondaryLabelColor
        toolsTextView.autoresizingMask = [.width]
        toolsTextView.isVerticallyResizable = true
        toolsTextView.isHorizontallyResizable = false
        toolsTextView.textContainer?.widthTracksTextView = true
        toolsTextView.string = LT("MCP", "mcp.tools.empty")
        let toolsScroll = NSScrollView()
        toolsScroll.hasVerticalScroller = true
        toolsScroll.borderType = .noBorder
        toolsScroll.drawsBackground = false
        toolsScroll.documentView = toolsTextView
        toolsScroll.translatesAutoresizingMaskIntoConstraints = false
        let toolsBox = DynamicColorView()
        toolsBox.dynamicBackgroundColor = NSColor.labelColor.withDynamicAlphaComponent(0.025)
        toolsBox.layer?.cornerRadius = 8
        toolsBox.layer?.cornerCurve = .continuous
        toolsBox.layer?.borderWidth = 1
        toolsBox.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.22).cgColor
        toolsBox.translatesAutoresizingMaskIntoConstraints = false
        toolsBox.addSubview(toolsScroll)
        NSLayoutConstraint.activate([
            toolsScroll.topAnchor.constraint(equalTo: toolsBox.topAnchor, constant: 7),
            toolsScroll.leadingAnchor.constraint(equalTo: toolsBox.leadingAnchor, constant: 9),
            toolsScroll.trailingAnchor.constraint(equalTo: toolsBox.trailingAnchor, constant: -9),
            toolsScroll.bottomAnchor.constraint(equalTo: toolsBox.bottomAnchor, constant: -7),
            toolsBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 92)
        ])

        let rows: [NSView] = [formTitleLabel, topRow, commandBlock!, argsBlock!,
                              environmentBlock!, urlBlock!, authModeBlock!,
                              bearerBlock!, customHeadersBlock!, secretHeadersBlock!,
                              oauthClientBlock!, oauthEndpointsBlock!, oauthScopesBlock!,
                              oauthActionsBlock!, statusLabel, toolsHeader, toolsBox]
        for row in rows {
            row.translatesAutoresizingMaskIntoConstraints = false
            formStack.addArrangedSubview(row)
            row.leadingAnchor.constraint(equalTo: formStack.leadingAnchor).isActive = true
            row.trailingAnchor.constraint(equalTo: formStack.trailingAnchor).isActive = true
        }
        formStack.setCustomSpacing(8, after: formTitleLabel)
        formStack.setCustomSpacing(13, after: topRow)
        formStack.setCustomSpacing(13, after: commandBlock!)
        formStack.setCustomSpacing(13, after: argsBlock!)
        formStack.setCustomSpacing(10, after: environmentBlock!)
        formStack.setCustomSpacing(10, after: urlBlock!)
        formStack.setCustomSpacing(10, after: authModeBlock!)
        formStack.setCustomSpacing(10, after: bearerBlock!)
        formStack.setCustomSpacing(10, after: customHeadersBlock!)
        formStack.setCustomSpacing(10, after: secretHeadersBlock!)
        formStack.setCustomSpacing(10, after: oauthClientBlock!)
        formStack.setCustomSpacing(10, after: oauthEndpointsBlock!)
        formStack.setCustomSpacing(10, after: oauthScopesBlock!)
        formStack.setCustomSpacing(10, after: oauthActionsBlock!)
        formStack.setCustomSpacing(8, after: statusLabel)
        formStack.setCustomSpacing(8, after: toolsHeader)
    }

    private func buildFooter() {
        connectButton.applySubtleStyle(font: .systemFont(ofSize: 10.5, weight: .semibold))
        connectButton.title = mcpSettingsText("mcp.reconnect", zh: "重新连接", en: "Reconnect")
        connectButton.target = self
        connectButton.action = #selector(connectClicked)
        disconnectButton.applySubtleStyle(font: .systemFont(ofSize: 10.5, weight: .semibold))
        disconnectButton.title = LT("MCP", "mcp.disconnect")
        disconnectButton.target = self
        disconnectButton.action = #selector(disconnectClicked)
        deleteButton.title = LT("MCP", "mcp.delete")
        deleteButton.target = self
        deleteButton.action = #selector(deleteClicked)
        deleteButton.applyDangerStyle(font: .systemFont(ofSize: 10.5, weight: .semibold))
        saveButton.applyPrimaryStyle(font: .systemFont(ofSize: 10.5, weight: .semibold))
        cancelButton.applySubtleStyle(font: .systemFont(ofSize: 10.5, weight: .semibold))

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [connectButton, deleteButton,
                                      spacer, cancelButton, saveButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 7
        row.translatesAutoresizingMaskIntoConstraints = false
        footerView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: footerView.leadingAnchor, constant: 18),
            row.trailingAnchor.constraint(equalTo: footerView.trailingAnchor, constant: -18),
            row.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
            row.heightAnchor.constraint(equalToConstant: 30)
        ])
    }

    private func styleMCPField(_ field: NSView) {
        if let control = field as? NSControl {
            control.font = .systemFont(ofSize: 11)
            control.controlSize = .small
        }
        PBWorkspaceChrome.applyFormControl(field)
        field.translatesAutoresizingMaskIntoConstraints = false
        field.heightAnchor.constraint(equalToConstant: 30).isActive = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    private func makeHintLabel(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 9.5)
        label.textColor = .tertiaryLabelColor
        label.maximumNumberOfLines = 0
        label.cell?.wraps = true
        return label
    }

    private func configureHeaderTextView(_ textView: NSTextView) {
        textView.isEditable = true
        textView.isRichText = false
        textView.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
    }

    private func makeScroll(for textView: NSTextView, height: CGFloat) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = false
        scroll.documentView = textView
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: height).isActive = true
        return scroll
    }

    private func makeLabeledControl(_ text: String, control: NSView) -> NSStackView {
        makeFieldBlock(text, control: control)
    }

    private func makeFieldBlock(_ text: String, control: NSView, hint: NSView? = nil) -> NSStackView {
        let label = makeFieldLabel(text)
        let views = [label, control, hint].compactMap { $0 }
        let block = NSStackView(views: views)
        block.orientation = .vertical
        block.alignment = .leading
        block.spacing = 5
        block.translatesAutoresizingMaskIntoConstraints = false
        control.leadingAnchor.constraint(equalTo: block.leadingAnchor).isActive = true
        control.trailingAnchor.constraint(equalTo: block.trailingAnchor).isActive = true
        if let hint {
            hint.leadingAnchor.constraint(equalTo: block.leadingAnchor).isActive = true
            hint.trailingAnchor.constraint(equalTo: block.trailingAnchor).isActive = true
        }
        return block
    }

    private func makeMCPSeparator() -> DynamicColorView {
        PBWorkspaceChrome.makeSeparator()
    }

    @objc private func searchChanged(_ sender: NSSearchField) {
        applyServerFilter()
        isUpdatingSelection = true
        tableView.reloadData()
        if let selectedServerID, let row = visibleServers.firstIndex(where: { $0.id == selectedServerID }) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
            tableView.deselectAll(nil)
        }
        isUpdatingSelection = false
        updateVisibleRowSelection()
        listEmptyLabel.isHidden = !visibleServers.isEmpty
        listEmptyLabel.stringValue = servers.isEmpty
            ? LT("MCP", "mcp.list.empty.short")
            : mcpSettingsText("mcp.search_no_results", zh: "没有匹配的服务器", en: "No matching servers")
        tableView.isHidden = visibleServers.isEmpty
    }

    private func applyServerFilter() {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            visibleServers = servers
            return
        }
        visibleServers = servers.filter { server in
            server.name.localizedCaseInsensitiveContains(query)
            || server.command.localizedCaseInsensitiveContains(query)
            || server.url.localizedCaseInsensitiveContains(query)
            || server.arguments.joined(separator: " ").localizedCaseInsensitiveContains(query)
        }
    }

    private func makeFieldLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 10.5, weight: .semibold)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func configureFormFields() {
        transportPopup.addItems(withTitles: [LT("MCP", "mcp.transport.stdio"),
                                             LT("MCP", "mcp.transport.http")])
        transportPopup.target = self
        transportPopup.action = #selector(transportChanged)

        commandField.placeholderString = LT("MCP", "mcp.form.command_placeholder")
        argsField.placeholderString = LT("MCP", "mcp.form.arguments_hint")
        urlField.placeholderString = "https://example.com/mcp"

        environmentTextView.string = ""
        enabledCheckbox.target = self
        enabledCheckbox.action = #selector(enabledCheckboxChanged)

        saveButton.title = mcpSettingsText("mcp.save_changes", zh: "保存更改", en: "Save")
        saveButton.target = self
        saveButton.action = #selector(saveClicked)
        saveButton.keyEquivalent = "\r"

        cancelButton.title = LT("MCP", "mcp.cancel")
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)

        connectButton.title = mcpSettingsText("mcp.reconnect", zh: "重新连接", en: "Reconnect")
        connectButton.target = self
        connectButton.action = #selector(connectClicked)

        disconnectButton.title = LT("MCP", "mcp.disconnect")
        disconnectButton.target = self
        disconnectButton.action = #selector(disconnectClicked)

        refreshToolsButton.title = LT("MCP", "mcp.refresh_tools")
        refreshToolsButton.target = self
        refreshToolsButton.action = #selector(refreshToolsClicked)
    }

    // MARK: - 服务器列表（NSTableViewDataSource / Delegate）

    func numberOfRows(in tableView: NSTableView) -> Int {
        visibleServers.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < visibleServers.count else { return nil }
        let identifier = MCPServerRowView.reuseID
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? MCPServerRowView)
            ?? MCPServerRowView(frame: .zero)
        let server = visibleServers[row]
        let connected = manager.isConnected(id: server.id)
        cell.configure(server: server,
                       row: row,
                       connected: connected,
                       selected: tableView.selectedRow == row,
                       target: self,
                       toggleAction: #selector(serverSwitchChanged(_:)))
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateVisibleRowSelection()
        guard !isUpdatingSelection else { return }
        let row = tableView.selectedRow
        guard row >= 0, row < visibleServers.count else {
            return
        }
        selectedServerID = visibleServers[row].id
        isCreating = false
        populateForm(with: visibleServers[row])
        updateControls()
    }

    private func updateVisibleRowSelection() {
        for row in 0..<visibleServers.count {
            (tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? MCPServerRowView)?
                .setRowSelected(row == tableView.selectedRow)
        }
    }

    /// 行内开关：直接启用并连接，或停用并断开；失败后恢复配置列表中的状态。
    @objc private func serverSwitchChanged(_ sender: NSSwitch) {
        guard !isBusy, visibleServers.indices.contains(sender.tag) else { return }
        let server = visibleServers[sender.tag]
        let enabled = sender.state == .on
        setBusy(true)
        workQueue.async { [weak self] in
            guard let self else { return }
            do {
                if enabled {
                    try self.manager.enable(id: server.id)
                    let tools = try? self.manager.refreshTools(id: server.id)
                    if let tools {
                        DispatchQueue.main.async { self.toolsByServerID[server.id] = tools }
                    }
                } else {
                    try self.manager.disable(id: server.id)
                }
                DispatchQueue.main.async {
                    if !enabled { self.toolsByServerID.removeValue(forKey: server.id) }
                    self.onConfigChanged?()
                    self.refreshServers(selecting: self.selectedServerID ?? server.id)
                }
            } catch {
                DispatchQueue.main.async {
                    self.setStatus(self.localizedMessage(for: error), kind: .error)
                    self.refreshServers(selecting: server.id)
                }
            }
            DispatchQueue.main.async { self.setBusy(false) }
        }
    }

    // MARK: - 数据加载

    /// 后台从 MCPManager 读取配置快照，回主线程刷新列表。
    private func refreshServers(selecting: UUID?) {
        workQueue.async { [weak self] in
            guard let self else { return }
            let loaded = (try? self.manager.loadServers()) ?? []
            DispatchQueue.main.async {
                self.servers = loaded
                self.applyServerFilter()
                let preferredID = selecting ?? self.selectedServerID ?? (self.isCreating ? nil : loaded.first?.id)
                let preferredServer = loaded.first(where: { $0.id == preferredID })
                if let preferredServer {
                    self.selectedServerID = preferredServer.id
                    self.isCreating = false
                } else if selecting != nil || self.selectedServerID != nil {
                    self.selectedServerID = nil
                }

                self.isUpdatingSelection = true
                self.tableView.reloadData()
                if let id = self.selectedServerID,
                   let row = self.visibleServers.firstIndex(where: { $0.id == id }) {
                    self.tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                } else {
                    self.tableView.deselectAll(nil)
                }
                self.isUpdatingSelection = false
                self.updateVisibleRowSelection()

                self.listEmptyLabel.isHidden = !self.visibleServers.isEmpty
                self.listEmptyLabel.stringValue = loaded.isEmpty
                    ? LT("MCP", "mcp.list.empty.short")
                    : mcpSettingsText("mcp.search_no_results", zh: "没有匹配的服务器", en: "No matching servers")
                self.tableView.isHidden = self.visibleServers.isEmpty

                if self.isCreating {
                    self.populateForm(with: nil)
                } else if let server = preferredServer {
                    self.populateForm(with: server)
                } else {
                    self.showEmptyDetail()
                }
                self.updateControls()
            }
        }
    }

    // MARK: - 表单填充与收集

    private func populateForm(with server: MCPServerConfig?) {
        emptyAddButton.isHidden = true
        if let server {
            formTitleLabel.stringValue = mcpSettingsText("mcp.section.startup", zh: "启动配置", en: "Startup configuration")
            nameField.stringValue = server.name
            transportPopup.selectItem(at: server.transport == .stdio ? 0 : 1)
            commandField.stringValue = server.command
            argsField.stringValue = server.arguments.joined(separator: " ")
            var environmentLines = server.environment
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
            for key in server.secretEnvironmentKeys.sorted() {
                environmentLines.append("\(key)=")
            }
            environmentTextView.string = environmentLines.joined(separator: "\n")
            urlField.stringValue = server.url
            populateAuthForm(with: server.auth)
            enabledCheckbox.state = server.enabled ? .on : .off
        } else {
            formTitleLabel.stringValue = mcpSettingsText("mcp.section.startup", zh: "启动配置", en: "Startup configuration")
            nameField.stringValue = ""
            transportPopup.selectItem(at: 0)
            commandField.stringValue = ""
            argsField.stringValue = ""
            environmentTextView.string = ""
            urlField.stringValue = ""
            populateAuthForm(with: MCPAuthConfiguration())
            enabledCheckbox.state = .on
        }
        detailScroll.isHidden = false
        detailHeaderView.isHidden = false
        footerView.isHidden = false
        detailEmptyLabel.isHidden = true
        updateTransportFieldVisibility()
        showTools(for: selectedServerID)
        updateDetailHeader()
    }

    private func populateAuthForm(with auth: MCPAuthConfiguration) {
        let modeIndex: Int
        switch auth.mode {
        case .none: modeIndex = 0
        case .bearer: modeIndex = 1
        case .customHeaders: modeIndex = 2
        case .oauth: modeIndex = 3
        }
        authModePopup.selectItem(at: modeIndex)
        bearerTokenField.stringValue = ""
        bearerTokenField.placeholderString = LT("MCP", "auth.secret.keep_placeholder")
        customHeadersTextView.string = auth.headers
            .sorted { $0.key.lowercased() < $1.key.lowercased() }
            .map { "\($0.key): \($0.value)" }
            .joined(separator: "\n")
        originalSecretHeaderNames = auth.secretHeaderNames
        secretHeadersTextView.string = auth.secretHeaderNames.sorted().map { "\($0): " }.joined(separator: "\n")
        oauthClientIDField.stringValue = auth.oauth.clientID ?? ""
        oauthClientSecretField.stringValue = ""
        oauthClientSecretField.placeholderString = LT("MCP", "auth.oauth.client_secret_placeholder")
        oauthAuthorizationField.stringValue = auth.oauth.authorizationEndpoint ?? ""
        oauthTokenField.stringValue = auth.oauth.tokenEndpoint ?? ""
        oauthRegistrationField.stringValue = auth.oauth.registrationEndpoint ?? ""
        oauthScopesField.stringValue = auth.oauth.scopes ?? ""
        updateAuthFieldVisibility()
    }

    private func showEmptyDetail() {
        detailScroll.isHidden = true
        detailHeaderView.isHidden = true
        footerView.isHidden = true
        enabledCheckbox.isHidden = true
        detailEmptyLabel.isHidden = false
        detailEmptyLabel.stringValue = mcpSettingsText(
            "mcp.empty.detail",
            zh: "还没有 MCP 服务器\n添加后，即可在 Agent 中调用其工具。",
            en: "No MCP servers yet\nAdd one to make its tools available to Agent."
        )
        emptyAddButton.isHidden = false
        detailTitleLabel.stringValue = LT("MCP", "mcp.title")
        detailMetaLabel.stringValue = ""
        detailIconView.configure(title: "MCP", key: "empty", symbol: "cube")
        setHeaderStatus("", connected: false, enabled: false)
    }

    private func updateDetailHeader() {
        let server = selectedServerID.flatMap { id in servers.first(where: { $0.id == id }) }
        let displayName = server?.name ?? nameField.stringValue
        let title = displayName.isEmpty
            ? (isCreating ? LT("MCP", "mcp.form.title.new") : LT("MCP", "mcp.title"))
            : displayName
        detailTitleLabel.stringValue = title

        let transport = transportPopup.indexOfSelectedItem == 0
            ? LT("MCP", "mcp.transport.stdio_short")
            : LT("MCP", "mcp.transport.http_short")
        let endpoint = transportPopup.indexOfSelectedItem == 0
            ? commandField.stringValue
            : urlField.stringValue
        let safeEndpoint = transportPopup.indexOfSelectedItem == 0
            ? endpoint : MCPSecretRedactor.displayURL(endpoint)
        detailMetaLabel.stringValue = safeEndpoint.isEmpty ? transport : "\(transport) · \(safeEndpoint)"
        detailIconView.configure(title: title,
                                 key: selectedServerID?.uuidString ?? UUID().uuidString,
                                 symbol: transportPopup.indexOfSelectedItem == 0 ? "terminal" : "network")

        guard let server else {
            setHeaderStatus(isCreating ? LT("MCP", "mcp.form.title.new") : "",
                            connected: false,
                            enabled: false)
            return
        }
        let connected = manager.isConnected(id: server.id)
        if !server.enabled {
            setHeaderStatus(LT("MCP", "mcp.status.disabled"), connected: false, enabled: false)
        } else if connected {
            setHeaderStatus(LT("MCP", "mcp.status.connected"), connected: true, enabled: true)
        } else {
            setHeaderStatus(LT("MCP", "mcp.status.disconnected"), connected: false, enabled: true)
        }
    }

    private func setHeaderStatus(_ text: String, connected: Bool, enabled: Bool) {
        headerStatusLabel.stringValue = text
        headerStatusLabel.isHidden = text.isEmpty
        headerStatusDot.isHidden = text.isEmpty
        let color: NSColor = !enabled ? .tertiaryLabelColor : (connected ? .systemGreen : .systemOrange)
        headerStatusLabel.textColor = color
        headerStatusDot.layer?.backgroundColor = color.cgColor
    }

    /// stdio 使用 command/args，HTTP 使用 URL；非当前 transport 的字段置灰。
    private func updateTransportFieldVisibility() {
        let isStdio = transportPopup.indexOfSelectedItem == 0
        commandBlock?.isHidden = !isStdio
        argsBlock?.isHidden = !isStdio
        environmentBlock?.isHidden = !isStdio
        urlBlock?.isHidden = isStdio
        commandField.isEnabled = isStdio && !isBusy
        argsField.isEnabled = isStdio && !isBusy
        urlField.isEnabled = !isStdio && !isBusy
        updateAuthFieldVisibility()
    }

    private func updateAuthFieldVisibility() {
        let isHTTP = transportPopup.indexOfSelectedItem != 0
        let mode = authModePopup.indexOfSelectedItem
        authModeBlock?.isHidden = !isHTTP
        bearerBlock?.isHidden = !isHTTP || mode != 1
        customHeadersBlock?.isHidden = !isHTTP || mode != 2
        secretHeadersBlock?.isHidden = !isHTTP || mode != 2
        let isOAuth = isHTTP && mode == 3
        oauthClientBlock?.isHidden = !isOAuth
        oauthEndpointsBlock?.isHidden = !isOAuth
        oauthScopesBlock?.isHidden = !isOAuth
        oauthActionsBlock?.isHidden = !isHTTP
        oauthAuthorizeButton.isHidden = !isOAuth
        // 非 OAuth 模式只保留“清除凭据”，不能留下一个空的红色按钮。
        clearCredentialsButton.isHidden = !isHTTP
    }

    @objc private func authModeChanged() {
        updateAuthFieldVisibility()
    }

    /// 从表单收集 MCPServerConfig（新增时生成新 id）。
    private func makeConfigFromForm() -> MCPServerConfig {
        let transport: MCPServerTransport = transportPopup.indexOfSelectedItem == 0 ? .stdio : .streamableHTTP
        let arguments = argsField.stringValue
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .map(String.init)
        var environment: [String: String] = [:]
        var secretEnvironmentKeys: [String] = []
        var environmentSecretValues: [String: String] = [:]
        for line in environmentTextView.string.components(separatedBy: CharacterSet.newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, let separator = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<separator]).trimmingCharacters(in: .whitespaces)
            let value = String(trimmed[trimmed.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            if MCPServerConfig.isLikelySecretEnvironmentKey(key) {
                secretEnvironmentKeys.append(key)
                if !value.isEmpty { environmentSecretValues[key] = value }
            } else {
                environment[key] = value
            }
        }
        let previous = selectedServerID.flatMap { id in servers.first(where: { $0.id == id }) }
        environmentValuesToPersist = environmentSecretValues
        let authMode: MCPAuthMode
        switch authModePopup.indexOfSelectedItem {
        case 1: authMode = .bearer
        case 2: authMode = .customHeaders
        case 3: authMode = .oauth
        default: authMode = .none
        }
        var headers: [String: String] = [:]
        for line in customHeadersTextView.string.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let separator = trimmed.firstIndex(of: ":") else { continue }
            let name = String(trimmed[..<separator]).trimmingCharacters(in: .whitespaces)
            let value = String(trimmed[trimmed.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            headers[name] = value
        }
        var secretNames: [String] = []
        for line in secretHeadersTextView.string.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            // 编辑时允许 "Name: new secret"；若只保留已保存名称和空冒号，则值留空表示不替换。
            let name: String
            if let separator = trimmed.firstIndex(of: ":") {
                name = String(trimmed[..<separator]).trimmingCharacters(in: .whitespaces)
            } else if let separator = trimmed.firstIndex(of: "=") {
                name = String(trimmed[..<separator]).trimmingCharacters(in: .whitespaces)
            } else {
                name = trimmed
            }
            if !name.isEmpty { secretNames.append(name) }
        }
        let oauth = MCPOAuthConfiguration(
            clientID: nilIfBlank(oauthClientIDField.stringValue),
            authorizationEndpoint: nilIfBlank(oauthAuthorizationField.stringValue),
            tokenEndpoint: nilIfBlank(oauthTokenField.stringValue),
            registrationEndpoint: nilIfBlank(oauthRegistrationField.stringValue),
            revocationEndpoint: previous?.auth.oauth.revocationEndpoint,
            issuer: previous?.auth.oauth.issuer,
            scopes: nilIfBlank(oauthScopesField.stringValue),
            resourceMetadataURL: previous?.auth.oauth.resourceMetadataURL,
            authorizationServerMetadataURL: previous?.auth.oauth.authorizationServerMetadataURL,
            redirectPort: previous?.auth.oauth.redirectPort,
            allowsDynamicRegistration: previous?.auth.oauth.allowsDynamicRegistration ?? true
        )
        let auth = MCPAuthConfiguration(mode: authMode,
                                        headers: headers,
                                        secretHeaderNames: secretNames,
                                        oauth: oauth)
        return MCPServerConfig(id: selectedServerID ?? UUID(),
                               name: nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                               transport: transport,
                               command: commandField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                               arguments: arguments,
                               environment: environment,
                               url: urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                               enabled: enabledCheckbox.state == .on,
                               toolPrefix: previous?.toolPrefix,
                               auth: auth,
                               secretEnvironmentKeys: secretEnvironmentKeys)
    }

    private func nilIfBlank(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 保存非 secret 配置后再处理 Keychain；空输入表示保留，勾选清除由独立按钮完成。
    private func persistEnteredSecrets(for config: MCPServerConfig) throws {
        for (key, value) in environmentValuesToPersist {
            try manager.authenticator.credentials.setEnvironmentValue(
                value, key: key, serverID: config.id)
        }
        if config.auth.mode == .bearer, !bearerTokenField.stringValue.isEmpty {
            try manager.setBearerToken(bearerTokenField.stringValue, for: config.id)
        }
        if !oauthClientSecretField.stringValue.isEmpty {
            try manager.authenticator.credentials.setOAuthClientSecret(
                oauthClientSecretField.stringValue, for: config.id)
        }
        for line in secretHeadersTextView.string.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty,
                  let separator = trimmed.firstIndex(of: ":") else { continue }
            let name = String(trimmed[..<separator]).trimmingCharacters(in: .whitespaces)
            let value = String(trimmed[trimmed.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, !value.isEmpty {
                try manager.setCustomHeaderSecret(value, name: name, serverID: config.id)
            }
        }
    }

    // MARK: - 动作

    @objc private func rescanClicked() {
        refreshServers(selecting: selectedServerID)
    }

    @objc private func addClicked() {
        guard !isBusy else { return }
        isCreating = true
        selectedServerID = nil
        isUpdatingSelection = true
        tableView.deselectAll(nil)
        isUpdatingSelection = false
        populateForm(with: nil)
        updateControls()
    }

    @objc private func deleteClicked() {
        guard !isBusy, let id = selectedServerID, let window = view.window else { return }
        guard let server = servers.first(where: { $0.id == id }) else { return }

        let alert = NSAlert()
        alert.messageText = LT("MCP", "mcp.confirm.delete_title")
        alert.informativeText = LT("MCP", "mcp.confirm.delete_message", server.name)
        alert.addButton(withTitle: LT("MCP", "mcp.confirm.delete_confirm"))
        alert.addButton(withTitle: LT("MCP", "mcp.confirm.delete_cancel"))
        alert.buttons.first?.hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.performDelete(id: id, name: server.name)
        }
    }

    private func performDelete(id: UUID, name: String) {
        setBusy(true)
        workQueue.async { [weak self] in
            guard let self else { return }
            do {
                var updated = try self.manager.loadServers()
                updated.removeAll { $0.id == id }
                try self.manager.save(updated)
                DispatchQueue.main.async {
                    self.toolsByServerID.removeValue(forKey: id)
                    self.selectedServerID = nil
                    self.setStatus(LT("MCP", "mcp.status.deleted_ok", name), kind: .success)
                    self.onConfigChanged?()
                    self.refreshServers(selecting: nil)
                }
            } catch {
                DispatchQueue.main.async {
                    self.setStatus(self.localizedMessage(for: error), kind: .error)
                }
            }
            DispatchQueue.main.async {
                self.setBusy(false)
            }
        }
    }

    @objc private func saveClicked() {
        performSave(thenAuthorize: false)
    }

    private func performSave(thenAuthorize: Bool) {
        guard !isBusy else { return }
        let config = makeConfigFromForm()
        setBusy(true)
        workQueue.async { [weak self] in
            guard let self else { return }
            do {
                var updated = try self.manager.loadServers()
                if let index = updated.firstIndex(where: { $0.id == config.id }) {
                    updated[index] = config
                } else {
                    updated.append(config)
                }
                try self.manager.save(updated)
                try self.persistEnteredSecrets(for: config)
                if thenAuthorize {
                    DispatchQueue.main.async {
                        self.setStatus(LT("MCP", "auth.oauth.waiting"), kind: .neutral)
                    }
                    let authorized = try self.manager.authorizeOAuth(id: config.id) { url in
                        DispatchQueue.main.async { NSWorkspace.shared.open(url) }
                    }
                    DispatchQueue.main.async {
                        if let index = self.servers.firstIndex(where: { $0.id == config.id }) {
                            self.servers[index].auth.oauth = authorized.auth.oauth
                        }
                        self.toolsByServerID.removeValue(forKey: config.id)
                        self.setStatus(LT("MCP", "auth.oauth.success"), kind: .success)
                        self.onConfigChanged?()
                        self.refreshServers(selecting: config.id)
                    }
                } else {
                    DispatchQueue.main.async {
                        self.isCreating = false
                        // 配置变更后连接已被 Manager 断开，缓存的工具列表一并失效。
                        self.toolsByServerID.removeValue(forKey: config.id)
                        self.setStatus(LT("MCP", "mcp.status.saved"), kind: .success)
                        self.onConfigChanged?()
                        self.refreshServers(selecting: config.id)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.setStatus(self.localizedMessage(for: error), kind: .error)
                }
            }
            DispatchQueue.main.async {
                self.setBusy(false)
            }
        }
    }

    @objc private func authorizeOAuthClicked() {
        guard selectedServerID != nil, !isCreating else {
            setStatus(LT("MCP", "auth.oauth.save_first"), kind: .neutral)
            return
        }
        performSave(thenAuthorize: true)
    }

    @objc private func clearCredentialsClicked() {
        guard !isBusy, let id = selectedServerID,
              let server = servers.first(where: { $0.id == id }), let window = view.window else {
            setStatus(LT("MCP", "mcp.error.select_server"), kind: .neutral)
            return
        }
        let alert = NSAlert()
        alert.messageText = LT("MCP", "auth.clear.confirm_title")
        alert.informativeText = LT("MCP", "auth.clear.confirm_message", server.name)
        alert.addButton(withTitle: LT("MCP", "auth.clear.confirm"))
        alert.addButton(withTitle: LT("MCP", "mcp.confirm.delete_cancel"))
        alert.buttons.first?.hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.performClearCredentials(id: id)
        }
    }

    private func performClearCredentials(id: UUID) {
        setBusy(true)
        workQueue.async { [weak self] in
            guard let self else { return }
            do {
                try self.manager.clearAuthorization(id: id)
                DispatchQueue.main.async {
                    self.bearerTokenField.stringValue = ""
                    self.oauthClientSecretField.stringValue = ""
                    self.environmentValuesToPersist.removeAll()
                    for textView in [self.secretHeadersTextView] { textView.string = "" }
                    self.toolsByServerID.removeValue(forKey: id)
                    self.setStatus(LT("MCP", "auth.clear.success"), kind: .success)
                    self.refreshServers(selecting: id)
                }
            } catch {
                DispatchQueue.main.async {
                    self.setStatus(self.localizedMessage(for: error), kind: .error)
                }
            }
            DispatchQueue.main.async { self.setBusy(false) }
        }
    }

    @objc private func cancelClicked() {
        guard !isBusy else { return }
        if let id = selectedServerID, let server = servers.first(where: { $0.id == id }) {
            populateForm(with: server)
        } else if let first = servers.first {
            isCreating = false
            refreshServers(selecting: first.id)
        } else {
            isCreating = false
            selectedServerID = nil
            showEmptyDetail()
            updateControls()
        }
    }

    @objc private func transportChanged() {
        updateTransportFieldVisibility()
        updateDetailHeader()
    }

    @objc private func enabledCheckboxChanged() {
        updateControls()
        updateDetailHeader()
    }

    /// 连接并拉取工具列表（阻塞调用，后台队列执行）。
    @objc private func connectClicked() {
        performConnect(id: selectedServerID)
    }

    private func performConnect(id: UUID?) {
        guard !isBusy, let id else {
            if id == nil { setStatus(LT("MCP", "mcp.error.select_server"), kind: .neutral) }
            return
        }
        setBusy(true)
        workQueue.async { [weak self] in
            guard let self else { return }
            do {
                try self.manager.connect(id: id)
                let tools = try self.manager.refreshTools(id: id)
                DispatchQueue.main.async {
                    self.toolsByServerID[id] = tools
                    let name = self.servers.first { $0.id == id }?.name ?? ""
                    self.setStatus(LT("MCP", "mcp.status.connected_ok", name)
                                   + " " + LT("MCP", "mcp.status.tools_refreshed", tools.count),
                                   kind: .success)
                    self.refreshServers(selecting: id)
                }
            } catch {
                DispatchQueue.main.async {
                    self.setStatus(self.localizedMessage(for: error), kind: .error)
                    self.refreshServers(selecting: id)
                }
            }
            DispatchQueue.main.async {
                self.setBusy(false)
            }
        }
    }

    /// 断开指定 server（阻塞调用，后台队列执行）。
    @objc private func disconnectClicked() {
        guard !isBusy, let id = selectedServerID else {
            setStatus(LT("MCP", "mcp.error.select_server"), kind: .neutral)
            return
        }
        setBusy(true)
        workQueue.async { [weak self] in
            guard let self else { return }
            self.manager.disconnect(id: id)
            DispatchQueue.main.async {
                let name = self.servers.first { $0.id == id }?.name ?? ""
                self.toolsByServerID.removeValue(forKey: id)
                self.setStatus(LT("MCP", "mcp.status.disconnected_ok", name), kind: .neutral)
                self.refreshServers(selecting: id)
                self.setBusy(false)
            }
        }
    }

    /// 刷新工具列表（未连接会先连接；阻塞调用，后台队列执行）。
    @objc private func refreshToolsClicked() {
        guard !isBusy, let id = selectedServerID else {
            setStatus(LT("MCP", "mcp.error.select_server"), kind: .neutral)
            return
        }
        setBusy(true)
        workQueue.async { [weak self] in
            guard let self else { return }
            do {
                let tools = try self.manager.refreshTools(id: id)
                DispatchQueue.main.async {
                    self.toolsByServerID[id] = tools
                    self.setStatus(LT("MCP", "mcp.status.tools_refreshed", tools.count), kind: .success)
                    self.showTools(for: id)
                    self.refreshServers(selecting: id)
                }
            } catch {
                DispatchQueue.main.async {
                    self.setStatus(self.localizedMessage(for: error), kind: .error)
                }
            }
            DispatchQueue.main.async {
                self.setBusy(false)
            }
        }
    }

    // MARK: - 工具展示与控件状态

    private func showTools(for id: UUID?) {
        let count = id.flatMap { toolsByServerID[$0]?.count } ?? 0
        toolsSection.label.stringValue = count > 0
            ? mcpSettingsText("mcp.tools.available_count", zh: "可用工具 · \(count)", en: "Available tools · \(count)")
            : LT("MCP", "mcp.tools.header")
        guard let id, let tools = toolsByServerID[id], !tools.isEmpty else {
            toolsTextView.string = LT("MCP", "mcp.tools.empty")
            return
        }
        var lines = [LT("MCP", "mcp.tools.count", tools.count)]
        for tool in tools {
            let description = (tool.description ?? "")
                .components(separatedBy: "\n").first ?? ""
            lines.append("• " + tool.name + (description.isEmpty ? "" : " — " + description))
        }
        toolsTextView.string = lines.joined(separator: "\n")
    }

    private func setBusy(_ busy: Bool) {
        isBusy = busy
        updateControls()
    }

    private func updateControls() {
        let hasSelection = selectedServerID != nil && !isCreating
        addButton.isEnabled = !isBusy
        deleteButton.isEnabled = !isBusy && hasSelection
        saveButton.isEnabled = !isBusy && (hasSelection || isCreating)
        cancelButton.isEnabled = !isBusy && (hasSelection || isCreating)
        connectButton.isEnabled = !isBusy && hasSelection
        disconnectButton.isEnabled = !isBusy && hasSelection
        refreshToolsButton.isEnabled = !isBusy && hasSelection
        let formEditable = !isBusy && (hasSelection || isCreating)
        nameField.isEnabled = formEditable
        transportPopup.isEnabled = formEditable
        commandField.isEnabled = formEditable
        argsField.isEnabled = formEditable
        urlField.isEnabled = formEditable
        authModePopup.isEnabled = formEditable
        bearerTokenField.isEnabled = formEditable
        customHeadersTextView.isEditable = formEditable
        secretHeadersTextView.isEditable = formEditable
        oauthClientIDField.isEnabled = formEditable
        oauthClientSecretField.isEnabled = formEditable
        oauthAuthorizationField.isEnabled = formEditable
        oauthTokenField.isEnabled = formEditable
        oauthRegistrationField.isEnabled = formEditable
        oauthScopesField.isEnabled = formEditable
        oauthAuthorizeButton.isEnabled = formEditable && hasSelection
        clearCredentialsButton.isEnabled = !isBusy && hasSelection
        environmentTextView.isEditable = formEditable
        enabledCheckbox.isEnabled = formEditable
        enabledCheckbox.isHidden = !formEditable || (!isCreating && servers.isEmpty)
        updateTransportFieldVisibility()
        updateDetailHeader()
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
    /// 把任意错误转成可展示文本：MCPError 等 LocalizedError 用本地化描述，
    /// 其余用调试描述兜底（不包含服务器响应正文）。
    private func localizedMessage(for error: Error) -> String {
        MCPSecretRedactor.redact((error as? LocalizedError)?.errorDescription ?? String(describing: error))
    }
}

/// MCP 服务行：渐变首字符 + 名称/传输徽章 + 命令或 URL 副行 + 状态点/开关。
private final class MCPServerRowView: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("MCPServerRowView")

    private let rowBackground = SettingsRowBackground()
    private let iconView = SettingsGradientIcon(size: 30)
    private let nameLabel = NSTextField(labelWithString: "")
    private let transportBadge = SettingsBadge(text: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let statusDot = SettingsStatusDot(state: .disabled)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseID

        nameLabel.font = Typography.emphasized(.semibold)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.font = Typography.caption()
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let metaRow = NSStackView(views: [transportBadge, detailLabel])
        metaRow.orientation = .horizontal
        metaRow.alignment = .centerY
        metaRow.spacing = 7
        metaRow.translatesAutoresizingMaskIntoConstraints = false
        let textStack = NSStackView(views: [nameLabel, metaRow])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 3
        textStack.translatesAutoresizingMaskIntoConstraints = false

        rowBackground.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rowBackground)
        addSubview(iconView)
        addSubview(textStack)
        addSubview(statusDot)

        NSLayoutConstraint.activate([
            rowBackground.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            rowBackground.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            rowBackground.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            rowBackground.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),

            iconView.leadingAnchor.constraint(equalTo: rowBackground.leadingAnchor, constant: 10),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: statusDot.leadingAnchor, constant: -8),
            nameLabel.leadingAnchor.constraint(equalTo: textStack.leadingAnchor),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: textStack.trailingAnchor),
            metaRow.leadingAnchor.constraint(equalTo: textStack.leadingAnchor),
            metaRow.trailingAnchor.constraint(lessThanOrEqualTo: textStack.trailingAnchor),

            statusDot.trailingAnchor.constraint(equalTo: rowBackground.trailingAnchor, constant: -14),
            statusDot.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(server: MCPServerConfig,
                   row: Int,
                   connected: Bool,
                   selected: Bool,
                   target: AnyObject,
                   toggleAction: Selector) {
        nameLabel.stringValue = server.name
        transportBadge.stringValue = server.transport == .stdio
            ? LT("MCP", "mcp.transport.stdio_short")
            : LT("MCP", "mcp.transport.http_short")
        transportBadge.apply(tone: server.transport == .stdio ? .accent : .neutral)
        let subtitle = server.transport == .stdio
            ? ([server.command] + server.arguments).joined(separator: " ")
            : MCPSecretRedactor.displayURL(server.url)
        detailLabel.stringValue = subtitle.isEmpty ? LT("MCP", "mcp.list.empty") : subtitle
        iconView.configure(title: server.name, key: server.id.uuidString,
                           symbol: server.transport == .stdio ? "terminal" : "network")
        rowBackground.isRowSelected = selected
        statusDot.update(state: !server.enabled ? .disabled : (connected ? .connected : .warning))
        statusDot.toolTip = !server.enabled
            ? LT("MCP", "mcp.status.disabled")
            : (connected ? LT("MCP", "mcp.status.connected") : LT("MCP", "mcp.status.disconnected"))
        _ = row
        _ = target
        _ = toggleAction
    }

    func setRowSelected(_ selected: Bool) {
        rowBackground.isRowSelected = selected
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        rowBackground.isRowSelected = false
    }
}

/// flipped 滚动文档视图：原点在左上，内容自上而下排列。
private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}


/// 仅修改控制器文件时，为新增视觉文案提供strings同步前的双语兜底。
private func mcpSettingsText(_ key: String, zh: String, en: String) -> String {
    let value = LT("MCP", key)
    guard value == key else { return value }
    let language = Bundle.main.preferredLocalizations.first ?? Locale.preferredLanguages.first ?? "en"
    return language.hasPrefix("zh") ? zh : en
}
