import AppKit

/// 访问窗内的 AI 助手控制器：可拖动悬浮入口 + 网页右侧轻量会话面板。
/// 每次打开覆盖层新建一个会话并落盘，与独立 AI 窗口共享 ConversationStore。
/// 文案复用 Assistant.strings；开关 pinbar.aiFloatingButton 控制悬浮入口。
final class BrowserChatOverlayController: NSObject {

    private let configStore: AIConfigStore
    private let conversationStore: ConversationStore
    private let keychain: KeychainStoring
    private let chatService: ChatService

    init(configStore: AIConfigStore = AIConfigStore(),
         conversationStore: ConversationStore = ConversationStore(),
         keychain: KeychainStoring = KeychainStore(),
         chatService: ChatService? = nil) {
        self.configStore = configStore
        self.conversationStore = conversationStore
        self.keychain = keychain
        self.chatService = chatService ?? ChatService(configStore: configStore,
                                                       conversationStore: conversationStore,
                                                       keychain: keychain,
                                                       client: AIClient())
        super.init()
    }

    /// 悬浮按钮宿主视图（BrowserViewController.view）。
    private weak var hostView: NSView?
    private var conversationID: UUID?
    private var activeRequestID: UUID?
    private var hasProvider = false
    private var selectedSkillIdentifier: String?
    private var selectedSkillName: String?
    private var lastFailedInput: String?
    private var failedRequestAccepted = false
    private var isRetryableFailure = false
    private var isCheckingConnection = false
    var currentPageProvider: (() -> (title: String?, url: URL?))?
    var browserReader: BrowserAIReadProviding?
    private var isPreparingPageContext = false

    // MARK: 子视图

    private lazy var floatingButton: DraggableAIFloatingButton = {
        let button = DraggableAIFloatingButton(frame: .zero)
        button.accessibilityLabel = LT("Assistant", "assistant.title")
        button.onOpen = { [weak self] in self?.floatingButtonClicked() }
        button.onPan = { [weak self] recognizer in self?.handleFloatingPan(recognizer) }
        return button
    }()

    private var isDraggingFloatingButton = false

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
        floatingButton.translatesAutoresizingMaskIntoConstraints = true
        floatingButton.frame = NSRect(x: 0, y: 0,
                                      width: FloatingButtonPlacement.size,
                                      height: FloatingButtonPlacement.size)
        // 本次产品要求：AI 会话覆盖整个浏览器窗口，而不是右下角小浮卡。
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: host.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ])
        overlay.isHidden = true
        applyFloatingPosition()
        syncFloatingVisibility()
    }

    /// 面板每次出现时按设置中心开关同步悬浮按钮。
    func syncFloatingVisibility() {
        floatingButton.isHidden = !Preferences.aiFloatingButtonEnabled
        if !floatingButton.isHidden { applyFloatingPosition() }
    }

    /// 宿主尺寸变化后重新钳制；拖动进行中不把鼠标位移覆盖掉。
    func hostViewDidLayout() {
        guard !isDraggingFloatingButton else { return }
        applyFloatingPosition()
    }

    private var hostIsFlipped: Bool {
        (hostView as? NSView)?.isFlipped ?? false
    }

    private func applyFloatingPosition() {
        guard let host = hostView, host.bounds.width > 0, host.bounds.height > 0 else { return }
        let origin: NSPoint
        if let normalized = Preferences.aiFloatingButtonPosition {
            origin = FloatingButtonPlacement.origin(for: normalized,
                                                    in: host.bounds,
                                                    flipped: hostIsFlipped)
        } else {
            origin = FloatingButtonPlacement.defaultOrigin(in: host.bounds,
                                                           flipped: hostIsFlipped)
        }
        floatingButton.frame.origin = origin
    }

    private func handleFloatingPan(_ recognizer: NSPanGestureRecognizer) {
        guard let host = hostView else { return }
        let translation = recognizer.translation(in: host)
        switch recognizer.state {
        case .began, .changed:
            moveFloatingButton(by: translation)
            recognizer.setTranslation(.zero, in: host)
        case .ended:
            moveFloatingButton(by: translation)
            finishFloatingDrag(cancelled: false)
        case .cancelled, .failed:
            finishFloatingDrag(cancelled: true)
        default:
            break
        }
    }

    #if DEBUG
    var debugFloatingButton: NSView { floatingButton }
    var debugOverlay: BrowserChatOverlayView { overlay }
    func debugOpenOverlay() { floatingButtonClicked() }
    func debugSendCurrentMessage() { sendCurrentMessage() }
    var debugConversationID: UUID? { conversationID }
    var debugCanRetryLastMessage: Bool { isRetryableFailure }
    func debugSetConversationID(_ id: UUID) { conversationID = id }
    func debugSetLastFailedInput(_ text: String) { lastFailedInput = text }
    func debugHandleEvent(_ event: ChatServiceEvent) { handleEvent(event) }
    func debugMoveFloatingButton(by translation: NSPoint) {
        moveFloatingButton(by: translation)
    }
    func debugFinishFloatingDrag(cancelled: Bool) {
        finishFloatingDrag(cancelled: cancelled)
    }
    #endif

    private func moveFloatingButton(by translation: NSPoint) {
        guard let host = hostView else { return }
        isDraggingFloatingButton = true
        let current = floatingButton.frame.origin
        let proposed = NSPoint(x: current.x + translation.x, y: current.y + translation.y)
        let origin = FloatingButtonPlacement.clampedOrigin(for: proposed,
                                                           in: host.bounds,
                                                           flipped: hostIsFlipped)
        floatingButton.frame.origin = origin
    }

    private func finishFloatingDrag(cancelled: Bool) {
        guard isDraggingFloatingButton else { return }
        isDraggingFloatingButton = false
        if cancelled {
            applyFloatingPosition()
        } else if let host = hostView {
            Preferences.aiFloatingButtonPosition = FloatingButtonPlacement.normalizedCenter(
                for: floatingButton.frame.origin, in: host.bounds)
        }
    }

    private func wireOverlay() {
        overlay.onClose = { [weak self] in self?.closeOverlay() }
        overlay.onNewConversation = { [weak self] in self?.startNewConversation() }
        overlay.onSend = { [weak self] in self?.sendCurrentMessage() }
        overlay.onStop = { [weak self] in self?.stopStreaming() }
        overlay.onSkillPickerRequested = { [weak self] anchor in
            self?.showSkillPicker(anchor: anchor)
        }
        overlay.onModelPickerRequested = { [weak self] anchor in
            self?.showModelPicker(anchor: anchor)
        }
        overlay.onOpenSettings = {
            SettingsWindowController.shared.showSettings(pane: "ai")
        }
        overlay.onRetry = { [weak self] in self?.retryConnection() }
        overlay.onSuggestion = { [weak self] prompt in
            self?.overlay.clearConnectionError()
            self?.overlay.inputText = prompt
            self?.sendCurrentMessage()
        }
        overlay.onExportTables = { [weak self] in self?.exportCurrentTables() }
    }

    // MARK: 打开 / 关闭

    @objc private func floatingButtonClicked() {
        overlay.isHidden = false
        let page = currentPageProvider?()
        overlay.updatePageContext(title: page?.title, host: page?.url?.host)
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
        lastFailedInput = nil
        isRetryableFailure = false
        overlay.clearConnectionError()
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

    private func sendCurrentMessage(retryingLastMessage: Bool = false) {
        let text = overlay.inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isPreparingPageContext else { return }
        refreshProviderState()
        guard hasProvider else { return }
        overlay.clearConnectionError()
        lastFailedInput = text
        failedRequestAccepted = false
        isRetryableFailure = retryingLastMessage
        guard ensureConversation() != nil else {
            overlay.statusText = AIError.storage.localizedDescription
            return
        }

        isPreparingPageContext = true
        overlay.updateControls()
        let page = currentPageProvider?()
        overlay.statusText = LT("Assistant", "assistant.overlay.reading_page")
        let finish: (AIBrowserPage?) -> Void = { [weak self] browserPage in
            guard let self else { return }
            self.isPreparingPageContext = false
            self.beginChatRequest(text: text, retrying: retryingLastMessage, page: browserPage)
        }
        if let browserReader {
            browserReader.currentPage(includeContent: true) { result in
                switch result {
                case .success(let page): finish(page)
                case .failure: finish(nil)
                }
            }
        } else {
            let fallback = AIBrowserPage(tabID: UUID(), title: page?.title, url: page?.url)
            finish(fallback)
        }
    }

    private func exportCurrentTables() {
        guard let browserReader else {
            overlay.statusText = AIBrowserBridgeError.unavailable.localizedDescription
            return
        }
        overlay.statusText = LT("Assistant", "assistant.overlay.reading_tables")
        browserReader.currentPage(includeContent: true) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let page):
                guard !page.tables.isEmpty else {
                    self.overlay.statusText = L("ai.table_export.no_tables")
                    return
                }
                DispatchQueue.main.async {
                    TableExporter.presentSavePanel(tables: page.tables,
                                                    window: self.overlay.window) { exportResult in
                        switch exportResult {
                        case .success(let url):
                            self.overlay.statusText = String(
                                format: L("ai.table_export.saved"), url.lastPathComponent)
                        case .failure(let error):
                            self.overlay.statusText = error.localizedDescription
                        }
                    }
                }
            case .failure(let error):
                self.overlay.statusText = error.localizedDescription
            }
        }
    }

    private func beginChatRequest(text: String, retrying: Bool, page: AIBrowserPage?) {
        guard let conversationID else { return }
        var prompt = LT("Assistant", "assistant.overlay.page_system_prompt")
        if let page {
            prompt += "\n\n" + AIBrowserContentSanitizer.promptBlock(page: page)
        } else {
            prompt += "\n" + LT("Assistant", "assistant.overlay.page_unavailable")
        }
        do {
            if let identifier = selectedSkillIdentifier {
                let body = try SkillCoordinator.shared.activate(identifier)
                let skillPrompt = LT("Assistant", "assistant.chat.skill_prompt_format",
                                     selectedSkillName ?? identifier) + "\n\n" + body
                prompt = [skillPrompt, prompt].joined(separator: "\n\n")
            }
            _ = try chatService.sendMessage(text,
                                            conversationID: conversationID,
                                            systemPrompt: prompt,
                                            retryingLastMessage: retrying) { [weak self] event in
                if case .started = event { self?.failedRequestAccepted = true }
                self?.handleEvent(event)
            }
            overlay.inputText = ""
        } catch {
            activeRequestID = nil
            isRetryableFailure = true
            if !failedRequestAccepted { overlay.inputText = text }
            overlay.statusText = error.localizedDescription
            overlay.showConnectionError(error.localizedDescription)
            renderConversation()
            overlay.updateState(hasProvider: true, streaming: false)
        }
    }

    private func retryConnection() {
        if let failed = lastFailedInput, !failed.isEmpty {
            overlay.inputText = failed
        }
        refreshProviderState()
        guard hasProvider else { return }
        guard !isCheckingConnection, let profile = configStore.defaultProfile else { return }
        isCheckingConnection = true
        overlay.statusText = "正在检查模型连接…"
        let apiKey = try? keychain.apiKey(for: profile.id)
        chatService.testConnection(profile: profile, apiKey: apiKey) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isCheckingConnection = false
                switch result {
                case .success:
                    self.overlay.clearConnectionError()
                    if self.isRetryableFailure,
                       let draft = self.lastFailedInput,
                       self.overlay.inputText.trimmingCharacters(in: .whitespacesAndNewlines) == draft {
                        self.overlay.statusText = "连接正常，正在重新生成回复…"
                        self.sendCurrentMessage(retryingLastMessage: true)
                    } else {
                        self.overlay.statusText = "连接正常，可以再次发送"
                        self.overlay.focusInput()
                    }
                case .failure(let error):
                    self.overlay.showConnectionError(error.localizedDescription)
                    self.overlay.statusText = error.localizedDescription
                }
                self.overlay.updateState(hasProvider: true, streaming: false)
            }
        }
    }

    // MARK: 流式事件

    private func handleEvent(_ event: ChatServiceEvent) {
        switch event {
        case .started(let requestID, let conversation):
            failedRequestAccepted = true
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
            lastFailedInput = nil
            isRetryableFailure = false
            overlay.clearConnectionError()
            overlay.renderTranscript(conversation: conversation)
            overlay.updateState(hasProvider: true, streaming: false)

        case .failed(let requestID, _, let error, let conversation):
            guard requestID == activeRequestID else { return }
            activeRequestID = nil
            isRetryableFailure = true
            overlay.inputText = lastFailedInput ?? overlay.inputText
            overlay.statusText = error.localizedDescription
            overlay.showConnectionError(error.localizedDescription)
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
        overlay.updateModelSelection(name: configStore.defaultProfile?.model)
        overlay.updateState(hasProvider: hasProvider,
                            streaming: activeRequestID != nil || chatService.isStreaming)
        if hasProvider, activeRequestID == nil {
            overlay.statusText = LT("Assistant", "assistant.chat.status.ready")
        }
    }

    private func showSkillPicker(anchor: NSButton) {
        AIInputPickerPresenter.shared.present(
            items: AIInputPickerItem.skillItems(selectedIdentifier: selectedSkillIdentifier),
            selectedIdentifier: selectedSkillIdentifier,
            anchor: anchor,
            accessibilityLabel: LT("Assistant", "assistant.chat.skill.none")
        ) { [weak self] identifier in
            self?.selectSkill(identifier: identifier)
        }
    }

    private func selectSkill(identifier: String?) {
        selectedSkillIdentifier = identifier
        selectedSkillName = nil
        if let identifier,
           let skill = SkillCoordinator.shared.enabledSkills().first(where: { $0.id == identifier }) {
            selectedSkillName = skill.name
        }
        overlay.updateSkillSelection(name: selectedSkillName)
    }

    private func showModelPicker(anchor: NSButton) {
        try? configStore.load()
        let currentID = configStore.defaultProfile?.id
        AIInputPickerPresenter.shared.present(
            items: AIInputPickerItem.modelItems(profiles: configStore.profiles, selectedIdentifier: currentID),
            selectedIdentifier: currentID?.uuidString,
            anchor: anchor,
            accessibilityLabel: LT("Assistant", "assistant.chat.model.none")
        ) { [weak self] rawIdentifier in
            guard let rawIdentifier, let id = UUID(uuidString: rawIdentifier) else { return }
            self?.selectModel(id: id)
        }
    }

    private func selectModel(id: UUID) {
        do {
            try configStore.setDefault(id: id)
            refreshProviderState()
        } catch {
            overlay.statusText = error.localizedDescription
        }
    }
}
