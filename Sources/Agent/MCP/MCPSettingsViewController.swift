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
    private var toolsByServerID: [UUID: [MCPTool]] = [:]
    private var selectedServerID: UUID?
    private var isCreating = false
    private var isUpdatingSelection = false
    private var isBusy = false

    // MARK: - 视图

    private let pageHeader = SettingsPageHeader(icon: "puzzlepiece.extension", title: "", subtitle: "")
    /// 服务器列表卡片
    private let listCard = SettingsCard(insets: NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6))
    /// 服务配置表单卡片
    private let formCard = SettingsCard()
    /// 工具列表卡片
    private let toolsCard = SettingsCard()
    private let tableView = NSTableView()
    private let addButton = NSButton(title: "", target: nil, action: nil)
    private let deleteButton = NSButton(title: "", target: nil, action: nil)
    private let listEmptyLabel = NSTextField(wrappingLabelWithString: "")
    private var listHeightConstraint: NSLayoutConstraint?

    private let formTitleLabel = NSTextField(labelWithString: "")
    private let nameField = NSTextField()
    private let transportPopup = NSPopUpButton()
    private let commandField = NSTextField()
    private let argsField = NSTextField()
    private let environmentScroll = NSScrollView()
    private let environmentTextView = NSTextView(frame: .zero)
    private let environmentHintLabel = NSTextField(wrappingLabelWithString: "")
    private let urlField = NSTextField()
    private let urlHintLabel = NSTextField(wrappingLabelWithString: "")
    private let enabledCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)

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
        view = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildInterface()
        refreshServers(selecting: nil)
    }

    // MARK: - 界面构建

    private func buildInterface() {
        pageHeader.setAndRender(icon: "puzzlepiece.extension",
                                title: LT("MCP", "mcp.title"),
                                subtitle: LT("MCP", "mcp.subtitle"))

        // 服务器列表（顶部横排占满宽度）
        tableView.style = .plain
        tableView.selectionHighlightStyle = .none
        tableView.headerView = nil
        tableView.rowHeight = 62
        tableView.intercellSpacing = NSSize(width: 0, height: 4)
        tableView.allowsEmptySelection = true
        tableView.backgroundColor = .clear
        tableView.dataSource = self
        tableView.delegate = self
        tableView.setAccessibilityLabel(LT("MCP", "mcp.title"))
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("server"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        let listScroll = NSScrollView()
        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.borderType = .noBorder
        listScroll.documentView = tableView
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        listCard.addSubview(listScroll)

        listEmptyLabel.stringValue = LT("MCP", "mcp.list.empty")
        listEmptyLabel.font = Typography.body()
        listEmptyLabel.textColor = .secondaryLabelColor
        listEmptyLabel.alignment = .center
        listEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        listCard.addSubview(listEmptyLabel)

        addButton.title = LT("MCP", "mcp.add")
        addButton.target = self
        addButton.action = #selector(addClicked)
        addButton.applyPrimaryStyle()

        deleteButton.title = LT("MCP", "mcp.delete")
        deleteButton.target = self
        deleteButton.action = #selector(deleteClicked)
        deleteButton.applyDangerStyle()

        let listButtons = NSStackView(views: [deleteButton, addButton])
        listButtons.orientation = .horizontal
        listButtons.spacing = Spacing.s
        listButtons.translatesAutoresizingMaskIntoConstraints = false
        pageHeader.addTrailingView(listButtons)

        // 表单字段（标签在上、控件在下，占满整行）
        let fieldsStack = NSStackView(views: formViews)
        fieldsStack.orientation = .vertical
        fieldsStack.alignment = .leading
        fieldsStack.spacing = 6
        fieldsStack.translatesAutoresizingMaskIntoConstraints = false
        formCard.addSubview(fieldsStack)

        let formButtons = NSStackView(views: [saveButton, cancelButton])
        formButtons.orientation = .horizontal
        formButtons.spacing = Spacing.s
        formButtons.translatesAutoresizingMaskIntoConstraints = false
        formCard.addSubview(formButtons)

        let connectionButtons = NSStackView(views: [connectButton, disconnectButton, refreshToolsButton])
        connectionButtons.orientation = .horizontal
        connectionButtons.spacing = Spacing.s
        connectionButtons.translatesAutoresizingMaskIntoConstraints = false
        formCard.addSubview(connectionButtons)

        saveButton.applyPrimaryStyle()
        cancelButton.applySubtleStyle()
        connectButton.applySubtleStyle()
        disconnectButton.applySubtleStyle()
        refreshToolsButton.applySubtleStyle()

        statusLabel.font = Typography.body()
        statusLabel.textColor = .secondaryLabelColor

        let toolsSection = SettingsSectionLabel(title: LT("MCP", "mcp.tools.header"))
        toolsSection.translatesAutoresizingMaskIntoConstraints = false
        toolsCard.addSubview(toolsSection)

        toolsTextView.isEditable = false
        toolsTextView.isRichText = false
        toolsTextView.font = Typography.caption()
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
        toolsCard.addSubview(toolsScroll)

        let contentStack = NSStackView(views: [
            pageHeader, listCard, formCard, statusLabel, toolsCard
        ])
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = Spacing.m
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.setCustomSpacing(Spacing.l, after: pageHeader)

        // 整页滚动：内容超出设置宿主高度时垂直滚动，不再横向溢出。
        let pageScroll = NSScrollView()
        pageScroll.drawsBackground = false
        pageScroll.hasVerticalScroller = true
        pageScroll.autohidesScrollers = true
        pageScroll.borderType = .noBorder
        pageScroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pageScroll)
        let document = FlippedDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(contentStack)
        pageScroll.documentView = document

        let margin: CGFloat = 20
        let cardInset = formCard.insets
        listHeightConstraint = listCard.heightAnchor.constraint(equalToConstant: 196)
        NSLayoutConstraint.activate([
            pageScroll.topAnchor.constraint(equalTo: view.topAnchor),
            pageScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pageScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pageScroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 18),
            contentStack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: margin),
            contentStack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -margin),
            contentStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -margin),
            // 宽度锚到 scrollView 自身（离屏布局时 clipView 宽度可能尚未确定）。
            document.leadingAnchor.constraint(equalTo: pageScroll.contentView.leadingAnchor),
            document.topAnchor.constraint(equalTo: pageScroll.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: pageScroll.widthAnchor),

            pageHeader.leadingAnchor.constraint(equalTo: contentStack.leadingAnchor),
            pageHeader.trailingAnchor.constraint(equalTo: contentStack.trailingAnchor),

            listCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            listHeightConstraint!,
            listScroll.topAnchor.constraint(equalTo: listCard.topAnchor, constant: 6),
            listScroll.bottomAnchor.constraint(equalTo: listCard.bottomAnchor, constant: -6),
            listScroll.leadingAnchor.constraint(equalTo: listCard.leadingAnchor, constant: 6),
            listScroll.trailingAnchor.constraint(equalTo: listCard.trailingAnchor, constant: -6),
            listEmptyLabel.centerXAnchor.constraint(equalTo: listCard.centerXAnchor),
            listEmptyLabel.centerYAnchor.constraint(equalTo: listCard.centerYAnchor),
            listEmptyLabel.widthAnchor.constraint(lessThanOrEqualTo: listCard.widthAnchor, constant: -32),

            formCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            fieldsStack.topAnchor.constraint(equalTo: formCard.topAnchor, constant: cardInset.top),
            fieldsStack.leadingAnchor.constraint(equalTo: formCard.leadingAnchor, constant: cardInset.left),
            fieldsStack.trailingAnchor.constraint(equalTo: formCard.trailingAnchor, constant: -cardInset.right),
            formButtons.topAnchor.constraint(equalTo: fieldsStack.bottomAnchor, constant: Spacing.l),
            formButtons.leadingAnchor.constraint(equalTo: formCard.leadingAnchor, constant: cardInset.left),
            formButtons.trailingAnchor.constraint(equalTo: formCard.trailingAnchor, constant: -cardInset.right),
            connectionButtons.topAnchor.constraint(equalTo: formButtons.bottomAnchor, constant: Spacing.s),
            connectionButtons.leadingAnchor.constraint(equalTo: formCard.leadingAnchor, constant: cardInset.left),
            connectionButtons.trailingAnchor.constraint(equalTo: formCard.trailingAnchor, constant: -cardInset.right),
            statusLabel.widthAnchor.constraint(equalTo: contentStack.widthAnchor),

            toolsCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            toolsSection.topAnchor.constraint(equalTo: toolsCard.topAnchor, constant: cardInset.top),
            toolsSection.leadingAnchor.constraint(equalTo: toolsCard.leadingAnchor, constant: cardInset.left),
            toolsSection.trailingAnchor.constraint(lessThanOrEqualTo: toolsCard.trailingAnchor, constant: -cardInset.right),
            toolsScroll.topAnchor.constraint(equalTo: toolsSection.bottomAnchor, constant: Spacing.s),
            toolsScroll.leadingAnchor.constraint(equalTo: toolsCard.leadingAnchor, constant: cardInset.left),
            toolsScroll.trailingAnchor.constraint(equalTo: toolsCard.trailingAnchor, constant: -cardInset.right),
            toolsScroll.bottomAnchor.constraint(equalTo: toolsCard.bottomAnchor, constant: -cardInset.bottom),
            toolsScroll.heightAnchor.constraint(equalToConstant: 130)
        ])

        // 字段、提示与输入控件统一占满整行。
        for arranged in fieldsStack.arrangedSubviews {
            arranged.leadingAnchor.constraint(equalTo: fieldsStack.leadingAnchor).isActive = true
            arranged.trailingAnchor.constraint(equalTo: fieldsStack.trailingAnchor).isActive = true
        }

        configureFormFields()
        setStatus("", kind: .neutral)
    }

    /// 每个字段的标题、占位符与固定宽度（宽字段由所属 stack 拉伸，窄字段按内容）。
    private var formViews: [NSView] {
        [formTitleLabel,
         makeFieldLabel(LT("MCP", "mcp.form.name")), nameField,
         makeFieldLabel(LT("MCP", "mcp.form.transport")), transportPopup,
         makeFieldLabel(LT("MCP", "mcp.form.command")), commandField,
         makeFieldLabel(LT("MCP", "mcp.form.arguments")), argsField,
         makeFieldLabel(LT("MCP", "mcp.form.environment")), environmentScroll, environmentHintLabel,
         makeFieldLabel(LT("MCP", "mcp.form.url")), urlField, urlHintLabel,
         enabledCheckbox]
    }

    private func makeFieldLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = Typography.caption(.bold)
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

        // 单列布局下控件随 stack 占满整行，无需固定最小宽度。
        for field: NSView in [nameField, transportPopup, commandField, argsField, urlField] {
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }

        environmentTextView.isEditable = true
        environmentTextView.isRichText = false
        environmentTextView.font = .monospacedSystemFont(ofSize: Typography.caption, weight: .regular)
        environmentTextView.autoresizingMask = [.width]
        environmentTextView.isVerticallyResizable = true
        environmentTextView.isHorizontallyResizable = false
        environmentTextView.textContainer?.widthTracksTextView = true
        environmentTextView.string = ""
        environmentScroll.hasVerticalScroller = true
        environmentScroll.borderType = .bezelBorder
        environmentScroll.documentView = environmentTextView
        environmentScroll.heightAnchor.constraint(equalToConstant: 76).isActive = true

        environmentHintLabel.stringValue = LT("MCP", "mcp.form.environment_hint")
        environmentHintLabel.font = Typography.mini()
        environmentHintLabel.textColor = .tertiaryLabelColor

        urlHintLabel.stringValue = LT("MCP", "mcp.form.url_hint")
        urlHintLabel.font = Typography.mini()
        urlHintLabel.textColor = .tertiaryLabelColor

        enabledCheckbox.title = LT("MCP", "mcp.form.enabled")
        enabledCheckbox.target = self
        enabledCheckbox.action = #selector(enabledCheckboxChanged)

        saveButton.bezelStyle = .rounded
        saveButton.title = LT("MCP", "mcp.save")
        saveButton.target = self
        saveButton.action = #selector(saveClicked)
        saveButton.keyEquivalent = "\r"

        cancelButton.bezelStyle = .rounded
        cancelButton.title = LT("MCP", "mcp.cancel")
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)

        connectButton.bezelStyle = .rounded
        connectButton.title = LT("MCP", "mcp.connect")
        connectButton.target = self
        connectButton.action = #selector(connectClicked)

        disconnectButton.bezelStyle = .rounded
        disconnectButton.title = LT("MCP", "mcp.disconnect")
        disconnectButton.target = self
        disconnectButton.action = #selector(disconnectClicked)

        refreshToolsButton.bezelStyle = .rounded
        refreshToolsButton.title = LT("MCP", "mcp.refresh_tools")
        refreshToolsButton.target = self
        refreshToolsButton.action = #selector(refreshToolsClicked)
    }

    // MARK: - 服务器列表（NSTableViewDataSource / Delegate）

    func numberOfRows(in tableView: NSTableView) -> Int {
        servers.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < servers.count else { return nil }
        let identifier = MCPServerRowView.reuseID
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? MCPServerRowView)
            ?? MCPServerRowView(frame: .zero)
        let server = servers[row]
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
        guard row >= 0, row < servers.count else {
            selectedServerID = nil
            return
        }
        selectedServerID = servers[row].id
        isCreating = false
        populateForm(with: servers[row])
        updateControls()
    }

    private func updateVisibleRowSelection() {
        for row in 0..<servers.count {
            (tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? MCPServerRowView)?
                .setRowSelected(row == tableView.selectedRow)
        }
    }

    /// 行内开关：直接启用并连接，或停用并断开；失败后恢复配置列表中的状态。
    @objc private func serverSwitchChanged(_ sender: NSSwitch) {
        guard !isBusy, servers.indices.contains(sender.tag) else { return }
        let server = servers[sender.tag]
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
                self.listHeightConstraint?.constant = min(196, max(82, CGFloat(loaded.count) * 66 + 12))
                self.isUpdatingSelection = true
                self.tableView.reloadData()
                if let id = selecting ?? self.selectedServerID,
                   let row = loaded.firstIndex(where: { $0.id == id }) {
                    self.tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                    self.selectedServerID = id
                } else {
                    self.tableView.deselectAll(nil)
                    self.selectedServerID = nil
                }
                self.isUpdatingSelection = false
                self.listEmptyLabel.isHidden = !loaded.isEmpty
                self.tableView.isHidden = loaded.isEmpty
                if let id = self.selectedServerID, let server = loaded.first(where: { $0.id == id }) {
                    self.populateForm(with: server)
                } else if self.isCreating {
                    self.populateForm(with: nil)
                }
                self.updateControls()
            }
        }
    }

    // MARK: - 表单填充与收集

    private func populateForm(with server: MCPServerConfig?) {
        if let server {
            formTitleLabel.stringValue = LT("MCP", "mcp.form.title.edit", server.name)
            nameField.stringValue = server.name
            transportPopup.selectItem(at: server.transport == .stdio ? 0 : 1)
            commandField.stringValue = server.command
            argsField.stringValue = server.arguments.joined(separator: " ")
            environmentTextView.string = server.environment
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: "\n")
            urlField.stringValue = server.url
            enabledCheckbox.state = server.enabled ? .on : .off
        } else {
            formTitleLabel.stringValue = LT("MCP", "mcp.form.title.new")
            nameField.stringValue = ""
            transportPopup.selectItem(at: 0)
            commandField.stringValue = ""
            argsField.stringValue = ""
            environmentTextView.string = ""
            urlField.stringValue = ""
            enabledCheckbox.state = .on
        }
        updateTransportFieldVisibility()
        showTools(for: selectedServerID)
    }

    /// stdio 使用 command/args，HTTP 使用 URL；非当前 transport 的字段置灰。
    private func updateTransportFieldVisibility() {
        let isStdio = transportPopup.indexOfSelectedItem == 0
        commandField.isEnabled = isStdio && !isBusy
        argsField.isEnabled = isStdio && !isBusy
        urlField.isEnabled = !isStdio && !isBusy
        urlHintLabel.isHidden = false
    }

    /// 从表单收集 MCPServerConfig（新增时生成新 id）。
    private func makeConfigFromForm() -> MCPServerConfig {
        let transport: MCPServerTransport = transportPopup.indexOfSelectedItem == 0 ? .stdio : .streamableHTTP
        let arguments = argsField.stringValue
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .map(String.init)
        var environment: [String: String] = [:]
        for line in environmentTextView.string.components(separatedBy: CharacterSet.newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, let separator = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<separator]).trimmingCharacters(in: .whitespaces)
            let value = String(trimmed[trimmed.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            environment[key] = value
        }
        return MCPServerConfig(id: selectedServerID ?? UUID(),
                               name: nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                               transport: transport,
                               command: commandField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                               arguments: arguments,
                               environment: environment,
                               url: urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                               enabled: enabledCheckbox.state == .on)
    }

    // MARK: - 动作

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
                DispatchQueue.main.async {
                    self.isCreating = false
                    // 配置变更后连接已被 Manager 断开，缓存的工具列表一并失效。
                    self.toolsByServerID.removeValue(forKey: config.id)
                    self.setStatus(LT("MCP", "mcp.status.saved"), kind: .success)
                    self.onConfigChanged?()
                    self.refreshServers(selecting: config.id)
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

    @objc private func cancelClicked() {
        guard !isBusy else { return }
        if let id = selectedServerID, let server = servers.first(where: { $0.id == id }) {
            populateForm(with: server)
        } else if let first = servers.first {
            isCreating = false
            refreshServers(selecting: first.id)
        } else {
            isCreating = false
            populateForm(with: nil)
        }
    }

    @objc private func transportChanged() {
        updateTransportFieldVisibility()
    }

    @objc private func enabledCheckboxChanged() {
        updateControls()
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
        saveButton.isEnabled = !isBusy
        cancelButton.isEnabled = !isBusy
        connectButton.isEnabled = !isBusy && hasSelection
        disconnectButton.isEnabled = !isBusy && hasSelection
        refreshToolsButton.isEnabled = !isBusy && hasSelection
        let formEditable = !isBusy
        nameField.isEnabled = formEditable
        transportPopup.isEnabled = formEditable
        commandField.isEnabled = formEditable
        argsField.isEnabled = formEditable
        urlField.isEnabled = formEditable
        environmentTextView.isEditable = formEditable
        enabledCheckbox.isEnabled = formEditable
        updateTransportFieldVisibility()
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
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}

/// MCP 服务行：渐变首字符 + 名称/传输徽章 + 命令或 URL 副行 + 状态点/开关。
private final class MCPServerRowView: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("MCPServerRowView")

    private let rowBackground = SettingsRowBackground()
    private let iconView = SettingsGradientIcon(size: 34)
    private let nameLabel = NSTextField(labelWithString: "")
    private let transportBadge = SettingsBadge(text: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let statusDot = SettingsStatusDot(state: .disabled)
    private let toggle = NSSwitch()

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
        toggle.translatesAutoresizingMaskIntoConstraints = false
        toggle.controlSize = .small

        let titleRow = NSStackView(views: [nameLabel, transportBadge])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 7
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        let textStack = NSStackView(views: [titleRow, detailLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 3
        textStack.translatesAutoresizingMaskIntoConstraints = false

        rowBackground.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rowBackground)
        addSubview(iconView)
        addSubview(textStack)
        addSubview(statusDot)
        addSubview(toggle)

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
            titleRow.leadingAnchor.constraint(equalTo: textStack.leadingAnchor),
            titleRow.trailingAnchor.constraint(equalTo: textStack.trailingAnchor),
            detailLabel.leadingAnchor.constraint(equalTo: textStack.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: textStack.trailingAnchor),

            toggle.trailingAnchor.constraint(equalTo: rowBackground.trailingAnchor, constant: -10),
            toggle.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusDot.trailingAnchor.constraint(equalTo: toggle.leadingAnchor, constant: -10),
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
            : server.url
        detailLabel.stringValue = subtitle.isEmpty ? LT("MCP", "mcp.list.empty") : subtitle
        iconView.configure(title: server.name, key: server.id.uuidString,
                           symbol: server.transport == .stdio ? "terminal" : "network")
        rowBackground.isRowSelected = selected
        statusDot.update(state: !server.enabled ? .disabled : (connected ? .connected : .warning))
        statusDot.toolTip = !server.enabled
            ? LT("MCP", "mcp.status.disabled")
            : (connected ? LT("MCP", "mcp.status.connected") : LT("MCP", "mcp.status.disconnected"))
        toggle.state = server.enabled ? .on : .off
        toggle.tag = row
        toggle.target = target
        toggle.action = toggleAction
        toggle.isEnabled = true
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
