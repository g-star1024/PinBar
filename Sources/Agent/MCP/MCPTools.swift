import Foundation

/// MCP 工具名 → AI 暴露名的映射规则。
///
/// 暴露名必须满足 `^[A-Za-z0-9_-]{1,64}$`（点号/冒号等不在白名单内），因此采用
/// `前缀_工具名` 形式：前缀来自自定义 toolPrefix 或清洗后的服务器名；名字冲突时按
/// 顺序追加 `_2`、`_3`……并整体截断到 64 字符。映射表（暴露名 → 服务器/原始工具名）
/// 由 MCPManager 缓存，供 executeTool 反查。
enum MCPToolCatalog {
    static let toolNamePattern = "^[A-Za-z0-9_-]{1,64}$"
    static let maxNameLength = 64
    static let maxPrefixLength = 24
    static let fallbackPrefix = "mcp"
    static let fallbackToolName = "tool"

    struct ToolReference: Equatable {
        var serverID: UUID
        var serverName: String
        var toolName: String
    }

    /// 清洗 MCP 工具名：白名单以外的字符替换为 "_"，截断到 64。
    static func sanitizeToolName(_ raw: String) -> String {
        sanitize(raw, fallback: fallbackToolName)
    }

    /// 清洗前缀：与工具名同规则，另截断到 maxPrefixLength 以便给后缀留空间。
    static func sanitizePrefix(_ raw: String) -> String {
        sanitize(String(raw.prefix(maxPrefixLength)), fallback: fallbackPrefix)
    }

    /// 服务器的暴露前缀：自定义 toolPrefix（非空白）优先，否则由服务器名清洗而来。
    static func exposurePrefix(for config: MCPServerConfig) -> String {
        if let custom = config.toolPrefix {
            let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return sanitizePrefix(trimmed)
            }
        }
        return sanitizePrefix(config.name)
    }

    /// 在 used 集合之外分配唯一名字；冲突时追加数字后缀并保持 ≤ maxNameLength。
    static func uniqueName(base: String, used: inout Set<String>) -> String {
        let truncated = String(base.prefix(maxNameLength))
        if !truncated.isEmpty, !used.contains(truncated) {
            used.insert(truncated)
            return truncated
        }
        var index = 2
        while true {
            let suffix = "_\(index)"
            let stem = String(base.prefix(maxNameLength - suffix.count))
            let candidate = stem + suffix
            if !used.contains(candidate) {
                used.insert(candidate)
                return candidate
            }
            index += 1
        }
    }

    /// 汇总（已连接且启用）服务器的工具，生成 AIToolDefinition 与暴露名目录。
    /// 服务器按名称（不区分大小写）+ id 稳定排序，决定冲突时谁先拿到短名字。
    /// 未启用的服务器被跳过；缺失工具列表的服务器也被跳过。
    static func buildCatalog(servers: [MCPServerConfig],
                             toolsByServerID: [UUID: [MCPTool]]) -> ([AIToolDefinition], [String: ToolReference]) {
        let ordered = servers
            .filter { $0.enabled }
            .sorted { lhs, rhs in
                let lhsName = lhs.name.lowercased()
                let rhsName = rhs.name.lowercased()
                if lhsName != rhsName {
                    return lhsName < rhsName
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }

        var used = Set<String>()
        var definitions: [AIToolDefinition] = []
        var directory: [String: ToolReference] = [:]

        for config in ordered {
            guard let tools = toolsByServerID[config.id] else { continue }
            let prefix = exposurePrefix(for: config)
            for tool in tools {
                let exposed = uniqueName(base: prefix + "_" + sanitizeToolName(tool.name),
                                         used: &used)
                definitions.append(AIToolDefinition(name: exposed,
                                                    description: tool.description ?? "",
                                                    parametersJSON: tool.inputSchemaJSON ?? defaultParametersJSON))
                directory[exposed] = ToolReference(serverID: config.id,
                                                   serverName: config.name,
                                                   toolName: tool.name)
            }
        }
        return (definitions, directory)
    }

    /// 工具缺省 inputSchema 时的兜底 schema。
    static var defaultParametersJSON: String {
        let schema: [String: Any] = ["type": "object", "properties": [String: Any]()]
        if let data = try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys]),
           let json = String(data: data, encoding: .utf8) {
            return json
        }
        return "{\"properties\":{},\"type\":\"object\"}"
    }

    private static func sanitize(_ raw: String, fallback: String) -> String {
        var allowed = ""
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 0x41...0x5A, // A-Z
                 0x61...0x7A, // a-z
                 0x30...0x39, // 0-9
                 0x5F,        // _
                 0x2D:        // -
                allowed.unicodeScalars.append(scalar)
            default:
                allowed.append("_")
            }
        }
        let truncated = String(allowed.prefix(maxNameLength))
        return truncated.isEmpty ? fallback : truncated
    }
}
