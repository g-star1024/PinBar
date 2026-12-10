import Cocoa

// MARK: - 对话列构建 / 空态 / 气泡流渲染

extension AIAssistantWindowController {

    func buildChatColumn() {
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

        messageStream.translatesAutoresizingMaskIntoConstraints = false
        chatColumn.addSubview(messageStream)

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

            messageStream.topAnchor.constraint(equalTo: modelLabel.bottomAnchor, constant: Spacing.m),
            messageStream.leadingAnchor.constraint(equalTo: chatColumn.leadingAnchor),
            messageStream.trailingAnchor.constraint(equalTo: chatColumn.trailingAnchor),

            inputCard.topAnchor.constraint(equalTo: messageStream.bottomAnchor, constant: Spacing.m),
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

    func buildEmptyState() {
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

    // MARK: 消息气泡流

    func renderTranscript(conversation: Conversation?) {
        messageStream.render(conversation: conversation)
    }

    func appendStreamingText(_ text: String) {
        messageStream.appendStreamText(text)
    }
}
