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

    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(wrappingLabelWithString: "")
    private let tableView = NSTableView()
    private let addButton = NSButton(title: "", target: nil, action: nil)
    private let deleteButton = NSButton(title: "", target: nil, action: nil)
    private let listEmptyLabel = NSTextField(wrappingLabelWithString: "")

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
    private let toolsHeaderLabel = NSTextField(labelWithString: "")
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
        view = NSView(frame: NSRect(x: 0, y: 0, width: 720, height: 540))
        preferredContentSize = NSSize(width: 720, height: 540)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildInterface()
        refreshServers(selecting: nil)
    }

    // MARK: - 界面构建

    private func buildInterface() {
        titleLabel.stringValue = LT("MCP", "mcp.title")
        titleLabel.font = .boldSystemFont(ofSize: 20)

        subtitleLabel.stringValue = LT("MCP", "mcp.subtitle")
        subtitleLabel.font = .systemFont(ofSize: 12)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let headerStack = NSStackView(views: [titleLabel, subtitleLabel])
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 4
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerStack)

        // 左侧：服务器列表
        let listPane = NSView()
        listPane.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(listPane)

        tableView.style = .inset
        tableView.headerView = nil
        tableView.rowHeight = 44
        tableView.allowsEmptySelection = true
        tableView.backgroundColor = .clear
        tableView.dataSource = self
        tableView.delegate = self
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("server"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        let listScroll = NSScrollView()
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.borderType = .noBorder
        listScroll.documentView = tableView
        listPane.addSubview(listScroll)

        addButton.bezelStyle = .texturedRounded
        addButton.title = LT("MCP", "mcp.add")
        addButton.target = self
        addButton.action = #selector(addClicked)
        addButton.translatesAutoresizingMaskIntoConstraints = false
        listPane.addSubview(addButton)

        deleteButton.bezelStyle = .texturedRounded
        deleteButton.title = LT("MCP", "mcp.delete")
        deleteButton.target = self
        deleteButton.action = #selector(deleteClicked)
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        listPane.addSubview(deleteButton)

        listEmptyLabel.stringValue = LT("MCP", "mcp.list.empty")
        listEmptyLabel.font = .systemFont(ofSize: 12)
        listEmptyLabel.textColor = .secondaryLabelColor
        listEmptyLabel.alignment = .center
        listEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        listPane.addSubview(listEmptyLabel)

        NSLayoutConstraint.activate([
            listScroll.topAnchor.constraint(equalTo: listPane.topAnchor),
            listScroll.leadingAnchor.constraint(equalTo: listPane.leadingAnchor),
            listScroll.trailingAnchor.constraint(equalTo: listPane.trailingAnchor),
            listScroll.bottomAnchor.constraint(equalTo: addButton.topAnchor, constant: -Spacing.s),
            addButton.leadingAnchor.constraint(equalTo: listPane.leadingAnchor),
            addButton.widthAnchor.constraint(equalTo: deleteButton.widthAnchor),
            deleteButton.leadingAnchor.constraint(equalTo: addButton.trailingAnchor, constant: Spacing.s),
            deleteButton.trailingAnchor.constraint(equalTo: listPane.trailingAnchor),
            deleteButton.topAnchor.constraint(equalTo: addButton.topAnchor),
            deleteButton.bottomAnchor.constraint(equalTo: listPane.bottomAnchor),
            listEmptyLabel.centerXAnchor.constraint(equalTo: listPane.centerXAnchor),
            listEmptyLabel.topAnchor.constraint(equalTo: listPane.topAnchor, constant: Spacing.xl),
            listEmptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: listPane.leadingAnchor, constant: Spacing.l),
            listEmptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: listPane.trailingAnchor, constant: -Spacing.l)
        ])

        // 右侧：表单与操作
        let formPane = NSView()
        formPane.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(formPane)

        let formScroll = NSScrollView()
        formScroll.translatesAutoresizingMaskIntoConstraints = false
        formScroll.drawsBackground = false
        formScroll.hasVerticalScroller = true
        formScroll.borderType = .noBorder
        formPane.addSubview(formScroll)
        let formDocumentView = NSView()
        formDocumentView.translatesAutoresizingMaskIntoConstraints = false
        formScroll.documentView = formDocumentView

        let formStack = NSStackView(views: formViews)
        formStack.orientation = .vertical
        formStack.alignment = .leading
        formStack.spacing = 6
        formStack.translatesAutoresizingMaskIntoConstraints = false
        formDocumentView.addSubview(formStack)

        let formButtons = NSStackView(views: [saveButton, cancelButton])
        formButtons.orientation = .horizontal
        formButtons.spacing = Spacing.s
        formButtons.translatesAutoresizingMaskIntoConstraints = false
        formDocumentView.addSubview(formButtons)

        let connectionButtons = NSStackView(views: [connectButton, disconnectButton, refreshToolsButton])
        connectionButtons.orientation = .horizontal
        connectionButtons.spacing = Spacing.s
        connectionButtons.translatesAutoresizingMaskIntoConstraints = false
        formDocumentView.addSubview(connectionButtons)

        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        formDocumentView.addSubview(statusLabel)

        toolsHeaderLabel.stringValue = LT("MCP", "mcp.tools.header")
        toolsHeaderLabel.font = .boldSystemFont(ofSize: 12)
        toolsHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        formDocumentView.addSubview(toolsHeaderLabel)

        toolsTextView.isEditable = false
        toolsTextView.isRichText = false
        toolsTextView.font = .systemFont(ofSize: 11)
        toolsTextView.textColor = .secondaryLabelColor
        toolsTextView.autoresizingMask = [.width]
        toolsTextView.isVerticallyResizable = true
        toolsTextView.isHorizontallyResizable = false
        toolsTextView.textContainer?.widthTracksTextView = true
        toolsTextView.string = LT("MCP", "mcp.tools.empty")
        let toolsScroll = NSScrollView()
        toolsScroll.translatesAutoresizingMaskIntoConstraints = false
        toolsScroll.hasVerticalScroller = true
        toolsScroll.borderType = .bezelBorder
        toolsScroll.documentView = toolsTextView
        formDocumentView.addSubview(toolsScroll)

        NSLayoutConstraint.activate([
            formScroll.topAnchor.constraint(equalTo: formPane.topAnchor),
            formScroll.leadingAnchor.constraint(equalTo: formPane.leadingAnchor),
            formScroll.trailingAnchor.constraint(equalTo: formPane.trailingAnchor),
            formScroll.bottomAnchor.constraint(equalTo: formPane.bottomAnchor),

            formStack.topAnchor.constraint(equalTo: formDocumentView.topAnchor, constant: Spacing.s),
            formStack.leadingAnchor.constraint(equalTo: formDocumentView.leadingAnchor),
            formStack.trailingAnchor.constraint(equalTo: formDocumentView.trailingAnchor),

            formButtons.topAnchor.constraint(equalTo: formStack.bottomAnchor, constant: Spacing.m),
            formButtons.leadingAnchor.constraint(equalTo: formDocumentView.leadingAnchor),
            formButtons.bottomAnchor.constraint(equalTo: connectionButtons.topAnchor, constant: -Spacing.m),

            connectionButtons.leadingAnchor.constraint(equalTo: formDocumentView.leadingAnchor),
            connectionButtons.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -Spacing.s),

            statusLabel.leadingAnchor.constraint(equalTo: formDocumentView.leadingAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: formDocumentView.trailingAnchor),

            toolsHeaderLabel.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: Spacing.s),
            toolsHeaderLabel.leadingAnchor.constraint(equalTo: formDocumentView.leadingAnchor),
            toolsHeaderLabel.bottomAnchor.constraint(equalTo: toolsScroll.topAnchor, constant: -Spacing.xs),

            toolsScroll.leadingAnchor.constraint(equalTo: formDocumentView.leadingAnchor),
            toolsScroll.trailingAnchor.constraint(equalTo: formDocumentView.trailingAnchor),
            toolsScroll.bottomAnchor.constraint(equalTo: formDocumentView.bottomAnchor, constant: -Spacing.s),
            toolsScroll.heightAnchor.constraint(equalToConstant: 130)
        ])

        // 文档视图宽度跟随可视区（contentView 锚点，兼容 macOS 11），高度由内容决定（垂直滚动）。
        let formClipView = formScroll.contentView
        NSLayoutConstraint.activate([
            formDocumentView.leadingAnchor.constraint(equalTo: formClipView.leadingAnchor),
            formDocumentView.trailingAnchor.constraint(equalTo: formClipView.trailingAnchor),
            formDocumentView.topAnchor.constraint(equalTo: formClipView.topAnchor),
            formDocumentView.bottomAnchor.constraint(equalTo: formClipView.bottomAnchor)
        ])

        // 顶部与整体布局
        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: view.topAnchor, constant: Spacing.l),
            headerStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Spacing.l),
            headerStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Spacing.l),

            listPane.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: Spacing.l),
            listPane.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Spacing.l),
            listPane.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -Spacing.l),
            listPane.widthAnchor.constraint(equalToConstant: 230),

            formPane.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: Spacing.l),
            formPane.leadingAnchor.constraint(equalTo: listPane.trailingAnchor, constant: Spacing.l),
            formPane.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Spacing.l),
            formPane.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -Spacing.l)
        ])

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
        label.font = .boldSystemFont(ofSize: 11)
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

        // 表单在 NSStackView（alignment .leading）中，文本控件按 intrinsic 宽度收缩，
        // 统一给最小宽度保证可用性。
        for field: NSView in [nameField, transportPopup, commandField, argsField, urlField] {
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 320).isActive = true
        }

        environmentTextView.isEditable = true
        environmentTextView.isRichText = false
        environmentTextView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        environmentTextView.autoresizingMask = [.width]
        environmentTextView.isVerticallyResizable = true
        environmentTextView.isHorizontallyResizable = false
        environmentTextView.textContainer?.widthTracksTextView = true
        environmentTextView.string = ""
        environmentScroll.hasVerticalScroller = true
        environmentScroll.borderType = .bezelBorder
        environmentScroll.documentView = environmentTextView
        environmentScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 320).isActive = true
        environmentScroll.heightAnchor.constraint(equalToConstant: 76).isActive = true

        environmentHintLabel.stringValue = LT("MCP", "mcp.form.environment_hint")
        environmentHintLabel.font = .systemFont(ofSize: 10)
        environmentHintLabel.textColor = .tertiaryLabelColor

        urlHintLabel.stringValue = LT("MCP", "mcp.form.url_hint")
        urlHintLabel.font = .systemFont(ofSize: 10)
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
        let server = servers[row]

        let cell = NSTableCellView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false

        let nameLabel = NSTextField(labelWithString: server.name)
        nameLabel.font = .systemFont(ofSize: 13)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let transportText = server.transport == .stdio
            ? LT("MCP", "mcp.transport.stdio_short")
            : LT("MCP", "mcp.transport.http_short")
        let statusText: String
        if !server.enabled {
            statusText = LT("MCP", "mcp.status.disabled")
        } else if manager.isConnected(id: server.id) {
            statusText = LT("MCP", "mcp.status.connected")
        } else {
            statusText = LT("MCP", "mcp.status.disconnected")
        }
        let detailLabel = NSTextField(labelWithString: transportText + " · " + statusText)
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = server.enabled && manager.isConnected(id: server.id)
            ? .systemGreen
            : .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        stack.addArrangedSubview(nameLabel)
        stack.addArrangedSubview(detailLabel)
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Spacing.xs),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -Spacing.xs),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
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

    // MARK: - 数据加载

    /// 后台从 MCPManager 读取配置快照，回主线程刷新列表。
    private func refreshServers(selecting: UUID?) {
        workQueue.async { [weak self] in
            guard let self else { return }
            let loaded = (try? self.manager.loadServers()) ?? []
            DispatchQueue.main.async {
                self.servers = loaded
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
