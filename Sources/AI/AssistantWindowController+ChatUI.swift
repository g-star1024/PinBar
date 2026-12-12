import Cocoa

// MARK: - 对话列构建 / 空态 / 气泡流渲染

extension AIAssistantWindowController {

    func buildChatColumn() {
        chatColumn.translatesAutoresizingMaskIntoConstraints = false
        chatPage.addSubview(chatColumn)

        // 模型 chip：accent 淡底胶囊 + sparkles 图标（refreshProviderState 更新 modelLabel 文字）
        modelLabel.font = .systemFont(ofSize: Typography.caption, weight: .medium)
        modelLabel.textColor = ThemeManager.accent
        modelLabel.lineBreakMode = .byTruncatingTail
        modelLabel.translatesAutoresizingMaskIntoConstraints = false

        let modelChipIcon = NSImageView()
        modelChipIcon.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        modelChipIcon.contentTintColor = ThemeManager.accent
        modelChipIcon.translatesAutoresizingMaskIntoConstraints = false

        let modelChip = NSView()
        modelChip.wantsLayer = true
        modelChip.layer?.cornerRadius = Radius.badge
        modelChip.layer?.cornerCurve = .continuous
        modelChip.translatesAutoresizingMaskIntoConstraints = false
        modelChip.addSubview(modelChipIcon)
        modelChip.addSubview(modelLabel)
        chatColumn.addSubview(modelChip)
        applyModelChipTheme(modelChip)

        NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self, weak modelChip] _ in
            guard let self, let modelChip else { return }
            self.applyModelChipTheme(modelChip)
            modelChipIcon.contentTintColor = ThemeManager.accent
        }

        statusLabel.font = Typography.caption()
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
        inputCard.layer?.shadowOpacity = 0.06
        inputCard.layer?.shadowRadius = 5
        inputCard.layer?.shadowOffset = CGSize(width: 0, height: -1)
        inputCard.layer?.masksToBounds = false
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

        // 发送按钮：accent 圆形图标按钮（arrow.up），runtime 只切 isEnabled
        sendButton.image = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .bold))
        sendButton.imagePosition = .imageOnly
        sendButton.bezelStyle = .inline
        sendButton.isBordered = false
        sendButton.applyPrimaryStyle(font: .systemFont(ofSize: Typography.body, weight: .bold))
        sendButton.target = self
        sendButton.action = #selector(sendClicked)
        sendButton.translatesAutoresizingMaskIntoConstraints = false
        inputCard.addSubview(sendButton)

        stopButton.bezelStyle = .inline
        stopButton.isBordered = false
        stopButton.applySubtleStyle(font: .systemFont(ofSize: Typography.caption, weight: .medium))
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

            modelChip.leadingAnchor.constraint(equalTo: chatColumn.leadingAnchor, constant: Spacing.l),
            modelChip.centerYAnchor.constraint(equalTo: chatColumn.topAnchor, constant: Spacing.l + 10),
            modelChip.heightAnchor.constraint(equalToConstant: 24),
            modelChipIcon.leadingAnchor.constraint(equalTo: modelChip.leadingAnchor, constant: Spacing.s),
            modelChipIcon.centerYAnchor.constraint(equalTo: modelChip.centerYAnchor),
            modelChipIcon.widthAnchor.constraint(equalToConstant: 12),
            modelChipIcon.heightAnchor.constraint(equalToConstant: 12),
            modelLabel.leadingAnchor.constraint(equalTo: modelChipIcon.trailingAnchor, constant: 5),
            modelLabel.trailingAnchor.constraint(equalTo: modelChip.trailingAnchor, constant: -Spacing.s),
            modelLabel.centerYAnchor.constraint(equalTo: modelChip.centerYAnchor),

            statusLabel.trailingAnchor.constraint(equalTo: chatColumn.trailingAnchor, constant: -Spacing.l),
            statusLabel.centerYAnchor.constraint(equalTo: modelChip.centerYAnchor),
            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: modelChip.trailingAnchor, constant: Spacing.l),

            messageStream.topAnchor.constraint(equalTo: modelChip.bottomAnchor, constant: Spacing.m),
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
            sendButton.widthAnchor.constraint(equalToConstant: 30),
            sendButton.heightAnchor.constraint(equalToConstant: 30),

            stopButton.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -Spacing.s),
            stopButton.centerYAnchor.constraint(equalTo: sendButton.centerYAnchor),
            stopButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 56),
            stopButton.heightAnchor.constraint(equalToConstant: 26)
        ])
    }

    /// 模型 chip 底色：accent 12% 淡底，主题切换时刷新
    private func applyModelChipTheme(_ chip: NSView) {
        chip.layer?.backgroundColor = ThemeManager.accent
            .withDynamicAlphaComponent(0.12).resolvedCGColor(for: chip.effectiveAppearance)
    }

    func buildEmptyState() {
        emptyStateContainer.translatesAutoresizingMaskIntoConstraints = false
        emptyStateContainer.isHidden = true
        chatPage.addSubview(emptyStateContainer)

        emptyStateStack.orientation = .vertical
        emptyStateStack.alignment = .centerX
        emptyStateStack.spacing = Spacing.m
        emptyStateStack.translatesAutoresizingMaskIntoConstraints = false

        // accent 淡底渐变徽标圆环
        let iconCircle = NSView()
        iconCircle.wantsLayer = true
        iconCircle.layer?.cornerRadius = 32
        iconCircle.layer?.cornerCurve = .continuous
        iconCircle.translatesAutoresizingMaskIntoConstraints = false
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 26, weight: .medium))
        icon.contentTintColor = ThemeManager.accent
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconCircle.addSubview(icon)

        let title = NSTextField(labelWithString: LT("Assistant", "assistant.empty.title"))
        title.font = Typography.subhead(.bold)

        let message = NSTextField(wrappingLabelWithString: LT("Assistant", "assistant.empty.message"))
        message.font = .systemFont(ofSize: Typography.emphasized)
        message.textColor = .secondaryLabelColor
        message.alignment = .center
        message.preferredMaxLayoutWidth = 360

        let button = NSButton(title: LT("Assistant", "assistant.empty.open_settings"), target: nil, action: nil)
        button.bezelStyle = .inline
        button.isBordered = false
        button.target = self
        button.action = #selector(openAISettingsClicked)
        button.keyEquivalent = "\r"
        button.applyPrimaryStyle()

        emptyStateStack.addArrangedSubview(iconCircle)
        emptyStateStack.addArrangedSubview(title)
        emptyStateStack.addArrangedSubview(message)
        emptyStateStack.addArrangedSubview(button)
        emptyStateStack.setCustomSpacing(Spacing.l, after: iconCircle)
        emptyStateStack.setCustomSpacing(Spacing.l, after: message)

        // 豆包式建议提示词 chips：点击填入输入框
        let suggestions = [
            LT("Assistant", "assistant.chat.suggest.1"),
            LT("Assistant", "assistant.chat.suggest.2"),
            LT("Assistant", "assistant.chat.suggest.3"),
            LT("Assistant", "assistant.chat.suggest.4")
        ]
        var chipRows: [NSView] = []
        for pair in stride(from: 0, to: suggestions.count, by: 2).map({ Array(suggestions[$0..<min($0 + 2, suggestions.count)]) }) {
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = Spacing.s
            for text in pair {
                let chip = NSButton(title: text, target: self,
                                    action: #selector(suggestChipClicked(_:)))
                chip.bezelStyle = .inline
                chip.isBordered = false
                chip.applySubtleStyle(font: .systemFont(ofSize: Typography.caption, weight: .medium))
                chip.contentTintColor = .secondaryLabelColor
                row.addArrangedSubview(chip)
            }
            chipRows.append(row)
        }
        for row in chipRows {
            emptyStateStack.addArrangedSubview(row)
        }
        // 开放设置按钮与建议 chips 之间加大间距
        emptyStateStack.setCustomSpacing(Spacing.xl, after: button)

        emptyStateContainer.addSubview(emptyStateStack)
        NSLayoutConstraint.activate([
            emptyStateContainer.topAnchor.constraint(equalTo: chatPage.topAnchor),
            emptyStateContainer.leadingAnchor.constraint(equalTo: chatPage.leadingAnchor),
            emptyStateContainer.trailingAnchor.constraint(equalTo: chatPage.trailingAnchor),
            emptyStateContainer.bottomAnchor.constraint(equalTo: chatPage.bottomAnchor),
            emptyStateStack.centerXAnchor.constraint(equalTo: emptyStateContainer.centerXAnchor),
            emptyStateStack.centerYAnchor.constraint(equalTo: emptyStateContainer.centerYAnchor),
            emptyStateStack.leadingAnchor.constraint(greaterThanOrEqualTo: emptyStateContainer.leadingAnchor, constant: Spacing.xl),
            emptyStateStack.trailingAnchor.constraint(lessThanOrEqualTo: emptyStateContainer.trailingAnchor, constant: -Spacing.xl),
            iconCircle.widthAnchor.constraint(equalToConstant: 64),
            iconCircle.heightAnchor.constraint(equalToConstant: 64),
            icon.centerXAnchor.constraint(equalTo: iconCircle.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconCircle.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 26),
            icon.heightAnchor.constraint(equalToConstant: 26)
        ])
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
            .withDynamicAlphaComponent(0.12).resolvedCGColor(for: circle.effectiveAppearance)
        circle.layer?.borderWidth = 1
        circle.layer?.borderColor = accent
            .withDynamicAlphaComponent(0.22).resolvedCGColor(for: circle.effectiveAppearance)
    }

    /// 点击建议 chip：文本填入输入框并聚焦
    @objc func suggestChipClicked(_ sender: NSButton) {
        let text = sender.title
        guard !text.isEmpty else { return }
        inputTextView.string = text
        refreshPlaceholder()
        window?.makeFirstResponder(inputTextView)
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
