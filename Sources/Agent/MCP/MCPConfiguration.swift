import Foundation

enum MCPServerTransport: String, Codable, CaseIterable {
    case stdio
    case streamableHTTP = "streamable-http"

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        switch raw.lowercased() {
        case "stdio":
            self = .stdio
        case "streamable-http", "streamablehttp", "streamable_http", "http":
            self = .streamableHTTP
        default:
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported MCP transport"
            )
        }
    }
}

/// 一个 MCP server 的本地配置。
///
/// 首期不支持 secret 环境变量：`environment` 只能放非 secret 值，保存时会拒绝常见的
/// TOKEN/SECRET/PASSWORD/KEY 类变量名。需要认证的 HTTP endpoint 也不支持 OAuth 或
/// Authorization header；不要把凭证嵌入 URL。
struct MCPServerConfig: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var transport: MCPServerTransport
    var command: String
    var arguments: [String]
    var environment: [String: String]
    var url: String
    var enabled: Bool
    /// 留空时使用 server name 生成安全前缀；最终暴露给模型的名称仍会做冲突处理。
    var toolPrefix: String?

    init(id: UUID = UUID(),
         name: String,
         transport: MCPServerTransport = .stdio,
         command: String = "",
         arguments: [String] = [],
         environment: [String: String] = [:],
         url: String = "",
         enabled: Bool = true,
         toolPrefix: String? = nil) {
        self.id = id
        self.name = name
        self.transport = transport
        self.command = command
        self.arguments = arguments
        self.environment = environment
        self.url = url
        self.enabled = enabled
        self.toolPrefix = toolPrefix
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, transport, command, arguments, environment, url, enabled
        case toolPrefix
        case toolNamePrefix
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        transport = try container.decodeIfPresent(MCPServerTransport.self, forKey: .transport) ?? .stdio
        command = try container.decodeIfPresent(String.self, forKey: .command) ?? ""
        arguments = try container.decodeIfPresent([String].self, forKey: .arguments) ?? []
        environment = try container.decodeIfPresent([String: String].self, forKey: .environment) ?? [:]
        url = try container.decodeIfPresent(String.self, forKey: .url) ?? ""
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        toolPrefix = try container.decodeIfPresent(String.self, forKey: .toolPrefix)
            ?? container.decodeIfPresent(String.self, forKey: .toolNamePrefix)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(transport, forKey: .transport)
        try container.encode(command, forKey: .command)
        try container.encode(arguments, forKey: .arguments)
        try container.encode(environment, forKey: .environment)
        try container.encode(url, forKey: .url)
        try container.encode(enabled, forKey: .enabled)
        try container.encodeIfPresent(toolPrefix, forKey: .toolPrefix)
    }

    func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MCPError.invalidName
        }

        switch transport {
        case .stdio:
            guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.missingCommand
            }
        case .streamableHTTP:
            _ = try validatedEndpointURL()
        }

        for (key, value) in environment {
            guard !key.isEmpty,
                  !key.contains("="),
                  !key.contains("\0"),
                  !value.contains("\0") else {
                throw MCPError.invalidEnvironment
            }
            if Self.isLikelySecretEnvironmentKey(key) {
                throw MCPError.secretEnvironmentNotSupported(key)
            }
        }
    }

    func validatedEndpointURL() throws -> URL {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host,
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.url != nil else {
            throw MCPError.invalidURL
        }
        components.fragment = nil
        guard let endpointWithoutFragment = components.url else {
            throw MCPError.invalidURL
        }
        return endpointWithoutFragment
    }

    static func isLikelySecretEnvironmentKey(_ key: String) -> Bool {
        let normalized = key
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
        let markers = [
            "password", "passwd", "secret", "token", "api_key", "apikey",
            "access_key", "private_key", "client_key", "credential",
            "authorization", "cookie"
        ]
        return markers.contains { normalized.contains($0) }
    }
}

final class MCPConfigStore {
    static let currentSchemaVersion = 1

    private struct Document: Codable {
        var version: Int
        var servers: [MCPServerConfig]
    }

    let directoryURL: URL
    let configURL: URL
    private let fileManager: FileManager

    /// 注入 directoryURL 时，它直接作为 Agent 配置目录，测试不会访问真实用户目录。
    init(directoryURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.directoryURL = support
                .appendingPathComponent("PinBar", isDirectory: true)
                .appendingPathComponent("Agent", isDirectory: true)
        }
        self.configURL = self.directoryURL.appendingPathComponent("mcp.json")
    }

    func load() throws -> [MCPServerConfig] {
        guard fileManager.fileExists(atPath: configURL.path) else { return [] }

        let document: Document
        do {
            let data = try Data(contentsOf: configURL)
            document = try JSONDecoder().decode(Document.self, from: data)
        } catch let error as MCPError {
            throw error
        } catch {
            throw MCPError.storage
        }

        guard document.version == Self.currentSchemaVersion else {
            throw MCPError.unsupportedConfigurationVersion(document.version)
        }
        for server in document.servers {
            try server.validate()
        }
        return document.servers
    }

    func save(_ servers: [MCPServerConfig]) throws {
        var ids = Set<UUID>()
        for server in servers {
            try server.validate()
            guard ids.insert(server.id).inserted else {
                throw MCPError.duplicateServerID
            }
        }

        let data: Data
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            data = try encoder.encode(Document(version: Self.currentSchemaVersion, servers: servers))
        } catch {
            throw MCPError.encoding
        }

        do {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            try data.write(to: configURL, options: .atomic)
            // 配置可能包含非 secret 但仍属内部信息的环境变量；尽量限制为当前用户可读写。
            try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
        } catch {
            throw MCPError.storage
        }
    }
}
