import Cocoa

// MARK: - Provider 状态 / 发送 / 流式事件 / 新建删除 / 输入回调

extension AIAssistantWindowController {

    // MARK: Provider 可用性

    func refreshProviderState() {
        try? configStore.load()
        let profile = configStore.defaultProfile
        let hasProvider = profile != nil
        chatColumn.isHidden = !hasProvider
        applyEmptyStateContent(hasProvider: hasProvider)
        agentEmptyContainer.isHidden = hasProvider
        agentMainView.isHidden = !hasProvider
        if let profile {
            // 顶栏空间有限，优先展示真实模型名；提供商名称放侧栏底部。
            modelLabel.stringValue = profile.model
            sidebarModelLabel.stringValue = profile.model
            sidebarModelKindLabel.stringValue = profile.name
            modelButton.title = profile.model
            agentModelButton.title = profile.model
            sidebarModelIcon.configure(title: profile.name, key: profile.id.uuidString, symbol: "cpu")
        } else {
            modelLabel.stringValue = LT("Assistant", "assistant.chat.model.none")
            sidebarModelLabel.stringValue = LT("Assistant", "assistant.chat.model.none")
            sidebarModelKindLabel.stringValue = ""
            modelButton.title = LT("Assistant", "assistant.chat.model.none")
            agentModelButton.title = LT("Assistant", "assistant.chat.model.none")
        }
        if activeRequestID == nil && !chatService.isStreaming && pendingDeleteID == nil {
            statusLabel.stringValue = LT("Assistant", "assistant.chat.status.ready")
        }
        updateControls()
        updateAgentControls()
    }

    /// 区分「未配置服务」与「已配置但当前会话为空」，避免欢迎建议被设置引导覆盖。
    func applyEmptyStateContent(hasProvider: Bool) {
        if hasProvider {
            emptyTitleLabel.stringValue = LT("Assistant", "assistant.chat.welcome.title")
            emptyMessageLabel.stringValue = LT("Assistant", "assistant.chat.welcome.message")
        } else {
            emptyTitleLabel.stringValue = LT("Assistant", "assistant.empty.title")
            emptyMessageLabel.stringValue = LT("Assistant", "assistant.empty.message")
        }
        emptySettingsButton.isHidden = hasProvider
        emptySuggestionsStack.isHidden = !hasProvider
    }

    // MARK: 控件状态

    func updateControls() {
        let streaming = activeRequestID != nil || chatService.isStreaming
        let hasProvider = configStore.defaultProfile != nil
        applyEmptyStateContent(hasProvider: hasProvider)
        let inputIsEmpty = inputTextView.string
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        sendButton.isEnabled = hasProvider && !streaming
            && pendingDeleteID == nil
            && !inputIsEmpty
        stopButton.isHidden = !streaming
        stopButton.isEnabled = streaming
        sendButton.alphaValue = 1
        newConversationButton.isEnabled = pendingDeleteID == nil
        deleteConversationButton.isEnabled = pendingDeleteID == nil
            && tableView.selectedRow >= 0
            && !summaries.isEmpty
        if currentConversationID == nil && !streaming {
            emptyStateContainer.isHidden = false
            messageStream.isHidden = true
        }
    }

    func refreshPlaceholder() {
        inputPlaceholderLabel.isHidden = !inputTextView.string.isEmpty
        updateControls()
    }

    // MARK: 发送 / 停止

    func sendCurrentMessage() {
        guard pendingDeleteID == nil else { return }
        let text = inputTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        refreshProviderState()
        guard configStore.defaultProfile != nil else { return }

        let conversationID: UUID
        if let currentConversationID {
            conversationID = currentConversationID
        } else {
            do {
                let created = try conversationStore.create()
                currentConversationID = created.id
                conversationID = created.id
                loadConversations()
                renderConversation(id: created.id)
            } catch {
                statusLabel.stringValue = error.localizedDescription
                return
            }
        }

        preparePageContextIfNeeded(for: text) { [weak self] pagePrompt in
            guard let self else { return }
            let knowledgePrompt: String?
            if KnowledgeContextIntent.needsKnowledge(text) {
                let results = KnowledgeIndexStore.shared.search(query: text, limit: 6)
                knowledgePrompt = KnowledgeIndexStore.shared.promptBlock(results: results)
            } else {
                knowledgePrompt = nil
            }
            let memoryPrompt = AIMemoryStore.shared.promptBlock()
            self.beginChatSend(text: text, conversationID: conversationID,
                               pagePrompt: [pagePrompt, knowledgePrompt, memoryPrompt]
                                .compactMap { $0 }.joined(separator: "\n\n"))
        }
    }

    private func preparePageContextIfNeeded(for text: String,
                                             completion: @escaping (String?) -> Void) {
        guard BrowserContextIntent.needsPageContext(text, skillIdentifier: selectedSkillIdentifier) else {
            completion(nil)
            return
        }
        guard let reader = BrowserAIHub.shared.activeProvider() else {
            completion(L("ai.browser.error.unavailable"))
            return
        }
        reader.currentPage(includeContent: true) { result in
            switch result {
            case .success(let page):
                completion(AIBrowserContentSanitizer.promptBlock(page: page))
            case .failure(let error):
                completion(LT("Assistant", "assistant.chat.page_read_failed",
                              error.localizedDescription))
            }
        }
    }

    private func beginChatSend(text: String, conversationID: UUID, pagePrompt: String?) {
        var systemPrompt: String?
        if let identifier = selectedSkillIdentifier {
            do {
                let body = try SkillCoordinator.shared.activate(identifier)
                systemPrompt = LT("Assistant", "assistant.chat.skill_prompt_format",
                                  selectedSkillName ?? identifier) + "\n\n" + body
            } catch {
                statusLabel.stringValue = error.localizedDescription
                return
            }
        }
        if let pagePrompt {
            systemPrompt = [systemPrompt, pagePrompt].compactMap { $0 }.joined(separator: "\n\n")
        }
        do {
            _ = try chatService.sendMessage(text,
                                            conversationID: conversationID,
                                            systemPrompt: systemPrompt) { [weak self] event in
                self?.handleEvent(event)
            }
            inputTextView.string = ""
            refreshPlaceholder()
            updateTranscriptEmptyState(messageCount: 1)
        } catch {
            activeRequestID = nil
            loadConversations()
            renderConversation(id: conversationID)
            statusLabel.stringValue = error.localizedDescription
            updateControls()
        }
    }

    @objc func sendClicked() {
        sendCurrentMessage()
    }

    @objc func stopClicked() {
        guard activeRequestID != nil || chatService.isStreaming else { return }
        statusLabel.stringValue = LT("Assistant", "assistant.chat.status.stopping")
        chatService.cancel()
        updateControls()
    }

    // MARK: 事件处理（requestID/conversationID 过滤防串流）

    func handleEvent(_ event: ChatServiceEvent) {
        switch event {
        case .started(let requestID, let conversation):
            activeRequestID = requestID
            statusLabel.stringValue = LT("Assistant", "assistant.chat.status.generating")
            loadConversations()
            if conversation.id == currentConversationID {
                messageStream.beginStreaming(conversation: conversation)
            }
            updateControls()

        case .textDelta(let requestID, let conversationID, let text):
            guard requestID == activeRequestID else { return }
            guard conversationID == currentConversationID else { return }
            appendStreamingText(text)

        case .usage:
            break

        case .completed(let requestID, let conversation, _):
            guard requestID == activeRequestID else { return }
            activeRequestID = nil
            statusLabel.stringValue = LT("Assistant", "assistant.chat.status.done")
            messageStream.endStreaming()
            loadConversations()
            if conversation.id == currentConversationID {
                renderTranscript(conversation: conversation)
            }
            resolvePendingDeleteIfReady()
            updateControls()

        case .failed(let requestID, let conversationID, let error, let conversation):
            guard requestID == activeRequestID else { return }
            activeRequestID = nil
            statusLabel.stringValue = error.localizedDescription
            messageStream.endStreaming()
            loadConversations()
            if conversationID == currentConversationID {
                renderTranscript(conversation: conversation)
            }
            resolvePendingDeleteIfReady()
            updateControls()

        case .cancelled(let requestID, let conversationID, let conversation):
            guard requestID == activeRequestID else { return }
            activeRequestID = nil
            statusLabel.stringValue = LT("Assistant", "assistant.chat.status.stopped")
            messageStream.endStreaming()
            loadConversations()
            if conversationID == currentConversationID {
                renderTranscript(conversation: conversation)
            }
            resolvePendingDeleteIfReady()
            updateControls()
        }
    }

    // MARK: 新建 / 删除会话

    @objc func newConversationClicked() {
        guard pendingDeleteID == nil else { return }
        do {
            let conversation = try conversationStore.create()
            currentConversationID = conversation.id
            loadConversations()
            renderConversation(id: conversation.id)
            statusLabel.stringValue = LT("Assistant", "assistant.chat.status.ready")
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
    }

    @objc func deleteConversationClicked() {
        guard pendingDeleteID == nil else { return }
        let row = tableView.selectedRow
        guard row >= 0, row < displayedSummaries.count, let window else { return }
        let summary = displayedSummaries[row]
        let title = summary.title.isEmpty
            ? LT("Assistant", "assistant.conversations.untitled")
            : summary.title

        let alert = NSAlert()
        alert.messageText = LT("Assistant", "assistant.conversations.delete_title")
        alert.informativeText = LT("Assistant", "assistant.conversations.delete_message", title)
        alert.addButton(withTitle: LT("Assistant", "assistant.conversations.delete_confirm"))
        alert.addButton(withTitle: LT("Assistant", "assistant.conversations.delete_cancel"))
        alert.buttons.first?.hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.beginDeleteConversation(id: summary.id)
        }
    }

    /// 删除正在生成的会话：先 cancel，等终态事件再删除
    func beginDeleteConversation(id: UUID) {
        guard pendingDeleteID == nil else { return }
        if chatService.streamingConversationID == id {
            pendingDeleteID = id
            statusLabel.stringValue = LT("Assistant", "assistant.chat.status.stopping")
            chatService.cancel()
            updateControls()
            // 兜底：终态事件缺失时 2 秒后重试
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.pendingDeleteID == id, !self.chatService.isStreaming else { return }
                self.performDeleteConversation(id: id)
            }
        } else {
            performDeleteConversation(id: id)
        }
    }

    func resolvePendingDeleteIfReady() {
        guard let id = pendingDeleteID, !chatService.isStreaming else { return }
        performDeleteConversation(id: id)
    }

    func performDeleteConversation(id: UUID) {
        pendingDeleteID = nil
        do {
            try conversationStore.delete(id: id)
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
        if currentConversationID == id {
            currentConversationID = nil
        }
        loadConversations()
        statusLabel.stringValue = LT("Assistant", "assistant.chat.status.ready")
    }

    // MARK: 空态 / 主题 / 输入

    @objc func openAISettingsClicked() {
        onOpenAISettings?()
    }

    func themeDidChange() {
        modelLabel.textColor = ThemeManager.accent
        if activeRequestID == nil {
            refreshProviderState()
        }
        // 流式生成中不从磁盘重渲染，避免丢失未落盘的增量文本
        guard activeRequestID == nil else { return }
        if let id = currentConversationID {
            renderConversation(id: id)
        }
    }

    func textDidChange(_ notification: Notification) {
        if (notification.object as? NSTextView) === agentInputTextView {
            agentInputPlaceholderLabel.isHidden = agentInputTextView.string.isEmpty
            updateAgentControls()
            return
        }
        refreshPlaceholder()
    }
}
