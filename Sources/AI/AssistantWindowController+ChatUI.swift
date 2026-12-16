import Cocoa

// MARK: - 对话列构建 / 空态 / 气泡流渲染

extension AIAssistantWindowController {

    func buildChatColumn() {
        chatColumn.translatesAutoresizingMaskIntoConstraints = false
        chatPage.addSubview(chatColumn)

        // 模型与运行状态已上移到窗口顶栏，消息流从顶部开始。
        messageStream.translatesAutoresizingMaskIntoConstraints = false
        chatColumn.addSubview(messageStream)

        chatColumn.addSubview(inputCard)

        inputScroll.drawsBackground = false
        inputScroll.hasVerticalScroller = true
        inputScroll.autohidesScrollers = true
        inputScroll.borderType = .noBorder

        inputTextView.isRichText = false
        inputTextView.drawsBackground = false
        inputTextView.font = .systemFont(ofSize: Typography.body + 0.5)
        inputTextView.textColor = AIAssistantTheme.text
        inputTextView.insertionPointColor = ThemeManager.accent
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

        inputPlaceholderLabel.font = .systemFont(ofSize: Typography.body + 0.5)
        inputPlaceholderLabel.textColor = AIAssistantTheme.text3(for: inputPlaceholderLabel.effectiveAppearance)
        inputPlaceholderLabel.lineBreakMode = .byTruncatingTail
        inputPlaceholderLabel.translatesAutoresizingMaskIntoConstraints = false

        // 发送按钮：accent 圆形图标按钮（arrow.up），runtime 只切 isEnabled
        sendButton.image = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .bold))
        sendButton.imagePosition = .imageOnly
        sendButton.bezelStyle = .inline
        sendButton.isBordered = false
        sendButton.applyAssistantStyle(.primary, font: .systemFont(ofSize: Typography.body, weight: .bold))
        sendButton.layer?.cornerRadius = 8
        sendButton.target = self
        sendButton.action = #selector(sendClicked)
        sendButton.translatesAutoresizingMaskIntoConstraints = false

        stopButton.bezelStyle = .inline
        stopButton.isBordered = false
        stopButton.applyAssistantStyle(.secondary, font: .systemFont(ofSize: Typography.caption, weight: .medium))
        stopButton.target = self
        stopButton.action = #selector(stopClicked)
        stopButton.translatesAutoresizingMaskIntoConstraints = false

        // 输入卡底部工具条：技能调用 + 模型切换（豆包/Trae 式）。
        chatToolbar.translatesAutoresizingMaskIntoConstraints = false

        skillButton.image = NSImage(systemSymbolName: "sparkles",
                                    accessibilityDescription: nil)
        skillButton.imagePosition = .imageLeading
        skillButton.applyAssistantStyle(.ghost, font: .systemFont(ofSize: Typography.body, weight: .medium))
        skillButton.target = self
        skillButton.action = #selector(skillButtonClicked)
        skillButton.translatesAutoresizingMaskIntoConstraints = false
        chatToolbar.addSubview(skillButton)

        modelButton.image = NSImage(systemSymbolName: "cpu",
                                    accessibilityDescription: nil)
        modelButton.imagePosition = .imageLeading
        modelButton.applyAssistantStyle(.ghost, font: .systemFont(ofSize: Typography.body, weight: .medium))
        modelButton.target = self
        modelButton.action = #selector(modelButtonClicked)
        modelButton.translatesAutoresizingMaskIntoConstraints = false
        chatToolbar.addSubview(modelButton)

        chatHeaderView.translatesAutoresizingMaskIntoConstraints = false
        chatHeaderView.dynamicBackgroundColor = AIAssistantTheme.surface
        chatHeaderView.dynamicBorderColor = AIAssistantTheme.line
        chatHeaderView.layer?.borderWidth = 0
        let headerSeparator = DynamicColorView(frame: .zero)
        headerSeparator.translatesAutoresizingMaskIntoConstraints = false
        headerSeparator.dynamicBackgroundColor = AIAssistantTheme.line
        chatHeaderTitleLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        chatHeaderTitleLabel.textColor = AIAssistantTheme.text
        chatHeaderTitleLabel.lineBreakMode = .byTruncatingTail
        chatHeaderSubtitleLabel.font = .systemFont(ofSize: 9)
        chatHeaderSubtitleLabel.textColor = AIAssistantTheme.text3(for: chatHeaderSubtitleLabel.effectiveAppearance)
        chatHeaderSubtitleLabel.lineBreakMode = .byTruncatingTail
        let headerText = NSStackView(views: [chatHeaderTitleLabel, chatHeaderSubtitleLabel])
        headerText.orientation = .horizontal
        headerText.alignment = .firstBaseline
        headerText.spacing = 7
        headerText.translatesAutoresizingMaskIntoConstraints = false
        chatHeaderView.addSubview(headerText)
        chatHeaderView.addSubview(headerSeparator)
        chatColumn.addSubview(chatHeaderView)

        NSLayoutConstraint.activate([
            chatColumn.topAnchor.constraint(equalTo: chatPage.topAnchor),
            chatColumn.leadingAnchor.constraint(equalTo: sidebarSeparator.trailingAnchor),
            chatColumn.trailingAnchor.constraint(equalTo: chatPage.trailingAnchor),
            chatColumn.bottomAnchor.constraint(equalTo: chatPage.bottomAnchor),

            chatHeaderView.topAnchor.constraint(equalTo: chatColumn.topAnchor),
            chatHeaderView.leadingAnchor.constraint(equalTo: chatColumn.leadingAnchor),
            chatHeaderView.trailingAnchor.constraint(equalTo: chatColumn.trailingAnchor),
            chatHeaderView.heightAnchor.constraint(equalToConstant: 51),
            headerText.leadingAnchor.constraint(equalTo: chatHeaderView.leadingAnchor, constant: 18),
            headerText.trailingAnchor.constraint(lessThanOrEqualTo: chatHeaderView.trailingAnchor, constant: -18),
            headerText.centerYAnchor.constraint(equalTo: chatHeaderView.centerYAnchor),
            headerSeparator.leadingAnchor.constraint(equalTo: chatHeaderView.leadingAnchor),
            headerSeparator.trailingAnchor.constraint(equalTo: chatHeaderView.trailingAnchor),
            headerSeparator.bottomAnchor.constraint(equalTo: chatHeaderView.bottomAnchor),
            headerSeparator.heightAnchor.constraint(equalToConstant: 1),

            messageStream.topAnchor.constraint(equalTo: chatHeaderView.bottomAnchor, constant: 4),
            messageStream.leadingAnchor.constraint(equalTo: chatColumn.leadingAnchor),
            messageStream.trailingAnchor.constraint(equalTo: chatColumn.trailingAnchor),

            inputCard.topAnchor.constraint(equalTo: messageStream.bottomAnchor, constant: Spacing.m),
            inputCard.leadingAnchor.constraint(equalTo: chatColumn.leadingAnchor, constant: Spacing.l),
            inputCard.trailingAnchor.constraint(equalTo: chatColumn.trailingAnchor, constant: -Spacing.l),
            inputCard.bottomAnchor.constraint(equalTo: chatColumn.bottomAnchor, constant: -Spacing.m),
            inputCard.heightAnchor.constraint(equalToConstant: 126),

            skillButton.leadingAnchor.constraint(equalTo: chatToolbar.leadingAnchor),
            skillButton.centerYAnchor.constraint(equalTo: chatToolbar.centerYAnchor),
            skillButton.heightAnchor.constraint(equalToConstant: 24),

            modelButton.leadingAnchor.constraint(equalTo: skillButton.trailingAnchor, constant: Spacing.s),
            modelButton.centerYAnchor.constraint(equalTo: chatToolbar.centerYAnchor),
            modelButton.heightAnchor.constraint(equalToConstant: 24)
        ])

        inputCard.install(inputScroll: inputScroll,
                          placeholder: inputPlaceholderLabel,
                          send: sendButton,
                          stop: stopButton,
                          toolbar: chatToolbar)
    }

    func buildEmptyState() {
        emptyStateContainer.translatesAutoresizingMaskIntoConstraints = false
        emptyStateContainer.isHidden = true
        chatColumn.addSubview(emptyStateContainer, positioned: .above, relativeTo: messageStream)

        emptyStateStack.orientation = .vertical
        emptyStateStack.alignment = .centerX
        emptyStateStack.spacing = Spacing.s
        emptyStateStack.translatesAutoresizingMaskIntoConstraints = false

        // accent 淡底渐变徽标圆环
        let iconCircle = NSView()
        iconCircle.wantsLayer = true
        iconCircle.layer?.cornerRadius = 15
        iconCircle.layer?.cornerCurve = .continuous
        iconCircle.translatesAutoresizingMaskIntoConstraints = false
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 22, weight: .medium))
        icon.contentTintColor = ThemeManager.accent
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconCircle.addSubview(icon)

        emptyTitleLabel.font = .systemFont(ofSize: 21, weight: .semibold)
        emptyTitleLabel.textColor = AIAssistantTheme.text
        emptyMessageLabel.font = .systemFont(ofSize: 11)
        emptyMessageLabel.textColor = AIAssistantTheme.text3(for: emptyMessageLabel.effectiveAppearance)
        emptyMessageLabel.alignment = .center
        emptyMessageLabel.lineBreakMode = .byWordWrapping
        emptyMessageLabel.cell?.wraps = true
        emptyMessageLabel.maximumNumberOfLines = 0
        emptyMessageLabel.preferredMaxLayoutWidth = 340

        emptySettingsButton.title = LT("Assistant", "assistant.empty.open_settings")
        emptySettingsButton.bezelStyle = .inline
        emptySettingsButton.isBordered = false
        emptySettingsButton.target = self
        emptySettingsButton.action = #selector(openAISettingsClicked)
        emptySettingsButton.keyEquivalent = "\r"
        emptySettingsButton.applyAssistantStyle(.primary)

        emptySuggestionsStack.orientation = .vertical
        emptySuggestionsStack.alignment = .centerX
        emptySuggestionsStack.spacing = 8
        emptyStateStack.addArrangedSubview(iconCircle)
        emptyStateStack.addArrangedSubview(emptyTitleLabel)
        emptyStateStack.addArrangedSubview(emptyMessageLabel)
        emptyStateStack.addArrangedSubview(emptySettingsButton)
        emptyStateStack.addArrangedSubview(emptySuggestionsStack)
        emptyStateStack.setCustomSpacing(Spacing.m, after: iconCircle)
        emptyStateStack.setCustomSpacing(Spacing.m, after: emptyMessageLabel)

        let suggestions = [
            LT("Assistant", "assistant.chat.suggest.1"),
            LT("Assistant", "assistant.chat.suggest.2"),
            LT("Assistant", "assistant.chat.suggest.3"),
            LT("Assistant", "assistant.chat.suggest.4")
        ]
        let descriptions = [
            LT("Assistant", "assistant.chat.suggest.detail.1"),
            LT("Assistant", "assistant.chat.suggest.detail.2"),
            LT("Assistant", "assistant.chat.suggest.detail.3"),
            LT("Assistant", "assistant.chat.suggest.detail.4")
        ]
        emptySuggestionsStack.orientation = .vertical
        emptySuggestionsStack.alignment = .leading
        emptySuggestionsStack.spacing = 8
        emptySuggestionsStack.translatesAutoresizingMaskIntoConstraints = false
        for pairIndex in stride(from: 0, to: suggestions.count, by: 2).map({ $0 }) {
            let row = NSStackView()
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.spacing = 8
            row.translatesAutoresizingMaskIntoConstraints = false
            for index in pairIndex..<min(pairIndex + 2, suggestions.count) {
                let card = NSButton(frame: .zero)
                card.bezelStyle = .inline
                card.isBordered = false
                card.alignment = .left
                card.target = self
                card.action = #selector(suggestChipClicked(_:))
                card.identifier = NSUserInterfaceItemIdentifier(suggestions[index])
                card.wantsLayer = true
                card.layer?.cornerRadius = 8
                card.layer?.cornerCurve = .continuous
                card.layer?.borderWidth = 1
                card.layer?.borderColor = AIAssistantTheme.line.resolvedCGColor(for: card.effectiveAppearance)
                card.layer?.backgroundColor = AIAssistantTheme.surfaceSubtle.resolvedCGColor(for: card.effectiveAppearance)
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = .left
                paragraph.lineSpacing = 3
                paragraph.headIndent = 12
                paragraph.firstLineHeadIndent = 12
                paragraph.tailIndent = -12
                let title = NSMutableAttributedString(
                    string: suggestions[index] + "\n",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                        .foregroundColor: AIAssistantTheme.text2(for: card.effectiveAppearance),
                        .paragraphStyle: paragraph
                    ]
                )
                title.append(NSAttributedString(
                    string: descriptions[index],
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 9),
                        .foregroundColor: AIAssistantTheme.text3(for: card.effectiveAppearance),
                        .paragraphStyle: paragraph
                    ]
                ))
                card.attributedTitle = title
                card.translatesAutoresizingMaskIntoConstraints = false
                card.heightAnchor.constraint(greaterThanOrEqualToConstant: 58).isActive = true
                card.widthAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
                row.addArrangedSubview(card)
            }
            emptySuggestionsStack.addArrangedSubview(row)
            row.leadingAnchor.constraint(equalTo: emptySuggestionsStack.leadingAnchor).isActive = true
            row.trailingAnchor.constraint(equalTo: emptySuggestionsStack.trailingAnchor).isActive = true
        }

        emptyStateStack.setCustomSpacing(Spacing.l, after: emptySettingsButton)

        emptyStateContainer.addSubview(emptyStateStack)
        NSLayoutConstraint.activate([
            emptyStateContainer.topAnchor.constraint(equalTo: chatColumn.topAnchor),
            emptyStateContainer.leadingAnchor.constraint(equalTo: chatColumn.leadingAnchor),
            emptyStateContainer.trailingAnchor.constraint(equalTo: chatColumn.trailingAnchor),
            emptyStateContainer.bottomAnchor.constraint(equalTo: inputCard.topAnchor, constant: -8),
            emptyStateStack.centerXAnchor.constraint(equalTo: emptyStateContainer.centerXAnchor),
            emptyStateStack.topAnchor.constraint(greaterThanOrEqualTo: emptyStateContainer.topAnchor, constant: 24),
            emptyStateStack.bottomAnchor.constraint(lessThanOrEqualTo: emptyStateContainer.bottomAnchor, constant: -24),
            emptyStateStack.leadingAnchor.constraint(greaterThanOrEqualTo: emptyStateContainer.leadingAnchor, constant: 24),
            emptyStateStack.trailingAnchor.constraint(lessThanOrEqualTo: emptyStateContainer.trailingAnchor, constant: -24),
            emptySuggestionsStack.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
            emptyMessageLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
            iconCircle.widthAnchor.constraint(equalToConstant: 50),
            iconCircle.heightAnchor.constraint(equalToConstant: 50),
            icon.centerXAnchor.constraint(equalTo: iconCircle.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconCircle.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 22),
            icon.heightAnchor.constraint(equalToConstant: 22)
        ])
        let centered = emptyStateStack.centerYAnchor.constraint(equalTo: emptyStateContainer.centerYAnchor)
        centered.priority = .init(750)
        centered.isActive = true
        applyEmptyBadgeTheme(iconCircle)
        NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self, weak iconCircle] _ in
            guard let self, let iconCircle else { return }
            self.applyEmptyBadgeTheme(iconCircle)
            icon.contentTintColor = ThemeManager.accent
        }
    }

    /// 空态徽标：accent 渐变淡底圆环，主题切换时刷新
    private func applyEmptyBadgeTheme(_ circle: NSView) {
        let accent = ThemeManager.accent
        circle.layer?.backgroundColor = accent
            .withDynamicAlphaComponent(0.10).resolvedCGColor(for: circle.effectiveAppearance)
        circle.layer?.borderWidth = 1
        circle.layer?.borderColor = accent
            .withDynamicAlphaComponent(0.15).resolvedCGColor(for: circle.effectiveAppearance)
    }

    /// 点击建议 chip：文本填入输入框并聚焦
    @objc func suggestChipClicked(_ sender: NSButton) {
        let text = sender.identifier?.rawValue ?? sender.title
        guard !text.isEmpty else { return }
        inputTextView.string = text
        refreshPlaceholder()
        window?.makeFirstResponder(inputTextView)
    }

    // MARK: 消息气泡流

    func renderTranscript(conversation: Conversation?) {
        let title = conversation?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        chatHeaderTitleLabel.stringValue = title.isEmpty
            ? LT("Assistant", "assistant.chat.header.title")
            : title
        chatHeaderSubtitleLabel.stringValue = conversation == nil
            ? LT("Assistant", "assistant.chat.header.new")
            : "\(conversation?.messages.count ?? 0) " + LT("Assistant", "assistant.chat.header.messages")
        messageStream.render(conversation: conversation)
        updateTranscriptEmptyState(messageCount: conversation?.messages.count ?? 0)
    }

    /// 发送后立即隐藏欢迎区；流式增量不经过磁盘重渲染，因此单独更新。
    func updateTranscriptEmptyState(messageCount: Int) {
        let isEmpty = (currentConversationID == nil || messageCount == 0) && activeRequestID == nil
        emptyStateContainer.isHidden = !isEmpty
        messageStream.isHidden = isEmpty
    }

    func appendStreamingText(_ text: String) {
        updateTranscriptEmptyState(messageCount: 2)
        messageStream.appendStreamText(text)
    }

    // MARK: 技能调用 / 模型切换（豆包/Trae 式输入卡工具条）

    /// 技能菜单：列出所有已启用技能，单击即选中，再次点「不使用技能」清除。
    @objc func skillButtonClicked() {
        showSkillMenu(anchor: skillButton)
    }

    @objc func agentSkillButtonClicked() {
        showSkillMenu(anchor: agentSkillButton)
    }

    private func showSkillMenu(anchor: NSButton) {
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
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.maxY + 4),
                   in: anchor)
    }

    @objc func skillMenuItemClicked(_ sender: NSMenuItem) {
        let identifier = sender.representedObject as? String
        selectedSkillIdentifier = identifier
        selectedSkillName = nil
        if let identifier,
           let skill = SkillCoordinator.shared.enabledSkills().first(where: { $0.id == identifier }) {
            selectedSkillName = skill.name
        }
        let title = selectedSkillName ?? LT("Assistant", "assistant.chat.skill.none")
        skillButton.title = title
        agentSkillButton.title = title
    }

    /// 模型菜单：列出全部 provider 配置，选中即切换默认模型（与设置中心一致，全局生效）。
    @objc func modelButtonClicked() {
        showModelMenu(anchor: modelButton)
    }

    @objc func agentModelButtonClicked() {
        showModelMenu(anchor: agentModelButton)
    }

    private func showModelMenu(anchor: NSButton) {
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
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.maxY + 4),
                   in: anchor)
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
