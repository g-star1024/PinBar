import Cocoa

// MARK: - 输入框：Enter 发送，Shift+Enter 换行

private final class AssistantInputTextView: NSTextView {
    var onEnter: (() -> Void)?

    override func insertNewline(_ sender: Any?) {
        if let flags = NSApp.currentEvent?.modifierFlags, flags.contains(.shift) {
            super.insertNewline(sender)
        } else {
            onEnter?()
        }
    }

    /// Shift+Return 走 insertLineBreak:，固定换行
    override func insertLineBreak(_ sender: Any?) {
        super.insertLineBreak(sender)
    }
}

/// AI 助手窗口：顶部「对话 / 系统监测 / Agent」切换。
/// 关窗仅 orderOut（windowShouldClose 返回 false），保留会话、输入与当前 tab；
/// 再次 show 恢复上次 tab。文案一律 LT("Assistant", ...)。
final class AIAssistantWindowController: NSWindowController,
                                          NSWindowDelegate,
                                          NSTableViewDataSource,
                                          NSTableViewDelegate,
                                          NSTextViewDelegate {

    static let shared = AIAssistantWindowController()

    /// 空态「打开 AI 设置」入口，由外部接线（如设置窗口 AI 分栏）
    var onOpenAISettings: (() -> Void)?

    private enum AssistantTab: Int {
        case chat = 0
        case monitor = 1
        case agent = 2
    }

    // MARK: 数据与依赖

    private let configStore = AIConfigStore()
    private let conversationStore = ConversationStore()
    private let keychain: KeychainStoring = KeychainStore()
    private let chatService: ChatService
    private let agentClient = AIClient()
    private var monitorController: MonitorViewController?

    private var summaries: [ConversationSummary] = []
    private var currentConversationID: UUID?
    private var lastTab: AssistantTab = .chat
    private var isUpdatingTableSelection = false
    private var themeObserver: NSObjectProtocol?

    // MARK: Agent 页状态

    /// 一次 Agent 任务的运行态：编排器 + 审批协调器（保持审批视图存活）。
    private struct AgentRunState {
        let orchestrator: AgentOrchestrator
        let approvalCoordinator: AgentApprovalCoordinator
    }

    /// nil = 未选择（默认），提示用户先选择工作目录。
    private var agentWorkingDirectory: URL?
    private var agentRun: AgentRunState?

    /// 事件按 requestID/conversationID 过滤，防止串流
    private var activeRequestID: UUID?
    /// 删除正在生成的会话：先 cancel，等终态事件再真正删除
    private var pendingDeleteID: UUID?

    private let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    // MARK: 视图

    private let tabSegment = NSSegmentedControl(labels: [LT("Assistant", "assistant.tab.chat"),
                                                         LT("Assistant", "assistant.tab.monitor"),
                                                         LT("Assistant", "assistant.tab.agent")],
                                                trackingMode: .selectOne,
                                                target: nil,
                                                action: nil)
    private let chatPage = NSView()
    private let monitorContainer = NSView()
    private let sidebar = NSView()
    private let conversationsLabel = NSTextField(labelWithString: LT("Assistant", "assistant.conversations.header"))
    private let newConversationButton = NSButton()
    private let deleteConversationButton = NSButton()
    private let tableView = NSTableView()
    private let conversationsEmptyLabel = NSTextField(wrappingLabelWithString: LT("Assistant", "assistant.conversations.empty"))
    private let sidebarSeparator = DynamicColorView(frame: .zero)
    private let chatColumn = NSView()
    private let modelLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let transcriptScroll = NSScrollView()
    private let transcriptView = NSTextView(frame: .zero)
    private let inputCard = DynamicColorView(frame: .zero)
    private let inputScroll = NSScrollView()
    private let inputTextView = AssistantInputTextView(frame: .zero)
    private let inputPlaceholderLabel = NSTextField(labelWithString: LT("Assistant", "assistant.chat.input_placeholder"))
    private let sendButton = NSButton(title: LT("Assistant", "assistant.chat.send"), target: nil, action: nil)
    private let stopButton = NSButton(title: LT("Assistant", "assistant.chat.stop"), target: nil, action: nil)
    private let emptyStateContainer = NSView()
    private let emptyStateStack = NSStackView()

    // MARK: Agent 页视图

    private let agentContainer = NSView()
    private let agentEmptyContainer = NSView()
    private let agentEmptyStack = NSStackView()
    private let agentMainView = NSView()
    private let agentWorkdirTitleLabel = NSTextField(labelWithString: LT("Assistant", "assistant.agent.workdir.label"))
    private let agentWorkdirPathLabel = NSTextField(labelWithString: LT("Assistant", "assistant.agent.workdir.none"))
    private let agentChooseDirButton = NSButton(title: LT("Assistant", "assistant.agent.workdir.choose"), target: nil, action: nil)
    private let agentTimelineScroll = NSScrollView()
    private let agentTimelineView = NSTextView(frame: .zero)
    private let agentApprovalContainer = NSView()
    private let agentInputCard = DynamicColorView(frame: .zero)
    private let agentInputScroll = NSScrollView()
    private let agentInputTextView = AssistantInputTextView(frame: .zero)
    private let agentInputPlaceholderLabel = NSTextField(labelWithString: LT("Assistant", "assistant.agent.input_placeholder"))
    private let agentSendButton = NSButton(title: LT("Assistant", "assistant.agent.send"), target: nil, action: nil)
    private let agentStopButton = NSButton(title: LT("Assistant", "assistant.agent.stop"), target: nil, action: nil)

    // MARK: - 生命周期

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 660),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 760, height: 500)
        window.title = LT("Assistant", "assistant.title")
        window.setFrameAutosaveName("AIAssistantWindow")
        chatService = ChatService(configStore: configStore,
                                  conversationStore: conversationStore,
                                  keychain: keychain,
                                  client: AIClient())
        super.init(window: window)
        window.delegate = self
        buildInterface()
        selectTab(.chat)

        themeObserver = NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.themeDidChange()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let themeObserver {
            NotificationCenter.default.removeObserver(themeObserver)
        }
    }

    // MARK: - 对外入口

    /// 显示窗口并恢复上次 tab
    func showAssistant() {
        refreshProviderState()
        loadConversations()
        selectTab(lastTab)
        if window?.isVisible != true {
            window?.center()
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if lastTab == .monitor {
            monitorController?.startMonitoring()
        }
    }

    /// 直达对话页
    func showChat() {
        showAssistant()
        selectTab(.chat)
    }

    /// 直达系统监测页
    func showMonitor() {
        showAssistant()
        selectTab(.monitor)
    }

    // MARK: - Tab 切换

    private func selectTab(_ tab: AssistantTab) {
        lastTab = tab
        tabSegment.selectedSegment = tab.rawValue
        switch tab {
        case .chat:
            chatPage.isHidden = false
            monitorContainer.isHidden = true
            agentContainer.isHidden = true
            // 切走监测页即停止采样
            monitorController?.stopMonitoring()
        case .monitor:
            attachMonitorIfNeeded()
            chatPage.isHidden = true
            agentContainer.isHidden = true
            monitorContainer.isHidden = false
            // isHidden 切换不会触发 viewDidAppear/Disappear，需显式调用
            if window?.isVisible == true {
                monitorController?.startMonitoring()
            }
        case .agent:
            chatPage.isHidden = true
            monitorContainer.isHidden = true
            agentContainer.isHidden = false
            // 切走监测页即停止采样
            monitorController?.stopMonitoring()
        }
    }

    private func attachMonitorIfNeeded() {
        guard monitorController == nil, let window else { return }
        let controller = MonitorViewController()
        // NSWindowController 不是 NSViewController 层级，直接强引用控制器并嵌入视图
        monitorContainer.addSubview(controller.view)
        controller.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            controller.view.topAnchor.constraint(equalTo: monitorContainer.topAnchor),
            controller.view.leadingAnchor.constraint(equalTo: monitorContainer.leadingAnchor),
            controller.view.trailingAnchor.constraint(equalTo: monitorContainer.trailingAnchor),
            controller.view.bottomAnchor.constraint(equalTo: monitorContainer.bottomAnchor)
        ])
        monitorController = controller
        _ = window
    }

    @objc private func tabSegmentChanged(_ sender: NSSegmentedControl) {
        let tab = AssistantTab(rawValue: sender.selectedSegment) ?? .chat
        selectTab(tab)
    }

    // MARK: - 窗口行为：关窗仅 orderOut

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        monitorController?.stopMonitoring()
        sender.makeFirstResponder(nil)
        sender.orderOut(nil)
        return false
    }

    func windowDidBecomeKey(_ notification: Notification) {
        refreshProviderState()
        loadConversations()
    }

    // MARK: - 界面构建

    private func buildInterface() {
        guard let window else { return }
        let content = DynamicColorView(frame: NSRect(x: 0, y: 0, width: 980, height: 660))
        content.dynamicBackgroundColor = .windowBackgroundColor
        window.contentView = content

        let headerHeight: CGFloat = 46
        tabSegment.target = self
        tabSegment.action = #selector(tabSegmentChanged(_:))
        tabSegment.font = .systemFont(ofSize: Typography.body)
        tabSegment.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(tabSegment)

        let headerSeparator = DynamicColorView(frame: .zero)
        headerSeparator.dynamicBackgroundColor = .separatorColor
        headerSeparator.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(headerSeparator)

        chatPage.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(chatPage)
        monitorContainer.translatesAutoresizingMaskIntoConstraints = false
        monitorContainer.isHidden = true
        content.addSubview(monitorContainer)
        agentContainer.translatesAutoresizingMaskIntoConstraints = false
        agentContainer.isHidden = true
        content.addSubview(agentContainer)

        NSLayoutConstraint.activate([
            tabSegment.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Spacing.l),
            tabSegment.centerYAnchor.constraint(equalTo: content.topAnchor, constant: headerHeight / 2),
            headerSeparator.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            headerSeparator.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            headerSeparator.topAnchor.constraint(equalTo: content.topAnchor, constant: headerHeight),
            headerSeparator.heightAnchor.constraint(equalToConstant: 1),
            chatPage.topAnchor.constraint(equalTo: headerSeparator.bottomAnchor),
            chatPage.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            chatPage.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            chatPage.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            monitorContainer.topAnchor.constraint(equalTo: headerSeparator.bottomAnchor),
            monitorContainer.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            monitorContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            monitorContainer.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            agentContainer.topAnchor.constraint(equalTo: headerSeparator.bottomAnchor),
            agentContainer.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            agentContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            agentContainer.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])

        buildSidebar()
        buildChatColumn()
        buildEmptyState()
        buildAgentPage()
        refreshPlaceholder()
    }

    private func buildSidebar() {
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        chatPage.addSubview(sidebar)

        sidebarSeparator.dynamicBackgroundColor = .separatorColor
        sidebarSeparator.translatesAutoresizingMaskIntoConstraints = false
        chatPage.addSubview(sidebarSeparator)

        conversationsLabel.font = Typography.emphasized(.bold)
        conversationsLabel.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(conversationsLabel)

        newConversationButton.bezelStyle = .texturedRounded
        newConversationButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        newConversationButton.imagePosition = .imageOnly
        newConversationButton.toolTip = LT("Assistant", "assistant.conversations.new")
        newConversationButton.target = self
        newConversationButton.action = #selector(newConversationClicked)
        newConversationButton.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(newConversationButton)

        deleteConversationButton.bezelStyle = .texturedRounded
        deleteConversationButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "trash.fill", accessibilityDescription: nil)
        deleteConversationButton.imagePosition = .imageOnly
        deleteConversationButton.toolTip = LT("Assistant", "assistant.conversations.delete")
        deleteConversationButton.target = self
        deleteConversationButton.action = #selector(deleteConversationClicked)
        deleteConversationButton.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(deleteConversationButton)

        tableView.style = .inset
        tableView.headerView = nil
        tableView.rowHeight = 46
        tableView.allowsEmptySelection = true
        tableView.backgroundColor = .clear
        tableView.dataSource = self
        tableView.delegate = self
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("conversation"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        let listScroll = NSScrollView()
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.borderType = .noBorder
        listScroll.documentView = tableView
        sidebar.addSubview(listScroll)

        conversationsEmptyLabel.font = .systemFont(ofSize: Typography.body)
        conversationsEmptyLabel.textColor = .secondaryLabelColor
        conversationsEmptyLabel.alignment = .center
        conversationsEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(conversationsEmptyLabel)

        NSLayoutConstraint.activate([
            sidebar.topAnchor.constraint(equalTo: chatPage.topAnchor),
            sidebar.leadingAnchor.constraint(equalTo: chatPage.leadingAnchor),
            sidebar.bottomAnchor.constraint(equalTo: chatPage.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 240),
            sidebarSeparator.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            sidebarSeparator.topAnchor.constraint(equalTo: sidebar.topAnchor),
            sidebarSeparator.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            sidebarSeparator.widthAnchor.constraint(equalToConstant: 1),

            conversationsLabel.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: Spacing.l),
            conversationsLabel.centerYAnchor.constraint(equalTo: newConversationButton.centerYAnchor),
            newConversationButton.trailingAnchor.constraint(equalTo: deleteConversationButton.leadingAnchor, constant: -Spacing.xs),
            deleteConversationButton.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -Spacing.m),
            newConversationButton.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: Spacing.m),
            newConversationButton.widthAnchor.constraint(equalToConstant: 28),
            newConversationButton.heightAnchor.constraint(equalToConstant: 24),
            deleteConversationButton.widthAnchor.constraint(equalToConstant: 28),
            deleteConversationButton.heightAnchor.constraint(equalToConstant: 24),

            listScroll.topAnchor.constraint(equalTo: newConversationButton.bottomAnchor, constant: Spacing.m),
            listScroll.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            listScroll.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            listScroll.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),

            conversationsEmptyLabel.centerXAnchor.constraint(equalTo: sidebar.centerXAnchor),
            conversationsEmptyLabel.topAnchor.constraint(equalTo: listScroll.topAnchor, constant: Spacing.xl),
            conversationsEmptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: sidebar.leadingAnchor, constant: Spacing.l),
            conversationsEmptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: sidebar.trailingAnchor, constant: -Spacing.l)
        ])
    }

    private func buildChatColumn() {
        chatColumn.translatesAutoresizingMaskIntoConstraints = false
        chatPage.addSubview(chatColumn)

        modelLabel.font = .systemFont(ofSize: Typography.body)
        modelLabel.textColor = .secondaryLabelColor
        modelLabel.lineBreakMode = .byTruncatingTail
        modelLabel.translatesAutoresizingMaskIntoConstraints = false
        chatColumn.addSubview(modelLabel)

        statusLabel.font = .systemFont(ofSize: Typography.body)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.alignment = .right
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        chatColumn.addSubview(statusLabel)

        transcriptScroll.translatesAutoresizingMaskIntoConstraints = false
        transcriptScroll.drawsBackground = false
        transcriptScroll.hasVerticalScroller = true
        transcriptScroll.autohidesScrollers = true
        transcriptScroll.borderType = .noBorder
        chatColumn.addSubview(transcriptScroll)

        transcriptView.isEditable = false
        transcriptView.isSelectable = true
        transcriptView.drawsBackground = false
        transcriptView.textContainerInset = NSSize(width: 0, height: Spacing.m)
        transcriptView.font = .systemFont(ofSize: Typography.emphasized)
        transcriptView.minSize = .zero
        transcriptView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        transcriptView.isVerticallyResizable = true
        transcriptView.isHorizontallyResizable = false
        transcriptView.autoresizingMask = [.width]
        transcriptView.textContainer?.widthTracksTextView = true
        transcriptScroll.documentView = transcriptView

        inputCard.wantsLayer = true
        inputCard.layer?.cornerRadius = Radius.card
        inputCard.layer?.cornerCurve = .continuous
        inputCard.dynamicBackgroundColor = .controlBackgroundColor
        inputCard.dynamicBorderColor = .separatorColor
        inputCard.translatesAutoresizingMaskIntoConstraints = false
        chatColumn.addSubview(inputCard)

        inputScroll.translatesAutoresizingMaskIntoConstraints = false
        inputScroll.drawsBackground = false
        inputScroll.hasVerticalScroller = true
        inputScroll.autohidesScrollers = true
        inputScroll.borderType = .noBorder
        inputCard.addSubview(inputScroll)

        inputTextView.isRichText = false
        inputTextView.drawsBackground = false
        inputTextView.font = .systemFont(ofSize: Typography.emphasized)
        inputTextView.textColor = .labelColor
        inputTextView.delegate = self
        inputTextView.onEnter = { [weak self] in
            self?.sendCurrentMessage()
        }
        inputTextView.minSize = .zero
        inputTextView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        inputTextView.isVerticallyResizable = true
        inputTextView.isHorizontallyResizable = false
        inputTextView.autoresizingMask = [.width]
        inputTextView.textContainer?.widthTracksTextView = true
        inputTextView.textContainerInset = NSSize(width: 0, height: Spacing.s)
        inputScroll.documentView = inputTextView

        inputPlaceholderLabel.font = .systemFont(ofSize: Typography.emphasized)
        inputPlaceholderLabel.textColor = .tertiaryLabelColor
        inputPlaceholderLabel.lineBreakMode = .byTruncatingTail
        inputPlaceholderLabel.translatesAutoresizingMaskIntoConstraints = false
        inputCard.addSubview(inputPlaceholderLabel)

        sendButton.bezelStyle = .rounded
        sendButton.target = self
        sendButton.action = #selector(sendClicked)
        sendButton.translatesAutoresizingMaskIntoConstraints = false
        inputCard.addSubview(sendButton)

        stopButton.bezelStyle = .rounded
        stopButton.target = self
        stopButton.action = #selector(stopClicked)
        stopButton.translatesAutoresizingMaskIntoConstraints = false
        inputCard.addSubview(stopButton)

        NSLayoutConstraint.activate([
            chatColumn.topAnchor.constraint(equalTo: chatPage.topAnchor),
            chatColumn.leadingAnchor.constraint(equalTo: sidebarSeparator.trailingAnchor),
            chatColumn.trailingAnchor.constraint(equalTo: chatPage.trailingAnchor),
            chatColumn.bottomAnchor.constraint(equalTo: chatPage.bottomAnchor),

            modelLabel.leadingAnchor.constraint(equalTo: chatColumn.leadingAnchor, constant: Spacing.l),
            modelLabel.centerYAnchor.constraint(equalTo: chatColumn.topAnchor, constant: Spacing.l + 10),
            modelLabel.trailingAnchor.constraint(lessThanOrEqualTo: statusLabel.leadingAnchor, constant: -Spacing.m),

            statusLabel.trailingAnchor.constraint(equalTo: chatColumn.trailingAnchor, constant: -Spacing.l),
            statusLabel.centerYAnchor.constraint(equalTo: modelLabel.centerYAnchor),
            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: chatColumn.leadingAnchor, constant: Spacing.l),

            transcriptScroll.topAnchor.constraint(equalTo: modelLabel.bottomAnchor, constant: Spacing.m),
            transcriptScroll.leadingAnchor.constraint(equalTo: chatColumn.leadingAnchor),
            transcriptScroll.trailingAnchor.constraint(equalTo: chatColumn.trailingAnchor),

            inputCard.topAnchor.constraint(equalTo: transcriptScroll.bottomAnchor, constant: Spacing.m),
            inputCard.leadingAnchor.constraint(equalTo: chatColumn.leadingAnchor, constant: Spacing.l),
            inputCard.trailingAnchor.constraint(equalTo: chatColumn.trailingAnchor, constant: -Spacing.l),
            inputCard.bottomAnchor.constraint(equalTo: chatColumn.bottomAnchor, constant: -Spacing.m),
            inputCard.heightAnchor.constraint(equalToConstant: 110),

            inputScroll.topAnchor.constraint(equalTo: inputCard.topAnchor, constant: Spacing.s + 2),
            inputScroll.leadingAnchor.constraint(equalTo: inputCard.leadingAnchor, constant: Spacing.m),
            inputScroll.trailingAnchor.constraint(equalTo: inputCard.trailingAnchor, constant: -Spacing.m),
            inputScroll.bottomAnchor.constraint(equalTo: sendButton.topAnchor, constant: -Spacing.s),

            inputPlaceholderLabel.leadingAnchor.constraint(equalTo: inputScroll.leadingAnchor, constant: 6),
            inputPlaceholderLabel.topAnchor.constraint(equalTo: inputScroll.topAnchor, constant: Spacing.s + 4),
            inputPlaceholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: inputCard.trailingAnchor, constant: -Spacing.m),

            sendButton.trailingAnchor.constraint(equalTo: inputCard.trailingAnchor, constant: -Spacing.m),
            sendButton.bottomAnchor.constraint(equalTo: inputCard.bottomAnchor, constant: -Spacing.s + 2),
            sendButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 72),
            sendButton.heightAnchor.constraint(equalToConstant: 26),

            stopButton.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -Spacing.s),
            stopButton.centerYAnchor.constraint(equalTo: sendButton.centerYAnchor),
            stopButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 64),
            stopButton.heightAnchor.constraint(equalToConstant: 26)
        ])
    }

    private func buildEmptyState() {
        emptyStateContainer.translatesAutoresizingMaskIntoConstraints = false
        emptyStateContainer.isHidden = true
        chatPage.addSubview(emptyStateContainer)

        emptyStateStack.orientation = .vertical
        emptyStateStack.alignment = .centerX
        emptyStateStack.spacing = Spacing.m
        emptyStateStack.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 36).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 36).isActive = true

        let title = NSTextField(labelWithString: LT("Assistant", "assistant.empty.title"))
        title.font = Typography.subhead(.bold)

        let message = NSTextField(wrappingLabelWithString: LT("Assistant", "assistant.empty.message"))
        message.font = .systemFont(ofSize: Typography.emphasized)
        message.textColor = .secondaryLabelColor
        message.alignment = .center
        message.preferredMaxLayoutWidth = 360

        let button = NSButton(title: LT("Assistant", "assistant.empty.open_settings"), target: nil, action: nil)
        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(openAISettingsClicked)
        button.keyEquivalent = "\r"

        emptyStateStack.addArrangedSubview(icon)
        emptyStateStack.addArrangedSubview(title)
        emptyStateStack.addArrangedSubview(message)
        emptyStateStack.addArrangedSubview(button)

        emptyStateContainer.addSubview(emptyStateStack)
        NSLayoutConstraint.activate([
            emptyStateContainer.topAnchor.constraint(equalTo: chatPage.topAnchor),
            emptyStateContainer.leadingAnchor.constraint(equalTo: chatPage.leadingAnchor),
            emptyStateContainer.trailingAnchor.constraint(equalTo: chatPage.trailingAnchor),
            emptyStateContainer.bottomAnchor.constraint(equalTo: chatPage.bottomAnchor),
            emptyStateStack.centerXAnchor.constraint(equalTo: emptyStateContainer.centerXAnchor),
            emptyStateStack.centerYAnchor.constraint(equalTo: emptyStateContainer.centerYAnchor),
            emptyStateStack.leadingAnchor.constraint(greaterThanOrEqualTo: emptyStateContainer.leadingAnchor, constant: Spacing.xl),
            emptyStateStack.trailingAnchor.constraint(lessThanOrEqualTo: emptyStateContainer.trailingAnchor, constant: -Spacing.xl)
        ])
    }

    // MARK: - Agent 页构建

    private func buildAgentPage() {
        agentEmptyContainer.translatesAutoresizingMaskIntoConstraints = false
        agentEmptyContainer.isHidden = true
        agentContainer.addSubview(agentEmptyContainer)

        agentEmptyStack.orientation = .vertical
        agentEmptyStack.alignment = .centerX
        agentEmptyStack.spacing = Spacing.m
        agentEmptyStack.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 36).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 36).isActive = true

        let title = NSTextField(labelWithString: LT("Assistant", "assistant.agent.empty.title"))
        title.font = Typography.subhead(.bold)

        let message = NSTextField(wrappingLabelWithString: LT("Assistant", "assistant.agent.empty.message"))
        message.font = .systemFont(ofSize: Typography.emphasized)
        message.textColor = .secondaryLabelColor
        message.alignment = .center
        message.preferredMaxLayoutWidth = 360

        let button = NSButton(title: LT("Assistant", "assistant.empty.open_settings"), target: nil, action: nil)
        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(openAISettingsClicked)
        button.keyEquivalent = "\r"

        agentEmptyStack.addArrangedSubview(icon)
        agentEmptyStack.addArrangedSubview(title)
        agentEmptyStack.addArrangedSubview(message)
        agentEmptyStack.addArrangedSubview(button)

        agentEmptyContainer.addSubview(agentEmptyStack)
        NSLayoutConstraint.activate([
            agentEmptyContainer.topAnchor.constraint(equalTo: agentContainer.topAnchor),
            agentEmptyContainer.leadingAnchor.constraint(equalTo: agentContainer.leadingAnchor),
            agentEmptyContainer.trailingAnchor.constraint(equalTo: agentContainer.trailingAnchor),
            agentEmptyContainer.bottomAnchor.constraint(equalTo: agentContainer.bottomAnchor),
            agentEmptyStack.centerXAnchor.constraint(equalTo: agentEmptyContainer.centerXAnchor),
            agentEmptyStack.centerYAnchor.constraint(equalTo: agentEmptyContainer.centerYAnchor),
            agentEmptyStack.leadingAnchor.constraint(greaterThanOrEqualTo: agentEmptyContainer.leadingAnchor, constant: Spacing.xl),
            agentEmptyStack.trailingAnchor.constraint(lessThanOrEqualTo: agentEmptyContainer.trailingAnchor, constant: -Spacing.xl)
        ])

        agentMainView.translatesAutoresizingMaskIntoConstraints = false
        agentContainer.addSubview(agentMainView)

        agentWorkdirTitleLabel.font = Typography.body(.bold)
        agentWorkdirTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        agentMainView.addSubview(agentWorkdirTitleLabel)

        agentWorkdirPathLabel.font = .systemFont(ofSize: Typography.caption)
        agentWorkdirPathLabel.textColor = .secondaryLabelColor
        agentWorkdirPathLabel.lineBreakMode = .byTruncatingMiddle
        agentWorkdirPathLabel.translatesAutoresizingMaskIntoConstraints = false
        agentMainView.addSubview(agentWorkdirPathLabel)

        agentChooseDirButton.bezelStyle = .rounded
        agentChooseDirButton.controlSize = .small
        agentChooseDirButton.target = self
        agentChooseDirButton.action = #selector(agentChooseDirectoryClicked)
        agentChooseDirButton.translatesAutoresizingMaskIntoConstraints = false
        agentMainView.addSubview(agentChooseDirButton)

        agentTimelineScroll.translatesAutoresizingMaskIntoConstraints = false
        agentTimelineScroll.drawsBackground = false
        agentTimelineScroll.hasVerticalScroller = true
        agentTimelineScroll.autohidesScrollers = true
        agentTimelineScroll.borderType = .noBorder
        agentMainView.addSubview(agentTimelineScroll)

        agentTimelineView.isEditable = false
        agentTimelineView.isSelectable = true
        agentTimelineView.drawsBackground = false
        agentTimelineView.textContainerInset = NSSize(width: 0, height: Spacing.m)
        agentTimelineView.font = .systemFont(ofSize: Typography.body)
        agentTimelineView.string = LT("Assistant", "assistant.agent.timeline.empty")
        agentTimelineView.minSize = .zero
        agentTimelineView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        agentTimelineView.isVerticallyResizable = true
        agentTimelineView.isHorizontallyResizable = false
        agentTimelineView.autoresizingMask = [.width]
        agentTimelineView.textContainer?.widthTracksTextView = true
        agentTimelineScroll.documentView = agentTimelineView

        // 审批容器：无请求时高度为 0（时间线直接贴近输入框）；
        // AgentApprovalCoordinator 会把审批视图钉在容器四边，容器随之撑开、时间线压缩。
        agentApprovalContainer.translatesAutoresizingMaskIntoConstraints = false
        agentMainView.addSubview(agentApprovalContainer)

        agentInputCard.wantsLayer = true
        agentInputCard.layer?.cornerRadius = Radius.card
        agentInputCard.layer?.cornerCurve = .continuous
        agentInputCard.dynamicBackgroundColor = .controlBackgroundColor
        agentInputCard.dynamicBorderColor = .separatorColor
        agentInputCard.translatesAutoresizingMaskIntoConstraints = false
        agentMainView.addSubview(agentInputCard)

        agentInputScroll.translatesAutoresizingMaskIntoConstraints = false
        agentInputScroll.drawsBackground = false
        agentInputScroll.hasVerticalScroller = true
        agentInputScroll.autohidesScrollers = true
        agentInputScroll.borderType = .noBorder
        agentInputCard.addSubview(agentInputScroll)

        agentInputTextView.isRichText = false
        agentInputTextView.drawsBackground = false
        agentInputTextView.font = .systemFont(ofSize: Typography.emphasized)
        agentInputTextView.textColor = .labelColor
        agentInputTextView.delegate = self
        agentInputTextView.onEnter = { [weak self] in
            self?.startAgentRun()
        }
        agentInputTextView.minSize = .zero
        agentInputTextView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        agentInputTextView.isVerticallyResizable = true
        agentInputTextView.isHorizontallyResizable = false
        agentInputTextView.autoresizingMask = [.width]
        agentInputTextView.textContainer?.widthTracksTextView = true
        agentInputTextView.textContainerInset = NSSize(width: 0, height: Spacing.s)
        agentInputScroll.documentView = agentInputTextView

        agentInputPlaceholderLabel.font = .systemFont(ofSize: Typography.emphasized)
        agentInputPlaceholderLabel.textColor = .tertiaryLabelColor
        agentInputPlaceholderLabel.lineBreakMode = .byTruncatingTail
        agentInputPlaceholderLabel.translatesAutoresizingMaskIntoConstraints = false
        agentInputCard.addSubview(agentInputPlaceholderLabel)

        agentSendButton.bezelStyle = .rounded
        agentSendButton.target = self
        agentSendButton.action = #selector(agentSendClicked)
        agentSendButton.translatesAutoresizingMaskIntoConstraints = false
        agentInputCard.addSubview(agentSendButton)

        agentStopButton.bezelStyle = .rounded
        agentStopButton.target = self
        agentStopButton.action = #selector(agentStopClicked)
        agentStopButton.isEnabled = false
        agentStopButton.translatesAutoresizingMaskIntoConstraints = false
        agentInputCard.addSubview(agentStopButton)

        NSLayoutConstraint.activate([
            agentMainView.topAnchor.constraint(equalTo: agentContainer.topAnchor),
            agentMainView.leadingAnchor.constraint(equalTo: agentContainer.leadingAnchor),
            agentMainView.trailingAnchor.constraint(equalTo: agentContainer.trailingAnchor),
            agentMainView.bottomAnchor.constraint(equalTo: agentContainer.bottomAnchor),

            agentWorkdirTitleLabel.leadingAnchor.constraint(equalTo: agentMainView.leadingAnchor, constant: Spacing.l),
            agentWorkdirTitleLabel.centerYAnchor.constraint(equalTo: agentMainView.topAnchor, constant: Spacing.l + 10),

            agentChooseDirButton.trailingAnchor.constraint(equalTo: agentMainView.trailingAnchor, constant: -Spacing.l),
            agentChooseDirButton.centerYAnchor.constraint(equalTo: agentWorkdirTitleLabel.centerYAnchor),

            agentWorkdirPathLabel.leadingAnchor.constraint(greaterThanOrEqualTo: agentWorkdirTitleLabel.trailingAnchor, constant: Spacing.m),
            agentWorkdirPathLabel.trailingAnchor.constraint(lessThanOrEqualTo: agentChooseDirButton.leadingAnchor, constant: -Spacing.m),
            agentWorkdirPathLabel.centerYAnchor.constraint(equalTo: agentWorkdirTitleLabel.centerYAnchor),

            agentTimelineScroll.topAnchor.constraint(equalTo: agentWorkdirTitleLabel.bottomAnchor, constant: Spacing.m),
            agentTimelineScroll.leadingAnchor.constraint(equalTo: agentMainView.leadingAnchor),
            agentTimelineScroll.trailingAnchor.constraint(equalTo: agentMainView.trailingAnchor),
            agentTimelineScroll.bottomAnchor.constraint(equalTo: agentApprovalContainer.topAnchor),

            agentApprovalContainer.leadingAnchor.constraint(equalTo: agentMainView.leadingAnchor, constant: Spacing.l),
            agentApprovalContainer.trailingAnchor.constraint(equalTo: agentMainView.trailingAnchor, constant: -Spacing.l),
            agentApprovalContainer.bottomAnchor.constraint(equalTo: agentInputCard.topAnchor, constant: -Spacing.s),

            agentInputCard.leadingAnchor.constraint(equalTo: agentMainView.leadingAnchor, constant: Spacing.l),
            agentInputCard.trailingAnchor.constraint(equalTo: agentMainView.trailingAnchor, constant: -Spacing.l),
            agentInputCard.bottomAnchor.constraint(equalTo: agentMainView.bottomAnchor, constant: -Spacing.m),
            agentInputCard.heightAnchor.constraint(equalToConstant: 110),

            agentInputScroll.topAnchor.constraint(equalTo: agentInputCard.topAnchor, constant: Spacing.s + 2),
            agentInputScroll.leadingAnchor.constraint(equalTo: agentInputCard.leadingAnchor, constant: Spacing.m),
            agentInputScroll.trailingAnchor.constraint(equalTo: agentInputCard.trailingAnchor, constant: -Spacing.m),
            agentInputScroll.bottomAnchor.constraint(equalTo: agentSendButton.topAnchor, constant: -Spacing.s),

            agentInputPlaceholderLabel.leadingAnchor.constraint(equalTo: agentInputScroll.leadingAnchor, constant: 6),
            agentInputPlaceholderLabel.topAnchor.constraint(equalTo: agentInputScroll.topAnchor, constant: Spacing.s + 4),
            agentInputPlaceholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: agentInputCard.trailingAnchor, constant: -Spacing.m),

            agentSendButton.trailingAnchor.constraint(equalTo: agentInputCard.trailingAnchor, constant: -Spacing.m),
            agentSendButton.bottomAnchor.constraint(equalTo: agentInputCard.bottomAnchor, constant: -Spacing.s + 2),
            agentSendButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 72),
            agentSendButton.heightAnchor.constraint(equalToConstant: 26),

            agentStopButton.trailingAnchor.constraint(equalTo: agentSendButton.leadingAnchor, constant: -Spacing.s),
            agentStopButton.centerYAnchor.constraint(equalTo: agentSendButton.centerYAnchor),
            agentStopButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 64),
            agentStopButton.heightAnchor.constraint(equalToConstant: 26)
        ])

        updateAgentControls()
    }

    // MARK: - Agent 工具注册

    /// 把 MCP 工具与 Skills 工具注册进 registry。
    ///
    /// - MCP：`allToolDefinitions()`（已连接且启用的 server），执行闭包按原始暴露名反查
    ///   MCPManager；与内置/技能工具重名时由 `registerExternal` 自动改名，改名后定义与
    ///   执行仍指向同一原始工具。
    /// - Skills：`SkillAgentTools.toolDefinitions()` 两个工具，执行时按原始名派发到
    ///   `SkillAgentTools.handle`；技能内容一律按不可信数据处理，绝不自动执行。
    /// - MCP 工具的执行是阻塞网络/子进程调用，统一在工具执行器内部的后台队列运行。
    private func registerExternalTools(on registry: AgentToolRegistry) throws {
        let mcpManager = MCPManager.shared
        for definition in try mcpManager.allToolDefinitions() {
            let exposedName = definition.name
            try registry.registerExternal(preferredPrefix: "mcp", baseName: exposedName) { suggested in
                AgentClosureTool(
                    definition: AIToolDefinition(name: suggested,
                                                 description: definition.description,
                                                 parametersJSON: definition.parametersJSON),
                    executor: { argumentsJSON in
                        try mcpManager.executeTool(exposedName: exposedName, argumentsJSON: argumentsJSON)
                    })
            }
        }

        for definition in try SkillAgentTools.toolDefinitions() {
            let baseName = definition.name
            try registry.registerExternal(preferredPrefix: "skill", baseName: baseName) { suggested in
                AgentClosureTool(
                    definition: AIToolDefinition(name: suggested,
                                                 description: definition.description,
                                                 parametersJSON: definition.parametersJSON),
                    executor: { argumentsJSON in
                        try SkillAgentTools.handle(name: baseName,
                                                   argumentsJSON: argumentsJSON,
                                                   manager: SkillManager.shared)
                    })
            }
        }
    }

    /// 外部工具（MCP / Skills）的轻量适配器：把阻塞执行闭包放到后台队列，
    /// 结果经 completion 回传（任意线程），由 Orchestrator 在主线程消费。
    private final class AgentClosureTool: AgentToolExecuting {
        let definition: AIToolDefinition
        let requiresApproval = false

        private let executor: (String) throws -> String

        init(definition: AIToolDefinition,
             executor: @escaping (String) throws -> String) {
            self.definition = definition
            self.executor = executor
        }

        func execute(argumentsJSON: String,
                     context: AgentToolContext,
                     completion: @escaping (Result<String, AgentToolError>) -> Void) -> AgentToolCancellable? {
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                do {
                    completion(.success(try executor(argumentsJSON)))
                } catch {
                    let message = (error as? LocalizedError)?.errorDescription
                        ?? String(describing: error)
                    if (error as? SkillError) == .invalidArguments
                        || (error as? MCPError) == .invalidArguments {
                        completion(.failure(.invalidArguments(message)))
                    } else {
                        completion(.failure(.readFailed(message)))
                    }
                }
            }
            return nil
        }
    }

    // MARK: - Agent 发送 / 停止 / 工作目录

    @objc private func agentSendClicked() {
        startAgentRun()
    }

    private func startAgentRun() {
        guard agentRun == nil else { return }
        let text = agentInputTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let workingDirectory = agentWorkingDirectory else {
            appendAgentLine(LT("Assistant", "assistant.agent.workdir_required"),
                            color: .systemOrange)
            return
        }
        refreshProviderState()
        guard let profile = configStore.defaultProfile else { return }
        let apiKey = (try? keychain.apiKey(for: profile.id)) ?? nil

        // 注册表构建包含 MCP 磁盘读取（阻塞），放后台；构建期间禁用输入。
        agentSendButton.isEnabled = false
        agentStopButton.isEnabled = false
        agentInputTextView.isEditable = false
        agentChooseDirButton.isEnabled = false
        agentInputPlaceholderLabel.isHidden = true
        clearAgentTimeline()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                let policy = AgentPathPolicy(rootDirectory: workingDirectory)
                let registry = try AgentToolRegistry.withBuiltins(policy: policy)
                try self.registerExternalTools(on: registry)
                DispatchQueue.main.async {
                    self.beginAgentRun(profile: profile,
                                       apiKey: apiKey,
                                       workingDirectory: workingDirectory,
                                       registry: registry,
                                       userText: text)
                }
            } catch {
                DispatchQueue.main.async {
                    let message = (error as? LocalizedError)?.errorDescription
                        ?? String(describing: error)
                    self.appendAgentLine(LT("Assistant", "assistant.agent.registry_failed", message),
                                         color: .systemRed, bold: true)
                    self.updateAgentControls()
                }
            }
        }
    }

    private func beginAgentRun(profile: AIProviderProfile,
                               apiKey: String?,
                               workingDirectory: URL,
                               registry: AgentToolRegistry,
                               userText: String) {
        guard agentRun == nil else { return }
        let coordinator = AgentApprovalCoordinator(container: agentApprovalContainer)
        let orchestrator = AgentOrchestrator(client: agentClient,
                                             profile: profile,
                                             apiKey: apiKey,
                                             workingDirectory: workingDirectory,
                                             registry: registry,
                                             approvalHandler: coordinator,
                                             onEvent: { [weak self] event in
                                                 self?.handleAgentEvent(event)
                                             })
        agentRun = AgentRunState(orchestrator: orchestrator,
                                 approvalCoordinator: coordinator)
        updateAgentControls()
        orchestrator.start(userText: userText)
    }

    @objc private func agentStopClicked() {
        guard let run = agentRun else { return }
        agentStopButton.isEnabled = false
        run.orchestrator.cancel()
    }

    @objc private func agentChooseDirectoryClicked() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.message = LT("Assistant", "assistant.agent.workdir.panel_message")
        panel.directoryURL = agentWorkingDirectory
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.agentWorkingDirectory = url
            self?.updateAgentControls()
        }
    }

    private func canSendAgentTask() -> Bool {
        configStore.defaultProfile != nil
            && agentWorkingDirectory != nil
            && !agentInputTextView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func updateAgentControls() {
        let running = agentRun != nil
        agentSendButton.isEnabled = !running && canSendAgentTask()
        agentStopButton.isEnabled = running
        agentInputTextView.isEditable = !running
        agentChooseDirButton.isEnabled = !running
        agentInputPlaceholderLabel.isHidden = running || !agentInputTextView.string.isEmpty
        agentWorkdirPathLabel.stringValue = agentWorkingDirectory?.path
            ?? LT("Assistant", "assistant.agent.workdir.none")
    }

    // MARK: - Agent 时间线渲染

    private func handleAgentEvent(_ event: AgentTimelineEvent) {
        switch event {
        case .roundStarted(let round):
            appendAgentLine(LT("Assistant", "assistant.agent.round", round),
                            color: .secondaryLabelColor, bold: true, spacingBefore: 12)
        case .assistantText(let delta):
            appendAgentText(delta)
        case .toolRequested(let call):
            appendAgentLine(LT("Assistant", "assistant.agent.tool_requested",
                               call.name, Self.agentArgumentPreview(call.argumentsJSON)),
                            color: .secondaryLabelColor)
        case .approvalRequested(let request):
            appendAgentLine(LT("Assistant", "assistant.agent.waiting_approval") + " " + request.summary,
                            color: .systemOrange)
        case .toolStarted:
            // 与 toolRequested 重复，时间线里省略。
            break
        case .toolFinished(let name, let summary):
            appendAgentLine(LT("Assistant", "assistant.agent.tool_finished", name, summary),
                            color: .systemGreen)
        case .toolFailed(let name, let message):
            appendAgentLine(LT("Assistant", "assistant.agent.tool_failed", name, message),
                            color: .systemRed)
        case .toolRejected(let name, _):
            appendAgentLine(LT("Assistant", "assistant.agent.tool_rejected", name),
                            color: .systemOrange)
        case .finished:
            // 正文已在流式阶段增量展示，完成事件不重复追加。
            agentRun = nil
            clearAgentApprovalContainer()
            appendAgentLine(LT("Assistant", "assistant.agent.status.done"),
                            color: .systemGreen, bold: true)
            updateAgentControls()
        case .failed(let message):
            agentRun = nil
            clearAgentApprovalContainer()
            appendAgentLine(LT("Assistant", "assistant.agent.status.failed", message),
                            color: .systemRed, bold: true)
            updateAgentControls()
        case .cancelled:
            agentRun = nil
            clearAgentApprovalContainer()
            appendAgentLine(LT("Assistant", "assistant.agent.status.cancelled"),
                            color: .secondaryLabelColor, bold: true)
            updateAgentControls()
        }
    }

    private func clearAgentTimeline() {
        agentTimelineView.textStorage?.setAttributedString(NSAttributedString(string: ""))
    }

    private func clearAgentApprovalContainer() {
        for subview in agentApprovalContainer.subviews {
            subview.removeFromSuperview()
        }
    }

    private func appendAgentLine(_ text: String,
                                 color: NSColor = .labelColor,
                                 bold: Bool = false,
                                 spacingBefore: CGFloat = 0) {
        guard let storage = agentTimelineView.textStorage, !text.isEmpty else { return }
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = spacingBefore
        style.paragraphSpacing = 4
        storage.append(NSAttributedString(
            string: text + "\n",
            attributes: [.font: bold ? NSFont.boldSystemFont(ofSize: Typography.body) : NSFont.systemFont(ofSize: Typography.body),
                         .foregroundColor: color,
                         .paragraphStyle: style]
        ))
        scrollAgentTimelineToBottom()
    }

    /// 流式正文增量：不加换行，跟随上一次输出续写。
    private func appendAgentText(_ text: String) {
        guard let storage = agentTimelineView.textStorage, !text.isEmpty else { return }
        storage.append(NSAttributedString(
            string: text,
            attributes: [.font: NSFont.systemFont(ofSize: Typography.emphasized),
                         .foregroundColor: NSColor.labelColor]
        ))
        scrollAgentTimelineToBottom()
    }

    private func scrollAgentTimelineToBottom() {
        let length = (agentTimelineView.string as NSString).length
        guard length > 0 else { return }
        agentTimelineView.scrollRangeToVisible(NSRange(location: length, length: 0))
    }

    /// 工具参数的紧凑预览：字符串值截断到 60 字符，非字符串按调试形式展示。
    private static func agentArgumentPreview(_ argumentsJSON: String) -> String {
        guard let data = argumentsJSON.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return String(argumentsJSON.prefix(80))
        }
        let parts = object
            .sorted { $0.key < $1.key }
            .map { key, value -> String in
                if let string = value as? String {
                    let flattened = string.replacingOccurrences(of: "\n", with: " ")
                    let truncated = flattened.count > 60
                        ? String(flattened.prefix(60)) + "…"
                        : flattened
                    return "\(key)=\(truncated)"
                }
                return "\(key)=\(value)"
            }
        return parts.joined(separator: ", ")
    }

    // MARK: - 会话列表（NSTableViewDataSource / Delegate）

    func numberOfRows(in tableView: NSTableView) -> Int {
        summaries.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < summaries.count else { return nil }
        let summary = summaries[row]

        let cell = NSTableCellView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false

        let title = summary.title.isEmpty
            ? LT("Assistant", "assistant.conversations.untitled")
            : summary.title
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: Typography.emphasized)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let timeLabel = NSTextField(labelWithString: relativeFormatter.localizedString(
            for: summary.updatedAt, relativeTo: Date()))
        timeLabel.font = .systemFont(ofSize: Typography.caption)
        timeLabel.textColor = .secondaryLabelColor

        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(timeLabel)
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Spacing.xs),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -Spacing.xs),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdatingTableSelection else { return }
        let row = tableView.selectedRow
        guard row >= 0, row < summaries.count else { return }
        let id = summaries[row].id
        guard id != currentConversationID else { return }
        currentConversationID = id
        renderConversation(id: id)
        updateControls()
    }

    // MARK: - 数据加载与渲染

    private func loadConversations() {
        summaries = (try? conversationStore.list()) ?? []

        isUpdatingTableSelection = true
        tableView.reloadData()
        if let current = currentConversationID,
           let row = summaries.firstIndex(where: { $0.id == current }) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
            currentConversationID = nil
            if let first = summaries.first {
                tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                currentConversationID = first.id
            }
        }
        isUpdatingTableSelection = false

        conversationsEmptyLabel.isHidden = !summaries.isEmpty
        if currentConversationID == nil {
            renderTranscript(conversation: nil)
        }
        updateControls()
    }

    private func renderConversation(id: UUID) {
        let conversation = try? conversationStore.load(id: id)
        renderTranscript(conversation: conversation)
    }

    // MARK: - 消息转录

    private static func headerAttributes(color: NSColor, spacingBefore: CGFloat) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = spacingBefore
        style.paragraphSpacing = 5
        return [.font: NSFont.boldSystemFont(ofSize: Typography.body),
                .foregroundColor: color,
                .paragraphStyle: style]
    }

    private static func contentAttributes(color: NSColor = .labelColor) -> [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: Typography.emphasized), .foregroundColor: color]
    }

    private func renderTranscript(conversation: Conversation?) {
        guard let storage = transcriptView.textStorage else { return }
        let messages = (conversation?.messages ?? []).filter { $0.role == .user || $0.role == .assistant }

        let result = NSMutableAttributedString()
        if messages.isEmpty {
            result.append(NSAttributedString(
                string: LT("Assistant", "assistant.chat.transcript_empty"),
                attributes: [.font: NSFont.systemFont(ofSize: Typography.emphasized),
                             .foregroundColor: NSColor.secondaryLabelColor]))
        } else {
            for (index, message) in messages.enumerated() {
                let isUser = message.role == .user
                let headerText = isUser
                    ? LT("Assistant", "assistant.chat.role.user")
                    : LT("Assistant", "assistant.chat.role.assistant")
                let headerColor = isUser ? ThemeManager.accent : NSColor.secondaryLabelColor
                result.append(NSAttributedString(
                    string: headerText + "\n",
                    attributes: Self.headerAttributes(color: headerColor, spacingBefore: index == 0 ? 0 : 14)))
                result.append(NSAttributedString(
                    string: message.content,
                    attributes: Self.contentAttributes()))
            }
        }

        storage.beginEditing()
        storage.setAttributedString(result)
        storage.endEditing()
        scrollTranscriptToBottom()
    }

    private func appendStreamingText(_ text: String) {
        guard let storage = transcriptView.textStorage, !text.isEmpty else { return }
        storage.append(NSAttributedString(string: text, attributes: Self.contentAttributes()))
        scrollTranscriptToBottom()
    }

    private func scrollTranscriptToBottom() {
        let length = (transcriptView.string as NSString).length
        guard length > 0 else { return }
        transcriptView.scrollRangeToVisible(NSRange(location: length, length: 0))
    }

    // MARK: - Provider 可用性

    private func refreshProviderState() {
        try? configStore.load()
        let profile = configStore.defaultProfile
        let hasProvider = profile != nil
        chatColumn.isHidden = !hasProvider
        emptyStateContainer.isHidden = hasProvider
        agentEmptyContainer.isHidden = hasProvider
        agentMainView.isHidden = !hasProvider
        if let profile {
            modelLabel.stringValue = LT("Assistant", "assistant.chat.model_format", profile.model, profile.name)
        } else {
            modelLabel.stringValue = ""
        }
        if activeRequestID == nil && !chatService.isStreaming && pendingDeleteID == nil {
            statusLabel.stringValue = LT("Assistant", "assistant.chat.status.ready")
        }
        updateControls()
        updateAgentControls()
    }

    // MARK: - 控件状态

    private func updateControls() {
        let streaming = activeRequestID != nil || chatService.isStreaming
        let hasProvider = configStore.defaultProfile != nil
        let inputIsEmpty = inputTextView.string
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        sendButton.isEnabled = hasProvider && !streaming
            && pendingDeleteID == nil
            && currentConversationID != nil
            && !inputIsEmpty
        stopButton.isEnabled = streaming
        newConversationButton.isEnabled = pendingDeleteID == nil
        deleteConversationButton.isEnabled = pendingDeleteID == nil
            && tableView.selectedRow >= 0
            && !summaries.isEmpty
    }

    private func refreshPlaceholder() {
        inputPlaceholderLabel.isHidden = !inputTextView.string.isEmpty
        updateControls()
    }

    // MARK: - 发送 / 停止

    private func sendCurrentMessage() {
        guard pendingDeleteID == nil else { return }
        let text = inputTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let conversationID = currentConversationID else { return }

        refreshProviderState()
        guard configStore.defaultProfile != nil else { return }

        do {
            // .started 事件会同步到达并登记 activeRequestID
            _ = try chatService.sendMessage(text, conversationID: conversationID) { [weak self] event in
                self?.handleEvent(event)
            }
            inputTextView.string = ""
            refreshPlaceholder()
        } catch {
            activeRequestID = nil
            loadConversations()
            renderConversation(id: conversationID)
            statusLabel.stringValue = error.localizedDescription
            updateControls()
        }
    }

    @objc private func sendClicked() {
        sendCurrentMessage()
    }

    @objc private func stopClicked() {
        guard activeRequestID != nil || chatService.isStreaming else { return }
        statusLabel.stringValue = LT("Assistant", "assistant.chat.status.stopping")
        chatService.cancel()
        updateControls()
    }

    // MARK: - 事件处理（requestID/conversationID 过滤防串流）

    private func handleEvent(_ event: ChatServiceEvent) {
        switch event {
        case .started(let requestID, let conversation):
            activeRequestID = requestID
            statusLabel.stringValue = LT("Assistant", "assistant.chat.status.generating")
            loadConversations()
            if conversation.id == currentConversationID {
                renderTranscript(conversation: conversation)
            }
            updateControls()

        case .textDelta(let requestID, let conversationID, let text):
            guard requestID == activeRequestID else { return }
            guard conversationID == currentConversationID else { return }
            appendStreamingText(text)

        case .usage:
            break

        case .completed(let requestID, let conversation, _):
            guard requestID == activeRequestID else { return }
            activeRequestID = nil
            statusLabel.stringValue = LT("Assistant", "assistant.chat.status.done")
            loadConversations()
            if conversation.id == currentConversationID {
                renderTranscript(conversation: conversation)
            }
            resolvePendingDeleteIfReady()
            updateControls()

        case .failed(let requestID, let conversationID, let error, let conversation):
            guard requestID == activeRequestID else { return }
            activeRequestID = nil
            statusLabel.stringValue = error.localizedDescription
            loadConversations()
            if conversationID == currentConversationID {
                renderTranscript(conversation: conversation)
            }
            resolvePendingDeleteIfReady()
            updateControls()

        case .cancelled(let requestID, let conversationID, let conversation):
            guard requestID == activeRequestID else { return }
            activeRequestID = nil
            statusLabel.stringValue = LT("Assistant", "assistant.chat.status.stopped")
            loadConversations()
            if conversationID == currentConversationID {
                renderTranscript(conversation: conversation)
            }
            resolvePendingDeleteIfReady()
            updateControls()
        }
    }

    // MARK: - 新建 / 删除会话

    @objc private func newConversationClicked() {
        guard pendingDeleteID == nil else { return }
        do {
            let conversation = try conversationStore.create()
            currentConversationID = conversation.id
            loadConversations()
            renderConversation(id: conversation.id)
            statusLabel.stringValue = LT("Assistant", "assistant.chat.status.ready")
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
    }

    @objc private func deleteConversationClicked() {
        guard pendingDeleteID == nil else { return }
        let row = tableView.selectedRow
        guard row >= 0, row < summaries.count, let window else { return }
        let summary = summaries[row]
        let title = summary.title.isEmpty
            ? LT("Assistant", "assistant.conversations.untitled")
            : summary.title

        let alert = NSAlert()
        alert.messageText = LT("Assistant", "assistant.conversations.delete_title")
        alert.informativeText = LT("Assistant", "assistant.conversations.delete_message", title)
        alert.addButton(withTitle: LT("Assistant", "assistant.conversations.delete_confirm"))
        alert.addButton(withTitle: LT("Assistant", "assistant.conversations.delete_cancel"))
        alert.buttons.first?.hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.beginDeleteConversation(id: summary.id)
        }
    }

    /// 删除正在生成的会话：先 cancel，等终态事件再删除
    private func beginDeleteConversation(id: UUID) {
        guard pendingDeleteID == nil else { return }
        if chatService.streamingConversationID == id {
            pendingDeleteID = id
            statusLabel.stringValue = LT("Assistant", "assistant.chat.status.stopping")
            chatService.cancel()
            updateControls()
            // 兜底：终态事件缺失时 2 秒后重试
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.pendingDeleteID == id, !self.chatService.isStreaming else { return }
                self.performDeleteConversation(id: id)
            }
        } else {
            performDeleteConversation(id: id)
        }
    }

    private func resolvePendingDeleteIfReady() {
        guard let id = pendingDeleteID, !chatService.isStreaming else { return }
        performDeleteConversation(id: id)
    }

    private func performDeleteConversation(id: UUID) {
        pendingDeleteID = nil
        do {
            try conversationStore.delete(id: id)
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
        if currentConversationID == id {
            currentConversationID = nil
        }
        loadConversations()
        statusLabel.stringValue = LT("Assistant", "assistant.chat.status.ready")
    }

    // MARK: - 空态 / 主题 / 输入

    @objc private func openAISettingsClicked() {
        onOpenAISettings?()
    }

    private func themeDidChange() {
        // 流式生成中不从磁盘重渲染，避免丢失未落盘的增量文本
        guard activeRequestID == nil else { return }
        if let id = currentConversationID {
            renderConversation(id: id)
        }
    }

    func textDidChange(_ notification: Notification) {
        if (notification.object as? NSTextView) === agentInputTextView {
            agentInputPlaceholderLabel.isHidden = agentInputTextView.string.isEmpty
            updateAgentControls()
            return
        }
        refreshPlaceholder()
    }
}
