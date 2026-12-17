import Cocoa

// MARK: - Agent 页界面构建

extension AIAssistantWindowController {

    func buildAgentPage() {
        agentEmptyContainer.translatesAutoresizingMaskIntoConstraints = false
        agentEmptyContainer.isHidden = true
        agentContainer.addSubview(agentEmptyContainer)

        agentEmptyStack.orientation = .vertical
        agentEmptyStack.alignment = .centerX
        agentEmptyStack.spacing = Spacing.m
        agentEmptyStack.translatesAutoresizingMaskIntoConstraints = false

        let iconCircle = AIAssistantAccentBadge()
        iconCircle.translatesAutoresizingMaskIntoConstraints = false
        let icon = NSImageView()
        icon.image = AIAssistantTheme.symbol("terminal", size: 21, weight: .medium)
        icon.contentTintColor = ThemeManager.accent
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconCircle.addSubview(icon)

        let title = NSTextField(labelWithString: LT("Assistant", "assistant.agent.empty.title"))
        title.font = .systemFont(ofSize: 20, weight: .bold)
        title.textColor = AIAssistantTheme.text

        let message = NSTextField(wrappingLabelWithString: LT("Assistant", "assistant.agent.empty.message"))
        message.font = .systemFont(ofSize: Typography.body)
        message.textColor = AIAssistantTheme.text3(for: message.effectiveAppearance)
        message.alignment = .center
        message.preferredMaxLayoutWidth = 360

        let button = NSButton(title: LT("Assistant", "assistant.empty.open_settings"), target: nil, action: nil)
        button.applyAssistantStyle(.primary)
        button.target = self
        button.action = #selector(openAISettingsClicked)
        button.keyEquivalent = "\r"

        agentEmptyStack.addArrangedSubview(iconCircle)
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
            agentEmptyStack.trailingAnchor.constraint(lessThanOrEqualTo: agentEmptyContainer.trailingAnchor, constant: -Spacing.xl),
            iconCircle.widthAnchor.constraint(equalToConstant: 50),
            iconCircle.heightAnchor.constraint(equalToConstant: 50),
            icon.centerXAnchor.constraint(equalTo: iconCircle.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconCircle.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 22),
            icon.heightAnchor.constraint(equalToConstant: 22)
        ])

        agentMainView.translatesAutoresizingMaskIntoConstraints = false
        agentContainer.addSubview(agentMainView)

        agentWorkdirPathLabel.font = .systemFont(ofSize: Typography.body, weight: .medium)
        agentWorkdirPathLabel.textColor = AIAssistantTheme.text2(for: agentWorkdirPathLabel.effectiveAppearance)
        agentWorkdirPathLabel.lineBreakMode = .byTruncatingMiddle
        agentWorkdirPathLabel.translatesAutoresizingMaskIntoConstraints = false

        agentChooseDirButton.applyAssistantStyle(.secondary, font: .systemFont(ofSize: Typography.body, weight: .medium))
        agentChooseDirButton.target = self
        agentChooseDirButton.action = #selector(agentChooseDirectoryClicked)
        agentChooseDirButton.translatesAutoresizingMaskIntoConstraints = false
        agentChooseDirButton.heightAnchor.constraint(equalToConstant: 29).isActive = true

        agentSandboxButton.controlSize = .small
        agentSandboxButton.font = .systemFont(ofSize: Typography.caption)
        agentSandboxButton.state = AgentCommandSandboxSetting.isEnabled() ? .on : .off
        agentSandboxButton.toolTip = LT("Assistant", "assistant.agent.sandbox.tooltip")
        agentSandboxButton.target = self
        agentSandboxButton.action = #selector(agentSandboxToggled(_:))
        agentSandboxButton.translatesAutoresizingMaskIntoConstraints = false

        agentWorkdirTitleLabel.font = .systemFont(ofSize: Typography.body, weight: .medium)
        agentWorkdirTitleLabel.textColor = AIAssistantTheme.text3(for: agentWorkdirTitleLabel.effectiveAppearance)
        agentWorkdirCard.translatesAutoresizingMaskIntoConstraints = false
        agentMainView.addSubview(agentWorkdirCard)
        agentWorkdirCard.addSubview(agentWorkdirTitleLabel)
        agentWorkdirCard.addSubview(agentWorkdirPathLabel)
        agentWorkdirCard.addSubview(agentChooseDirButton)
        agentWorkdirCard.addSubview(agentSandboxButton)
        agentWorkdirTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        agentWorkdirPathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        agentTimelineView.isHidden = true
        agentTimelineScroll.translatesAutoresizingMaskIntoConstraints = false
        agentTimelineScroll.drawsBackground = false
        agentTimelineScroll.hasVerticalScroller = true
        agentTimelineScroll.autohidesScrollers = true
        agentTimelineScroll.borderType = .noBorder
        agentMainView.addSubview(agentTimelineScroll)
        agentTaskEmptyLabel.font = .systemFont(ofSize: 12)
        agentTaskEmptyLabel.textColor = AIAssistantTheme.text3(for: agentTaskEmptyLabel.effectiveAppearance)
        agentTaskEmptyLabel.alignment = .center
        agentTaskEmptyLabel.maximumNumberOfLines = 0
        agentTaskEmptyLabel.preferredMaxLayoutWidth = 430
        agentTaskEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        agentMainView.addSubview(agentTaskEmptyLabel)

        // 时间线使用翻转文档 + 纵向卡片栈；空态仍复用同一个 NSTextView 展示说明。
        let document = AgentTimelineDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        agentTimelineScroll.documentView = document
        agentTimelineStack.orientation = .vertical
        agentTimelineStack.alignment = .leading
        agentTimelineStack.spacing = 10
        agentTimelineStack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(agentTimelineStack)
        NSLayoutConstraint.activate([
            agentTimelineStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 10),
            agentTimelineStack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 16),
            agentTimelineStack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -16),
            agentTimelineStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -10),
            document.widthAnchor.constraint(equalTo: agentTimelineScroll.widthAnchor)
        ])
        agentTimelineView.isEditable = false
        agentTimelineView.isSelectable = true
        agentTimelineView.drawsBackground = false
        agentTimelineView.textContainerInset = NSSize(width: 4, height: 12)
        agentTimelineView.font = .systemFont(ofSize: Typography.body)
        agentTimelineView.textColor = AIAssistantTheme.text3(for: agentTimelineView.effectiveAppearance)
        agentTimelineView.string = LT("Assistant", "assistant.agent.timeline.empty")
        agentTimelineView.translatesAutoresizingMaskIntoConstraints = false
        agentTimelineStack.addArrangedSubview(agentTimelineView)
        agentTimelineView.widthAnchor.constraint(equalTo: agentTimelineStack.widthAnchor).isActive = true

        // 审批容器：无请求时高度为 0（时间线直接贴近输入框）；
        // AgentApprovalCoordinator 会把审批视图钉在容器四边，容器随之撑开、时间线压缩。
        agentApprovalContainer.translatesAutoresizingMaskIntoConstraints = false
        agentMainView.addSubview(agentApprovalContainer)

        agentMainView.addSubview(agentInputCard)

        agentInputScroll.drawsBackground = false
        agentInputScroll.hasVerticalScroller = true
        agentInputScroll.autohidesScrollers = true
        agentInputScroll.borderType = .noBorder

        agentInputTextView.isRichText = false
        agentInputTextView.drawsBackground = false
        agentInputTextView.font = .systemFont(ofSize: Typography.body + 0.5)
        agentInputTextView.textColor = AIAssistantTheme.text
        agentInputTextView.insertionPointColor = ThemeManager.accent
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

        agentInputPlaceholderLabel.font = .systemFont(ofSize: Typography.body + 0.5)
        agentInputPlaceholderLabel.textColor = AIAssistantTheme.text3(for: agentInputPlaceholderLabel.effectiveAppearance)
        agentInputPlaceholderLabel.lineBreakMode = .byTruncatingTail
        agentInputPlaceholderLabel.translatesAutoresizingMaskIntoConstraints = false

        agentSendButton.bezelStyle = .inline
        agentSendButton.isBordered = false
        agentSendButton.image = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .bold))
        agentSendButton.imagePosition = .imageOnly
        agentSendButton.applyAssistantStyle(.primary, font: .systemFont(ofSize: Typography.body, weight: .bold))
        agentSendButton.layer?.cornerRadius = 8
        agentSendButton.toolTip = LT("Assistant", "assistant.agent.send")
        agentSendButton.target = self
        agentSendButton.action = #selector(agentSendClicked)
        agentSendButton.translatesAutoresizingMaskIntoConstraints = false

        agentStopButton.bezelStyle = .inline
        agentStopButton.isBordered = false
        agentStopButton.applyAssistantStyle(.secondary, font: .systemFont(ofSize: Typography.caption, weight: .medium))
        agentStopButton.target = self
        agentStopButton.action = #selector(agentStopClicked)
        agentStopButton.isEnabled = false
        agentStopButton.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            agentMainView.topAnchor.constraint(equalTo: agentContainer.topAnchor),
            agentMainView.leadingAnchor.constraint(equalTo: agentContainer.leadingAnchor),
            agentMainView.trailingAnchor.constraint(equalTo: agentContainer.trailingAnchor),
            agentMainView.bottomAnchor.constraint(equalTo: agentContainer.bottomAnchor),

            agentWorkdirCard.topAnchor.constraint(equalTo: agentMainView.topAnchor, constant: 12),
            agentWorkdirCard.leadingAnchor.constraint(equalTo: agentMainView.leadingAnchor, constant: Spacing.l),
            agentWorkdirCard.trailingAnchor.constraint(equalTo: agentMainView.trailingAnchor, constant: -Spacing.l),
            agentWorkdirCard.heightAnchor.constraint(equalToConstant: 46),
            agentWorkdirTitleLabel.leadingAnchor.constraint(equalTo: agentWorkdirCard.leadingAnchor, constant: 13),
            agentWorkdirTitleLabel.centerYAnchor.constraint(equalTo: agentWorkdirCard.centerYAnchor),
            agentChooseDirButton.trailingAnchor.constraint(equalTo: agentWorkdirCard.trailingAnchor, constant: -10),
            agentChooseDirButton.centerYAnchor.constraint(equalTo: agentWorkdirCard.centerYAnchor),
            agentSandboxButton.trailingAnchor.constraint(equalTo: agentChooseDirButton.leadingAnchor, constant: -8),
            agentSandboxButton.centerYAnchor.constraint(equalTo: agentWorkdirCard.centerYAnchor),
            agentWorkdirPathLabel.leadingAnchor.constraint(equalTo: agentWorkdirTitleLabel.trailingAnchor, constant: 10),
            agentWorkdirPathLabel.trailingAnchor.constraint(lessThanOrEqualTo: agentSandboxButton.leadingAnchor, constant: -8),
            agentWorkdirPathLabel.centerYAnchor.constraint(equalTo: agentWorkdirCard.centerYAnchor),

            agentTimelineScroll.topAnchor.constraint(equalTo: agentWorkdirCard.bottomAnchor, constant: 4),
            agentTimelineScroll.leadingAnchor.constraint(equalTo: agentMainView.leadingAnchor),
            agentTimelineScroll.trailingAnchor.constraint(equalTo: agentMainView.trailingAnchor),
            agentTimelineScroll.bottomAnchor.constraint(equalTo: agentApprovalContainer.topAnchor),
            agentTaskEmptyLabel.centerXAnchor.constraint(equalTo: agentTimelineScroll.centerXAnchor),
            agentTaskEmptyLabel.centerYAnchor.constraint(equalTo: agentTimelineScroll.centerYAnchor),
            agentTaskEmptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: agentTimelineScroll.leadingAnchor, constant: 28),
            agentTaskEmptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: agentTimelineScroll.trailingAnchor, constant: -28),

            agentApprovalContainer.leadingAnchor.constraint(equalTo: agentMainView.leadingAnchor, constant: Spacing.l),
            agentApprovalContainer.trailingAnchor.constraint(equalTo: agentMainView.trailingAnchor, constant: -Spacing.l),
            agentApprovalContainer.bottomAnchor.constraint(equalTo: agentInputCard.topAnchor, constant: -Spacing.s),

            agentInputCard.leadingAnchor.constraint(equalTo: agentMainView.leadingAnchor, constant: Spacing.l),
            agentInputCard.trailingAnchor.constraint(equalTo: agentMainView.trailingAnchor, constant: -Spacing.l),
            agentInputCard.bottomAnchor.constraint(equalTo: agentMainView.bottomAnchor, constant: -Spacing.m),
            agentInputCard.heightAnchor.constraint(equalToConstant: 126)
        ])

        agentSnapshotButton.bezelStyle = .inline
        agentSnapshotButton.isBordered = false
        agentSnapshotButton.controlSize = .small
        agentSnapshotButton.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: nil)
        agentSnapshotButton.imagePosition = .imageLeading
        agentSnapshotButton.target = self
        agentSnapshotButton.action = #selector(attachPageSnapshot)
        agentSaveRecipeButton.bezelStyle = .inline
        agentSaveRecipeButton.isBordered = false
        agentSaveRecipeButton.controlSize = .small
        agentSaveRecipeButton.target = self
        agentSaveRecipeButton.action = #selector(saveCurrentTaskAsRecipe)
        agentSavePageButton.bezelStyle = .inline
        agentSavePageButton.isBordered = false
        agentSavePageButton.controlSize = .small
        agentSavePageButton.target = self
        agentSavePageButton.action = #selector(saveCurrentPageToKnowledge)
        agentResumeButton.bezelStyle = .inline
        agentResumeButton.isBordered = false
        agentResumeButton.controlSize = .small
        agentResumeButton.target = self
        agentResumeButton.action = #selector(recoverInterruptedTask)
        agentTaskHistoryButton.bezelStyle = .inline
        agentTaskHistoryButton.isBordered = false
        agentTaskHistoryButton.controlSize = .small
        agentTaskHistoryButton.target = self
        agentTaskHistoryButton.action = #selector(showTaskRecoveryHistory)
        let toolbar = NSStackView(views: [agentSkillButton, agentModelButton,
                                          agentSnapshotButton, agentSavePageButton,
                                          agentSaveRecipeButton, agentResumeButton,
                                          agentTaskHistoryButton])
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 6
        agentSkillButton.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        agentSkillButton.imagePosition = .imageLeading
        agentModelButton.image = NSImage(systemSymbolName: "cpu", accessibilityDescription: nil)
        agentModelButton.imagePosition = .imageLeading
        for button in [agentSkillButton, agentModelButton] {
            button.bezelStyle = .inline
            button.isBordered = false
            button.controlSize = .small
            button.applyAssistantStyle(.ghost, font: .systemFont(ofSize: 10, weight: .medium))
        }
        agentSkillButton.target = self
        agentSkillButton.action = #selector(agentSkillButtonClicked)
        agentModelButton.target = self
        agentModelButton.action = #selector(agentModelButtonClicked)

        agentInputCard.install(inputScroll: agentInputScroll,
                               placeholder: agentInputPlaceholderLabel,
                               send: agentSendButton,
                               stop: agentStopButton,
                               toolbar: toolbar)

        updateAgentControls()
    }
}

/// 翻转时间线文档，使卡片从顶部开始排列。
private final class AgentTimelineDocumentView: NSView {
    override var isFlipped: Bool { true }
}
