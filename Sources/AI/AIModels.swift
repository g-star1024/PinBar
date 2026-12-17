import Foundation

enum AIProviderKind: String, Codable, CaseIterable, Equatable {
    case openAICompatible = "openai-compatible"
    case anthropic = "anthropic"

    var displayName: String {
        switch self {
        case .openAICompatible:
            return LT("AI", "provider.kind.openai")
        case .anthropic:
            return LT("AI", "provider.kind.anthropic")
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .openAICompatible:
            return "https://api.openai.com/v1"
        case .anthropic:
            return "https://api.anthropic.com"
        }
    }

    func endpointURL(baseURL: String) throws -> URL {
        try AIURLBuilder.endpoint(kind: self, baseURL: baseURL)
    }
}

struct AIProviderProfile: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var kind: AIProviderKind
    var baseURL: String
    var model: String
    var isDefault: Bool
    var createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(),
         name: String,
         kind: AIProviderKind,
         baseURL: String,
         model: String,
         isDefault: Bool = false,
         createdAt: Date = Date(),
         updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.kind = kind
        self.baseURL = baseURL
        self.model = model
        self.isDefault = isDefault
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

enum AIMessageRole: String, Codable, Equatable {
    case system
    case user
    case assistant
    case tool
}

struct AIToolCall: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    /// JSON 文本，而不是已经解析的参数对象；流式阶段可先按 id/index 累积。
    var argumentsJSON: String

    init(id: String, name: String, argumentsJSON: String) {
        self.id = id
        self.name = name
        self.argumentsJSON = argumentsJSON
    }
}

struct AIMessage: Codable, Equatable, Identifiable {
    enum CodingKeys: String, CodingKey {
        case id, role, content, toolCalls, toolCallID, createdAt
    }

    var id: UUID
    var role: AIMessageRole
    var content: String
    var toolCalls: [AIToolCall]?
    var toolCallID: String?
    var createdAt: Date
    /// One-shot image attachment. Not persisted to conversation history.
    var imageData: Data?
    var imageMediaType: String?

    init(id: UUID = UUID(),
         role: AIMessageRole,
         content: String,
         toolCalls: [AIToolCall]? = nil,
         toolCallID: String? = nil,
         createdAt: Date = Date(),
         imageData: Data? = nil,
         imageMediaType: String? = nil) {
        self.id = id
        self.role = role
        self.content = content
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
        self.createdAt = createdAt
        self.imageData = imageData
        self.imageMediaType = imageMediaType
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        role = try container.decode(AIMessageRole.self, forKey: .role)
        content = try container.decode(String.self, forKey: .content)
        toolCalls = try container.decodeIfPresent([AIToolCall].self, forKey: .toolCalls)
        toolCallID = try container.decodeIfPresent(String.self, forKey: .toolCallID)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        imageData = nil
        imageMediaType = nil
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(role, forKey: .role)
        try container.encode(content, forKey: .content)
        try container.encodeIfPresent(toolCalls, forKey: .toolCalls)
        try container.encodeIfPresent(toolCallID, forKey: .toolCallID)
        try container.encode(createdAt, forKey: .createdAt)
        // Image attachments are deliberately transient and never encoded.
    }
}

struct AIToolDefinition: Codable, Equatable {
    var name: String
    var description: String
    /// JSON Schema 文本，后续可直接传给 OpenAI function 或 Anthropic input_schema。
    var parametersJSON: String

    init(name: String, description: String, parametersJSON: String) {
        self.name = name
        self.description = description
        self.parametersJSON = parametersJSON
    }

    init(name: String, description: String, parameters: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: parameters, options: [.sortedKeys])
        guard let json = String(data: data, encoding: .utf8) else {
            throw AIError.invalidRequest
        }
        self.init(name: name, description: description, parametersJSON: json)
    }

    func schemaObject() throws -> [String: Any] {
        guard let data = parametersJSON.data(using: .utf8),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIError.invalidRequest
        }
        return object
    }
}

struct AIRequest: Equatable {
    var messages: [AIMessage]
    var maxTokens: Int?
    var temperature: Double?
    var tools: [AIToolDefinition]?

    init(messages: [AIMessage],
         maxTokens: Int? = nil,
         temperature: Double? = nil,
         tools: [AIToolDefinition]? = nil) {
        self.messages = messages
        self.maxTokens = maxTokens
        self.temperature = temperature
        self.tools = tools
    }
}

struct AIUsage: Codable, Equatable {
    var inputTokens: Int?
    var outputTokens: Int?
    var totalTokens: Int?

    init(inputTokens: Int? = nil, outputTokens: Int? = nil, totalTokens: Int? = nil) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.totalTokens = totalTokens
    }

    func merging(_ newer: AIUsage) -> AIUsage {
        let input = newer.inputTokens ?? inputTokens
        let output = newer.outputTokens ?? outputTokens
        let total: Int?
        if let input, let output {
            total = input + output
        } else {
            total = newer.totalTokens ?? totalTokens
        }
        return AIUsage(inputTokens: input, outputTokens: output, totalTokens: total)
    }
}

struct AIResponse: Equatable {
    var text: String
    var finishReason: String?
    var usage: AIUsage?

    init(text: String, finishReason: String? = nil, usage: AIUsage? = nil) {
        self.text = text
        self.finishReason = finishReason
        self.usage = usage
    }
}

enum AIEvent: Equatable {
    case textDelta(String)
    /// 流式阶段解析出的完整工具调用（在 completed 之前一次性发出）。
    case toolCalls([AIToolCall])
    case usage(AIUsage)
    case completed(finishReason: String?, usage: AIUsage?)
    case failed(AIError)
    case cancelled
}

enum AIError: Error, Equatable, LocalizedError {
    case invalidURL
    case invalidRequest
    case missingModel
    case missingAPIKey
    case invalidResponse
    case emptyResponse
    case parseFailed
    case provider(message: String)
    case http(status: Int, message: String?)
    case timedOut
    case network(code: Int)
    case cancelled
    case incompleteStream
    case keychain(status: Int32)
    case storage
    case conversationNotFound
    case providerNotFound
    case unsupportedConversationVersion(Int)
    case busy
    case conversationGenerating

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return LT("AI", "error.invalid_url")
        case .invalidRequest:
            return LT("AI", "error.invalid_request")
        case .missingModel:
            return LT("AI", "error.missing_model")
        case .missingAPIKey:
            return LT("AI", "error.missing_api_key")
        case .invalidResponse:
            return LT("AI", "error.invalid_response")
        case .emptyResponse:
            return LT("AI", "error.empty_response")
        case .parseFailed:
            return LT("AI", "error.parse_failed")
        case .provider(let message):
            return LT("AI", "error.provider", message)
        case .http(let status, let message):
            let base: String
            switch status {
            case 401, 403:
                base = LT("AI", "error.http_auth", status)
            case 429:
                base = LT("AI", "error.http_rate_limit", status)
            case 500...599:
                base = LT("AI", "error.http_server", status)
            default:
                base = LT("AI", "error.http_status", status)
            }
            if let message, !message.isEmpty {
                return LT("AI", "error.http_detail", base, message)
            }
            return base
        case .timedOut:
            return LT("AI", "error.timeout")
        case .network(let code):
            return LT("AI", "error.network", code)
        case .cancelled:
            return LT("AI", "error.cancelled")
        case .incompleteStream:
            return LT("AI", "error.incomplete_stream")
        case .keychain(let status):
            return LT("AI", "error.keychain", status)
        case .storage:
            return LT("AI", "error.storage")
        case .conversationNotFound:
            return LT("AI", "error.conversation_not_found")
        case .providerNotFound:
            return LT("AI", "error.provider_not_found")
        case .unsupportedConversationVersion(let version):
            return LT("AI", "error.conversation_version", version)
        case .busy:
            return LT("AI", "error.busy")
        case .conversationGenerating:
            return LT("AI", "error.conversation_generating")
        }
    }

    /// 诊断描述故意不包含 HTTP 响应正文，避免 provider 意外回显 secret。
    var debugDescription: String {
        switch self {
        case .invalidURL: return "invalidURL"
        case .invalidRequest: return "invalidRequest"
        case .missingModel: return "missingModel"
        case .missingAPIKey: return "missingAPIKey"
        case .invalidResponse: return "invalidResponse"
        case .emptyResponse: return "emptyResponse"
        case .parseFailed: return "parseFailed"
        case .provider: return "providerResponseError"
        case .http(let status, _): return "httpStatus(\(status))"
        case .timedOut: return "timedOut"
        case .network(let code): return "network(\(code))"
        case .cancelled: return "cancelled"
        case .incompleteStream: return "incompleteStream"
        case .keychain(let status): return "keychain(\(status))"
        case .storage: return "storage"
        case .conversationNotFound: return "conversationNotFound"
        case .providerNotFound: return "providerNotFound"
        case .unsupportedConversationVersion(let version):
            return "unsupportedConversationVersion(\(version))"
        case .busy: return "busy"
        case .conversationGenerating: return "conversationGenerating"
        }
    }
}

enum AIURLBuilder {
    static func endpoint(kind: AIProviderKind, baseURL: String) throws -> URL {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host,
              !host.isEmpty else {
            throw AIError.invalidURL
        }

        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        let lowercasedPath = path.lowercased()
        let endpoint = kind.endpointPath

        if lowercasedPath.hasSuffix("/" + endpoint) || lowercasedPath == endpoint {
            components.path = path
        } else {
            let lastComponent = path.split(separator: "/").last.map(String.init) ?? ""
            let isVersionRoot = lastComponent == "v1"
                || lastComponent.range(of: #"^v[0-9]+$"#, options: .regularExpression) != nil
            if isVersionRoot {
                components.path = path + "/" + endpoint
            } else {
                components.path = path + "/v1/" + endpoint
            }
        }
        components.fragment = nil
        guard let url = components.url else { throw AIError.invalidURL }
        return url
    }
}

private extension AIProviderKind {
    var endpointPath: String {
        switch self {
        case .openAICompatible:
            return "chat/completions"
        case .anthropic:
            return "messages"
        }
    }
}

enum AISensitiveData {
    static func redact(_ text: String, secrets: [String]) -> String {
        var result = text
        for secret in Set(secrets).filter({ !$0.isEmpty }).sorted(by: { $0.count > $1.count }) {
            result = result.replacingOccurrences(of: secret, with: "***")
        }

        let patterns = [
            #"(?i)(authorization\s*:\s*bearer\s+)[^\s,"}]+"#,
            #"(?i)(x-api-key\s*:\s*)[^\s,"}]+"#,
            #"(?i)((?:api[_-]?key|access[_-]?token)\s*[:=]\s*)[^\s,"}]+"#
        ]
        for pattern in patterns {
            guard let expression = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = expression.stringByReplacingMatches(
                in: result,
                options: [],
                range: range,
                withTemplate: "$1***"
            )
        }
        return result
    }

    static func serverMessage(from data: Data, secrets: [String]) -> String? {
        guard !data.isEmpty else { return nil }

        var message: String?
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = object["error"] as? [String: Any] {
                message = error["message"] as? String
                if message == nil { message = error["type"] as? String }
            } else if let error = object["error"] as? String {
                message = error
            } else {
                message = object["message"] as? String
            }
        }
        if message == nil, let plain = String(data: data, encoding: .utf8) {
            message = plain
        }
        guard let message else { return nil }

        let flattened = message
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !flattened.isEmpty else { return nil }
        let limited = String(flattened.prefix(600))
        return redact(limited, secrets: secrets)
    }
}
