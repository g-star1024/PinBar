import Foundation

enum ChatServiceEvent: Equatable {
    case started(requestID: UUID, conversation: Conversation)
    case textDelta(requestID: UUID, conversationID: UUID, text: String)
    case usage(requestID: UUID, conversationID: UUID, usage: AIUsage)
    case completed(requestID: UUID, conversation: Conversation, usage: AIUsage?)
    case failed(requestID: UUID, conversationID: UUID, error: AIError, conversation: Conversation)
    case cancelled(requestID: UUID, conversationID: UUID, conversation: Conversation)
}

final class ChatService {
    private let configStore: AIConfigStore
    private let conversationStore: ConversationStore
    private let keychain: KeychainStoring
    private let client: AIClient
    private let stateLock = NSLock()

    private var activeRequestID: UUID?
    private var activeConversationID: UUID?
    private var activeTask: AIStreamCancelling?

    init(configStore: AIConfigStore,
         conversationStore: ConversationStore,
         keychain: KeychainStoring,
         client: AIClient) {
        self.configStore = configStore
        self.conversationStore = conversationStore
        self.keychain = keychain
        self.client = client
    }

    convenience init() {
        self.init(configStore: AIConfigStore(),
                  conversationStore: ConversationStore(),
                  keychain: KeychainStore(),
                  client: AIClient())
    }

    var isStreaming: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeRequestID != nil
    }

    var streamingConversationID: UUID? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeConversationID
    }

    /// 同一时间只允许一个流式请求；事件携带 requestID/conversationID，UI 切换会话后可安全忽略旧事件。
    /// systemPrompt：技能调用注入的指引文本，仅作为 system 消息参与本次请求，不落盘会话历史。
    @discardableResult
    func sendMessage(_ text: String,
                     conversationID: UUID,
                     providerID: UUID? = nil,
                     systemPrompt: String? = nil,
                     onEvent: @escaping (ChatServiceEvent) -> Void) throws -> UUID {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AIError.invalidRequest }

        let requestID = UUID()
        stateLock.lock()
        guard activeRequestID == nil else {
            stateLock.unlock()
            throw AIError.busy
        }
        activeRequestID = requestID
        activeConversationID = conversationID
        activeTask = nil
        stateLock.unlock()

        var preparedConversation: Conversation?
        var preparedAssistantID: UUID?

        do {
            try configStore.load()
            guard let profile = configStore.profile(id: providerID) else {
                throw AIError.providerNotFound
            }
            let apiKey = try keychain.apiKey(for: profile.id)
            guard var conversation = try conversationStore.load(id: conversationID) else {
                throw AIError.conversationNotFound
            }

            let isFirstMessage = conversation.messages.isEmpty
            let userMessage = AIMessage(role: .user, content: trimmed)
            let assistantMessage = AIMessage(role: .assistant, content: "")
            let assistantID = assistantMessage.id
            conversation.messages.append(userMessage)
            conversation.messages.append(assistantMessage)
            conversation.providerID = profile.id
            if isFirstMessage {
                conversation.title = Self.conversationTitle(from: trimmed)
            }
            conversation = try conversationStore.save(conversation)
            preparedConversation = conversation
            preparedAssistantID = assistantID

            // 最后一条是空 assistant 占位，不应作为历史输入发回服务端。
            var requestMessages = Array(conversation.messages.dropLast())
            if let systemPrompt, !systemPrompt.isEmpty {
                requestMessages.insert(AIMessage(role: .system, content: systemPrompt), at: 0)
            }
            let aiRequest = AIRequest(messages: requestMessages)
            notify(onEvent, .started(requestID: requestID, conversation: conversation))

            let task = try client.stream(profile: profile, apiKey: apiKey, request: aiRequest) {
                [weak self] event in
                self?.handle(event: event,
                             requestID: requestID,
                             conversationID: conversationID,
                             assistantID: assistantID,
                             conversation: &conversation,
                             onEvent: onEvent)
            }
            stateLock.lock()
            if activeRequestID == requestID {
                activeTask = task
            }
            stateLock.unlock()
            return requestID
        } catch {
            if var conversation = preparedConversation,
               let assistantID = preparedAssistantID,
               let index = conversation.messages.firstIndex(where: { $0.id == assistantID }),
               conversation.messages[index].content.isEmpty {
                conversation.messages.remove(at: index)
                _ = try? conversationStore.save(conversation)
            }
            clearActive(requestID: requestID)
            if let aiError = error as? AIError {
                throw aiError
            }
            throw AIError.storage
        }
    }

    func cancel() {
        stateLock.lock()
        let task = activeTask
        stateLock.unlock()
        task?.cancel()
    }

    func testConnection(profile: AIProviderProfile,
                        apiKey: String?,
                        completion: @escaping (Result<AIResponse, AIError>) -> Void) {
        client.testConnection(profile: profile, apiKey: apiKey, completion: completion)
    }

    private func handle(event: AIEvent,
                        requestID: UUID,
                        conversationID: UUID,
                        assistantID: UUID,
                        conversation: inout Conversation,
                        onEvent: @escaping (ChatServiceEvent) -> Void) {
        guard isCurrent(requestID: requestID) else { return }

        switch event {
        case .textDelta(let text):
            if let index = conversation.messages.firstIndex(where: { $0.id == assistantID }) {
                conversation.messages[index].content.append(text)
            }
            notify(onEvent, .textDelta(requestID: requestID,
                                       conversationID: conversationID,
                                       text: text))
        case .toolCalls:
            // 普通聊天面板不执行工具；工具调用由 Agent 编排器消费。
            break
        case .usage(let usage):
            notify(onEvent, .usage(requestID: requestID,
                                   conversationID: conversationID,
                                   usage: usage))
        case .completed(_, let usage):
            conversation.updatedAt = Date()
            do {
                let saved = try conversationStore.save(conversation)
                clearActive(requestID: requestID)
                notify(onEvent, .completed(requestID: requestID,
                                           conversation: saved,
                                           usage: usage))
            } catch {
                clearActive(requestID: requestID)
                notify(onEvent, .failed(requestID: requestID,
                                        conversationID: conversationID,
                                        error: .storage,
                                        conversation: conversation))
            }
        case .failed(let error):
            conversation.updatedAt = Date()
            let saved = try? conversationStore.save(conversation)
            clearActive(requestID: requestID)
            notify(onEvent, .failed(requestID: requestID,
                                    conversationID: conversationID,
                                    error: error,
                                    conversation: saved ?? conversation))
        case .cancelled:
            conversation.updatedAt = Date()
            let saved = try? conversationStore.save(conversation)
            clearActive(requestID: requestID)
            notify(onEvent, .cancelled(requestID: requestID,
                                       conversationID: conversationID,
                                       conversation: saved ?? conversation))
        }
    }

    private static func conversationTitle(from text: String) -> String {
        let firstLine = text
            .components(separatedBy: .newlines)
            .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            ?? text
        let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return LT("AI", "conversation.new_title") }
        return String(trimmed.prefix(48))
    }

    private func isCurrent(requestID: UUID) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeRequestID == requestID
    }

    private func clearActive(requestID: UUID) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard activeRequestID == requestID else { return }
        activeRequestID = nil
        activeConversationID = nil
        activeTask = nil
    }

    private func notify(_ onEvent: @escaping (ChatServiceEvent) -> Void,
                        _ event: ChatServiceEvent) {
        if Thread.isMainThread {
            onEvent(event)
        } else {
            DispatchQueue.main.async { onEvent(event) }
        }
    }
}
