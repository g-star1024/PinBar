import Cocoa

/// AI 助手窗口：顶部「对话 / Agent」切换。
/// 关窗仅 orderOut（windowShouldClose 返回 false），保留会话、输入与当前 tab；
/// 再次 show 恢复上次 tab。文案一律 LT("Assistant", ...)。
///
/// 职责按 extension 拆分（同目录 + 前缀文件）：
/// - +AgentUI / +AgentRuntime / +AgentTimeline：Agent 页界面、运行与时间线
/// - +Conversations：侧栏、表格数据源、搜索、重命名、删除
/// - +ChatUI / +ChatRuntime：对话列界面、发送、流式事件、输入回调
final class AIAssistantWindowController: NSWindowController,
                                          NSWindowDelegate,
                                          NSTableViewDataSource,
                                          NSTableViewDelegate,
                                          NSTextViewDelegate {

    static let shared = AIAssistantWindowController()

    /// 空态「打开 AI 设置」入口，由外部接线（如设置窗口 AI 分栏）
    var onOpenAISettings: (() -> Void)?

    enum AssistantTab: Int {
        case chat = 0
        case agent = 1
    }

    // MARK: 数据与依赖

    let configStore: AIConfigStore
    let conversationStore: ConversationStore
    let keychain: KeychainStoring
    let chatService: ChatService
    let agentClient = AIClient()

    var summaries: [ConversationSummary] = []
    /// 搜索过滤后的会话；nil 表示未启用搜索，显示全部。
    var filteredSummaries: [ConversationSummary]?
    var currentConversationID: UUID?
    var lastTab: AssistantTab = .chat
    var isUpdatingTableSelection = false
    var themeObserver: NSObjectProtocol?

    /// 表格实际数据源（搜索态用过滤结果）。
    var displayedSummaries: [ConversationSummary] {
        filteredSummaries ?? summaries
    }

    // MARK: Agent 页状态

    /// 一次 Agent 任务的运行态：编排器 + 审批协调器（保持审批视图存活）。
    struct AgentRunState {
        let orchestrator: AgentOrchestrator
        let approvalCoordinator: AgentApprovalCoordinator
    }

    /// nil = 未选择（默认），提示用户先选择工作目录。
    var agentWorkingDirectory: URL?
    var agentRun: AgentRunState?

    /// 事件按 requestID/conversationID 过滤，防止串流
    var activeRequestID: UUID?
    /// 删除正在生成的会话：先 cancel，等终态事件再真正删除
    var pendingDeleteID: UUID?
    /// 本次会话选中启用的技能（豆包/Trae 式：作为 system 指引注入下一条消息，不落盘）。
    var selectedSkillIdentifier: String?
    var selectedSkillName: String?

    let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    // MARK: 视图

    lazy var tabSegment = SettingsSegmentedControl(items: [LT("Assistant", "assistant.tab.chat"),
                                                          LT("Assistant", "assistant.tab.agent")],
                                                   assistantMetrics: true)
    let statusDot = SettingsStatusDot(state: .connected)
    let sidebarModelIcon = SettingsGradientIcon(size: 25, cornerRadius: 7)
    let sidebarModelLabel = NSTextField(labelWithString: "")
    let sidebarModelKindLabel = NSTextField(labelWithString: "")
    let chatPage = AIAssistantSurface(background: AIAssistantTheme.windowBackground)
    /// 会话侧栏：毛玻璃材质（v0.9.8 视觉重设计）
    let sidebar = AIAssistantSurface(background: AIAssistantTheme.sidebarBackground)
    let conversationsLabel = NSTextField(labelWithString: LT("Assistant", "assistant.conversations.header"))
    let newConversationButton = NSButton()
    let deleteConversationButton = NSButton()
    let searchField = PBPreviewSearchField()
    let tableView = NSTableView()
    let conversationsEmptyLabel = NSTextField(wrappingLabelWithString: LT("Assistant", "assistant.conversations.empty"))
    let sidebarSeparator = DynamicColorView(frame: .zero)
    let chatColumn = AIAssistantSurface(background: AIAssistantTheme.surface)
    let chatHeaderView = DynamicColorView(frame: .zero)
    let chatHeaderTitleLabel = NSTextField(labelWithString: LT("Assistant", "assistant.chat.header.title"))
    let chatHeaderSubtitleLabel = NSTextField(labelWithString: "")
    let modelLabel = NSTextField(labelWithString: "")
    let statusLabel = NSTextField(labelWithString: "")
    let messageStream = ChatMessageStreamView(visualStyle: .assistant)
    lazy var inputCard = AIComposerCard(style: .assistant)
    let inputScroll = NSScrollView()
    let inputTextView = AssistantInputTextView(frame: .zero)
    let inputPlaceholderLabel = NSTextField(labelWithString: LT("Assistant", "assistant.chat.input_placeholder"))
    /// 输入卡底部工具条：技能调用 + 模型切换（豆包/Trae 式）。
    let chatToolbar = NSView()
    let skillButton = NSButton(title: LT("Assistant", "assistant.chat.skill.none"), target: nil, action: nil)
    let modelButton = NSButton(title: LT("Assistant", "assistant.chat.model.none"), target: nil, action: nil)
    let agentSkillButton = NSButton(title: LT("Assistant", "assistant.chat.skill.none"), target: nil, action: nil)
    let agentModelButton = NSButton(title: LT("Assistant", "assistant.chat.model.none"), target: nil, action: nil)
    let sendButton = AIComposerIconButton(title: LT("Assistant", "assistant.chat.send"), target: nil, action: nil)
    let stopButton = NSButton(title: LT("Assistant", "assistant.chat.stop"), target: nil, action: nil)
    let emptyStateContainer = AIClickThroughView()
    let emptyStateStack = NSStackView()
    let emptyTitleLabel = NSTextField(labelWithString: "")
    let emptyMessageLabel = NSTextField(wrappingLabelWithString: "")
    let emptySettingsButton = NSButton()
    let emptySuggestionsStack = NSStackView()

    // MARK: Agent 页视图

    let agentContainer = AIAssistantSurface(background: AIAssistantTheme.surface)
    let agentEmptyContainer = NSView()
    let agentEmptyStack = NSStackView()
    let agentMainView = NSView()
    let agentWorkdirTitleLabel = NSTextField(labelWithString: LT("Assistant", "assistant.agent.workdir.label"))
    let agentWorkdirPathLabel = NSTextField(labelWithString: LT("Assistant", "assistant.agent.workdir.none"))
    let agentChooseDirButton = NSButton(title: LT("Assistant", "assistant.agent.workdir.choose"), target: nil, action: nil)
    let agentSandboxButton = NSButton(checkboxWithTitle: LT("Assistant", "assistant.agent.sandbox.enabled"), target: nil, action: nil)
    let agentTimelineScroll = NSScrollView()
    let agentTimelineView = NSTextView(frame: .zero)
    let agentTimelineStack = NSStackView()
    let agentTaskEmptyLabel = NSTextField(wrappingLabelWithString: LT("Assistant", "assistant.agent.timeline.empty"))
    let agentWorkdirCard = AIAssistantCard(subtle: true)
    var agentCurrentRoundCard: AIAssistantCard?
    var agentCurrentRoundQueryLabel: NSTextField?
    var agentRoundCount = 0
    var agentUserTaskText = ""
    var pendingRecipe: AIRecipe?
    var pendingResume: AgentTaskRecord?
    var agentRequestedTools = Set<String>()
    let agentApprovalContainer = NSView()
    lazy var agentInputCard = AIComposerCard(style: .agent)
    let agentInputScroll = NSScrollView()
    let agentInputTextView = AssistantInputTextView(frame: .zero)
    let agentInputPlaceholderLabel = NSTextField(labelWithString: LT("Assistant", "assistant.agent.input_placeholder"))
    let agentSendButton = AIComposerIconButton(title: LT("Assistant", "assistant.agent.send"), target: nil, action: nil)
    let agentStopButton = NSButton(title: LT("Assistant", "assistant.agent.stop"), target: nil, action: nil)
    let agentSnapshotButton = NSButton(title: L("ai.screenshot.attach"), target: nil, action: nil)
    let agentSaveRecipeButton = NSButton(title: L("ai.recipe.save_current"), target: nil, action: nil)
    let agentSavePageButton = NSButton(title: L("ai.knowledge.save_page"), target: nil, action: nil)
    let agentResumeButton = NSButton(title: L("ai.task.resume"), target: nil, action: nil)
    let agentTaskHistoryButton = NSButton(title: L("ai.task.history"), target: nil, action: nil)
    var pendingSnapshot: AIPageSnapshot?

    // MARK: - 生命周期

    init(configStore: AIConfigStore = AIConfigStore(),
         conversationStore: ConversationStore = ConversationStore(),
         keychain: KeychainStoring = KeychainStore(),
         chatService: ChatService? = nil) {
        self.configStore = configStore
        self.conversationStore = conversationStore
        self.keychain = keychain
        self.chatService = chatService ?? ChatService(
            configStore: configStore,
            conversationStore: conversationStore,
            keychain: keychain,
            client: AIClient()
        )
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 660),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 760, height: 500)
        window.title = LT("Assistant", "assistant.title")
        window.setFrameAutosaveName("AIAssistantWindow")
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
        if let window {
            // 高度钳制：历史 frame 或异常布局可能让窗口超出屏幕，导致看不到底部输入框。
            let screen = window.screen ?? NSScreen.main
            if let maxH = screen?.visibleFrame.height, window.frame.height > maxH {
                var frame = window.frame
                frame.size.height = maxH
                frame.origin.y = frame.maxY - maxH
                window.setFrame(frame, display: true)
            }
            if window.isVisible != true {
                window.center()
            }
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 直达对话页
    func showChat() {
        showAssistant()
        selectTab(.chat)
    }

    // MARK: - Tab 切换

    func selectTab(_ tab: AssistantTab) {
        lastTab = tab
        tabSegment.select(index: tab.rawValue)
        switch tab {
        case .chat:
            chatPage.isHidden = false
            chatColumn.isHidden = false
            agentContainer.isHidden = true
        case .agent:
            // chatPage 同时承载会话侧栏；只隐藏聊天列，避免切换时侧栏消失、
            // 主区域横向跳变。Agent 容器从侧栏分隔线右侧开始。
            chatPage.isHidden = false
            chatColumn.isHidden = true
            agentContainer.isHidden = false
        }
    }

    @objc private func tabSegmentChanged(_ sender: NSSegmentedControl) {
        selectTab(AssistantTab(rawValue: sender.selectedSegment) ?? .chat)
    }

    // MARK: - 窗口行为：关窗仅 orderOut

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.makeFirstResponder(nil)
        sender.orderOut(nil)
        return false
    }

    func windowDidBecomeKey(_ notification: Notification) {
        refreshProviderState()
        loadConversations()
    }

    // MARK: - 界面骨架（各子页构建见 extension）

    private func buildInterface() {
        guard let window else { return }
        let content = DynamicColorView(frame: NSRect(x: 0, y: 0, width: 980, height: 660))
        content.dynamicBackgroundColor = AIAssistantTheme.windowBackground
        window.backgroundColor = AIAssistantTheme.windowBackground
        window.contentView = content

        let headerHeight: CGFloat = 53
        tabSegment.onChange = { [weak self] index in
            guard let tab = AssistantTab(rawValue: index) else { return }
            self?.selectTab(tab)
        }
        content.addSubview(tabSegment)

        let headerSeparator = AIAssistantSurface(background: AIAssistantTheme.line)
        headerSeparator.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(headerSeparator)

        // 模型与状态统一放在顶栏右侧，宽度不足时优先保留模型名。
        modelLabel.font = .systemFont(ofSize: Typography.body, weight: .medium)
        modelLabel.textColor = ThemeManager.accent
        modelLabel.lineBreakMode = .byTruncatingTail
        modelLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        modelLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        modelLabel.translatesAutoresizingMaskIntoConstraints = false
        let modelChipIcon = NSImageView()
        modelChipIcon.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        modelChipIcon.contentTintColor = ThemeManager.accent
        modelChipIcon.translatesAutoresizingMaskIntoConstraints = false
        let topModelChip = DynamicColorView()
        topModelChip.wantsLayer = true
        topModelChip.layer?.cornerRadius = 7
        topModelChip.layer?.cornerCurve = .continuous
        topModelChip.dynamicBackgroundColor = AIAssistantTheme.accentSoft(for: topModelChip.effectiveAppearance)
        topModelChip.translatesAutoresizingMaskIntoConstraints = false
        topModelChip.addSubview(modelChipIcon)
        topModelChip.addSubview(modelLabel)
        content.addSubview(topModelChip)

        statusLabel.font = .systemFont(ofSize: Typography.body)
        statusLabel.textColor = AIAssistantTheme.text3(for: statusLabel.effectiveAppearance)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(statusDot)
        content.addSubview(statusLabel)

        chatPage.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(chatPage)
        agentContainer.translatesAutoresizingMaskIntoConstraints = false
        agentContainer.isHidden = true
        chatPage.addSubview(agentContainer)

        NSLayoutConstraint.activate([
            headerSeparator.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            headerSeparator.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            headerSeparator.topAnchor.constraint(equalTo: content.topAnchor, constant: headerHeight),
            headerSeparator.heightAnchor.constraint(equalToConstant: 1),

            tabSegment.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Spacing.l),
            tabSegment.centerYAnchor.constraint(equalTo: content.topAnchor, constant: headerHeight / 2),

            statusLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Spacing.l),
            statusLabel.centerYAnchor.constraint(equalTo: tabSegment.centerYAnchor),
            statusDot.trailingAnchor.constraint(equalTo: statusLabel.leadingAnchor, constant: -6),
            statusDot.centerYAnchor.constraint(equalTo: tabSegment.centerYAnchor),
            topModelChip.trailingAnchor.constraint(equalTo: statusDot.leadingAnchor, constant: -12),
            topModelChip.centerYAnchor.constraint(equalTo: tabSegment.centerYAnchor),
            topModelChip.leadingAnchor.constraint(greaterThanOrEqualTo: tabSegment.trailingAnchor, constant: Spacing.m),
            topModelChip.heightAnchor.constraint(equalToConstant: 23),
            modelChipIcon.leadingAnchor.constraint(equalTo: topModelChip.leadingAnchor, constant: 9),
            modelChipIcon.centerYAnchor.constraint(equalTo: topModelChip.centerYAnchor),
            modelChipIcon.widthAnchor.constraint(equalToConstant: 11),
            modelChipIcon.heightAnchor.constraint(equalToConstant: 11),
            modelLabel.leadingAnchor.constraint(equalTo: modelChipIcon.trailingAnchor, constant: 5),
            modelLabel.trailingAnchor.constraint(equalTo: topModelChip.trailingAnchor, constant: -10),
            modelLabel.centerYAnchor.constraint(equalTo: topModelChip.centerYAnchor),

            chatPage.topAnchor.constraint(equalTo: headerSeparator.bottomAnchor),
            chatPage.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            chatPage.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            chatPage.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])

        buildSidebar()
        NSLayoutConstraint.activate([
            agentContainer.topAnchor.constraint(equalTo: chatPage.topAnchor),
            agentContainer.leadingAnchor.constraint(equalTo: sidebarSeparator.trailingAnchor),
            agentContainer.trailingAnchor.constraint(equalTo: chatPage.trailingAnchor),
            agentContainer.bottomAnchor.constraint(equalTo: chatPage.bottomAnchor)
        ])
        buildChatColumn()
        buildEmptyState()
        buildAgentPage()
        refreshPlaceholder()
    }
}
