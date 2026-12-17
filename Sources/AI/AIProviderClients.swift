import Foundation

protocol AIProviderHandling {
    var kind: AIProviderKind { get }
    func makeRequest(profile: AIProviderProfile,
                     apiKey: String?,
                     request: AIRequest,
                     stream: Bool) throws -> URLRequest
    func parseResponse(data: Data) throws -> AIResponse
    func makeStreamParser() -> AIStreamParsing
}

protocol AIStreamParsing: AnyObject {
    func process(data: String) throws -> [AIEvent]
    func finish() throws -> [AIEvent]
}

enum AIProviderFactory {
    static func provider(for kind: AIProviderKind) -> AIProviderHandling {
        switch kind {
        case .openAICompatible:
            return OpenAICompatibleProvider()
        case .anthropic:
            return AnthropicMessagesProvider()
        }
    }
}

enum AIRequestBuilder {
    static func validate(profile: AIProviderProfile, request: AIRequest) throws {
        guard !profile.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIError.missingModel
        }
        guard !request.messages.isEmpty else { throw AIError.invalidRequest }
        for message in request.messages where message.role == .tool {
            guard let toolCallID = message.toolCallID, !toolCallID.isEmpty else {
                throw AIError.invalidRequest
            }
        }
    }

    static func makeURLRequest(url: URL,
                               apiKey: String?,
                               stream: Bool,
                               body: [String: Any]) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(stream ? "text/event-stream" : "application/json",
                         forHTTPHeaderField: "Accept")
        if let apiKey, !apiKey.isEmpty {
            request.setValue(apiKey, forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    static func data(from object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    static func usage(from dictionary: [String: Any]?) -> AIUsage? {
        guard let dictionary else { return nil }
        let input = dictionary["prompt_tokens"] as? Int
            ?? dictionary["input_tokens"] as? Int
        let output = dictionary["completion_tokens"] as? Int
            ?? dictionary["output_tokens"] as? Int
        let total = dictionary["total_tokens"] as? Int
            ?? ((input != nil || output != nil) ? (input ?? 0) + (output ?? 0) : nil)
        guard input != nil || output != nil || total != nil else { return nil }
        return AIUsage(inputTokens: input, outputTokens: output, totalTokens: total)
    }

    static func errorMessage(from data: Data) -> String? {
        AISensitiveData.serverMessage(from: data, secrets: [])
    }
}

final class OpenAICompatibleProvider: AIProviderHandling {
    let kind: AIProviderKind = .openAICompatible

    func makeRequest(profile: AIProviderProfile,
                     apiKey: String?,
                     request: AIRequest,
                     stream: Bool) throws -> URLRequest {
        try AIRequestBuilder.validate(profile: profile, request: request)
        let url = try kind.endpointURL(baseURL: profile.baseURL)

        var messages: [[String: Any]] = []
        for message in request.messages {
            let content: Any
            if let imageData = message.imageData, !imageData.isEmpty {
                let mediaType = message.imageMediaType ?? "image/png"
                content = [
                    ["type": "text", "text": message.content],
                    ["type": "image_url", "image_url": [
                        "url": "data:\(mediaType);base64,\(imageData.base64EncodedString())"
                    ]]
                ]
            } else {
                content = message.content
            }
            var item: [String: Any] = [
                "role": message.role.rawValue,
                "content": content
            ]
            if let toolCallID = message.toolCallID {
                item["tool_call_id"] = toolCallID
            }
            if let toolCalls = message.toolCalls, !toolCalls.isEmpty {
                item["tool_calls"] = toolCalls.map { call in
                    [
                        "id": call.id,
                        "type": "function",
                        "function": [
                            "name": call.name,
                            "arguments": call.argumentsJSON
                        ]
                    ]
                }
            }
            messages.append(item)
        }

        var body: [String: Any] = [
            "model": profile.model,
            "messages": messages,
            "stream": stream
        ]
        if let maxTokens = request.maxTokens {
            body["max_tokens"] = maxTokens
        }
        if let temperature = request.temperature {
            body["temperature"] = temperature
        }
        if let tools = request.tools, !tools.isEmpty {
            body["tools"] = try tools.map { tool in
                [
                    "type": "function",
                    "function": [
                        "name": tool.name,
                        "description": tool.description,
                        "parameters": try tool.schemaObject()
                    ]
                ]
            }
        }
        if stream {
            body["stream_options"] = ["include_usage": true]
        }

        var urlRequest = try AIRequestBuilder.makeURLRequest(
            url: url, apiKey: apiKey, stream: stream, body: body
        )
        if let apiKey, !apiKey.isEmpty {
            urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        return urlRequest
    }

    func parseResponse(data: Data) throws -> AIResponse {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let choice = choices.first else {
            if let message = AIRequestBuilder.errorMessage(from: data) {
                throw AIError.provider(message: message)
            }
            throw AIError.invalidResponse
        }

        let message = choice["message"] as? [String: Any]
        var text = message?["content"] as? String ?? ""
        if text.isEmpty, let parts = message?["content"] as? [[String: Any]] {
            text = parts.compactMap { $0["text"] as? String }.joined()
        }
        let finishReason = choice["finish_reason"] as? String
        let usage = AIRequestBuilder.usage(from: root["usage"] as? [String: Any])
        return AIResponse(text: text, finishReason: finishReason, usage: usage)
    }

    func makeStreamParser() -> AIStreamParsing {
        OpenAIStreamParser()
    }
}

final class AnthropicMessagesProvider: AIProviderHandling {
    let kind: AIProviderKind = .anthropic
    static let apiVersion = "2023-06-01"

    func makeRequest(profile: AIProviderProfile,
                     apiKey: String?,
                     request: AIRequest,
                     stream: Bool) throws -> URLRequest {
        try AIRequestBuilder.validate(profile: profile, request: request)
        let url = try kind.endpointURL(baseURL: profile.baseURL)

        var systemParts: [String] = []
        var messages: [[String: Any]] = []
        for message in request.messages {
            if message.role == .system {
                if !message.content.isEmpty { systemParts.append(message.content) }
                continue
            }

            let role = message.role == .tool ? "user" : message.role.rawValue
            var blocks: [[String: Any]] = []
            if let imageData = message.imageData {
                guard message.role == .user else { throw AIError.invalidRequest }
                blocks.append([
                    "type": "image",
                    "source": [
                        "type": "base64",
                        "media_type": message.imageMediaType ?? "image/jpeg",
                        "data": imageData.base64EncodedString()
                    ]
                ])
            }
            if message.role == .tool {
                blocks.append([
                    "type": "tool_result",
                    "tool_use_id": message.toolCallID ?? "",
                    "content": message.content
                ])
            } else {
                if !message.content.isEmpty || (message.toolCalls?.isEmpty ?? true) {
                    blocks.append(["type": "text", "text": message.content])
                }
                if let toolCalls = message.toolCalls {
                    for call in toolCalls {
                        guard let arguments = try? JSONSerialization.jsonObject(
                            with: Data(call.argumentsJSON.utf8)
                        ) else {
                            throw AIError.invalidRequest
                        }
                        blocks.append([
                            "type": "tool_use",
                            "id": call.id,
                            "name": call.name,
                            "input": arguments
                        ])
                    }
                }
            }
            messages.append(["role": role, "content": blocks])
        }

        var body: [String: Any] = [
            "model": profile.model,
            "messages": messages,
            "max_tokens": request.maxTokens ?? 4096,
            "stream": stream
        ]
        if !systemParts.isEmpty {
            body["system"] = systemParts.joined(separator: "\n\n")
        }
        if let temperature = request.temperature {
            body["temperature"] = temperature
        }
        if let tools = request.tools, !tools.isEmpty {
            body["tools"] = try tools.map { tool in
                [
                    "name": tool.name,
                    "description": tool.description,
                    "input_schema": try tool.schemaObject()
                ]
            }
        }

        var urlRequest = try AIRequestBuilder.makeURLRequest(
            url: url, apiKey: nil, stream: stream, body: body
        )
        urlRequest.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        if let apiKey, !apiKey.isEmpty {
            urlRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        }
        return urlRequest
    }

    func parseResponse(data: Data) throws -> AIResponse {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = root["content"] as? [[String: Any]] else {
            if let message = AIRequestBuilder.errorMessage(from: data) {
                throw AIError.provider(message: message)
            }
            throw AIError.invalidResponse
        }
        let text = content.compactMap { block -> String? in
            guard block["type"] as? String == "text" else { return nil }
            return block["text"] as? String
        }.joined()
        let finishReason = root["stop_reason"] as? String
        let usage = AIRequestBuilder.usage(from: root["usage"] as? [String: Any])
        return AIResponse(text: text, finishReason: finishReason, usage: usage)
    }

    func makeStreamParser() -> AIStreamParsing {
        AnthropicStreamParser()
    }
}

final class OpenAIStreamParser: AIStreamParsing {
    private struct PendingToolCall {
        var id: String
        var name: String
        var arguments: String
    }

    private var usage: AIUsage?
    private var finishReason: String?
    private var hasPayload = false
    private var completed = false
    private var pendingToolCalls: [Int: PendingToolCall] = [:]

    func process(data: String) throws -> [AIEvent] {
        let payload = data.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty else { return [] }
        if payload == "[DONE]" {
            hasPayload = true
            return completedEventIfNeeded()
        }

        guard let jsonData = payload.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            throw AIError.parseFailed
        }
        hasPayload = true
        if let error = root["error"] {
            let message: String?
            if let errorObject = error as? [String: Any] {
                message = errorObject["message"] as? String ?? errorObject["type"] as? String
            } else {
                message = error as? String
            }
            throw AIError.provider(message: message ?? "")
        }

        var events: [AIEvent] = []
        if let usageDictionary = root["usage"] as? [String: Any],
           let nextUsage = AIRequestBuilder.usage(from: usageDictionary) {
            usage = usage?.merging(nextUsage) ?? nextUsage
            events.append(.usage(usage ?? nextUsage))
        }

        if let choices = root["choices"] as? [[String: Any]], let choice = choices.first {
            if let reason = choice["finish_reason"] as? String {
                finishReason = reason
            }
            if let delta = choice["delta"] as? [String: Any] {
                if let text = delta["content"] as? String, !text.isEmpty {
                    events.append(.textDelta(text))
                } else if let parts = delta["content"] as? [[String: Any]] {
                    let text = parts.compactMap { $0["text"] as? String }.joined()
                    if !text.isEmpty { events.append(.textDelta(text)) }
                }
                if let toolDeltas = delta["tool_calls"] as? [[String: Any]] {
                    for toolDelta in toolDeltas {
                        let index = toolDelta["index"] as? Int ?? 0
                        var entry = pendingToolCalls[index] ?? PendingToolCall(id: "", name: "", arguments: "")
                        if let id = toolDelta["id"] as? String, !id.isEmpty { entry.id = id }
                        if let function = toolDelta["function"] as? [String: Any] {
                            if let name = function["name"] as? String, !name.isEmpty {
                                entry.name = name
                            }
                            if let arguments = function["arguments"] as? String {
                                entry.arguments += arguments
                            }
                        }
                        pendingToolCalls[index] = entry
                    }
                }
            }
        }
        return events
    }

    func finish() throws -> [AIEvent] {
        if completed { return [] }
        guard hasPayload else { throw AIError.emptyResponse }
        guard finishReason != nil else { throw AIError.incompleteStream }
        return completedEventIfNeeded()
    }

    private func completedEventIfNeeded() -> [AIEvent] {
        guard !completed else { return [] }
        completed = true
        var events: [AIEvent] = []
        let calls = pendingToolCalls
            .sorted { $0.key < $1.key }
            .map { AIToolCall(id: $1.id, name: $1.name, argumentsJSON: $1.arguments) }
            .filter { !$0.name.isEmpty }
        if !calls.isEmpty {
            events.append(.toolCalls(calls))
        }
        events.append(.completed(finishReason: finishReason, usage: usage))
        return events
    }
}

final class AnthropicStreamParser: AIStreamParsing {
    private struct PendingToolCall {
        var id: String
        var name: String
        var arguments: String
    }

    private var usage: AIUsage?
    private var stopReason: String?
    private var started = false
    private var completed = false
    private var pendingToolCalls: [Int: PendingToolCall] = [:]

    func process(data: String) throws -> [AIEvent] {
        let payload = data.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty, payload != "[DONE]" else { return [] }
        guard let jsonData = payload.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let type = root["type"] as? String else {
            throw AIError.parseFailed
        }

        if type == "error" {
            let errorObject = root["error"] as? [String: Any]
            let message = errorObject?["message"] as? String ?? errorObject?["type"] as? String
            throw AIError.provider(message: message ?? "")
        }

        var events: [AIEvent] = []
        switch type {
        case "message_start":
            started = true
            if let message = root["message"] as? [String: Any],
               let nextUsage = AIRequestBuilder.usage(from: message["usage"] as? [String: Any]) {
                usage = usage?.merging(nextUsage) ?? nextUsage
                events.append(.usage(usage ?? nextUsage))
            }
        case "content_block_start":
            if let block = root["content_block"] as? [String: Any],
               block["type"] as? String == "tool_use",
               let index = root["index"] as? Int {
                pendingToolCalls[index] = PendingToolCall(id: block["id"] as? String ?? "",
                                                          name: block["name"] as? String ?? "",
                                                          arguments: "")
            }
        case "content_block_delta":
            if let delta = root["delta"] as? [String: Any] {
                switch delta["type"] as? String {
                case "text_delta":
                    if let text = delta["text"] as? String, !text.isEmpty {
                        events.append(.textDelta(text))
                    }
                case "input_json_delta":
                    if let index = root["index"] as? Int,
                       let partial = delta["partial_json"] as? String,
                       var entry = pendingToolCalls[index] {
                        entry.arguments += partial
                        pendingToolCalls[index] = entry
                    }
                default:
                    break
                }
            }
        case "message_delta":
            if let delta = root["delta"] as? [String: Any],
               let reason = delta["stop_reason"] as? String {
                stopReason = reason
            }
            if let nextUsage = AIRequestBuilder.usage(from: root["usage"] as? [String: Any]) {
                usage = usage?.merging(nextUsage) ?? nextUsage
                events.append(.usage(usage ?? nextUsage))
            }
        case "message_stop":
            started = true
            events.append(contentsOf: completedEventIfNeeded())
        default:
            // ping、content_block_start/stop 与未来的 tool 增量在本轮无需产生事件。
            break
        }
        return events
    }

    func finish() throws -> [AIEvent] {
        if completed { return [] }
        guard started else { throw AIError.emptyResponse }
        guard stopReason != nil else { throw AIError.incompleteStream }
        return completedEventIfNeeded()
    }

    private func completedEventIfNeeded() -> [AIEvent] {
        guard !completed else { return [] }
        completed = true
        var events: [AIEvent] = []
        let calls = pendingToolCalls
            .sorted { $0.key < $1.key }
            .map { AIToolCall(id: $1.id, name: $1.name, argumentsJSON: $1.arguments) }
            .filter { !$0.name.isEmpty }
        if !calls.isEmpty {
            events.append(.toolCalls(calls))
        }
        events.append(.completed(finishReason: stopReason, usage: usage))
        return events
    }
}

extension AIError {
    func redacted(secrets: [String]) -> AIError {
        switch self {
        case .provider(let message):
            return .provider(message: AISensitiveData.redact(message, secrets: secrets))
        case .http(let status, let message):
            return .http(status: status,
                         message: message.map { AISensitiveData.redact($0, secrets: secrets) })
        default:
            return self
        }
    }
}
