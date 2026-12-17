import Cocoa

// MARK: - Agent 时间线渲染

extension AIAssistantWindowController {

    func handleAgentEvent(_ event: AgentTimelineEvent) {
        if event.isTerminal {
            AIRecipeScope.activeNavigationScope = nil
            for provider in BrowserAIHub.shared.allProviders() {
                (provider as? BrowserViewController)?.activeAIRecipeScope = nil
            }
        }
        switch event {
        case .roundStarted(let round):
            beginAgentRound(round)
        case .assistantText(let delta):
            appendAgentText(delta)
        case .toolRequested(let call):
            agentRequestedTools.insert(call.name)
            appendAgentLine(LT("Assistant", "assistant.agent.tool_requested",
                               call.name, Self.agentArgumentPreview(call.argumentsJSON)),
                            color: .secondaryLabelColor)
        case .approvalRequested(let request):
            appendAgentLine(LT("Assistant", "assistant.agent.waiting_approval") + " " + request.summary,
                            color: .systemOrange)
        case .toolStarted:
            // 与 toolRequested 重复，时间线里省略。
            break
        case .toolFinished(let name, let summary):
            appendAgentLine(LT("Assistant", "assistant.agent.tool_finished", name, summary),
                            color: .systemGreen)
        case .toolFailed(let name, let message):
            appendAgentLine(LT("Assistant", "assistant.agent.tool_failed", name, message),
                            color: .systemRed)
        case .toolRejected(let name, _):
            appendAgentLine(LT("Assistant", "assistant.agent.tool_rejected", name),
                            color: .systemOrange)
        case .finished:
            agentRun = nil
            clearAgentApprovalContainer()
            appendAgentLine(LT("Assistant", "assistant.agent.status.done"),
                            color: .systemGreen, bold: true)
            updateAgentControls()
        case .failed(let message):
            agentRun = nil
            clearAgentApprovalContainer()
            appendAgentLine(LT("Assistant", "assistant.agent.status.failed", message),
                            color: .systemRed, bold: true)
            updateAgentControls()
        case .cancelled:
            agentRun = nil
            clearAgentApprovalContainer()
            appendAgentLine(LT("Assistant", "assistant.agent.status.cancelled"),
                            color: .secondaryLabelColor, bold: true)
            updateAgentControls()
        }
    }

    func clearAgentTimeline() {
        agentRoundCount = 0
        agentCurrentRoundCard = nil
        agentCurrentRoundQueryLabel = nil
        agentTimelineView.isHidden = true
        agentTaskEmptyLabel.isHidden = false
        agentTimelineView.string = ""
        for view in agentTimelineStack.arrangedSubviews where view !== agentTimelineView {
            agentTimelineStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    func clearAgentApprovalContainer() {
        for subview in agentApprovalContainer.subviews {
            subview.removeFromSuperview()
        }
    }

    private func beginAgentRound(_ round: Int) {
        agentRoundCount = max(agentRoundCount, round)
        agentTimelineView.isHidden = true
        agentTaskEmptyLabel.isHidden = true
        let card = AIAssistantCard()
        card.translatesAutoresizingMaskIntoConstraints = false
        let badge = SettingsBadge(text: LT("Assistant", "assistant.agent.round", round))
        let query = NSTextField(labelWithString: agentUserTaskText)
        query.font = .systemFont(ofSize: Typography.body, weight: .semibold)
        query.textColor = AIAssistantTheme.text
        query.lineBreakMode = .byTruncatingTail
        query.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [badge, query])
        header.orientation = .horizontal
        header.spacing = 8
        header.alignment = .centerY
        header.translatesAutoresizingMaskIntoConstraints = false
        let content = NSStackView(views: [header])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 7
        content.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(content)
        agentTimelineStack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: agentTimelineStack.widthAnchor).isActive = true
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            content.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor)
        ])
        agentCurrentRoundCard = card
        agentCurrentRoundQueryLabel = query
        scrollAgentTimelineToBottom()
    }

    func appendAgentLine(_ text: String,
                         color: NSColor = .labelColor,
                         bold: Bool = false,
                         spacingBefore: CGFloat = 0) {
        guard !text.isEmpty else { return }
        if agentCurrentRoundCard == nil {
            beginAgentRound(max(1, agentRoundCount + 1))
        }
        guard let card = agentCurrentRoundCard,
              let content = card.subviews.compactMap({ $0 as? NSStackView }).first else { return }

        let isTool = text.hasPrefix(LT("Assistant", "assistant.agent.tool_requested", "", ""))
            || text.contains(LT("Assistant", "assistant.agent.tool_finished", "", ""))
        let row = DynamicColorView()
        row.wantsLayer = true
        row.layer?.cornerRadius = 8
        row.layer?.cornerCurve = .continuous
        row.dynamicBackgroundColor = AIAssistantTheme.surfaceSubtle
        row.translatesAutoresizingMaskIntoConstraints = false

        let dot = SettingsStatusDot(state: color == .systemRed ? .warning :
                (color == .systemGreen ? .connected : .disabled))
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = bold
            ? .systemFont(ofSize: Typography.body, weight: .semibold)
            : .systemFont(ofSize: Typography.body)
        label.textColor = color == .labelColor ? AIAssistantTheme.text2(for: label.effectiveAppearance) : color
        label.isSelectable = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(dot)
        row.addSubview(label)
        content.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 10),
            dot.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: row.topAnchor, constant: 7),
            label.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -7)
        ])
        dot.isHidden = !isTool && !bold
        scrollAgentTimelineToBottom()
    }

    /// 流式正文增量：追加到当前轮次的正文标签，不重建整个时间线。
    func appendAgentText(_ text: String) {
        guard !text.isEmpty else { return }
        if agentCurrentRoundCard == nil { beginAgentRound(1) }
        guard let card = agentCurrentRoundCard,
              let content = card.subviews.compactMap({ $0 as? NSStackView }).first else { return }
        if let label = content.arrangedSubviews.compactMap({ $0 as? NSTextField }).last(where: {
            $0.tag == 901
        }) {
            label.stringValue += text
        } else {
            let label = NSTextField(wrappingLabelWithString: text)
            label.tag = 901
            label.font = .systemFont(ofSize: Typography.body + 0.5)
            label.textColor = AIAssistantTheme.text
            label.isSelectable = true
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            content.addArrangedSubview(label)
            label.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        }
        scrollAgentTimelineToBottom()
    }

    func scrollAgentTimelineToBottom() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let scroll = self.agentTimelineScroll
            scroll.documentView?.layoutSubtreeIfNeeded()
            let documentHeight = scroll.documentView?.bounds.height ?? 0
            let contentHeight = scroll.contentView.bounds.height
            let point = NSPoint(x: 0, y: max(0, documentHeight - contentHeight))
            scroll.contentView.scroll(to: point)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    /// 工具参数的紧凑预览：字符串值截断到 60 字符，非字符串按调试形式展示。
    static func agentArgumentPreview(_ argumentsJSON: String) -> String {
        guard let data = argumentsJSON.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return String(argumentsJSON.prefix(80))
        }
        let parts = object
            .sorted { $0.key < $1.key }
            .map { key, value -> String in
                if let string = value as? String {
                    let flattened = string.replacingOccurrences(of: "\n", with: " ")
                    let truncated = flattened.count > 60
                        ? String(flattened.prefix(60)) + "…"
                        : flattened
                    return "\(key)=\(truncated)"
                }
                return "\(key)=\(value)"
            }
        return parts.joined(separator: ", ")
    }
}
