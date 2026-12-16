import Foundation
import Security
import CryptoKit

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

enum MCPAuthMode: String, Codable, CaseIterable {
    case none
    case bearer
    case customHeaders = "custom-headers"
    case oauth

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        switch raw.lowercased() {
        case "", "none", "anonymous":
            self = .none
        case "bearer", "bearer-token", "token":
            self = .bearer
        case "custom-headers", "custom_headers", "headers", "header":
            self = .customHeaders
        case "oauth", "oauth2", "oauth-2.0", "authorization-code":
            self = .oauth
        default:
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported MCP auth mode"
            )
        }
    }
}

/// 非敏感 OAuth 客户端元数据。Client Secret、access/refresh token 不在这里。
struct MCPOAuthConfiguration: Codable, Equatable {
    var clientID: String?
    var authorizationEndpoint: String?
    var tokenEndpoint: String?
    var registrationEndpoint: String?
    var revocationEndpoint: String?
    var issuer: String?
    var scopes: String?
    var resourceMetadataURL: String?
    var authorizationServerMetadataURL: String?
    /// nil/0 表示由系统选择随机空闲端口；仅用于 loopback callback。
    var redirectPort: Int?
    /// 无 Client ID 且发现 registration_endpoint 时是否允许动态注册。
    var allowsDynamicRegistration: Bool

    init(clientID: String? = nil,
         authorizationEndpoint: String? = nil,
         tokenEndpoint: String? = nil,
         registrationEndpoint: String? = nil,
         revocationEndpoint: String? = nil,
         issuer: String? = nil,
         scopes: String? = nil,
         resourceMetadataURL: String? = nil,
         authorizationServerMetadataURL: String? = nil,
         redirectPort: Int? = nil,
         allowsDynamicRegistration: Bool = true) {
        self.clientID = clientID
        self.authorizationEndpoint = authorizationEndpoint
        self.tokenEndpoint = tokenEndpoint
        self.registrationEndpoint = registrationEndpoint
        self.revocationEndpoint = revocationEndpoint
        self.issuer = issuer
        self.scopes = scopes
        self.resourceMetadataURL = resourceMetadataURL
        self.authorizationServerMetadataURL = authorizationServerMetadataURL
        self.redirectPort = redirectPort
        self.allowsDynamicRegistration = allowsDynamicRegistration
    }

    private enum CodingKeys: String, CodingKey {
        case clientID, clientId
        case authorizationEndpoint, tokenEndpoint, registrationEndpoint, revocationEndpoint
        case issuer, scopes, resourceMetadataURL, authorizationServerMetadataURL
        case redirectPort, allowsDynamicRegistration
        // 仅用于解码旧/外部明文配置；编码时永不写出。
        case clientSecret
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clientID = try c.decodeIfPresent(String.self, forKey: .clientID)
            ?? c.decodeIfPresent(String.self, forKey: .clientId)
        authorizationEndpoint = try c.decodeIfPresent(String.self, forKey: .authorizationEndpoint)
        tokenEndpoint = try c.decodeIfPresent(String.self, forKey: .tokenEndpoint)
        registrationEndpoint = try c.decodeIfPresent(String.self, forKey: .registrationEndpoint)
        revocationEndpoint = try c.decodeIfPresent(String.self, forKey: .revocationEndpoint)
        issuer = try c.decodeIfPresent(String.self, forKey: .issuer)
        scopes = try c.decodeIfPresent(String.self, forKey: .scopes)
        resourceMetadataURL = try c.decodeIfPresent(String.self, forKey: .resourceMetadataURL)
        authorizationServerMetadataURL = try c.decodeIfPresent(String.self,
                                                               forKey: .authorizationServerMetadataURL)
        redirectPort = try c.decodeIfPresent(Int.self, forKey: .redirectPort)
        allowsDynamicRegistration = try c.decodeIfPresent(Bool.self,
                                                          forKey: .allowsDynamicRegistration) ?? true
        legacyClientSecret = try c.decodeIfPresent(String.self, forKey: .clientSecret)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(clientID, forKey: .clientID)
        try c.encodeIfPresent(authorizationEndpoint, forKey: .authorizationEndpoint)
        try c.encodeIfPresent(tokenEndpoint, forKey: .tokenEndpoint)
        try c.encodeIfPresent(registrationEndpoint, forKey: .registrationEndpoint)
        try c.encodeIfPresent(revocationEndpoint, forKey: .revocationEndpoint)
        try c.encodeIfPresent(issuer, forKey: .issuer)
        try c.encodeIfPresent(scopes, forKey: .scopes)
        try c.encodeIfPresent(resourceMetadataURL, forKey: .resourceMetadataURL)
        try c.encodeIfPresent(authorizationServerMetadataURL, forKey: .authorizationServerMetadataURL)
        try c.encodeIfPresent(redirectPort, forKey: .redirectPort)
        try c.encode(allowsDynamicRegistration, forKey: .allowsDynamicRegistration)
    }

    /// 旧文件中可能存在的明文 client secret；只在迁移期间驻留内存，不参与编码/相等性。
    var legacyClientSecret: String?

    private enum PersistedCodingKeys: String, CodingKey {
        case clientID, authorizationEndpoint, tokenEndpoint, registrationEndpoint
        case revocationEndpoint, issuer, scopes, resourceMetadataURL
        case authorizationServerMetadataURL, redirectPort, allowsDynamicRegistration
    }

    static func == (lhs: MCPOAuthConfiguration, rhs: MCPOAuthConfiguration) -> Bool {
        lhs.clientID == rhs.clientID
            && lhs.authorizationEndpoint == rhs.authorizationEndpoint
            && lhs.tokenEndpoint == rhs.tokenEndpoint
            && lhs.registrationEndpoint == rhs.registrationEndpoint
            && lhs.revocationEndpoint == rhs.revocationEndpoint
            && lhs.issuer == rhs.issuer
            && lhs.scopes == rhs.scopes
            && lhs.resourceMetadataURL == rhs.resourceMetadataURL
            && lhs.authorizationServerMetadataURL == rhs.authorizationServerMetadataURL
            && lhs.redirectPort == rhs.redirectPort
            && lhs.allowsDynamicRegistration == rhs.allowsDynamicRegistration
    }
}

/// 自定义 Header 分两类：普通值写入 mcp.json；敏感 Header 只保存名称/引用，值在 Keychain。
struct MCPAuthConfiguration: Codable, Equatable {
    var mode: MCPAuthMode
    var headers: [String: String]
    var secretHeaderNames: [String]
    var oauth: MCPOAuthConfiguration

    init(mode: MCPAuthMode = .none,
         headers: [String: String] = [:],
         secretHeaderNames: [String] = [],
         oauth: MCPOAuthConfiguration = MCPOAuthConfiguration()) {
        self.mode = mode
        self.headers = headers
        self.secretHeaderNames = Self.uniqueHeaderNames(secretHeaderNames)
        self.oauth = oauth
    }

    private enum CodingKeys: String, CodingKey {
        case mode, type
        case headers, customHeaders
        case secretHeaderNames, secretHeaders, credentialHeaders
        case oauth
        case bearerToken
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(MCPAuthMode.self, forKey: .mode)
            ?? c.decodeIfPresent(MCPAuthMode.self, forKey: .type)
            ?? .none
        oauth = try c.decodeIfPresent(MCPOAuthConfiguration.self, forKey: .oauth)
            ?? MCPOAuthConfiguration()

        var decodedHeaders = try c.decodeIfPresent([String: String].self, forKey: .headers)
            ?? c.decodeIfPresent([String: String].self, forKey: .customHeaders)
            ?? [:]
        var names = try c.decodeIfPresent([String].self, forKey: .secretHeaderNames)
            ?? c.decodeIfPresent([String].self, forKey: .credentialHeaders)
            ?? []

        // 某些外部配置用字典声明敏感 Header。数组形式优先；字典值只作为待迁移 secret。
        var legacySecretValues: [String: String] = [:]
        if names.isEmpty,
           let dictionary = try? c.decodeIfPresent([String: String].self, forKey: .secretHeaders) {
            names = Array(dictionary.keys)
            legacySecretValues = dictionary
        } else if names.isEmpty,
                  let list = try? c.decodeIfPresent([String].self, forKey: .secretHeaders) {
            names = list
        }

        let explicitHeaderNames = Set(names.map { $0.lowercased() })
        for (name, value) in decodedHeaders
        where explicitHeaderNames.contains(name.lowercased())
            || MCPSecretRedactor.isSensitiveHeaderName(name) {
            names.append(name)
            legacySecretValues[name] = value
            decodedHeaders.removeValue(forKey: name)
        }

        headers = decodedHeaders
        secretHeaderNames = Self.uniqueHeaderNames(names)
        pendingSecrets = [:]
        for (name, value) in legacySecretValues where !value.isEmpty {
            pendingSecrets[MCPLegacySecretKey.header(name)] = value
        }
        if let bearer = try c.decodeIfPresent(String.self, forKey: .bearerToken), !bearer.isEmpty {
            pendingSecrets[MCPLegacySecretKey.bearer] = bearer
            if mode == .none { mode = .bearer }
        }
        if let clientSecret = oauth.legacyClientSecret, !clientSecret.isEmpty {
            pendingSecrets[MCPLegacySecretKey.oauthClientSecret] = clientSecret
        }
        oauth.legacyClientSecret = nil
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mode, forKey: .mode)
        try c.encode(headers, forKey: .headers)
        try c.encode(secretHeaderNames.sorted(), forKey: .secretHeaderNames)
        try c.encode(oauth, forKey: .oauth)
        // 刻意不编码 bearerToken / pendingSecrets / oauth.clientSecret。
    }

    /// 旧明文 secret 迁移载体；不参与持久化与相等性。
    var pendingSecrets: [String: String] = [:]

    var hasOAuthClientSecretReference: Bool {
        // 引用由 server id 确定性生成；这里只用于 UI 语义说明。
        true
    }

    static func == (lhs: MCPAuthConfiguration, rhs: MCPAuthConfiguration) -> Bool {
        lhs.mode == rhs.mode
            && lhs.headers == rhs.headers
            && lhs.secretHeaderNames == rhs.secretHeaderNames
            && lhs.oauth == rhs.oauth
    }

    private static func uniqueHeaderNames(_ names: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for name in names where !name.isEmpty {
            let key = name.lowercased()
            guard seen.insert(key).inserted else { continue }
            result.append(name)
        }
        return result
    }
}

enum MCPLegacySecretKey {
    static let bearer = "bearer"
    static let oauthClientSecret = "oauth-client-secret"
    static func header(_ name: String) -> String { "header:\(name.lowercased())" }
}

/// 一个 MCP server 的本地配置。secret 只存在于 Keychain；本结构的 Codable 表示可安全备份。
struct MCPServerConfig: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var transport: MCPServerTransport
    var command: String
    var arguments: [String]
    var environment: [String: String]
    /// 敏感 stdio 环境变量名；值只在 Keychain，environment 中对应值必须为空。
    var secretEnvironmentKeys: [String]
    var url: String
    var enabled: Bool
    /// 留空时使用 server name 生成安全前缀；最终暴露给模型的名称仍会做冲突处理。
    var toolPrefix: String?
    var auth: MCPAuthConfiguration

    init(id: UUID = UUID(),
         name: String,
         transport: MCPServerTransport = .stdio,
         command: String = "",
         arguments: [String] = [],
         environment: [String: String] = [:],
         url: String = "",
         enabled: Bool = true,
         toolPrefix: String? = nil,
         auth: MCPAuthConfiguration = MCPAuthConfiguration(),
         secretEnvironmentKeys: [String] = []) {
        self.id = id
        self.name = name
        self.transport = transport
        self.command = command
        self.arguments = arguments
        self.environment = environment
        self.secretEnvironmentKeys = Self.uniqueEnvironmentKeys(secretEnvironmentKeys)
        self.url = url
        self.enabled = enabled
        self.toolPrefix = toolPrefix
        self.auth = auth
    }

    /// 旧 environment 明文 secret 的迁移载体，不参与编码/相等性。
    var pendingEnvironmentSecrets: [String: String] = [:]

    private static func uniqueEnvironmentKeys(_ keys: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for key in keys where !key.isEmpty && seen.insert(key).inserted {
            result.append(key)
        }
        return result
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, transport, command, arguments, environment, secretEnvironmentKeys, url, enabled
        case toolPrefix
        case toolNamePrefix
        case auth
        // 外部/旧版扁平字段。
        case authMode, headers, secretHeaderNames, oauth, bearerToken
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        transport = try c.decodeIfPresent(MCPServerTransport.self, forKey: .transport) ?? .stdio
        command = try c.decodeIfPresent(String.self, forKey: .command) ?? ""
        arguments = try c.decodeIfPresent([String].self, forKey: .arguments) ?? []
        var decodedEnvironment = try c.decodeIfPresent([String: String].self, forKey: .environment) ?? [:]
        var environmentSecretNames = try c.decodeIfPresent([String].self, forKey: .secretEnvironmentKeys) ?? []
        let explicitEnvironmentNames = Set(environmentSecretNames.map { $0.lowercased() })
        for (key, value) in decodedEnvironment
        where explicitEnvironmentNames.contains(key.lowercased())
            || Self.isLikelySecretEnvironmentKey(key) {
            environmentSecretNames.append(key)
            pendingEnvironmentSecrets[key] = value
            decodedEnvironment.removeValue(forKey: key)
        }
        environment = decodedEnvironment
        secretEnvironmentKeys = Self.uniqueEnvironmentKeys(environmentSecretNames)
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        toolPrefix = try c.decodeIfPresent(String.self, forKey: .toolPrefix)
            ?? c.decodeIfPresent(String.self, forKey: .toolNamePrefix)

        if let nested = try c.decodeIfPresent(MCPAuthConfiguration.self, forKey: .auth) {
            auth = nested
        } else {
            var legacy = MCPAuthConfiguration()
            if let mode = try c.decodeIfPresent(MCPAuthMode.self, forKey: .authMode) {
                legacy.mode = mode
            }
            if let headers = try c.decodeIfPresent([String: String].self, forKey: .headers) {
                legacy.headers = headers
            }
            if let names = try c.decodeIfPresent([String].self, forKey: .secretHeaderNames) {
                legacy.secretHeaderNames = names
            }
            if var oauth = try c.decodeIfPresent(MCPOAuthConfiguration.self, forKey: .oauth) {
                if let clientSecret = oauth.legacyClientSecret, !clientSecret.isEmpty {
                    legacy.pendingSecrets[MCPLegacySecretKey.oauthClientSecret] = clientSecret
                }
                oauth.legacyClientSecret = nil
                legacy.oauth = oauth
            }
            if let bearer = try c.decodeIfPresent(String.self, forKey: .bearerToken), !bearer.isEmpty {
                legacy.pendingSecrets[MCPLegacySecretKey.bearer] = bearer
                if legacy.mode == .none { legacy.mode = .bearer }
            }
            let legacyExplicitHeaders = Set(legacy.secretHeaderNames.map { $0.lowercased() })
            for (name, value) in legacy.headers
            where legacyExplicitHeaders.contains(name.lowercased())
                || MCPSecretRedactor.isSensitiveHeaderName(name) {
                legacy.secretHeaderNames.append(name)
                legacy.pendingSecrets[MCPLegacySecretKey.header(name)] = value
                legacy.headers.removeValue(forKey: name)
            }
            auth = legacy
        }
        if auth.mode == .none, !auth.headers.isEmpty || !auth.secretHeaderNames.isEmpty {
            auth.mode = .customHeaders
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(transport, forKey: .transport)
        try c.encode(command, forKey: .command)
        try c.encode(arguments, forKey: .arguments)
        try c.encode(environment, forKey: .environment)
        try c.encode(secretEnvironmentKeys.sorted(), forKey: .secretEnvironmentKeys)
        try c.encode(url, forKey: .url)
        try c.encode(enabled, forKey: .enabled)
        try c.encodeIfPresent(toolPrefix, forKey: .toolPrefix)
        try c.encode(auth, forKey: .auth)
    }

    /// 导出/备份副本：保留运行所需的非敏感环境配置，隐藏疑似 secret 的环境变量值。
    /// 注意：完整本地 mcp.json 仍需保留这些值才能运行；云备份收集器必须使用此副本或 exportData。
    func sanitizedForExport() -> MCPServerConfig {
        var copy = self
        let explicitEnvironment = Set(copy.secretEnvironmentKeys.map { $0.lowercased() })
        for (key, _) in copy.environment
        where explicitEnvironment.contains(key.lowercased())
            || Self.isLikelySecretEnvironmentKey(key) {
            copy.environment.removeValue(forKey: key)
            if !copy.secretEnvironmentKeys.contains(key) { copy.secretEnvironmentKeys.append(key) }
        }
        copy.pendingEnvironmentSecrets.removeAll()
        copy.arguments = MCPSecretRedactor.sanitizedArguments(copy.arguments)
        let explicitHeaders = Set(copy.auth.secretHeaderNames.map { $0.lowercased() })
        for (name, _) in copy.auth.headers
        where explicitHeaders.contains(name.lowercased())
            || MCPSecretRedactor.isSensitiveHeaderName(name) {
            copy.auth.headers.removeValue(forKey: name)
            if !copy.auth.secretHeaderNames.contains(name) {
                copy.auth.secretHeaderNames.append(name)
            }
        }
        // URL 中不允许 userinfo/敏感 query；这里再做一次防御性剥离。
        if let components = URLComponents(string: copy.url) {
            var safe = components
            safe.user = nil
            safe.password = nil
            safe.fragment = nil
            safe.queryItems = safe.queryItems?.filter { item in
                !MCPSecretRedactor.sensitiveQueryKeys.contains(item.name.lowercased())
            }
            copy.url = safe.string ?? ""
        }
        copy.auth.pendingSecrets.removeAll()
        return copy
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
            try validateAuth()
        }

        for (key, value) in environment {
            guard !key.isEmpty,
                  !key.contains("="),
                  !key.utf8.contains(0),
                  !value.utf8.contains(0) else {
                throw MCPError.invalidEnvironment
            }
            // 敏感值必须从普通 environment 字典移除，只保留 secretEnvironmentKeys 名称。
            if Self.isLikelySecretEnvironmentKey(key) {
                throw MCPError.secretEnvironmentNotSupported(key)
            }
        }
        for key in secretEnvironmentKeys {
            guard !key.isEmpty, !key.contains("="), !key.utf8.contains(0),
                  environment[key] == nil else { throw MCPError.invalidEnvironment }
        }
    }

    func validatedEndpointURL() throws -> URL {
        try Self.validatedURL(url, allowAnyHTTPHost: true)
    }

    static func validatedHTTPMetadataURL(_ raw: String) throws -> URL {
        try validatedURL(raw, allowAnyHTTPHost: false)
    }

    private static func validatedURL(_ raw: String, allowAnyHTTPHost: Bool) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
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
        if let queryItems = components.queryItems,
           queryItems.contains(where: { MCPSecretRedactor.sensitiveQueryKeys.contains($0.name.lowercased()) }) {
            throw MCPError.invalidURL
        }
        if scheme == "http" && !allowAnyHTTPHost && !MCPOAuthURLPolicy.isLoopbackHost(host) {
            throw MCPError.invalidURL
        }
        components.fragment = nil
        guard let endpointWithoutFragment = components.url else {
            throw MCPError.invalidURL
        }
        return endpointWithoutFragment
    }

    private func validateAuth() throws {
        var seenHeaders = Set<String>()
        for (name, value) in auth.headers {
            try validateHeaderName(name)
            guard !value.utf8.contains(13), !value.utf8.contains(10) else {
                throw MCPError.invalidAuthConfiguration
            }
            let lower = name.lowercased()
            guard seenHeaders.insert(lower).inserted else {
                throw MCPError.invalidAuthConfiguration
            }
            // 明确禁止把敏感 Header 写进可备份的普通字典。
            if MCPSecretRedactor.isSensitiveHeaderName(name) {
                throw MCPError.secretHeaderMustUseKeychain(name)
            }
        }
        for name in auth.secretHeaderNames {
            try validateHeaderName(name)
            guard seenHeaders.insert(name.lowercased()).inserted else {
                throw MCPError.invalidAuthConfiguration
            }
        }
        let oauth = auth.oauth
        for endpoint in [oauth.authorizationEndpoint, oauth.tokenEndpoint,
                          oauth.registrationEndpoint, oauth.revocationEndpoint,
                          oauth.resourceMetadataURL, oauth.authorizationServerMetadataURL] {
            if let endpoint, !endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                _ = try Self.validatedHTTPMetadataURL(endpoint)
            }
        }
        if let port = oauth.redirectPort, !(0...65535).contains(port) {
            throw MCPError.invalidAuthConfiguration
        }
        for value in [oauth.clientID, oauth.scopes] {
            if let value, value.utf8.contains(13) || value.utf8.contains(10) || value.utf8.contains(0) {
                throw MCPError.invalidAuthConfiguration
            }
        }
    }

    private func validateHeaderName(_ name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed == name,
              trimmed.unicodeScalars.allSatisfy({ MCPHeaderRules.isTokenCharacter($0) }) else {
            throw MCPError.invalidHeaderName(name)
        }
        let forbidden: Set<String> = [
            "host", "content-length", "connection", "transfer-encoding",
            "upgrade", "proxy-connection", "proxy-authenticate"
        ]
        guard !forbidden.contains(trimmed.lowercased()) else {
            throw MCPError.invalidAuthConfiguration
        }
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

enum MCPHeaderRules {
    static func isTokenCharacter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x21, 0x23...0x27, 0x2A, 0x2B, 0x2D, 0x2E,
             0x30...0x39, 0x41...0x5A, 0x5E...0x60, 0x61...0x7A, 0x7C, 0x7E:
            return true
        default:
            return false
        }
    }
}

/// 错误/UI 兜底文本与 URL 展示脱敏。不尝试解析或保留任何匹配到的秘密。
enum MCPSecretRedactor {
    fileprivate static let sensitiveQueryKeys: Set<String> = [
        "access_token", "refresh_token", "id_token", "token", "code", "client_secret",
        "password", "secret", "state", "code_verifier", "api_key", "apikey",
        "api-key", "x-api-key", "authorization", "signature"
    ]

    static func isSensitiveHeaderName(_ name: String) -> Bool {
        let normalized = name.lowercased().replacingOccurrences(of: "_", with: "-")
        let markers = [
            "authorization", "proxy-authorization", "cookie", "set-cookie",
            "token", "secret", "password", "api-key", "apikey", "credential",
            "x-api-key", "private-key", "access-key"
        ]
        return markers.contains { normalized.contains($0) }
    }

    static func redact(_ text: String) -> String {
        var result = text
        let patterns = [
            #"(?i)(https?://)[^/@\s]+@"#,
            #"(?i)(bearer\s+)[A-Za-z0-9._~+/=-]+"#,
            #"(?i)(basic\s+)[A-Za-z0-9+/=]+"#,
            #"(?i)((?:access|refresh|id|auth)?_?token|client_secret|code_verifier|password|secret|code|state|api[_-]?key|x-api-key|private[_-]?key)=([^&\s"']+)"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(
                in: result, range: range,
                withTemplate: "$1[REDACTED]")
        }
        return result
    }

    /// 启动参数里的 token 无法安全迁移到 Keychain；导出时替换为占位符，
    /// 宁可恢复后要求重新配置，也不把明文参数带进备份。
    static func sanitizedArguments(_ arguments: [String]) -> [String] {
        let names: Set<String> = [
            "token", "access-token", "refresh-token", "auth-token", "api-key", "apikey",
            "secret", "client-secret", "password", "authorization", "private-key"
        ]
        var result = arguments
        var index = 0
        while index < result.count {
            let argument = result[index]
            let trimmed = argument.trimmingCharacters(in: .whitespaces)
            if let equal = trimmed.firstIndex(of: "=") {
                let name = String(trimmed[..<equal])
                    .lowercased()
                    .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
                let normalized = name.replacingOccurrences(of: "_", with: "-")
                if names.contains(normalized) || normalized.contains("api-key")
                    || normalized.hasSuffix("-token") || normalized.hasSuffix("-secret") {
                    let prefix = String(trimmed[..<equal])
                    result[index] = prefix + "=REDACTED"
                    index += 1
                    continue
                }
                if ["header", "h"].contains(normalized) {
                    let header = String(trimmed[trimmed.index(after: equal)...])
                    if let colon = header.firstIndex(of: ":") {
                        let name = String(header[..<colon])
                        let prefix = String(trimmed[..<equal]) + "=" + name + ":"
                        result[index] = MCPSecretRedactor.isSensitiveHeaderName(name)
                            ? prefix + " REDACTED"
                            : String(trimmed[..<equal]) + "=" + redact(header)
                        index += 1
                        continue
                    }
                }
            }
            let flag = trimmed.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            if ["header", "headers", "h"].contains(flag), index + 1 < result.count {
                let header = result[index + 1]
                if let colon = header.firstIndex(of: ":") {
                    let name = String(header[..<colon])
                    if MCPSecretRedactor.isSensitiveHeaderName(name) {
                        result[index + 1] = name + ": REDACTED"
                    } else {
                        result[index + 1] = redact(header)
                    }
                } else {
                    result[index + 1] = "REDACTED"
                }
                index += 2
                continue
            }
            if names.contains(flag), index + 1 < result.count {
                result[index + 1] = "REDACTED"
                index += 2
                continue
            }
            result[index] = redact(argument)
            index += 1
        }
        return result
    }

    /// 仅用于展示；实际请求仍使用完整 endpoint。敏感 query 值替换为 REDACTED。
    static func displayURL(_ raw: String) -> String {
        guard var components = URLComponents(string: raw) else {
            return redact(raw)
        }
        components.user = nil
        components.password = nil
        components.fragment = nil
        components.queryItems = components.queryItems?.map { item in
            guard sensitiveQueryKeys.contains(item.name.lowercased()) else { return item }
            var redacted = item
            redacted.value = "REDACTED"
            return redacted
        }
        return components.string ?? redact(raw)
    }
}

// MARK: - Keychain

protocol MCPSecretStoring: AnyObject {
    func readData(account: String) throws -> Data?
    func writeData(_ data: Data?, account: String) throws
    func deleteData(account: String) throws
}

extension MCPSecretStoring {
    func readString(account: String) throws -> String? {
        guard let data = try readData(account: account) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func writeString(_ value: String?, account: String) throws {
        if let value {
            guard let data = value.data(using: .utf8) else { throw MCPError.encoding }
            try writeData(data, account: account)
        } else {
            try deleteData(account: account)
        }
    }
}

enum MCPSecretAccount {
    static let service = "com.pinbar.app.mcp"

    static func bearer(_ id: UUID) -> String { "\(id.uuidString).bearer" }
    static func oauthTokens(_ id: UUID) -> String { "\(id.uuidString).oauth-tokens" }
    static func oauthClientSecret(_ id: UUID) -> String { "\(id.uuidString).oauth-client-secret" }
    static func header(_ name: String, serverID: UUID) -> String {
        "\(serverID.uuidString).header.\(name.lowercased())"
    }
    static func environment(_ key: String, serverID: UUID) -> String {
        "\(serverID.uuidString).environment.\(key)"
    }
}

/// Generic Password Keychain。account 只含 server UUID/Header 名，不含 secret。
final class MCPKeychainStore: MCPSecretStoring {
    private let service: String
    private let lock = NSLock()
    private var loadedAccounts = Set<String>()
    private var cachedData: [String: Data] = [:]

    init(service: String? = nil) {
        if let service {
            self.service = service
        } else if SpaceContext.spaceID == SpaceContext.defaultSpaceID {
            self.service = MCPSecretAccount.service
        } else {
            self.service = "\(MCPSecretAccount.service).space.\(SpaceContext.spaceID)"
        }
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    func readData(account: String) throws -> Data? {
        lock.lock()
        if loadedAccounts.contains(account) {
            let value = cachedData[account]
            lock.unlock()
            return value
        }
        lock.unlock()

        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            lock.lock()
            loadedAccounts.insert(account)
            cachedData.removeValue(forKey: account)
            lock.unlock()
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw MCPError.keychain(status: status)
        }
        lock.lock()
        loadedAccounts.insert(account)
        cachedData[account] = data
        lock.unlock()
        return data
    }

    func writeData(_ data: Data?, account: String) throws {
        guard let data else {
            try deleteData(account: account)
            return
        }
        let query = baseQuery(account: account)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let update = [kSecValueData as String: data]
            let updateStatus = SecItemUpdate(query as CFDictionary, update as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw MCPError.keychain(status: updateStatus)
            }
        } else {
            guard status == errSecSuccess else {
                throw MCPError.keychain(status: status)
            }
        }
        lock.lock()
        loadedAccounts.insert(account)
        cachedData[account] = data
        lock.unlock()
    }

    func deleteData(account: String) throws {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw MCPError.keychain(status: status)
        }
        lock.lock()
        loadedAccounts.insert(account)
        cachedData.removeValue(forKey: account)
        lock.unlock()
    }
}

/// 面向 MCP 配置的 secret 读写与清理。
final class MCPAuthCredentialStore {
    let keychain: MCPSecretStoring

    init(keychain: MCPSecretStoring = MCPKeychainStore()) {
        self.keychain = keychain
    }

    func bearerToken(for id: UUID) throws -> String? {
        try keychain.readString(account: MCPSecretAccount.bearer(id))
    }

    func setBearerToken(_ token: String?, for id: UUID) throws {
        try keychain.writeString(token, account: MCPSecretAccount.bearer(id))
    }

    func headerValue(name: String, serverID: UUID) throws -> String? {
        try keychain.readString(account: MCPSecretAccount.header(name, serverID: serverID))
    }

    func setHeaderValue(_ value: String?, name: String, serverID: UUID) throws {
        try keychain.writeString(value,
                                 account: MCPSecretAccount.header(name, serverID: serverID))
    }

    func environmentValue(key: String, serverID: UUID) throws -> String? {
        try keychain.readString(account: MCPSecretAccount.environment(key, serverID: serverID))
    }

    func setEnvironmentValue(_ value: String?, key: String, serverID: UUID) throws {
        try keychain.writeString(value,
                                 account: MCPSecretAccount.environment(key, serverID: serverID))
    }

    func oauthClientSecret(for id: UUID) throws -> String? {
        try keychain.readString(account: MCPSecretAccount.oauthClientSecret(id))
    }

    func setOAuthClientSecret(_ secret: String?, for id: UUID) throws {
        try keychain.writeString(secret, account: MCPSecretAccount.oauthClientSecret(id))
    }

    func oauthTokens(for id: UUID) throws -> MCPOAuthTokenSet? {
        guard let data = try keychain.readData(account: MCPSecretAccount.oauthTokens(id)) else {
            return nil
        }
        do {
            return try JSONDecoder().decode(MCPOAuthTokenSet.self, from: data)
        } catch {
            // 损坏/旧格式 token 不可继续使用；要求重新授权，而不是把内容暴露到错误里。
            try? keychain.deleteData(account: MCPSecretAccount.oauthTokens(id))
            throw MCPError.oauthReauthorizationRequired
        }
    }

    func saveOAuthTokens(_ tokens: MCPOAuthTokenSet, for id: UUID) throws {
        let data = try JSONEncoder().encode(tokens)
        try keychain.writeData(data, account: MCPSecretAccount.oauthTokens(id))
    }

    func deleteOAuthTokens(for id: UUID) throws {
        try keychain.deleteData(account: MCPSecretAccount.oauthTokens(id))
    }

    func clear(server: MCPServerConfig) throws {
        var firstError: Error?
        func attempt(_ block: () throws -> Void) {
            do { try block() } catch { if firstError == nil { firstError = error } }
        }
        attempt { try setBearerToken(nil, for: server.id) }
        attempt { try deleteOAuthTokens(for: server.id) }
        attempt { try setOAuthClientSecret(nil, for: server.id) }
        for name in server.auth.secretHeaderNames {
            attempt { try setHeaderValue(nil, name: name, serverID: server.id) }
        }
        for key in server.secretEnvironmentKeys {
            attempt { try setEnvironmentValue(nil, key: key, serverID: server.id) }
        }
        if let error = firstError { throw error }
    }
}

// MARK: - Config store / safe export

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
            self.directoryURL = SpaceContext.dataDirectory
                .appendingPathComponent("Agent", isDirectory: true)
        }
        self.configURL = self.directoryURL.appendingPathComponent("mcp.json")
    }

    func load(keychain: MCPSecretStoring = MCPKeychainStore()) throws -> [MCPServerConfig] {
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

        var migratedServers = document.servers
        var didMigrateSecrets = false
        for index in migratedServers.indices {
            let pendingEnvironment = migratedServers[index].pendingEnvironmentSecrets
            for (key, value) in pendingEnvironment where !value.isEmpty {
                try keychain.writeString(value,
                                         account: MCPSecretAccount.environment(
                                            key, serverID: migratedServers[index].id))
            }
            migratedServers[index].pendingEnvironmentSecrets.removeAll()

            let pending = migratedServers[index].auth.pendingSecrets
            for (key, value) in pending {
                let account: String
                switch key {
                case MCPLegacySecretKey.bearer:
                    account = MCPSecretAccount.bearer(migratedServers[index].id)
                case MCPLegacySecretKey.oauthClientSecret:
                    account = MCPSecretAccount.oauthClientSecret(migratedServers[index].id)
                default:
                    if key.hasPrefix("header:") {
                        let name = String(key.dropFirst("header:".count))
                        account = MCPSecretAccount.header(name, serverID: migratedServers[index].id)
                    } else {
                        throw MCPError.invalidAuthConfiguration
                    }
                }
                try keychain.writeString(value, account: account)
            }
            migratedServers[index].auth.pendingSecrets.removeAll()
            if !pendingEnvironment.isEmpty || !pending.isEmpty { didMigrateSecrets = true }
        }
        if didMigrateSecrets {
            // 只有所有 Keychain 写入成功后才重写；失败时保留原文件以便重试。
            try save(migratedServers)
        }
        return migratedServers
    }

    func save(_ servers: [MCPServerConfig]) throws {
        var ids = Set<UUID>()
        for server in servers {
            try server.validate()
            guard ids.insert(server.id).inserted else {
                throw MCPError.duplicateServerID
            }
            guard server.auth.pendingSecrets.isEmpty, server.pendingEnvironmentSecrets.isEmpty else {
                throw MCPError.secretMustBeStoredInKeychain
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

    /// 配置导入/导出与未来备份统一使用此编码入口。secret 字段在 Encoder 中被白名单排除。
    func exportData(_ servers: [MCPServerConfig]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            return try encoder.encode(Document(version: Self.currentSchemaVersion,
                                               servers: servers.map { $0.sanitizedForExport() }))
        } catch {
            throw MCPError.encoding
        }
    }

    func exportData() throws -> Data {
        try exportData(load())
    }

    func importData(_ data: Data) throws -> [MCPServerConfig] {
        let document: Document
        do {
            document = try JSONDecoder().decode(Document.self, from: data)
        } catch let error as MCPError {
            throw error
        } catch {
            throw MCPError.invalidResponse
        }
        guard document.version == Self.currentSchemaVersion else {
            throw MCPError.unsupportedConfigurationVersion(document.version)
        }
        return document.servers
    }
}

enum MCPOAuthURLPolicy {
    static func isLoopbackHost(_ host: String) -> Bool {
        let normalized = host.lowercased()
        return normalized == "localhost"
            || normalized == "127.0.0.1"
            || normalized == "::1"
    }
}


// MARK: - OAuth 2.0 核心（authorization code + PKCE）

struct MCPOAuthTokenSet: Codable, Equatable {
    var accessToken: String
    var refreshToken: String?
    var tokenType: String
    var expiresAt: Date?
    var scope: String?

    init(accessToken: String,
         refreshToken: String? = nil,
         tokenType: String = "Bearer",
         expiresAt: Date? = nil,
         scope: String? = nil) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.tokenType = tokenType
        self.expiresAt = expiresAt
        self.scope = scope
    }

    var isExpired: Bool {
        guard let expiresAt else { return false }
        return expiresAt.timeIntervalSinceNow <= 30
    }
}

struct MCPOAuthMetadata: Equatable {
    var authorizationEndpoint: URL?
    var tokenEndpoint: URL?
    var registrationEndpoint: URL?
    var revocationEndpoint: URL?
    var issuer: URL?
    var scopes: [String] = []
    var supportsPKCES256 = true

    init(dictionary: [String: Any]) {
        func url(_ key: String) -> URL? {
            guard let raw = dictionary[key] as? String else { return nil }
            return try? MCPServerConfig.validatedHTTPMetadataURL(raw)
        }
        authorizationEndpoint = url("authorization_endpoint")
        tokenEndpoint = url("token_endpoint")
        registrationEndpoint = url("registration_endpoint")
        revocationEndpoint = url("revocation_endpoint")
        issuer = url("issuer")
        scopes = dictionary["scopes_supported"] as? [String] ?? []
        if let methods = dictionary["code_challenge_methods_supported"] as? [String],
           !methods.isEmpty {
            supportsPKCES256 = methods.contains { $0.uppercased() == "S256" }
        }
    }
}

struct MCPOAuthAuthorizationRequest {
    var url: URL
    var state: String
    var codeVerifier: String
    var redirectURI: String
}

enum MCPOAuthPKCE {
    static func randomURLSafeBytes(count: Int) throws -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard status == errSecSuccess else { throw MCPError.encoding }
        return Data(bytes).base64URLEncodedString()
    }

    static func codeChallenge(for verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncodedString()
    }

    static func makeState() throws -> String { try randomURLSafeBytes(count: 32) }
    static func makeVerifier() throws -> String { try randomURLSafeBytes(count: 32) }
}

extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

enum MCPOAuthCallback {
    static let callbackPath = "/callback"

    static func parse(_ url: URL, expectedState: String) throws -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.fragment == nil,
              components.path == callbackPath || components.path == "/" else {
            throw MCPError.oauthCallbackInvalid
        }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first(where: { $0.name == name })?.value
        }
        guard let state = value("state"), !state.isEmpty else {
            throw MCPError.oauthStateMismatch
        }
        // 先校验 state，再处理 error/code，避免伪造回调驱动后续流程。
        guard secureEqual(state, expectedState) else {
            throw MCPError.oauthStateMismatch
        }
        if let error = value("error"), !error.isEmpty {
            if error == "access_denied" || error == "consent_required" {
                throw MCPError.oauthAuthorizationDenied
            }
            throw MCPError.oauthAuthorizationDenied
        }
        guard let code = value("code"), !code.isEmpty else {
            throw MCPError.oauthCallbackInvalid
        }
        return code
    }

    private static func secureEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8), b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for (x, y) in zip(a, b) { difference |= x ^ y }
        return difference == 0
    }
}

/// 同步 HTTP 抽象：仅用于后台 workQueue。错误不携带响应正文。
protocol MCPHTTPRequesting {
    func execute(_ request: URLRequest) throws -> (Data, HTTPURLResponse)
}

final class MCPHTTPClient: MCPHTTPRequesting {
    private let session: URLSession
    private let timeout: TimeInterval

    init(session: URLSession? = nil, timeout: TimeInterval = 30) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = timeout
            configuration.timeoutIntervalForResource = timeout + 15
            configuration.httpShouldSetCookies = false
            self.session = URLSession(configuration: configuration)
        }
        self.timeout = timeout
    }

    func execute(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        var result: Result<(Data, HTTPURLResponse), MCPError>?
        let lock = NSLock()
        let signal = DispatchSemaphore(value: 0)
        var request = request
        request.timeoutInterval = timeout
        let task = session.dataTask(with: request) { data, response, error in
            let outcome: Result<(Data, HTTPURLResponse), MCPError>
            if let error {
                let code = (error as NSError).code
                outcome = .failure(code == NSURLErrorCancelled ? .cancelled : .network(code: code))
            } else if let http = response as? HTTPURLResponse {
                outcome = .success((data ?? Data(), http))
            } else {
                outcome = .failure(.invalidResponse)
            }
            lock.lock()
            result = outcome
            lock.unlock()
            signal.signal()
        }
        task.resume()
        if signal.wait(timeout: .now() + timeout + 5) == .timedOut {
            task.cancel()
            throw MCPError.timedOut
        }
        lock.lock()
        let outcome = result
        lock.unlock()
        guard let outcome else { throw MCPError.invalidResponse }
        return try outcome.get()
    }
}

/// 仅绑定 IPv4 loopback 的一次性 HTTP callback。不依赖 AppKit / 第三方库。
final class MCPLoopbackCallbackServer {
    private var listenFD: Int32 = -1
    private let lock = NSLock()
    private var closed = false
    let port: Int

    init(preferredPort: Int? = nil) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw MCPError.oauthLoopbackFailed }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = in_port_t((UInt16(preferredPort ?? 0)).bigEndian)
        let bindResult = withUnsafePointer(to: &address) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0, Darwin.listen(fd, 1) == 0 else {
            Darwin.close(fd)
            throw MCPError.oauthLoopbackFailed
        }
        var bound = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &bound) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                getsockname(fd, sockaddrPointer, &length)
            }
        }
        guard nameResult == 0 else {
            Darwin.close(fd)
            throw MCPError.oauthLoopbackFailed
        }
        listenFD = fd
        port = Int(UInt16(bigEndian: bound.sin_port))
    }

    var redirectURI: String { "http://127.0.0.1:\(port)\(MCPOAuthCallback.callbackPath)" }

    func waitForCallback(timeout: TimeInterval = 180) throws -> URL {
        lock.lock()
        if closed {
            lock.unlock()
            throw MCPError.oauthCancelled
        }
        let fd = listenFD
        lock.unlock()

        var descriptors = [pollfd(fd: fd, events: Int16(POLLIN), revents: 0)]
        let ready = poll(&descriptors, 1, Int32(max(1, timeout * 1000)))
        if ready == 0 { throw MCPError.timedOut }
        if ready < 0 { throw MCPError.oauthLoopbackFailed }

        var clientAddress = sockaddr_in()
        var addressLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        let clientFD = withUnsafeMutablePointer(to: &clientAddress) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                accept(fd, sockaddrPointer, &addressLength)
            }
        }
        guard clientFD >= 0 else { throw MCPError.oauthLoopbackFailed }
        defer { Darwin.close(clientFD) }

        var receiveTimeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &receiveTimeout,
                   socklen_t(MemoryLayout<timeval>.size))
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 2048)
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, data.count < 16_384 {
            let count = recv(clientFD, &buffer, buffer.count, 0)
            if count <= 0 { break }
            data.append(buffer, count: count)
            if let text = String(data: data, encoding: .utf8), text.contains("\r\n\r\n") {
                break
            }
        }
        let response = "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\n"
            + "Content-Length: 30\r\nConnection: close\r\n\r\nPinBar authorization received."
        _ = response.data(using: .utf8)?.withUnsafeBytes { bytes in
            send(clientFD, bytes.baseAddress, bytes.count, 0)
        }

        guard let requestText = String(data: data, encoding: .utf8),
              let requestLine = requestText.components(separatedBy: "\r\n").first else {
            throw MCPError.oauthCallbackInvalid
        }
        let parts = requestLine.split(separator: " ")
        let target = parts.count >= 2 ? String(parts[1]) : ""
        guard parts.count >= 2, parts[0] == "GET", target.hasPrefix("/"),
              let components = URLComponents(string: target), components.host == nil,
              let path = components.path as String?,
              path == MCPOAuthCallback.callbackPath || path == "/",
              let url = components.url(relativeTo: URL(string: redirectURI))?.absoluteURL else {
            throw MCPError.oauthCallbackInvalid
        }
        return url
    }

    func cancel() {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        closed = true
        let fd = listenFD
        listenFD = -1
        lock.unlock()
        if fd >= 0 { Darwin.shutdown(fd, SHUT_RDWR); Darwin.close(fd) }
    }

    deinit { cancel() }
}

/// 元数据发现、动态注册和 token endpoint 协议。
final class MCPOAuthClient {
    let http: MCPHTTPRequesting

    init(http: MCPHTTPRequesting) {
        self.http = http
    }

    func discover(config: MCPServerConfig,
                  resourceMetadataChallenge: String? = nil) throws -> MCPOAuthMetadata {
        let oauth = config.auth.oauth
        if let authorization = oauth.authorizationEndpoint, !authorization.isEmpty,
           let token = oauth.tokenEndpoint, !token.isEmpty {
            return manualMetadata(oauth)
        }

        var resourceMetadata: [String: Any]?
        let resourceURLs = resourceMetadataCandidates(config: config,
                                                       explicit: oauth.resourceMetadataURL,
                                                       challenge: resourceMetadataChallenge)
        for url in resourceURLs {
            if let object = try? getJSON(url), object["authorization_servers"] != nil {
                resourceMetadata = object
                break
            }
        }

        var issuerStrings: [String] = []
        if let servers = resourceMetadata?["authorization_servers"] as? [String] {
            issuerStrings.append(contentsOf: servers)
        }
        if let issuer = oauth.issuer, !issuer.isEmpty { issuerStrings.insert(issuer, at: 0) }

        let explicitMetadataURL = oauth.authorizationServerMetadataURL
        var metadataCandidates: [URL] = []
        if let explicitMetadataURL, let url = try? MCPServerConfig.validatedHTTPMetadataURL(explicitMetadataURL) {
            metadataCandidates.append(url)
        }
        for issuer in issuerStrings {
            metadataCandidates.append(contentsOf: authorizationServerMetadataCandidates(issuer: issuer))
        }

        for url in metadataCandidates {
            if let object = try? getJSON(url),
               let metadata = Optional(MCPOAuthMetadata(dictionary: object)),
               metadata.authorizationEndpoint != nil, metadata.tokenEndpoint != nil {
                return metadata
            }
        }

        let manual = manualMetadata(oauth)
        if manual.authorizationEndpoint != nil && manual.tokenEndpoint != nil {
            return manual
        }
        if !metadataCandidates.isEmpty || resourceMetadata != nil {
            throw MCPError.oauthDiscoveryFailed
        }
        throw MCPError.oauthUnsupported
    }

    private func manualMetadata(_ oauth: MCPOAuthConfiguration) -> MCPOAuthMetadata {
        var dictionary: [String: Any] = [:]
        dictionary["authorization_endpoint"] = oauth.authorizationEndpoint
        dictionary["token_endpoint"] = oauth.tokenEndpoint
        dictionary["registration_endpoint"] = oauth.registrationEndpoint
        dictionary["revocation_endpoint"] = oauth.revocationEndpoint
        dictionary["issuer"] = oauth.issuer
        if let scopes = oauth.scopes, !scopes.isEmpty {
            dictionary["scopes_supported"] = scopes.split(separator: " ").map(String.init)
        }
        return MCPOAuthMetadata(dictionary: dictionary)
    }

    private func resourceMetadataCandidates(config: MCPServerConfig,
                                            explicit: String?,
                                            challenge: String?) -> [URL] {
        var strings: [String] = []
        if let explicit, !explicit.isEmpty { strings.append(explicit) }
        if let challenge, !challenge.isEmpty {
            if let challengeURL = URL(string: challenge), challengeURL.scheme != nil {
                strings.append(challenge)
            } else if let endpoint = try? config.validatedEndpointURL(),
                      let resolved = URL(string: challenge, relativeTo: endpoint)?.absoluteURL {
                strings.append(resolved.absoluteString)
            }
        }
        if let endpoint = try? config.validatedEndpointURL() {
            var origin = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
            let path = origin?.path ?? ""
            origin?.path = "/.well-known/oauth-protected-resource\(path)"
            origin?.queryItems = nil
            if let url = origin?.url { strings.append(url.absoluteString) }
            origin?.path = "/.well-known/oauth-protected-resource"
            if let url = origin?.url { strings.append(url.absoluteString) }
        }
        var seen = Set<String>()
        return strings.compactMap { raw in
            guard seen.insert(raw).inserted,
                  let url = try? MCPServerConfig.validatedHTTPMetadataURL(raw) else { return nil }
            return url
        }
    }

    private func authorizationServerMetadataCandidates(issuer: String) -> [URL] {
        guard let issuerURL = try? MCPServerConfig.validatedHTTPMetadataURL(issuer),
              var components = URLComponents(url: issuerURL, resolvingAgainstBaseURL: false) else {
            return []
        }
        let issuerPath = components.path
        var result: [URL] = []
        let paths = [
            "/.well-known/oauth-authorization-server\(issuerPath == "/" ? "" : issuerPath)",
            "/.well-known/openid-configuration\(issuerPath == "/" ? "" : issuerPath)",
            "\(issuerPath)/.well-known/openid-configuration"
        ]
        for path in paths {
            components.path = path
            if let url = components.url { result.append(url) }
        }
        return result
    }

    private func getJSON(_ url: URL) throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try http.execute(request)
        guard (200...299).contains(response.statusCode) else {
            throw MCPError.http(status: response.statusCode)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MCPError.invalidResponse
        }
        return object
    }

    func registerClient(metadata: MCPOAuthMetadata,
                        redirectURI: String,
                        config: MCPServerConfig) throws -> (clientID: String, clientSecret: String?) {
        guard let endpoint = metadata.registrationEndpoint else { throw MCPError.oauthNoClientID }
        var body: [String: Any] = [
            "client_name": "PinBar",
            "redirect_uris": [redirectURI],
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": "none"
        ]
        if let scopes = config.auth.oauth.scopes, !scopes.isEmpty {
            body["scope"] = scopes
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try http.execute(request)
        guard (200...299).contains(response.statusCode) else {
            throw MCPError.oauthRegistrationFailed
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let clientID = object["client_id"] as? String, !clientID.isEmpty else {
            throw MCPError.oauthRegistrationFailed
        }
        return (clientID, object["client_secret"] as? String)
    }

    func buildAuthorizationRequest(config: MCPServerConfig,
                                   metadata: MCPOAuthMetadata,
                                   clientID: String,
                                   redirectURI: String,
                                   state: String,
                                   verifier: String) throws -> MCPOAuthAuthorizationRequest {
        guard let endpoint = metadata.authorizationEndpoint,
              metadata.supportsPKCES256 else {
            throw MCPError.oauthUnsupported
        }
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw MCPError.invalidURL
        }
        var items = components.queryItems ?? []
        items.append(contentsOf: [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: MCPOAuthPKCE.codeChallenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ])
        let scopes = config.auth.oauth.scopes?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !scopes.isEmpty {
            items.append(URLQueryItem(name: "scope", value: scopes))
        } else if !metadata.scopes.isEmpty {
            items.append(URLQueryItem(name: "scope", value: metadata.scopes.joined(separator: " ")))
        }
        components.queryItems = items
        guard let url = components.url else { throw MCPError.invalidURL }
        return MCPOAuthAuthorizationRequest(url: url,
                                            state: state,
                                            codeVerifier: verifier,
                                            redirectURI: redirectURI)
    }

    func exchangeCode(_ code: String,
                      request: MCPOAuthAuthorizationRequest,
                      config: MCPServerConfig,
                      metadata: MCPOAuthMetadata,
                      clientID: String,
                      clientSecret: String?) throws -> MCPOAuthTokenSet {
        guard let endpoint = metadata.tokenEndpoint else { throw MCPError.oauthUnsupported }
        var fields: [String: String] = [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": request.redirectURI,
            "client_id": clientID,
            "code_verifier": request.codeVerifier
        ]
        if let clientSecret, !clientSecret.isEmpty { fields["client_secret"] = clientSecret }
        return try tokenRequest(endpoint: endpoint, fields: fields, refresh: false)
    }

    func refreshToken(_ refreshToken: String,
                      config: MCPServerConfig,
                      metadata: MCPOAuthMetadata?,
                      clientID: String,
                      clientSecret: String?) throws -> MCPOAuthTokenSet {
        let endpoint = metadata?.tokenEndpoint
            ?? config.auth.oauth.tokenEndpoint.flatMap { try? MCPServerConfig.validatedHTTPMetadataURL($0) }
        guard let endpoint else { throw MCPError.oauthRefreshFailed }
        var fields: [String: String] = [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": clientID
        ]
        if let clientSecret, !clientSecret.isEmpty { fields["client_secret"] = clientSecret }
        if let scopes = config.auth.oauth.scopes, !scopes.isEmpty { fields["scope"] = scopes }
        return try tokenRequest(endpoint: endpoint, fields: fields, refresh: true)
    }

    private func tokenRequest(endpoint: URL,
                              fields: [String: String],
                              refresh: Bool) throws -> MCPOAuthTokenSet {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = formEncoded(fields).data(using: .utf8)
        let (data, response) = try http.execute(request)
        guard (200...299).contains(response.statusCode) else {
            if refresh {
                if response.statusCode == 400 || response.statusCode == 401 || response.statusCode == 403 {
                    throw MCPError.oauthRefreshFailed
                }
                throw MCPError.http(status: response.statusCode)
            }
            throw MCPError.oauthTokenExchangeFailed(status: response.statusCode)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = object["access_token"] as? String, !accessToken.isEmpty else {
            throw refresh ? MCPError.oauthRefreshFailed : MCPError.oauthTokenExchangeFailed(status: response.statusCode)
        }
        let expiresIn = (object["expires_in"] as? NSNumber)?.doubleValue
            ?? (object["expires_in"] as? String).flatMap(Double.init)
        let expiresAt = expiresIn.map { Date().addingTimeInterval(max(0, $0)) }
        return MCPOAuthTokenSet(
            accessToken: accessToken,
            refreshToken: object["refresh_token"] as? String,
            tokenType: object["token_type"] as? String ?? "Bearer",
            expiresAt: expiresAt,
            scope: object["scope"] as? String
        )
    }

    private func formEncoded(_ fields: [String: String]) -> String {
        fields
            .sorted { $0.key < $1.key }
            .map { key, value in
                "\(Self.formEncode(key))=\(Self.formEncode(value))"
            }
            .joined(separator: "&")
    }

    private static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
}

/// 负责 access token 读取、主动刷新、401 后强制刷新与并发去重。
final class MCPOAuthTokenStore {
    private let credentials: MCPAuthCredentialStore
    private let client: MCPOAuthClient
    private let lock = NSLock()
    private var refreshWaiters: [UUID: DispatchGroup] = [:]

    init(credentials: MCPAuthCredentialStore, client: MCPOAuthClient) {
        self.credentials = credentials
        self.client = client
    }

    func accessToken(for config: MCPServerConfig, forceRefresh: Bool = false) throws -> String {
        guard config.auth.mode == .oauth else { throw MCPError.oauthUnsupported }
        if !forceRefresh,
           let tokens = try credentials.oauthTokens(for: config.id),
           !tokens.accessToken.isEmpty {
            if !tokens.isExpired { return tokens.accessToken }
            if tokens.refreshToken == nil { throw MCPError.oauthReauthorizationRequired }
        }

        let group: DispatchGroup
        let isRefreshing: Bool
        lock.lock()
        if let existing = refreshWaiters[config.id] {
            group = existing
            isRefreshing = false
        } else {
            let created = DispatchGroup()
            created.enter()
            refreshWaiters[config.id] = created
            group = created
            isRefreshing = true
        }
        lock.unlock()

        if !isRefreshing {
            group.wait()
            if let tokens = try credentials.oauthTokens(for: config.id), !tokens.isExpired {
                return tokens.accessToken
            }
            throw MCPError.oauthReauthorizationRequired
        }

        defer {
            lock.lock()
            refreshWaiters.removeValue(forKey: config.id)
            lock.unlock()
            group.leave()
        }

        let existing = try credentials.oauthTokens(for: config.id)
        guard let refreshToken = existing?.refreshToken, !refreshToken.isEmpty else {
            throw MCPError.oauthReauthorizationRequired
        }
        let clientID = config.auth.oauth.clientID ?? ""
        guard !clientID.isEmpty else { throw MCPError.oauthReauthorizationRequired }
        let clientSecret = try credentials.oauthClientSecret(for: config.id)
        let metadata: MCPOAuthMetadata?
        if let tokenEndpoint = config.auth.oauth.tokenEndpoint,
           let tokenURL = try? MCPServerConfig.validatedHTTPMetadataURL(tokenEndpoint) {
            metadata = MCPOAuthMetadata(dictionary: ["token_endpoint": tokenURL.absoluteString])
        } else {
            metadata = try? client.discover(config: config)
        }
        do {
            var refreshed = try client.refreshToken(refreshToken,
                                                    config: config,
                                                    metadata: metadata,
                                                    clientID: clientID,
                                                    clientSecret: clientSecret)
            if refreshed.refreshToken == nil { refreshed.refreshToken = refreshToken }
            // 刷新响应未给 expires_in 时视为未知有效期，不能沿用已经过期的旧时间。
            try credentials.saveOAuthTokens(refreshed, for: config.id)
            return refreshed.accessToken
        } catch let error as MCPError {
            if error == .oauthRefreshFailed {
                try? credentials.deleteOAuthTokens(for: config.id)
                throw MCPError.oauthReauthorizationRequired
            }
            throw error
        }
    }
}

/// 传输层与设置页共用的认证门面。
final class MCPAuthenticator {
    let credentials: MCPAuthCredentialStore
    let oauthClient: MCPOAuthClient
    let tokens: MCPOAuthTokenStore
    private let challengeLock = NSLock()
    private var resourceMetadataChallenges: [UUID: String] = [:]

    init(keychain: MCPSecretStoring = MCPKeychainStore(),
         http: MCPHTTPRequesting? = nil) {
        let credentials = MCPAuthCredentialStore(keychain: keychain)
        let client = MCPOAuthClient(http: http ?? MCPHTTPClient())
        self.credentials = credentials
        self.oauthClient = client
        self.tokens = MCPOAuthTokenStore(credentials: credentials, client: client)
    }

    func headers(for config: MCPServerConfig) throws -> [String: String] {
        var result = config.auth.headers
        for name in config.auth.secretHeaderNames {
            guard let value = try credentials.headerValue(name: name, serverID: config.id),
                  !value.isEmpty else {
                throw MCPError.missingCredential
            }
            result[name] = value
        }
        switch config.auth.mode {
        case .none, .customHeaders:
            break
        case .bearer:
            guard let token = try credentials.bearerToken(for: config.id), !token.isEmpty else {
                throw MCPError.missingCredential
            }
            result["Authorization"] = "Bearer \(token)"
        case .oauth:
            let token = try tokens.accessToken(for: config)
            result["Authorization"] = "Bearer \(token)"
        }
        return result
    }

    /// 401 时尝试一次强制刷新；没有 refresh token 或刷新失败时要求重新授权。
    func refreshAfterUnauthorized(config: MCPServerConfig) throws -> Bool {
        guard config.auth.mode == .oauth else { return false }
        _ = try tokens.accessToken(for: config, forceRefresh: true)
        return true
    }

    func recordResourceMetadataChallenge(_ challenge: String?, for id: UUID) {
        challengeLock.lock()
        if let challenge, !challenge.isEmpty {
            resourceMetadataChallenges[id] = challenge
        } else {
            resourceMetadataChallenges.removeValue(forKey: id)
        }
        challengeLock.unlock()
    }

    func resourceMetadataChallenge(for id: UUID) -> String? {
        challengeLock.lock()
        defer { challengeLock.unlock() }
        return resourceMetadataChallenges[id]
    }

    func authorize(config: MCPServerConfig,
                   openURL: (URL) -> Void,
                   onConfigurationUpdate: ((MCPOAuthConfiguration) throws -> Void)? = nil) throws -> MCPOAuthConfiguration {
        var updated = config.auth.oauth
        let challenge = resourceMetadataChallenge(for: config.id)
            ?? config.auth.oauth.resourceMetadataURL
        let metadata = try oauthClient.discover(config: config,
                                                resourceMetadataChallenge: challenge)
        if let authorization = metadata.authorizationEndpoint {
            updated.authorizationEndpoint = authorization.absoluteString
        }
        if let token = metadata.tokenEndpoint {
            updated.tokenEndpoint = token.absoluteString
        }
        if let registration = metadata.registrationEndpoint {
            updated.registrationEndpoint = registration.absoluteString
        }
        if let revocation = metadata.revocationEndpoint {
            updated.revocationEndpoint = revocation.absoluteString
        }
        if let issuer = metadata.issuer {
            updated.issuer = issuer.absoluteString
        }
        try onConfigurationUpdate?(updated)

        let loopback = try MCPLoopbackCallbackServer(preferredPort: updated.redirectPort)
        defer { loopback.cancel() }

        var clientID = updated.clientID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if clientID.isEmpty {
            guard updated.allowsDynamicRegistration else { throw MCPError.oauthNoClientID }
            let registered = try oauthClient.registerClient(metadata: metadata,
                                                            redirectURI: loopback.redirectURI,
                                                            config: config)
            clientID = registered.clientID
            updated.clientID = clientID
            if let secret = registered.clientSecret {
                try credentials.setOAuthClientSecret(secret, for: config.id)
            }
            // 即使后续用户拒绝/回调失败，也保留 client 注册结果，避免重复注册。
            try onConfigurationUpdate?(updated)
        }

        let state = try MCPOAuthPKCE.makeState()
        let verifier = try MCPOAuthPKCE.makeVerifier()
        let request = try oauthClient.buildAuthorizationRequest(config: config,
                                                                metadata: metadata,
                                                                clientID: clientID,
                                                                redirectURI: loopback.redirectURI,
                                                                state: state,
                                                                verifier: verifier)
        openURL(request.url)
        let callbackURL = try loopback.waitForCallback()
        let code = try MCPOAuthCallback.parse(callbackURL, expectedState: state)
        let clientSecret = try credentials.oauthClientSecret(for: config.id)
        let tokenSet = try oauthClient.exchangeCode(code,
                                                    request: request,
                                                    config: config,
                                                    metadata: metadata,
                                                    clientID: clientID,
                                                    clientSecret: clientSecret)
        try credentials.saveOAuthTokens(tokenSet, for: config.id)
        return updated
    }

    /// 尽力通知授权服务器撤销，然后始终删除本地 token。
    func clearAuthorization(config: MCPServerConfig) throws {
        var revocationError: Error?
        let tokens = try? credentials.oauthTokens(for: config.id)
        let revocation = config.auth.oauth.revocationEndpoint
            .flatMap { try? MCPServerConfig.validatedHTTPMetadataURL($0) }
        var revocationFailed = false
        if let tokens, let revocation {
            var revocationTokens: [(String, String)] = []
            if let refresh = tokens.refreshToken, !refresh.isEmpty {
                revocationTokens.append((refresh, "refresh_token"))
            }
            if !tokens.accessToken.isEmpty {
                revocationTokens.append((tokens.accessToken, "access_token"))
            }
            for (token, hint) in revocationTokens {
                var request = URLRequest(url: revocation)
                request.httpMethod = "POST"
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                let fields = ["token": token, "token_type_hint": hint]
                request.httpBody = fields
                    .sorted { $0.key < $1.key }
                    .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")" }
                    .joined(separator: "&")
                    .data(using: .utf8)
                if let (_, response) = try? oauthClient.http.execute(request),
                   !(200...299).contains(response.statusCode) {
                    revocationFailed = true
                }
            }
        }
        do { try credentials.deleteOAuthTokens(for: config.id) }
        catch { revocationError = error }
        if revocationFailed, revocationError == nil { revocationError = MCPError.oauthRevocationFailed }
        if let revocationError { throw revocationError }
    }
}
