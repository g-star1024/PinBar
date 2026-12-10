import AppKit

/// 访问窗 AI 沉浸会话覆盖层视图：顶部栏 + 消息流 + 输入卡 + 无服务空态。
/// 只负责渲染与交互回调，会话和流式状态由 BrowserChatOverlayController 管理。
final class BrowserChatOverlayView: DynamicColorView {

    let closeButton = NSButton()
    let inputCard = BrowserChatInputCard()

    var onClose: (() -> Void)?
    var onSend: (() -> Void)?
    var onStop: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    private let topBar = DynamicColorView()
    private let titleLabel = NSTextField(labelWithString: LT("Assistant", "assistant.title"))
    private let statusLabel = NSTextField(labelWithString: "")
    private let transcriptScroll = NSScrollView()
    private let transcriptView = ChatTranscriptRenderer.makeTranscriptView()
    private let emptyStateStack = NSStackView()

    private(set) var hasProvider = true
    private(set) var isStreaming = false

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
        buildInterface()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: 状态切换

    func updateState(hasProvider: Bool, streaming: Bool) {
        self.hasProvider = hasProvider
        self.isStreaming = streaming
        emptyStateStack.isHidden = hasProvider
        transcriptScroll.isHidden = !hasProvider
        inputCard.isHidden = !hasProvider
        updateControls()
    }

    func updateControls() {
        inputCard.updateControls(hasProvider: hasProvider, streaming: isStreaming)
    }

    // MARK: 界面构建

    private func buildInterface() {
        wantsLayer = true
        dynamicBackgroundColor = .windowBackgroundColor
        buildTopBar()
        buildTranscript()
        buildInputCard()
        buildEmptyState()
    }

    private func buildTopBar() {
        topBar.wantsLayer = true
        topBar.dynamicBackgroundColor = .windowBackgroundColor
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

        let separator = DynamicColorView()
        separator.dynamicBackgroundColor = .separatorColor
        separator.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(separator)

        NSLayoutConstraint.activate([
            topBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBar.topAnchor.constraint(equalTo: topAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 44),

            titleLabel.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: Spacing.l),
            titleLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: Spacing.s),
            statusLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor,
                                                   constant: -Spacing.s),

            closeButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -Spacing.s),
            closeButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 28),
            closeButton.heightAnchor.constraint(equalToConstant: 28),

            separator.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    private func buildTranscript() {
        transcriptScroll.drawsBackground = false
        transcriptScroll.hasVerticalScroller = true
        transcriptScroll.autohidesScrollers = true
        transcriptScroll.borderType = .noBorder
        transcriptScroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(transcriptScroll)
        transcriptScroll.documentView = transcriptView
    }

    private func buildInputCard() {
        inputCard.translatesAutoresizingMaskIntoConstraints = false
        addSubview(inputCard)
        inputCard.onSend = { [weak self] in self?.onSend?() }
        inputCard.onStop = { [weak self] in self?.onStop?() }
        inputCard.onTextChange = { [weak self] in self?.updateControls() }

        NSLayoutConstraint.activate([
            transcriptScroll.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            transcriptScroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.l),
            transcriptScroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.l),

            inputCard.topAnchor.constraint(equalTo: transcriptScroll.bottomAnchor, constant: Spacing.m),
            inputCard.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.l),
            inputCard.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.l),
            inputCard.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.m),
            inputCard.heightAnchor.constraint(equalToConstant: 96)
        ])
    }

    private func buildEmptyState() {
        emptyStateStack.orientation = .vertical
        emptyStateStack.alignment = .centerX
        emptyStateStack.spacing = Spacing.m
        emptyStateStack.translatesAutoresizingMaskIntoConstraints = false
        emptyStateStack.isHidden = true

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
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
        message.preferredMaxLayoutWidth = 320

        let button = NSButton(title: LT("Assistant", "assistant.empty.open_settings"),
                              target: self, action: #selector(settingsClicked))
        button.bezelStyle = .rounded

        emptyStateStack.addArrangedSubview(icon)
        emptyStateStack.addArrangedSubview(title)
        emptyStateStack.addArrangedSubview(message)
        emptyStateStack.addArrangedSubview(button)
        addSubview(emptyStateStack)

        NSLayoutConstraint.activate([
            emptyStateStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            emptyStateStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            emptyStateStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor,
                                                     constant: Spacing.xl),
            emptyStateStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor,
                                                      constant: -Spacing.xl)
        ])
    }

    // MARK: 消息渲染（排版复用 ChatTranscriptRenderer）

    func renderTranscript(conversation: Conversation?) {
        ChatTranscriptRenderer.render(conversation, into: transcriptView)
    }

    func appendStreamingText(_ text: String) {
        ChatTranscriptRenderer.append(text, into: transcriptView)
    }

    func focusInput() {
        window?.makeFirstResponder(inputCard.inputTextView)
    }

    @objc private func closeClicked() { onClose?() }
    @objc private func settingsClicked() { onOpenSettings?() }
}
