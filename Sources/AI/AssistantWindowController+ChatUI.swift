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

        // 输入卡底部工具条：技能调用 + 模型切换（豆包/Trae 式）。
        chatToolbar.translatesAutoresizingMaskIntoConstraints = false
        inputCard.addSubview(chatToolbar)

        skillButton.bezelStyle = .inline
        skillButton.isBordered = false
        skillButton.image = NSImage(systemSymbolName: "sparkles",
                                    accessibilityDescription: nil)
        skillButton.imagePosition = .imageLeading
        skillButton.font = Typography.caption()
        skillButton.contentTintColor = .secondaryLabelColor
        skillButton.target = self
        skillButton.action = #selector(skillButtonClicked)
        skillButton.translatesAutoresizingMaskIntoConstraints = false
        chatToolbar.addSubview(skillButton)

        modelButton.bezelStyle = .inline
        modelButton.isBordered = false
        modelButton.image = NSImage(systemSymbolName: "cpu",
                                    accessibilityDescription: nil)
        modelButton.imagePosition = .imageLeading
        modelButton.font = Typography.caption()
        modelButton.contentTintColor = .secondaryLabelColor
        modelButton.target = self
        modelButton.action = #selector(modelButtonClicked)
        modelButton.translatesAutoresizingMaskIntoConstraints = false
        chatToolbar.addSubview(modelButton)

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
            inputCard.heightAnchor.constraint(equalToConstant: 134),

            inputScroll.topAnchor.constraint(equalTo: inputCard.topAnchor, constant: Spacing.s + 2),
            inputScroll.leadingAnchor.constraint(equalTo: inputCard.leadingAnchor, constant: Spacing.m),
            inputScroll.trailingAnchor.constraint(equalTo: inputCard.trailingAnchor, constant: -Spacing.m),
            inputScroll.bottomAnchor.constraint(equalTo: chatToolbar.topAnchor, constant: -Spacing.s),

            inputPlaceholderLabel.leadingAnchor.constraint(equalTo: inputScroll.leadingAnchor, constant: 6),
            inputPlaceholderLabel.topAnchor.constraint(equalTo: inputScroll.topAnchor, constant: Spacing.s + 4),
            inputPlaceholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: inputCard.trailingAnchor, constant: -Spacing.m),

            chatToolbar.leadingAnchor.constraint(equalTo: inputCard.leadingAnchor, constant: Spacing.m),
            chatToolbar.trailingAnchor.constraint(lessThanOrEqualTo: stopButton.leadingAnchor, constant: -Spacing.s),
            chatToolbar.bottomAnchor.constraint(equalTo: inputCard.bottomAnchor, constant: -Spacing.s + 2),
            chatToolbar.heightAnchor.constraint(equalToConstant: 24),

            skillButton.leadingAnchor.constraint(equalTo: chatToolbar.leadingAnchor),
            skillButton.centerYAnchor.constraint(equalTo: chatToolbar.centerYAnchor),
            skillButton.heightAnchor.constraint(equalToConstant: 22),

            modelButton.leadingAnchor.constraint(equalTo: skillButton.trailingAnchor, constant: Spacing.s),
            modelButton.centerYAnchor.constraint(equalTo: chatToolbar.centerYAnchor),
            modelButton.heightAnchor.constraint(equalToConstant: 22),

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

    // MARK: 技能调用 / 模型切换（豆包/Trae 式输入卡工具条）

    /// 技能菜单：列出所有已启用技能，单击即选中，再次点「不使用技能」清除。
    @objc func skillButtonClicked() {
        let menu = NSMenu()
        let clearItem = NSMenuItem(
            title: LT("Assistant", "assistant.chat.skill.none"),
            action: #selector(skillMenuItemClicked(_:)), keyEquivalent: "")
        clearItem.target = self
        clearItem.representedObject = nil
        clearItem.state = selectedSkillIdentifier == nil ? .on : .off
        menu.addItem(clearItem)
        menu.addItem(.separator())

        let skills = SkillCoordinator.shared.enabledSkills()
        if skills.isEmpty {
            let empty = NSMenuItem(
                title: LT("Assistant", "assistant.chat.skill.empty"),
                action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for skill in skills {
                let item = NSMenuItem(title: skill.name,
                                      action: #selector(skillMenuItemClicked(_:)),
                                      keyEquivalent: "")
                item.target = self
                item.representedObject = skill.id
                item.state = selectedSkillIdentifier == skill.id ? .on : .off
                menu.addItem(item)
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: skillButton.bounds.maxY + 4),
                   in: skillButton)
    }

    @objc func skillMenuItemClicked(_ sender: NSMenuItem) {
        let identifier = sender.representedObject as? String
        selectedSkillIdentifier = identifier
        selectedSkillName = nil
        if let identifier,
           let skill = SkillCoordinator.shared.enabledSkills().first(where: { $0.id == identifier }) {
            selectedSkillName = skill.name
        }
        skillButton.title = selectedSkillName
            ?? LT("Assistant", "assistant.chat.skill.none")
    }

    /// 模型菜单：列出全部 provider 配置，选中即切换默认模型（与设置中心一致，全局生效）。
    @objc func modelButtonClicked() {
        try? configStore.load()
        let menu = NSMenu()
        let currentID = configStore.defaultProfile?.id
        for profile in configStore.profiles {
            let item = NSMenuItem(
                title: "\(profile.model) · \(profile.name)",
                action: #selector(modelMenuItemClicked(_:)), keyEquivalent: "")
            item.target = self
            // UUID 不是 plist 对象，representedObject 存 uuidString。
            item.representedObject = profile.id.uuidString
            item.state = profile.id == currentID ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: modelButton.bounds.maxY + 4),
                   in: modelButton)
    }

    @objc func modelMenuItemClicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let id = UUID(uuidString: raw) else { return }
        do {
            try configStore.setDefault(id: id)
            refreshProviderState()
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
    }
}
