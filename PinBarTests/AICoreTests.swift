import AppKit
import XCTest
@testable import PinBar

final class AICoreTests: XCTestCase {
    private var temporaryDirectory: URL!

    override func setUpWithError() throws {
        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PinBarAITests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory,
                                                withIntermediateDirectories: true)
        MockURLProtocol.requestHandler = nil
    }

    override func tearDownWithError() throws {
        MockURLProtocol.requestHandler = nil
        try? FileManager.default.removeItem(at: temporaryDirectory)
        temporaryDirectory = nil
    }

    // MARK: - SSE

    func testSSEParserCRLFMultilineDataHeartbeatAndByteChunks() throws {
        let text = ": heartbeat\r\n\r\n"
            + "event: message\r\n"
            + "data: first\r\n"
            + "data: second\r\n\r\n"
            + "data: [DONE]\r\n\r\n"
        let data = Data(text.utf8)
        var parser = SSEParser()
        var events: [String] = []

        for byte in data {
            events.append(contentsOf: parser.append(Data([byte])))
        }
        events.append(contentsOf: parser.finish())

        XCTAssertEqual(events, ["first\nsecond", "[DONE]"])
    }

    func testSSEParserPreservesSplitUTF8AndFlushesEOFEvent() throws {
        let data = Data("data: 你好🚀\n\n".utf8)
        let split = 7 // “你”的 UTF-8 字节中间。
        var parser = SSEParser()
        XCTAssertTrue(parser.append(data.prefix(split)).isEmpty)
        let events = parser.append(data.suffix(from: split))
        XCTAssertEqual(events, ["你好🚀"])

        var eofParser = SSEParser()
        _ = eofParser.append(Data("data: [DONE]".utf8))
        XCTAssertEqual(eofParser.finish(), ["[DONE]"])
    }

    // MARK: - URL and requests

    func testEndpointConstructionAvoidsDuplicateVersionAndSupportsFullEndpoint() throws {
        let openAI = AIProviderKind.openAICompatible
        XCTAssertEqual(try openAI.endpointURL(baseURL: "https://api.openai.com").absoluteString,
                       "https://api.openai.com/v1/chat/completions")
        XCTAssertEqual(try openAI.endpointURL(baseURL: "https://api.openai.com/v1/").absoluteString,
                       "https://api.openai.com/v1/chat/completions")
        XCTAssertEqual(
            try openAI.endpointURL(baseURL: "https://example.com/v1/chat/completions").absoluteString,
            "https://example.com/v1/chat/completions"
        )
        XCTAssertEqual(try openAI.endpointURL(baseURL: "https://openrouter.ai/api/v1").absoluteString,
                       "https://openrouter.ai/api/v1/chat/completions")

        let anthropic = AIProviderKind.anthropic
        XCTAssertEqual(try anthropic.endpointURL(baseURL: "https://api.anthropic.com").absoluteString,
                       "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(try anthropic.endpointURL(baseURL: "https://api.anthropic.com/v1").absoluteString,
                       "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(try anthropic.endpointURL(baseURL: "https://example.com/v1/messages").absoluteString,
                       "https://example.com/v1/messages")

        XCTAssertThrowsError(try openAI.endpointURL(baseURL: "ftp://example.com")) { error in
            XCTAssertEqual(error as? AIError, .invalidURL)
        }
    }

    func testOpenAIRequestHeadersBodyAndToolSchema() throws {
        let profile = makeProfile(kind: .openAICompatible,
                                  baseURL: "https://example.com/v1")
        let tool = try AIToolDefinition(
            name: "get_time",
            description: "Get current time",
            parameters: ["type": "object", "properties": [:]]
        )
        let request = AIRequest(
            messages: [AIMessage(role: .system, content: "Be concise"),
                       AIMessage(role: .user, content: "Hello")],
            maxTokens: 17,
            temperature: 0.25,
            tools: [tool]
        )

        let urlRequest = try OpenAICompatibleProvider().makeRequest(
            profile: profile, apiKey: "sk-openai-secret", request: request, stream: false
        )
        XCTAssertEqual(urlRequest.url?.absoluteString,
                       "https://example.com/v1/chat/completions")
        XCTAssertEqual(urlRequest.value(forHTTPHeaderField: "Authorization"),
                       "Bearer sk-openai-secret")
        XCTAssertEqual(urlRequest.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(urlRequest.value(forHTTPHeaderField: "Accept"), "application/json")

        let body = try jsonObject(from: urlRequest)
        XCTAssertEqual(body["model"] as? String, "test-model")
        XCTAssertEqual(body["stream"] as? Bool, false)
        XCTAssertEqual(body["max_tokens"] as? Int, 17)
        XCTAssertEqual(body["temperature"] as? Double, 0.25)
        XCTAssertEqual((body["messages"] as? [[String: Any]])?.count, 2)
        let tools = body["tools"] as? [[String: Any]]
        let function = tools?.first?["function"] as? [String: Any]
        XCTAssertEqual(function?["name"] as? String, "get_time")
        XCTAssertNotNil(function?["parameters"])
        XCTAssertFalse(String(decoding: urlRequest.httpBody ?? Data(), as: UTF8.self)
            .contains("sk-openai-secret"))
    }

    func testAnthropicRequestHeadersSystemMappingAndBody() throws {
        let profile = makeProfile(kind: .anthropic, baseURL: "https://api.anthropic.com")
        let request = AIRequest(
            messages: [AIMessage(role: .system, content: "System one"),
                       AIMessage(role: .system, content: "System two"),
                       AIMessage(role: .user, content: "Hello")],
            maxTokens: 31
        )

        let urlRequest = try AnthropicMessagesProvider().makeRequest(
            profile: profile, apiKey: "anthropic-secret", request: request, stream: true
        )
        XCTAssertEqual(urlRequest.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(urlRequest.value(forHTTPHeaderField: "x-api-key"), "anthropic-secret")
        XCTAssertEqual(urlRequest.value(forHTTPHeaderField: "anthropic-version"),
                       AnthropicMessagesProvider.apiVersion)
        XCTAssertEqual(urlRequest.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertNil(urlRequest.value(forHTTPHeaderField: "Authorization"))

        let body = try jsonObject(from: urlRequest)
        XCTAssertEqual(body["model"] as? String, "test-model")
        XCTAssertEqual(body["max_tokens"] as? Int, 31)
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual(body["system"] as? String, "System one\n\nSystem two")
        let messages = body["messages"] as? [[String: Any]]
        XCTAssertEqual(messages?.count, 1)
        XCTAssertEqual(messages?.first?["role"] as? String, "user")
        XCTAssertFalse(String(decoding: urlRequest.httpBody ?? Data(), as: UTF8.self)
            .contains("anthropic-secret"))
    }

    // MARK: - Stream events

    func testOpenAIStreamParsesTextUsageFinishAndDone() throws {
        let parser = OpenAICompatibleProvider().makeStreamParser()
        var events: [AIEvent] = []
        let payloads = [
            #"{"choices":[{"delta":{"content":"Hel"}}]}"#,
            #"{"choices":[{"delta":{"content":"lo"}}]}"#,
            #"{"choices":[{"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":3,"completion_tokens":2,"total_tokens":5}}"#,
            #"[DONE]"#
        ]
        for payload in payloads {
            events.append(contentsOf: try parser.process(data: payload))
        }

        XCTAssertEqual(events, [
            .textDelta("Hel"),
            .textDelta("lo"),
            .usage(AIUsage(inputTokens: 3, outputTokens: 2, totalTokens: 5)),
            .completed(finishReason: "stop",
                        usage: AIUsage(inputTokens: 3, outputTokens: 2, totalTokens: 5))
        ])
        XCTAssertTrue(try parser.finish().isEmpty)
    }

    func testAnthropicStreamParsesMessageLifecycleAndMergesUsage() throws {
        let parser = AnthropicMessagesProvider().makeStreamParser()
        var events: [AIEvent] = []
        let payloads = [
            #"{"type":"message_start","message":{"usage":{"input_tokens":11,"output_tokens":1}}}"#,
            #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"你"}}"#,
            #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"好"}}"#,
            #"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":3}}"#,
            #"{"type":"message_stop"}"#
        ]
        for payload in payloads {
            events.append(contentsOf: try parser.process(data: payload))
        }

        let text = events.compactMap { event -> String? in
            if case .textDelta(let value) = event { return value }
            return nil
        }.joined()
        XCTAssertEqual(text, "你好")
        XCTAssertTrue(events.contains(.usage(AIUsage(inputTokens: 11,
                                                    outputTokens: 3,
                                                    totalTokens: 14))))
        XCTAssertTrue(events.contains(.completed(
            finishReason: "end_turn",
            usage: AIUsage(inputTokens: 11, outputTokens: 3, totalTokens: 14)
        )))
    }

    func testStreamErrorIsRedacted() throws {
        let secret = "sk-sensitive-secret"
        let response = #"{"error":{"message":"rejected \#(secret), Authorization: Bearer \#(secret)"}}"#
        let message = AISensitiveData.serverMessage(from: Data(response.utf8), secrets: [secret])
        XCTAssertNotNil(message)
        XCTAssertFalse(message?.contains(secret) ?? true)

        let error = AIError.provider(message: message ?? "").redacted(secrets: [secret])
        XCTAssertFalse(error.errorDescription?.contains(secret) ?? true)
        XCTAssertFalse(error.debugDescription.contains(secret))
    }

    // MARK: - Persistence

    func testConfigStoreNeverPersistsInjectedUnknownAPIKeyField() throws {
        let directory = temporaryDirectory.appendingPathComponent("AI", isDirectory: true)
        let store = AIConfigStore(directoryURL: directory)
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        var profile = makeProfile(kind: .openAICompatible, baseURL: "https://example.com/v1")
        profile.createdAt = fixedDate
        profile.updatedAt = fixedDate
        try store.save([profile])

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let profileData = try encoder.encode(profile)
        var profileObject = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: profileData) as? [String: Any]
        )
        profileObject["apiKey"] = "must-not-be-saved"
        let document: [String: Any] = ["version": 1, "profiles": [profileObject]]
        let taintedData = try JSONSerialization.data(withJSONObject: document)
        try taintedData.write(to: store.configURL)

        let loaded = try store.load()
        XCTAssertEqual(loaded, [profile])
        try store.save(loaded)
        let raw = try String(contentsOf: store.configURL, encoding: .utf8)
        XCTAssertFalse(raw.contains("must-not-be-saved"))
        XCTAssertFalse(raw.contains("apiKey"))
    }

    func testConversationCreateSaveListLoadDeleteAndVersion() throws {
        let directory = temporaryDirectory.appendingPathComponent("conversations", isDirectory: true)
        let store = ConversationStore(directoryURL: directory)
        var conversation = try store.create(title: "测试会话")
        conversation.messages = [
            AIMessage(role: .user, content: "Hello"),
            AIMessage(role: .assistant, content: "Hi")
        ]
        let saved = try store.save(conversation)

        let loaded = try store.load(id: conversation.id)
        XCTAssertEqual(loaded?.messages.count, 2)
        XCTAssertEqual(loaded?.schemaVersion, Conversation.currentSchemaVersion)
        let list = try store.list()
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list.first?.messageCount, 2)
        XCTAssertEqual(list.first?.title, "测试会话")

        let fileURL = directory.appendingPathComponent("\(conversation.id.uuidString).json")
        let raw = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertTrue(raw.contains("schemaVersion"))

        try store.delete(id: conversation.id)
        XCTAssertNil(try store.load(id: conversation.id))
        XCTAssertTrue(try store.list().isEmpty)
        XCTAssertEqual(saved.id, conversation.id)
    }

    // MARK: - Service integration without real network/Keychain

    func testChatServiceStreamsPersistsAndUsesInjectedKeychain() throws {
        let aiDirectory = temporaryDirectory.appendingPathComponent("AI", isDirectory: true)
        let conversationDirectory = temporaryDirectory.appendingPathComponent("conversations",
                                                                              isDirectory: true)
        let configStore = AIConfigStore(directoryURL: aiDirectory)
        let profile = makeProfile(kind: .openAICompatible, baseURL: "https://example.com/v1")
        try configStore.save([profile])

        let conversationStore = ConversationStore(directoryURL: conversationDirectory)
        let conversation = try conversationStore.create()
        let keychain = MockKeychain()
        keychain.values[profile.id] = "keychain-secret"

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let client = AIClient(sessionConfiguration: configuration)
        let service = ChatService(configStore: configStore,
                                  conversationStore: conversationStore,
                                  keychain: keychain,
                                  client: client)

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"),
                           "Bearer keychain-secret")
            let body = try self.jsonObject(from: request)
            let messages = body["messages"] as? [[String: Any]]
            XCTAssertEqual(messages?.count, 1)
            let response = HTTPURLResponse(url: request.url!,
                                           statusCode: 200,
                                           httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "text/event-stream"])!
            let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}\n\n"
                + "data: {\"choices\":[{\"delta\":{\"content\":\"世界\"},\"finish_reason\":\"stop\"}],"
                + "\"usage\":{\"prompt_tokens\":4,\"completion_tokens\":2,\"total_tokens\":6}}\n\n"
                + "data: [DONE]\n\n"
            return (response, Data(sse.utf8))
        }

        let expectation = XCTestExpectation(description: "stream completion")
        var finalConversation: Conversation?
        try service.sendMessage("Hello", conversationID: conversation.id) { event in
            if case .completed(_, let saved, _) = event {
                finalConversation = saved
                expectation.fulfill()
            } else if case .failed(_, _, let error, _) = event {
                XCTFail("Streaming failed: \(error.debugDescription)")
                expectation.fulfill()
            }
        }
        wait(for: [expectation], timeout: 3)

        XCTAssertEqual(finalConversation?.messages.count, 2)
        XCTAssertEqual(finalConversation?.messages.last?.content, "你好世界")
        XCTAssertEqual(finalConversation?.messages.first?.role, .user)
        XCTAssertFalse(service.isStreaming)
        XCTAssertEqual(keychain.readIDs, [profile.id])
        let persisted = try conversationStore.load(id: conversation.id)
        XCTAssertEqual(persisted?.messages.last?.content, "你好世界")
        let rawConversation = try String(
            contentsOf: conversationDirectory.appendingPathComponent("\(conversation.id.uuidString).json"),
            encoding: .utf8
        )
        XCTAssertFalse(rawConversation.contains("keychain-secret"))
    }

    @MainActor
    func testAssistantSuggestionCanSendWithoutPrecreatedConversation() throws {
        let configStore = AIConfigStore(
            directoryURL: temporaryDirectory.appendingPathComponent("AI", isDirectory: true)
        )
        let profile = makeProfile(kind: .openAICompatible, baseURL: "https://example.com/v1")
        try configStore.save([profile])
        let conversationStore = ConversationStore(
            directoryURL: temporaryDirectory.appendingPathComponent("conversations", isDirectory: true)
        )
        let keychain = MockKeychain()
        keychain.values[profile.id] = "keychain-secret"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let service = ChatService(configStore: configStore,
                                  conversationStore: conversationStore,
                                  keychain: keychain,
                                  client: AIClient(sessionConfiguration: configuration))
        let controller = AIAssistantWindowController(configStore: configStore,
                                                      conversationStore: conversationStore,
                                                      keychain: keychain,
                                                      chatService: service)
        controller.showWindow(nil)
        defer {
            controller.stopClicked()
            controller.window?.orderOut(nil)
        }

        controller.loadConversations()
        controller.refreshProviderState()
        XCTAssertNil(controller.currentConversationID)

        let suggestion = NSButton()
        suggestion.identifier = NSUserInterfaceItemIdentifier("你好")
        controller.suggestChipClicked(suggestion)
        XCTAssertEqual(controller.inputTextView.string, "你好")
        XCTAssertTrue(controller.sendButton.isEnabled)

        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!,
                                           statusCode: 200,
                                           httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "text/event-stream"])!
            let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"回复\"}}]}\n\n"
                + "data: {\"choices\":[{\"delta\":{\"content\":\"完成\"},\"finish_reason\":\"stop\"}]}\n\n"
                + "data: [DONE]\n\n"
            return (response, Data(sse.utf8))
        }
        controller.sendButton.performClick(nil)

        let conversationID = try XCTUnwrap(controller.currentConversationID)
        let deadline = Date().addingTimeInterval(3)
        while service.isStreaming && Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        XCTAssertFalse(service.isStreaming)
        let conversation = try conversationStore.load(id: conversationID)
        XCTAssertEqual(conversation?.messages.count, 2)
        XCTAssertEqual(conversation?.messages.first?.role, .user)
        XCTAssertEqual(conversation?.messages.last?.content, "回复完成")
        XCTAssertEqual(controller.inputTextView.string, "")
    }

    func testRetryLastMessageReplacesFailedAssistantWithoutDuplicatingUser() throws {
        let aiDirectory = temporaryDirectory.appendingPathComponent("AIRetry", isDirectory: true)
        let conversationDirectory = temporaryDirectory.appendingPathComponent("conversationRetry",
                                                                              isDirectory: true)
        let configStore = AIConfigStore(directoryURL: aiDirectory)
        let profile = makeProfile(kind: .openAICompatible, baseURL: "https://example.com/v1")
        try configStore.save([profile])
        let conversationStore = ConversationStore(directoryURL: conversationDirectory)
        var conversation = try conversationStore.create()
        let originalUser = AIMessage(role: .user, content: "继续")
        let failedAssistant = AIMessage(role: .assistant, content: "中断的一半回复")
        conversation.messages = [originalUser, failedAssistant]
        conversation = try conversationStore.save(conversation)
        let keychain = MockKeychain()
        keychain.values[profile.id] = "secret"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let client = AIClient(sessionConfiguration: configuration)
        let service = ChatService(configStore: configStore,
                                  conversationStore: conversationStore,
                                  keychain: keychain,
                                  client: client)
        MockURLProtocol.requestHandler = { request in
            let body = try self.jsonObject(from: request)
            let messages = body["messages"] as? [[String: Any]]
            XCTAssertEqual(messages?.count, 1)
            XCTAssertEqual(messages?.first?["content"] as? String, "继续")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200,
                                           httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "text/event-stream"])!
            let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"重试成功\"},\"finish_reason\":\"stop\"}]}\n\n"
                + "data: [DONE]\n\n"
            return (response, Data(sse.utf8))
        }
        let expectation = XCTestExpectation(description: "retry completion")
        try service.sendMessage("继续", conversationID: conversation.id, retryingLastMessage: true) { event in
            if case .completed(_, let saved, _) = event {
                XCTAssertEqual(saved.messages.count, 2)
                XCTAssertEqual(saved.messages.filter { $0.role == .user }.count, 1)
                XCTAssertEqual(saved.messages.first?.id, originalUser.id)
                XCTAssertNotEqual(saved.messages.last?.id, failedAssistant.id)
                XCTAssertEqual(saved.messages.last?.content, "重试成功")
                expectation.fulfill()
            } else if case .failed(_, _, let error, _) = event {
                XCTFail("Retry failed: \(error.debugDescription)")
                expectation.fulfill()
            }
        }
        wait(for: [expectation], timeout: 3)
    }

    func testConversationMergePreservesOtherWindowMessagesAndRetryReplacement() throws {
        let directory = temporaryDirectory.appendingPathComponent("merge-conversations", isDirectory: true)
        let store = ConversationStore(directoryURL: directory)
        let originalUser = AIMessage(role: .user, content: "继续")
        let oldAssistant = AIMessage(role: .assistant, content: "失败回复")
        var conversation = Conversation(title: "测试", messages: [originalUser, oldAssistant])
        conversation = try store.save(conversation)
        let baseline = Set(conversation.messages.map(\.id))

        // 另一个窗口在本轮读取后追加了新消息。
        let otherUser = AIMessage(role: .user, content: "另一窗口")
        let otherAssistant = AIMessage(role: .assistant, content: "另一回复")
        var remote = try XCTUnwrap(try store.load(id: conversation.id))
        remote.messages.append(contentsOf: [otherUser, otherAssistant])
        _ = try store.save(remote)

        let replacement = AIMessage(role: .assistant, content: "新回复")
        conversation.messages[1] = replacement
        let merged = try store.mergeSave(
            conversation,
            baselineMessageIDs: baseline,
            replacedMessageIDs: [oldAssistant.id]
        )
        XCTAssertEqual(merged.messages.map(\.id),
                       [originalUser.id, replacement.id, otherUser.id, otherAssistant.id])
        XCTAssertFalse(merged.messages.contains { $0.id == oldAssistant.id })

        try store.delete(id: conversation.id)
        XCTAssertThrowsError(try store.mergeSave(merged, baselineMessageIDs: baseline)) { error in
            guard case AIError.conversationNotFound = error else {
                return XCTFail("删除后不得重新创建会话，实际 \(error)")
            }
        }
        XCTAssertNil(try store.load(id: conversation.id))
    }

    @MainActor
    func testSameConversationSecondGeneratorIsRejectedWithoutPersistingDuplicateUser() async throws {
        let aiDirectory = temporaryDirectory.appendingPathComponent("AILock", isDirectory: true)
        let conversationDirectory = temporaryDirectory.appendingPathComponent("conversationLock",
                                                                              isDirectory: true)
        let configStore = AIConfigStore(directoryURL: aiDirectory)
        let profile = makeProfile(kind: .openAICompatible, baseURL: "https://example.com/v1")
        try configStore.save([profile])
        let store = ConversationStore(directoryURL: conversationDirectory)
        let conversation = try store.create()
        let keychain = MockKeychain()
        keychain.values[profile.id] = "secret"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let client = AIClient(sessionConfiguration: configuration)
        let first = ChatService(configStore: configStore, conversationStore: store,
                                keychain: keychain, client: client)
        let second = ChatService(configStore: configStore, conversationStore: store,
                                 keychain: keychain, client: client)

        let requestStarted = XCTestExpectation(description: "First request started")
        let firstCompleted = XCTestExpectation(description: "First completed")
        MockURLProtocol.requestHandler = { request in
            requestStarted.fulfill()
            Thread.sleep(forTimeInterval: 0.3)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200,
                                           httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "text/event-stream"])!
            return (response, Data("data: {\"choices\":[{\"delta\":{\"content\":\"完成\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n".utf8))
        }

        try first.sendMessage("第一条", conversationID: conversation.id) { event in
            if case .completed = event { firstCompleted.fulfill() }
        }
        await fulfillment(of: [requestStarted], timeout: 2)
        XCTAssertThrowsError(try second.sendMessage("第二条",
                                                    conversationID: conversation.id,
                                                    onEvent: { _ in })) { error in
            guard case AIError.conversationGenerating = error else {
                return XCTFail("应为 conversationGenerating，实际 \(error)")
            }
        }
        await fulfillment(of: [firstCompleted], timeout: 3)
        let persisted = try store.load(id: conversation.id)
        XCTAssertEqual(persisted?.messages.filter { $0.role == .user }.map(\.content), ["第一条"])

        // 完成后锁必须释放，同一会话可以再次发送。
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200,
                                           httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "text/event-stream"])!
            return (response, Data("data: {\"choices\":[{\"delta\":{\"content\":\"第二次\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n".utf8))
        }
        let secondCompleted = XCTestExpectation(description: "Second send completed")
        try second.sendMessage("继续", conversationID: conversation.id) { event in
            if case .completed = event { secondCompleted.fulfill() }
        }
        await fulfillment(of: [secondCompleted], timeout: 3)
        XCTAssertFalse(second.isStreaming)
    }

    func testSynchronousStreamBuildFailureRollsBackEntireTurn() throws {
        let aiDirectory = temporaryDirectory.appendingPathComponent("AIInvalid", isDirectory: true)
        let conversationDirectory = temporaryDirectory.appendingPathComponent("conversationInvalid",
                                                                              isDirectory: true)
        let configStore = AIConfigStore(directoryURL: aiDirectory)
        let profile = makeProfile(kind: .openAICompatible, baseURL: "not-a-url")
        try configStore.save([profile])
        let store = ConversationStore(directoryURL: conversationDirectory)
        let conversation = try store.create()
        let keychain = MockKeychain()
        keychain.values[profile.id] = "secret"
        let service = ChatService(configStore: configStore, conversationStore: store,
                                  keychain: keychain, client: AIClient())

        XCTAssertThrowsError(try service.sendMessage("不要重复",
                                                      conversationID: conversation.id,
                                                      onEvent: { _ in }))
        let persisted = try XCTUnwrap(try store.load(id: conversation.id))
        XCTAssertTrue(persisted.messages.isEmpty,
                      "建立流失败后不得留下孤立 user 或空 assistant：\(persisted.messages)")
        XCTAssertFalse(service.isStreaming)
    }

    func testConnectionUsesMaxTokensOne() throws {
        let profile = makeProfile(kind: .openAICompatible, baseURL: "https://example.com/v1")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let client = AIClient(sessionConfiguration: configuration)

        MockURLProtocol.requestHandler = { request in
            let body = try self.jsonObject(from: request)
            XCTAssertEqual(body["max_tokens"] as? Int, 1)
            XCTAssertEqual(body["stream"] as? Bool, false)
            let response = HTTPURLResponse(url: request.url!,
                                           statusCode: 200,
                                           httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            let json: [String: Any] = [
                "choices": [["message": ["content": ""], "finish_reason": "length"]]
            ]
            return (response, try JSONSerialization.data(withJSONObject: json))
        }

        let expectation = XCTestExpectation(description: "connection test")
        client.testConnection(profile: profile, apiKey: "secret") { result in
            switch result {
            case .success(let response):
                XCTAssertEqual(response.finishReason, "length")
            case .failure(let error):
                XCTFail("Connection failed: \(error.debugDescription)")
            }
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3)
    }

    // MARK: - Helpers

    private func makeProfile(kind: AIProviderKind, baseURL: String) -> AIProviderProfile {
        AIProviderProfile(name: "Test Provider",
                          kind: kind,
                          baseURL: baseURL,
                          model: "test-model",
                          isDefault: true)
    }

    private func jsonObject(from request: URLRequest) throws -> [String: Any] {
        let data: Data
        if let body = request.httpBody {
            data = body
        } else if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            data = try XCTUnwrap(stream.readAll())
        } else {
            data = Data()
        }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

private extension InputStream {
    func readAll() -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while hasBytesAvailable {
            let count = read(&buffer, maxLength: buffer.count)
            if count < 0 { return nil }
            if count == 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

private final class MockKeychain: KeychainStoring {
    var values: [UUID: String] = [:]
    var readIDs: [UUID] = []

    func apiKey(for providerID: UUID) throws -> String? {
        readIDs.append(providerID)
        return values[providerID]
    }

    func setAPIKey(_ apiKey: String?, for providerID: UUID) throws {
        values[providerID] = apiKey
    }

    func deleteAPIKey(for providerID: UUID) throws {
        values.removeValue(forKey: providerID)
    }
}

private final class MockURLProtocol: URLProtocol {
    static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.requestHandler else {
            client?.urlProtocol(self, didFailWithError: AIError.invalidRequest)
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
