import AppKit

/// 访问窗内的 AI 助手控制器：右下角悬浮按钮 + 全屏沉浸会话覆盖层。
/// 每次打开覆盖层新建一个会话并落盘，与独立 AI 窗口共享 ConversationStore。
/// 文案复用 Assistant.strings；开关 pinbar.aiFloatingButton 控制悬浮入口。
final class BrowserChatOverlayController: NSObject {

    private let configStore = AIConfigStore()
    private let conversationStore = ConversationStore()
    private let keychain: KeychainStoring = KeychainStore()
    private lazy var chatService = ChatService(configStore: configStore,
                                               conversationStore: conversationStore,
                                               keychain: keychain,
                                               client: AIClient())

    /// 悬浮按钮宿主视图（BrowserViewController.view）。
    private weak var hostView: NSView?
    private var conversationID: UUID?
    private var activeRequestID: UUID?
    private var hasProvider = false

    // MARK: 子视图

    private lazy var floatingButton: NSButton = {
        let button = NSButton()
        button.bezelStyle = .inline
        button.isBordered = false
        button.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        button.contentTintColor = .white
        button.wantsLayer = true
        button.layer?.backgroundColor = ThemeManager.accent.cgColor
        button.layer?.cornerRadius = 18
        button.layer?.cornerCurve = .continuous
        button.target = self
        button.action = #selector(floatingButtonClicked)
        button.setAccessibilityLabel(LT("Assistant", "assistant.title"))
        return button
    }()

    private lazy var overlay = BrowserChatOverlayView()

    // MARK: 安装与显隐

    /// 由 BrowserViewController 在 layout() 中调用一次；悬浮层位于缩放层之上。
    func install(in host: NSView) {
        guard hostView == nil else {
            syncFloatingVisibility()
            return
        }
        hostView = host
        wireOverlay()
        floatingButton.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(floatingButton)
        overlay.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(overlay)
        // 覆盖层底部止于工具栏顶部：打开会话时仍可操作底部工具栏（主页/刷新/前进等），
        // 避免全屏不透明视图盖住工具栏导致点击全部被吞。
        NSLayoutConstraint.activate([
            floatingButton.widthAnchor.constraint(equalToConstant: 36),
            floatingButton.heightAnchor.constraint(equalToConstant: 36),
            floatingButton.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -Spacing.m),
            floatingButton.bottomAnchor.constraint(equalTo: host.bottomAnchor,
                                                   constant: -(Metrics.toolbarHeight + Spacing.m)),

            overlay.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: host.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: host.bottomAnchor,
                                            constant: -Metrics.toolbarHeight)
        ])
        overlay.isHidden = true
        syncFloatingVisibility()
    }

    /// 面板每次出现时按设置中心开关同步悬浮按钮。
    func syncFloatingVisibility() {
        floatingButton.isHidden = !Preferences.aiFloatingButtonEnabled
    }

    private func wireOverlay() {
        overlay.onClose = { [weak self] in self?.closeOverlay() }
        overlay.onNewConversation = { [weak self] in self?.startNewConversation() }
        overlay.onSend = { [weak self] in self?.sendCurrentMessage() }
        overlay.onStop = { [weak self] in self?.stopStreaming() }
        overlay.onOpenSettings = {
            SettingsWindowController.shared.showSettings(pane: "ai")
        }
    }

    // MARK: 打开 / 关闭

    @objc private func floatingButtonClicked() {
        overlay.isHidden = false
        refreshProviderState()
        // 恢复上次会话历史（跨打开周期缓存）；ID 失效（已删除）则回空态。
        if conversationID == nil {
            conversationID = Preferences.aiOverlayConversationID
        }
        if hasProvider {
            renderConversation()
            overlay.focusInput()
        }
    }

    /// 新开对话：清空会话记忆回到空态，下次发送创建全新会话。
    func startNewConversation() {
        guard activeRequestID == nil && !chatService.isStreaming else { return }
        conversationID = nil
        Preferences.aiOverlayConversationID = nil
        renderConversation()
        overlay.updateState(hasProvider: hasProvider, streaming: false)
        if hasProvider {
            overlay.statusText = LT("Assistant", "assistant.chat.status.ready")
            overlay.focusInput()
        }
    }

    private func closeOverlay() {
        if activeRequestID != nil || chatService.isStreaming {
            chatService.cancel()
        }
        overlay.isHidden = true
    }

    /// 首次发消息时才落盘新会话，避免仅打开覆盖层就产生空会话。
    @discardableResult
    private func ensureConversation() -> UUID? {
        if let conversationID { return conversationID }
        let created = try? conversationStore.create().id
        conversationID = created
        // 记住会话 ID，下次打开覆盖层恢复历史。
        Preferences.aiOverlayConversationID = created
        return conversationID
    }

    // MARK: 发送 / 停止

    private func stopStreaming() {
        guard activeRequestID != nil || chatService.isStreaming else { return }
        overlay.statusText = LT("Assistant", "assistant.chat.status.stopping")
        chatService.cancel()
        overlay.updateControls()
    }

    private func sendCurrentMessage() {
        let text = overlay.inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        refreshProviderState()
        guard hasProvider else { return }
        guard let conversationID = ensureConversation() else {
            overlay.statusText = AIError.storage.localizedDescription
            return
        }

        do {
            _ = try chatService.sendMessage(text, conversationID: conversationID) { [weak self] event in
                self?.handleEvent(event)
            }
            overlay.inputText = ""
        } catch {
            activeRequestID = nil
            overlay.statusText = error.localizedDescription
            renderConversation()
            overlay.updateControls()
        }
    }

    // MARK: 流式事件

    private func handleEvent(_ event: ChatServiceEvent) {
        switch event {
        case .started(let requestID, let conversation):
            activeRequestID = requestID
            overlay.statusText = LT("Assistant", "assistant.chat.status.generating")
            overlay.beginStreaming(conversation: conversation)
            overlay.updateState(hasProvider: true, streaming: true)

        case .textDelta(let requestID, _, let text):
            guard requestID == activeRequestID else { return }
            overlay.appendStreamingText(text)

        case .usage:
            break

        case .completed(let requestID, let conversation, _):
            guard requestID == activeRequestID else { return }
            activeRequestID = nil
            overlay.statusText = LT("Assistant", "assistant.chat.status.done")
            overlay.renderTranscript(conversation: conversation)
            overlay.updateState(hasProvider: true, streaming: false)

        case .failed(let requestID, _, let error, let conversation):
            guard requestID == activeRequestID else { return }
            activeRequestID = nil
            overlay.statusText = error.localizedDescription
            overlay.renderTranscript(conversation: conversation)
            overlay.updateState(hasProvider: true, streaming: false)

        case .cancelled(let requestID, _, let conversation):
            guard requestID == activeRequestID else { return }
            activeRequestID = nil
            overlay.statusText = LT("Assistant", "assistant.chat.status.stopped")
            overlay.renderTranscript(conversation: conversation)
            overlay.updateState(hasProvider: true, streaming: false)
        }
    }

    // MARK: 渲染与状态

    private func renderConversation() {
        guard let conversationID,
              let conversation = try? conversationStore.load(id: conversationID) else {
            // 会话已被删除或从未创建：清除记忆，下次全新对话。
            Preferences.aiOverlayConversationID = nil
            overlay.renderTranscript(conversation: nil)
            return
        }
        overlay.renderTranscript(conversation: conversation)
    }

    private func refreshProviderState() {
        try? configStore.load()
        hasProvider = configStore.defaultProfile != nil
        overlay.updateState(hasProvider: hasProvider,
                            streaming: activeRequestID != nil || chatService.isStreaming)
        if hasProvider, activeRequestID == nil {
            overlay.statusText = LT("Assistant", "assistant.chat.status.ready")
        }
    }
}
