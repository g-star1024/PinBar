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
}
