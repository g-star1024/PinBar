import Cocoa

// MARK: - Agent 时间线渲染

extension AIAssistantWindowController {

    func handleAgentEvent(_ event: AgentTimelineEvent) {
        switch event {
        case .roundStarted(let round):
            appendAgentLine(LT("Assistant", "assistant.agent.round", round),
                            color: .secondaryLabelColor, bold: true, spacingBefore: 12)
        case .assistantText(let delta):
            appendAgentText(delta)
        case .toolRequested(let call):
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
            // 正文已在流式阶段增量展示，完成事件不重复追加。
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
        agentTimelineView.textStorage?.setAttributedString(NSAttributedString(string: ""))
    }

    func clearAgentApprovalContainer() {
        for subview in agentApprovalContainer.subviews {
            subview.removeFromSuperview()
        }
    }

    func appendAgentLine(_ text: String,
                         color: NSColor = .labelColor,
                         bold: Bool = false,
                         spacingBefore: CGFloat = 0) {
        guard let storage = agentTimelineView.textStorage, !text.isEmpty else { return }
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = spacingBefore
        style.paragraphSpacing = 4
        storage.append(NSAttributedString(
            string: text + "\n",
            attributes: [.font: bold ? NSFont.boldSystemFont(ofSize: Typography.body) : NSFont.systemFont(ofSize: Typography.body),
                         .foregroundColor: color,
                         .paragraphStyle: style]
        ))
        scrollAgentTimelineToBottom()
    }

    /// 流式正文增量：不加换行，跟随上一次输出续写。
    func appendAgentText(_ text: String) {
        guard let storage = agentTimelineView.textStorage, !text.isEmpty else { return }
        storage.append(NSAttributedString(
            string: text,
            attributes: [.font: NSFont.systemFont(ofSize: Typography.emphasized),
                         .foregroundColor: NSColor.labelColor]
        ))
        scrollAgentTimelineToBottom()
    }

    func scrollAgentTimelineToBottom() {
        let length = (agentTimelineView.string as NSString).length
        guard length > 0 else { return }
        agentTimelineView.scrollRangeToVisible(NSRange(location: length, length: 0))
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
