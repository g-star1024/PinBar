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

        agentWorkdirPathLabel.font = .systemFont(ofSize: Typography.caption, weight: .medium)
        agentWorkdirPathLabel.textColor = .labelColor
        agentWorkdirPathLabel.lineBreakMode = .byTruncatingMiddle
        agentWorkdirPathLabel.translatesAutoresizingMaskIntoConstraints = false

        agentChooseDirButton.applySubtleStyle(font: .systemFont(ofSize: Typography.caption, weight: .medium))
        agentChooseDirButton.target = self
        agentChooseDirButton.action = #selector(agentChooseDirectoryClicked)
        agentChooseDirButton.translatesAutoresizingMaskIntoConstraints = false
        agentChooseDirButton.heightAnchor.constraint(equalToConstant: 26).isActive = true

        agentWorkdirTitleLabel.font = .systemFont(ofSize: Typography.caption, weight: .medium)
        agentWorkdirTitleLabel.textColor = .tertiaryLabelColor
        agentWorkdirCard.translatesAutoresizingMaskIntoConstraints = false
        agentMainView.addSubview(agentWorkdirCard)
        agentWorkdirCard.addSubview(agentWorkdirTitleLabel)
        agentWorkdirCard.addSubview(agentWorkdirPathLabel)
        agentWorkdirCard.addSubview(agentChooseDirButton)
        agentWorkdirTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        agentWorkdirPathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        agentTimelineScroll.translatesAutoresizingMaskIntoConstraints = false
        agentTimelineScroll.drawsBackground = false
        agentTimelineScroll.hasVerticalScroller = true
        agentTimelineScroll.autohidesScrollers = true
        agentTimelineScroll.borderType = .noBorder
        agentMainView.addSubview(agentTimelineScroll)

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
        agentTimelineView.string = LT("Assistant", "assistant.agent.timeline.empty")
        agentTimelineView.translatesAutoresizingMaskIntoConstraints = false
        agentTimelineStack.addArrangedSubview(agentTimelineView)
        agentTimelineView.widthAnchor.constraint(equalTo: agentTimelineStack.widthAnchor).isActive = true

        // 审批容器：无请求时高度为 0（时间线直接贴近输入框）；
        // AgentApprovalCoordinator 会把审批视图钉在容器四边，容器随之撑开、时间线压缩。
        agentApprovalContainer.translatesAutoresizingMaskIntoConstraints = false
        agentMainView.addSubview(agentApprovalContainer)

        agentInputCard.wantsLayer = true
        agentInputCard.layer?.cornerRadius = Radius.card
        agentInputCard.layer?.cornerCurve = .continuous
        agentInputCard.dynamicBackgroundColor = .textBackgroundColor
        agentInputCard.dynamicBorderColor = nil
        agentInputCard.layer?.shadowOpacity = 0.08
        agentInputCard.layer?.shadowRadius = 8
        agentInputCard.layer?.shadowOffset = CGSize(width: 0, height: -2)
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

        agentSendButton.bezelStyle = .inline
        agentSendButton.isBordered = false
        agentSendButton.image = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .bold))
        agentSendButton.imagePosition = .imageOnly
        agentSendButton.applyPrimaryStyle(font: .systemFont(ofSize: Typography.body, weight: .bold))
        agentSendButton.layer?.cornerRadius = 15
        agentSendButton.toolTip = LT("Assistant", "assistant.agent.send")
        agentSendButton.target = self
        agentSendButton.action = #selector(agentSendClicked)
        agentSendButton.translatesAutoresizingMaskIntoConstraints = false
        agentInputCard.addSubview(agentSendButton)

        agentStopButton.bezelStyle = .inline
        agentStopButton.isBordered = false
        agentStopButton.applySubtleStyle(font: .systemFont(ofSize: Typography.caption, weight: .medium))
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

            agentWorkdirCard.topAnchor.constraint(equalTo: agentMainView.topAnchor, constant: 12),
            agentWorkdirCard.leadingAnchor.constraint(equalTo: agentMainView.leadingAnchor, constant: Spacing.l),
            agentWorkdirCard.trailingAnchor.constraint(equalTo: agentMainView.trailingAnchor, constant: -Spacing.l),
            agentWorkdirCard.heightAnchor.constraint(equalToConstant: 44),
            agentWorkdirTitleLabel.leadingAnchor.constraint(equalTo: agentWorkdirCard.leadingAnchor, constant: 13),
            agentWorkdirTitleLabel.centerYAnchor.constraint(equalTo: agentWorkdirCard.centerYAnchor),
            agentChooseDirButton.trailingAnchor.constraint(equalTo: agentWorkdirCard.trailingAnchor, constant: -10),
            agentChooseDirButton.centerYAnchor.constraint(equalTo: agentWorkdirCard.centerYAnchor),
            agentWorkdirPathLabel.leadingAnchor.constraint(equalTo: agentWorkdirTitleLabel.trailingAnchor, constant: 10),
            agentWorkdirPathLabel.trailingAnchor.constraint(lessThanOrEqualTo: agentChooseDirButton.leadingAnchor, constant: -10),
            agentWorkdirPathLabel.centerYAnchor.constraint(equalTo: agentWorkdirCard.centerYAnchor),

            agentTimelineScroll.topAnchor.constraint(equalTo: agentWorkdirCard.bottomAnchor, constant: 4),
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
            agentSendButton.widthAnchor.constraint(equalToConstant: 30),
            agentSendButton.heightAnchor.constraint(equalToConstant: 30),

            agentStopButton.trailingAnchor.constraint(equalTo: agentSendButton.leadingAnchor, constant: -Spacing.s),
            agentStopButton.centerYAnchor.constraint(equalTo: agentSendButton.centerYAnchor),
            agentStopButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 64),
            agentStopButton.heightAnchor.constraint(equalToConstant: 26)
        ])

        updateAgentControls()
    }
}

/// 翻转时间线文档，使卡片从顶部开始排列。
private final class AgentTimelineDocumentView: NSView {
    override var isFlipped: Bool { true }
}
