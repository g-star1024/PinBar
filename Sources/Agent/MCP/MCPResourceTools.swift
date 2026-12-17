import Foundation

/// Resources/Prompts 的四个全局只读入口。它们不会把 resource/prompt 自动转成可写工具，
/// 也不会调用 resources/templates/list、sampling 或响应服务器反向请求。
enum MCPResourceAgentToolKind: String, CaseIterable {
    case listResources = "mcp_list_resources"
    case readResource = "mcp_read_resource"
    case listPrompts = "mcp_list_prompts"
    case getPrompt = "mcp_get_prompt"

    var requiresApproval: Bool {
        switch self {
        case .listResources, .listPrompts:
            return false
        case .readResource, .getPrompt:
            return true
        }
    }

    var descriptionKey: String {
        switch self {
        case .listResources: return "ai.mcp.resources.list.desc"
        case .readResource: return "ai.mcp.resources.read.desc"
        case .listPrompts: return "ai.mcp.prompts.list.desc"
        case .getPrompt: return "ai.mcp.prompts.get.desc"
        }
    }
}

enum MCPResourceAgentTools {
    static let maxMetadataPerServer = 100

    /// 与动态 MCP tools 分开注册；名称冲突时由 registry 改名，绝不覆盖已有工具。
    static func register(on registry: AgentToolRegistry, manager: MCPManager) throws {
        for kind in MCPResourceAgentToolKind.allCases {
            try registry.registerExternal(preferredPrefix: "mcp", baseName: kind.rawValue) { suggested in
                makeTool(kind: kind, name: suggested, manager: manager)
            }
        }
    }

    /// 测试与注册共用同一构造路径；默认名称即四个全局工具名。
    static func makeTools(manager: MCPManager = .shared) -> [AIAssistantWindowController.AgentClosureTool] {
        MCPResourceAgentToolKind.allCases.map {
            makeTool(kind: $0, name: $0.rawValue, manager: manager)
        }
    }

    static func makeTool(kind: MCPResourceAgentToolKind,
                         name: String,
                         manager: MCPManager) -> AIAssistantWindowController.AgentClosureTool {
        let definition = AIToolDefinition(
            name: name,
            description: L(kind.descriptionKey),
            parametersJSON: parametersJSON(for: kind)
        )
        return AIAssistantWindowController.AgentClosureTool(
            definition: definition,
            requiresApproval: kind.requiresApproval,
            approvalSummary: nil,
            approvalSummaryProvider: { argumentsJSON in
                approvalSummary(for: kind, argumentsJSON: argumentsJSON, manager: manager)
            },
            executor: { argumentsJSON in
                try execute(kind: kind, argumentsJSON: argumentsJSON, manager: manager)
            }
        )
    }

    // MARK: - 参数

    private static func parametersJSON(for kind: MCPResourceAgentToolKind) -> String {
        let serverID: [String: Any] = [
            "type": "string",
            "description": L("ai.mcp.content.server_id_schema")
        ]
        var properties: [String: Any] = ["server_id": serverID]
        var required: [String] = []
        switch kind {
        case .listResources, .listPrompts:
            properties["offset"] = [
                "type": "integer",
                "minimum": 0,
                "description": L("ai.mcp.content.offset_schema")
            ]
        case .readResource:
            properties["uri"] = [
                "type": "string",
                "description": L("ai.mcp.resources.uri_schema")
            ]
            required = ["server_id", "uri"]
        case .getPrompt:
            properties["name"] = [
                "type": "string",
                "description": L("ai.mcp.prompts.name_schema")
            ]
            properties["arguments_json"] = [
                "type": "string",
                "description": L("ai.mcp.prompts.arguments_json_schema")
            ]
            required = ["server_id", "name"]
        }
        let schema: [String: Any] = [
            "type": "object",
            "properties": properties,
            "required": required,
            "additionalProperties": false
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return "{\"type\":\"object\",\"properties\":{}}"
        }
        return json
    }

    private static func argumentObject(_ json: String) throws -> [String: Any] {
        let data = Data(json.utf8)
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let arguments = object as? [String: Any] else {
            throw MCPError.invalidArguments
        }
        return arguments
    }

    private static func validateAllowedArguments(_ arguments: [String: Any],
                                                 kind: MCPResourceAgentToolKind) throws {
        var allowed: Set<String> = ["server_id"]
        switch kind {
        case .listResources, .listPrompts:
            allowed.insert("offset")
        case .readResource:
            allowed.insert("uri")
        case .getPrompt:
            allowed.formUnion(["name", "arguments_json"])
        }
        guard Set(arguments.keys).isSubset(of: allowed) else {
            throw MCPError.invalidArguments
        }
    }

    private static func optionalOffset(_ arguments: [String: Any]) throws -> Int {
        guard let raw = arguments["offset"] else { return 0 }
        guard let number = raw as? NSNumber,
              CFGetTypeID(number as CFTypeRef) != CFBooleanGetTypeID() else {
            throw MCPError.invalidArguments
        }
        let value = number.doubleValue
        guard value >= 0,
              value.rounded() == value,
              value <= Double(Int.max) else {
            throw MCPError.invalidArguments
        }
        return Int(value)
    }

    private static func optionalServerID(_ arguments: [String: Any]) throws -> UUID? {
        guard let raw = arguments["server_id"] else { return nil }
        guard let text = raw as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let uuid = UUID(uuidString: text) else {
            throw MCPError.invalidArguments
        }
        return uuid
    }

    private static func requiredServerID(_ arguments: [String: Any]) throws -> UUID {
        guard let id = try optionalServerID(arguments) else { throw MCPError.invalidArguments }
        return id
    }

    private static func requiredString(_ key: String, in arguments: [String: Any]) throws -> String {
        guard let value = arguments[key] as? String,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MCPError.invalidArguments
        }
        return value
    }

    private static func optionalArgumentsJSON(_ arguments: [String: Any]) throws -> String {
        guard let raw = arguments["arguments_json"] else { return "" }
        guard let text = raw as? String else { throw MCPError.invalidArguments }
        _ = try MCPArguments.object(from: text)
        return text
    }

    // MARK: - 执行

    private static func execute(kind: MCPResourceAgentToolKind,
                                argumentsJSON: String,
                                manager: MCPManager) throws -> String {
        let arguments = try argumentObject(argumentsJSON)
        try validateAllowedArguments(arguments, kind: kind)
        switch kind {
        case .listResources:
            let serverID = try optionalServerID(arguments)
            let offset = try optionalOffset(arguments)
            return try renderResourceListings(serverID: serverID, offset: offset, manager: manager)
        case .readResource:
            let serverID = try requiredServerID(arguments)
            let uri = try requiredString("uri", in: arguments)
            let response = try manager.readResource(serverID: serverID, uri: uri)
            return try render(payload: [
                "server": serverJSON(response.server),
                "uri": response.result.uri,
                "mime_type": response.result.mimeType ?? "",
                "text": response.result.text,
                "skipped_binary_count": response.result.skippedBinaryCount,
                "truncated": response.result.truncated
            ])
        case .listPrompts:
            let serverID = try optionalServerID(arguments)
            let offset = try optionalOffset(arguments)
            return try renderPromptListings(serverID: serverID, offset: offset, manager: manager)
        case .getPrompt:
            let serverID = try requiredServerID(arguments)
            let name = try requiredString("name", in: arguments)
            let promptArguments = try optionalArgumentsJSON(arguments)
            let response = try manager.getPrompt(serverID: serverID,
                                                 name: name,
                                                 argumentsJSON: promptArguments)
            return try render(payload: [
                "server": serverJSON(response.server),
                "name": response.result.name,
                "description": response.result.description ?? "",
                "text": response.result.text,
                "skipped_binary_count": response.result.skippedBinaryCount,
                "truncated": response.result.truncated
            ])
        }
    }

    private static func renderResourceListings(serverID: UUID?,
                                                offset: Int,
                                                manager: MCPManager) throws -> String {
        if let serverID {
            let listings = try manager.listResources(serverID: serverID)
            return try render(payload: [
                "servers": listings.map { resourceListingJSON($0, offset: offset) }
            ])
        }
        var servers: [[String: Any]] = []
        var failures: [[String: Any]] = []
        for server in manager.connectedServers() {
            do {
                servers.append(contentsOf: try manager.listResources(serverID: server.serverID).map {
                    resourceListingJSON($0, offset: offset)
                })
            } catch {
                failures.append(failureJSON(server: server, error: error))
            }
        }
        return try render(payload: ["servers": servers, "failures": failures])
    }

    private static func renderPromptListings(serverID: UUID?,
                                             offset: Int,
                                             manager: MCPManager) throws -> String {
        if let serverID {
            let listings = try manager.listPrompts(serverID: serverID)
            return try render(payload: [
                "servers": listings.map { promptListingJSON($0, offset: offset) }
            ])
        }
        var servers: [[String: Any]] = []
        var failures: [[String: Any]] = []
        for server in manager.connectedServers() {
            do {
                servers.append(contentsOf: try manager.listPrompts(serverID: server.serverID).map {
                    promptListingJSON($0, offset: offset)
                })
            } catch {
                failures.append(failureJSON(server: server, error: error))
            }
        }
        return try render(payload: ["servers": servers, "failures": failures])
    }

    private static func metadataRange(total: Int, offset: Int) -> Range<Int> {
        let start = min(offset, total)
        return start..<min(start + maxMetadataPerServer, total)
    }

    private static func resourceListingJSON(_ listing: MCPResourceListing,
                                            offset: Int) -> [String: Any] {
        let range = metadataRange(total: listing.resources.count, offset: offset)
        let visible = Array(listing.resources[range])
        let hasMore = range.upperBound < listing.resources.count
        return [
            "server": serverJSON(listing.server),
            "resources": visible.map { resource in
                var json: [String: Any] = [
                    "uri": resource.uri,
                    "name": resource.name
                ]
                if let description = resource.description { json["description"] = description }
                if let mimeType = resource.mimeType { json["mime_type"] = mimeType }
                return json
            },
            "total_count": listing.resources.count,
            "offset": range.lowerBound,
            "returned_count": visible.count,
            "next_offset": hasMore ? range.upperBound : NSNull(),
            "truncated": hasMore
        ]
    }

    private static func promptListingJSON(_ listing: MCPPromptListing,
                                          offset: Int) -> [String: Any] {
        let range = metadataRange(total: listing.prompts.count, offset: offset)
        let visible = Array(listing.prompts[range])
        let hasMore = range.upperBound < listing.prompts.count
        return [
            "server": serverJSON(listing.server),
            "prompts": visible.map { prompt in
                var json: [String: Any] = ["name": prompt.name]
                if let description = prompt.description { json["description"] = description }
                if let arguments = prompt.arguments {
                    json["arguments"] = arguments.map { argument in
                        var argumentJSON: [String: Any] = ["name": argument.name]
                        if let description = argument.description {
                            argumentJSON["description"] = description
                        }
                        if let required = argument.required {
                            argumentJSON["required"] = required
                        }
                        return argumentJSON
                    }
                }
                return json
            },
            "total_count": listing.prompts.count,
            "offset": range.lowerBound,
            "returned_count": visible.count,
            "next_offset": hasMore ? range.upperBound : NSNull(),
            "truncated": hasMore
        ]
    }

    private static func serverJSON(_ server: MCPConnectedServer) -> [String: Any] {
        ["id": server.serverID.uuidString, "name": server.name]
    }

    private static func failureJSON(server: MCPConnectedServer, error: Error) -> [String: Any] {
        // 跨服务器列表只输出安全错误码，不输出 localizedDescription 或任何服务器正文。
        let code: String
        if let mcpError = error as? MCPError {
            switch mcpError {
            case .protocolError(let protocolCode):
                code = "protocol_error_\(protocolCode)"
            case .timedOut:
                code = "timed_out"
            case .disconnected:
                code = "disconnected"
            case .paginationLimit:
                code = "pagination_limit"
            case .invalidResponse:
                code = "invalid_response"
            default:
                code = "mcp_error"
            }
        } else {
            code = "mcp_error"
        }
        return ["server": serverJSON(server), "error": code]
    }

    /// 所有服务器元数据/正文都放在 JSON 字符串中；`<`/`>` 转义为 JSON unicode escape，
    /// 防止恶意 `</mcp_content>` 提前闭合外层标记。
    private static func render(payload: [String: Any]) throws -> String {
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              var json = String(data: data, encoding: .utf8) else {
            throw MCPError.encoding
        }
        json = json.replacingOccurrences(of: "<", with: "\\u003c")
            .replacingOccurrences(of: ">", with: "\\u003e")
            .replacingOccurrences(of: "&", with: "\\u0026")
        let notice = L("ai.mcp.content_untrusted_notice")
        return "<mcp_content trusted=\"false\">\n\(notice)\n\(json)\n</mcp_content>"
    }

    // MARK: - 审批摘要

    static func approvalSummary(for kind: MCPResourceAgentToolKind,
                                argumentsJSON: String,
                                manager: MCPManager) -> String {
        let arguments = (try? argumentObject(argumentsJSON)) ?? [:]
        let serverID = try? requiredServerID(arguments)
        let server = serverID.flatMap { id in
            manager.connectedServers().first { $0.serverID == id }
        }
        let serverText: String
        if let serverID {
            if let server {
                serverText = "\(safeApprovalText(server.name)) (\(serverID.uuidString))"
            } else {
                serverText = serverID.uuidString
            }
        } else {
            serverText = L("ai.mcp.content.invalid_server")
        }

        switch kind {
        case .listResources, .listPrompts:
            return L("ai.mcp.content.approval_list", serverText)
        case .readResource:
            let uri = (try? requiredString("uri", in: arguments))
                .map(safeApprovalText) ?? L("ai.mcp.content.invalid_target")
            return L("ai.mcp.resources.read.approval", serverText, uri)
        case .getPrompt:
            let name = (try? requiredString("name", in: arguments))
                .map(safeApprovalText) ?? L("ai.mcp.content.invalid_target")
            var summary = L("ai.mcp.prompts.get.approval", serverText, name)
            if let rawArguments = arguments["arguments_json"] {
                if let text = rawArguments as? String,
                   !text.isEmpty,
                   let object = try? MCPArguments.object(from: text),
                   JSONSerialization.isValidJSONObject(object),
                   let data = try? JSONSerialization.data(
                       withJSONObject: object,
                       options: [.prettyPrinted, .sortedKeys]
                   ),
                   let pretty = String(data: data, encoding: .utf8) {
                    summary += "\n\n" + L("ai.mcp.prompts.get.approval_arguments") + "\n" + pretty
                } else {
                    summary += "\n\n" + L("ai.mcp.prompts.get.approval_invalid_arguments")
                }
            }
            return summary
        }
    }

    private static func safeApprovalText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }
}
