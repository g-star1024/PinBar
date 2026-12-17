import AppKit

/// 访问窗 AI 沉浸会话覆盖层视图：顶部栏 + 消息流 + 输入卡 + 无服务空态。
/// 只负责渲染与交互回调，会话和流式状态由 BrowserChatOverlayController 管理。
final class BrowserChatOverlayView: DynamicColorView {

    let closeButton = NSButton()
    let newConversationButton = NSButton()
    let inputCard = BrowserChatInputCard()

    var onClose: (() -> Void)?
    var onNewConversation: (() -> Void)?
    var onSend: (() -> Void)?
    var onStop: (() -> Void)?
    var onSkillPickerRequested: ((NSButton) -> Void)?
    var onModelPickerRequested: ((NSButton) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onRetry: (() -> Void)?
    var onSuggestion: ((String) -> Void)?
    var onExportTables: (() -> Void)?
    private(set) lazy var exportTablesButton = NSButton(
        title: LT("Assistant", "assistant.overlay.export_tables"),
        target: self, action: #selector(exportTablesClicked))

    private let topBar = DynamicColorView()
    private let contentColumn = NSView()
    private let titleLabel = NSTextField(labelWithString: LT("Assistant", "assistant.title"))
    private let statusLabel = NSTextField(labelWithString: "")
    private(set) lazy var messageStream = ChatMessageStreamView(visualStyle: .overlay)
    private let contextLabel = NSTextField(labelWithString: "")
    private let contextHost = DynamicColorView()
    private let stateContainer = NSView()
    private let emptyStateStack = NSStackView()
    private let unavailableStateStack = NSStackView()
    private let errorStateStack = NSStackView()
    private var errorMessageLabel: NSTextField!
    private let suggestionsStack = NSStackView()
    private var stateConstraints: [NSStackView: [NSLayoutConstraint]] = [:]

    private(set) var hasProvider = true
    private(set) var isStreaming = false
    private(set) var connectionError: String?
    private var hasMessages = false
    var showsEmptySuggestions: Bool { !emptyStateStack.isHidden }
    var showsUnavailableState: Bool { !unavailableStateStack.isHidden }
    var showsConnectionError: Bool { !errorStateStack.isHidden }
    var visibleErrorMessage: String? { showsConnectionError ? errorMessageLabel.stringValue : nil }
    var pageContextText: String { contextLabel.stringValue }
    private var suggestionButtons: [NSButton] {
        emptyStateStack.arrangedSubviews.compactMap { $0 as? NSStackView }
            .flatMap(\.arrangedSubviews)
            .compactMap { $0 as? NSButton }
    }

    private var pageSuggestionViews: [OverlayPageSuggestionButton] {
        emptyStateStack.arrangedSubviews.compactMap { $0 as? NSStackView }
            .flatMap(\.arrangedSubviews)
            .compactMap { $0 as? OverlayPageSuggestionButton }
    }

    var suggestionTitles: [String] { suggestionButtons.map(\.title) }

    #if DEBUG
    func debugClickSuggestion(at index: Int) {
        let buttons = suggestionButtons
        guard buttons.indices.contains(index) else { return }
        suggestionClicked(buttons[index])
    }

    func debugSuggestionFrames() -> [NSRect] { pageSuggestionViews.map(\.frame) }

    func debugClickRetry() { retryClicked() }
    #endif

    var statusText: String {
        get { statusLabel.stringValue }
        set { statusLabel.stringValue = newValue }
    }

    var inputText: String {
        get { inputCard.inputText }
        set { inputCard.inputText = newValue }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        buildInterface(embedded: false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: 状态切换

    func updateState(hasProvider: Bool, streaming: Bool) {
        self.hasProvider = hasProvider
        self.isStreaming = streaming
        statusLabel.stringValue = hasProvider
            ? (connectionError == nil ? "已连接" : "连接异常")
            : "尚未配置模型"
        updateVisibility()
        updateControls()
    }

    func showConnectionError(_ message: String?) {
        connectionError = message
        errorMessageLabel.stringValue = message ?? "请求中断，请检查网络或模型服务后重试。"
        updateVisibility()
    }

    func clearConnectionError() {
        connectionError = nil
        updateVisibility()
    }

    func updatePageContext(title: String?, host: String?) {
        let pageName = [title, host].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "当前页面"
        contextLabel.stringValue = LT("Assistant", "assistant.overlay.page_context", pageName)
        contextHost.isHidden = false
    }

    private func updateVisibility() {
        let showMessages = hasMessages && connectionError == nil
        messageStream.isHidden = !showMessages
        emptyStateStack.isHidden = !hasProvider || hasMessages || connectionError != nil
        unavailableStateStack.isHidden = hasProvider
        errorStateStack.isHidden = !hasProvider || connectionError == nil
        stateContainer.isHidden = showMessages
        inputCard.isHidden = !hasProvider
        suggestionsStack.isHidden = !hasProvider || connectionError != nil
        for (stack, constraints) in stateConstraints {
            constraints.forEach { $0.isActive = !stack.isHidden }
        }
    }

    func updateControls() {
        inputCard.updateControls(hasProvider: hasProvider, streaming: isStreaming)
    }

    func updateSkillSelection(name: String?) {
        inputCard.updateSkill(title: name)
    }

    func updateModelSelection(name: String?) {
        inputCard.updateModel(title: name)
    }

    // MARK: 界面构建

    private func buildInterface(embedded: Bool) {
        setAccessibilityIdentifier("pinbar.ai.overlay")
        wantsLayer = true
        layer?.cornerRadius = 0
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0
        dynamicBackgroundColor = .textBackgroundColor
        dynamicBorderColor = NSColor.separatorColor.withDynamicAlphaComponent(0.65)
        buildTopBar()
        contentColumn.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentColumn)
        let preferredWidth = contentColumn.widthAnchor.constraint(equalToConstant: 760)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            contentColumn.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            contentColumn.bottomAnchor.constraint(equalTo: bottomAnchor),
            contentColumn.centerXAnchor.constraint(equalTo: centerXAnchor),
            contentColumn.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 20),
            contentColumn.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
            contentColumn.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40),
            preferredWidth
        ])
        buildContextBar()
        buildTranscript()
        buildSuggestions()
        buildInputCard()
        buildEmptyState()
    }

    private func buildTopBar() {
        topBar.wantsLayer = true
        topBar.dynamicBackgroundColor = .textBackgroundColor
        topBar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topBar)

        titleLabel.font = Typography.subhead(.bold)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(titleLabel)

        statusLabel.font = Typography.caption()
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(statusLabel)

        closeButton.bezelStyle = .inline
        closeButton.isBordered = false
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(closeButton)

        // 新开对话：清空当前会话回到空态（历史仍在侧栏/存储中，仅覆盖层回空态）。
        newConversationButton.bezelStyle = .inline
        newConversationButton.isBordered = false
        newConversationButton.image = NSImage(systemSymbolName: "plus.bubble",
                                              accessibilityDescription: nil)
        newConversationButton.contentTintColor = .secondaryLabelColor
        newConversationButton.target = self
        newConversationButton.action = #selector(newConversationClicked)
        newConversationButton.setAccessibilityLabel(
            LT("Assistant", "assistant.chat.new_conversation"))
        newConversationButton.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(newConversationButton)

        let separator = DynamicColorView()
        separator.dynamicBackgroundColor = .separatorColor
        separator.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(separator)

        NSLayoutConstraint.activate([
            topBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBar.topAnchor.constraint(equalTo: topAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 48),

            titleLabel.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 20),
            titleLabel.topAnchor.constraint(equalTo: topBar.topAnchor, constant: 8),
            statusLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            statusLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: newConversationButton.leadingAnchor,
                                                   constant: -Spacing.s),

            newConversationButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor,
                                                            constant: -Spacing.s),
            newConversationButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            newConversationButton.widthAnchor.constraint(equalToConstant: 28),
            newConversationButton.heightAnchor.constraint(equalToConstant: 28),

            closeButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -20),
            closeButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 28),
            closeButton.heightAnchor.constraint(equalToConstant: 28),

            separator.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    private func buildContextBar() {
        contextHost.dynamicBackgroundColor = AIAssistantTheme.surfaceSubtle
        contextHost.translatesAutoresizingMaskIntoConstraints = false
        contextHost.wantsLayer = true
        contextHost.layer?.cornerRadius = 7
        contextHost.addSubview(contextLabel)
        contextLabel.font = .systemFont(ofSize: 9.5)
        contextLabel.textColor = .secondaryLabelColor
        contextLabel.lineBreakMode = .byTruncatingTail
        contextLabel.setContentHuggingPriority(.required, for: .horizontal)
        contextLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        contextLabel.identifier = NSUserInterfaceItemIdentifier("pinbar.overlay.context.title")
        contextLabel.translatesAutoresizingMaskIntoConstraints = false
        let badge = NSTextField(labelWithString: LT("Assistant", "assistant.overlay.page_badge"))
        badge.font = .systemFont(ofSize: 9.5, weight: .medium)
        badge.textColor = ThemeManager.accent
        badge.translatesAutoresizingMaskIntoConstraints = false
        contextHost.addSubview(badge)
        contentColumn.addSubview(contextHost)
        NSLayoutConstraint.activate([
            contextHost.topAnchor.constraint(equalTo: contentColumn.topAnchor, constant: 10),
            contextHost.leadingAnchor.constraint(equalTo: contentColumn.leadingAnchor),
            contextHost.trailingAnchor.constraint(equalTo: contentColumn.trailingAnchor),
            contextHost.heightAnchor.constraint(equalToConstant: 29),
            contextLabel.leadingAnchor.constraint(equalTo: contextHost.leadingAnchor, constant: 9),
            contextLabel.centerYAnchor.constraint(equalTo: contextHost.centerYAnchor),
            contextLabel.trailingAnchor.constraint(lessThanOrEqualTo: badge.leadingAnchor, constant: -8),
            badge.trailingAnchor.constraint(equalTo: contextHost.trailingAnchor, constant: -9),
            badge.centerYAnchor.constraint(equalTo: contextHost.centerYAnchor)
        ])
    }

    private func buildTranscript() {
        messageStream.translatesAutoresizingMaskIntoConstraints = false
        contentColumn.addSubview(messageStream)
        NSLayoutConstraint.activate([
            messageStream.topAnchor.constraint(equalTo: contextHost.bottomAnchor),
            messageStream.leadingAnchor.constraint(equalTo: contentColumn.leadingAnchor),
            messageStream.trailingAnchor.constraint(equalTo: contentColumn.trailingAnchor)
        ])
    }

    private func buildSuggestions() {
        suggestionsStack.orientation = .horizontal
        suggestionsStack.alignment = .centerY
        suggestionsStack.spacing = 5
        suggestionsStack.translatesAutoresizingMaskIntoConstraints = false
        for title in ["总结页面", "提取待办", "翻译要点"] {
            let button = NSButton(title: title, target: self, action: #selector(suggestionClicked(_:)))
            button.applyAssistantStyle(.suggestion)
            button.font = .systemFont(ofSize: 9.5)
            button.setContentHuggingPriority(.required, for: .horizontal)
            suggestionsStack.addArrangedSubview(button)
        }
        exportTablesButton.applyAssistantStyle(.suggestion)
        exportTablesButton.font = .systemFont(ofSize: 9.5)
        suggestionsStack.addArrangedSubview(exportTablesButton)
        contentColumn.addSubview(suggestionsStack)
        NSLayoutConstraint.activate([
            suggestionsStack.leadingAnchor.constraint(equalTo: contentColumn.leadingAnchor),
            suggestionsStack.trailingAnchor.constraint(lessThanOrEqualTo: contentColumn.trailingAnchor),
            suggestionsStack.heightAnchor.constraint(equalToConstant: 22)
        ])
    }

    private func buildInputCard() {
        inputCard.translatesAutoresizingMaskIntoConstraints = false
        contentColumn.addSubview(inputCard)
        inputCard.onSend = { [weak self] in self?.onSend?() }
        inputCard.onStop = { [weak self] in self?.onStop?() }
        inputCard.onTextChange = { [weak self] in self?.updateControls() }
        inputCard.onSkillPickerRequested = { [weak self] anchor in
            self?.onSkillPickerRequested?(anchor)
        }
        inputCard.onModelPickerRequested = { [weak self] anchor in
            self?.onModelPickerRequested?(anchor)
        }

        NSLayoutConstraint.activate([
            suggestionsStack.topAnchor.constraint(equalTo: messageStream.bottomAnchor, constant: 4),
            suggestionsStack.bottomAnchor.constraint(equalTo: inputCard.topAnchor, constant: -8),
            inputCard.leadingAnchor.constraint(equalTo: contentColumn.leadingAnchor),
            inputCard.trailingAnchor.constraint(equalTo: contentColumn.trailingAnchor),
            inputCard.bottomAnchor.constraint(equalTo: contentColumn.bottomAnchor, constant: -22),
            inputCard.heightAnchor.constraint(equalToConstant: 89)
        ])
    }

    private func buildEmptyState() {
        stateContainer.translatesAutoresizingMaskIntoConstraints = false
        contentColumn.addSubview(stateContainer)
        NSLayoutConstraint.activate([
            stateContainer.topAnchor.constraint(equalTo: contextHost.bottomAnchor),
            stateContainer.leadingAnchor.constraint(equalTo: contentColumn.leadingAnchor),
            stateContainer.trailingAnchor.constraint(equalTo: contentColumn.trailingAnchor),
            stateContainer.bottomAnchor.constraint(equalTo: suggestionsStack.topAnchor)
        ])
        configureCenteredState(emptyStateStack,
                               icon: "sparkles",
                               title: "这个页面，想做点什么？",
                               message: "可以总结要点、提取待办，或结合当前页面继续追问。不会在未经确认时操作网页。")
        let actions = makeVerticalActions()
        for (index, title) in ["总结当前页面", "提取待办与关键结论", "解释页面中的技术内容"].enumerated() {
            let button = OverlayPageSuggestionButton(title: title, target: self,
                                                     action: #selector(suggestionClicked(_:)))
            button.identifier = NSUserInterfaceItemIdentifier("pinbar.overlay.empty.suggestion.\(index)")
            actions.addArrangedSubview(button)
            button.widthAnchor.constraint(equalTo: actions.widthAnchor).isActive = true
        }
        emptyStateStack.addArrangedSubview(actions)
        install(stateStack: emptyStateStack)

        configureCenteredState(unavailableStateStack,
                               icon: "cpu",
                               title: "先连接一个模型",
                               message: "配置 API Key 后即可在当前网页旁开始对话。Key 仅保存在本机钥匙串中。")
        let settingsButton = NSButton(title: "打开 AI 模型设置", target: self,
                                      action: #selector(settingsClicked))
        settingsButton.applyPrimaryStyle()
        settingsButton.heightAnchor.constraint(equalToConstant: 30).isActive = true
        unavailableStateStack.addArrangedSubview(settingsButton)
        install(stateStack: unavailableStateStack)

        configureCenteredState(errorStateStack,
                               icon: "exclamationmark.triangle",
                               title: "模型连接中断",
                               message: "请求中断，刚才的消息尚未完成。可以检查网络或模型服务后重试，已输入内容会保留。")
        let retryButton = NSButton(title: "重新连接", target: self, action: #selector(retryClicked))
        retryButton.applyPrimaryStyle()
        let errorSettings = NSButton(title: "检查模型设置", target: self,
                                     action: #selector(settingsClicked))
        errorSettings.applySubtleStyle()
        retryButton.heightAnchor.constraint(equalToConstant: 30).isActive = true
        errorSettings.heightAnchor.constraint(equalToConstant: 30).isActive = true
        let errorActions = NSStackView(views: [retryButton, errorSettings])
        errorActions.spacing = 8
        errorStateStack.addArrangedSubview(errorActions)
        install(stateStack: errorStateStack)
        updateVisibility()
    }

    private func makeVerticalActions() -> NSStackView {
        let actions = NSStackView()
        actions.orientation = .vertical
        actions.alignment = .leading
        actions.spacing = 6
        actions.translatesAutoresizingMaskIntoConstraints = false
        actions.widthAnchor.constraint(equalToConstant: 285).isActive = true
        return actions
    }

    private func configureCenteredState(_ stack: NSStackView,
                                         icon symbol: String,
                                         title: String,
                                         message: String) {
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.widthAnchor.constraint(equalToConstant: 30).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 30).isActive = true
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        let messageLabel = NSTextField(wrappingLabelWithString: message)
        messageLabel.font = .systemFont(ofSize: 10.5)
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.alignment = .center
        messageLabel.preferredMaxLayoutWidth = 280
        if stack === errorStateStack { errorMessageLabel = messageLabel }
        stack.addArrangedSubview(icon)
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(messageLabel)
    }

    private func install(stateStack: NSStackView) {
        stateStack.translatesAutoresizingMaskIntoConstraints = false
        stateContainer.addSubview(stateStack)
        stateStack.isHidden = true
        let constraints = [
            stateStack.leadingAnchor.constraint(greaterThanOrEqualTo: stateContainer.leadingAnchor, constant: 28),
            stateStack.trailingAnchor.constraint(lessThanOrEqualTo: stateContainer.trailingAnchor, constant: -28),
            stateStack.topAnchor.constraint(greaterThanOrEqualTo: stateContainer.topAnchor, constant: 12),
            stateStack.bottomAnchor.constraint(lessThanOrEqualTo: stateContainer.bottomAnchor, constant: -8),
            stateStack.centerXAnchor.constraint(equalTo: stateContainer.centerXAnchor),
            stateStack.centerYAnchor.constraint(equalTo: stateContainer.centerYAnchor)
        ]
        constraints.forEach { $0.priority = .defaultHigh }
        stateConstraints[stateStack] = constraints
        NSLayoutConstraint.activate(constraints)
    }

    // MARK: 消息渲染（气泡流，与独立助手窗口同一套排版）

    func renderTranscript(conversation: Conversation?) {
        messageStream.render(conversation: conversation)
        hasMessages = !(conversation?.messages.isEmpty ?? true)
        updateVisibility()
    }

    func beginStreaming(conversation: Conversation) {
        clearConnectionError()
        messageStream.beginStreaming(conversation: conversation)
        hasMessages = true
        updateVisibility()
    }

    func appendStreamingText(_ text: String) {
        messageStream.appendStreamText(text)
    }

    func endStreaming() {
        messageStream.endStreaming()
    }

    func focusInput() {
        window?.makeFirstResponder(inputCard.inputTextView)
    }

    @objc private func closeClicked() { onClose?() }
    @objc private func newConversationClicked() { onNewConversation?() }
    @objc private func settingsClicked() { onOpenSettings?() }
    @objc private func retryClicked() { onRetry?() }

    @objc private func suggestionClicked(_ sender: NSButton) {
        let title = sender.title
        let prompt: String
        switch title {
        case "提取待办", "提取待办与关键结论":
            prompt = "请结合当前页面，提取待办事项与关键结论，并按优先级列出。"
        case "翻译要点":
            prompt = "请结合当前页面，总结主要要点并翻译成英文。"
        case "解释页面中的技术内容":
            prompt = "请结合当前页面，解释其中的技术概念、关键步骤和注意事项。"
        default:
            prompt = "请总结当前页面的主要内容、核心观点和可执行建议。"
        }
        inputText = prompt
        onSuggestion?(prompt)
    }

    @objc private func exportTablesClicked() { onExportTables?() }
}

/// 页面建议行：整宽、33pt 高、左对齐；不套用共享按钮的最小宽度和居中规则。
private final class OverlayPageSuggestionButton: NSButton {
    init(title: String, target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        bezelStyle = .inline
        font = .systemFont(ofSize: 9.5, weight: .medium)
        contentTintColor = .secondaryLabelColor
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.borderColor = AIAssistantTheme.line.resolvedCGColor(for: effectiveAppearance)
        layer?.backgroundColor = AIAssistantTheme.surface.resolvedCGColor(for: effectiveAppearance)
        heightAnchor.constraint(equalToConstant: 33).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        // 背景由 layer 绘制；只绘制一次左对齐标题，避免 cell 再画一份居中文字。
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font as Any,
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph
        ]
        let textHeight = title.size(withAttributes: attributes).height
        let textRect = NSRect(x: 10, y: (bounds.height - textHeight) / 2,
                              width: max(0, bounds.width - 20), height: textHeight)
        title.draw(in: textRect, withAttributes: attributes)
    }
}
