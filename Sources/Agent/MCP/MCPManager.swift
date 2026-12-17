import Foundation

/// 仅枚举当前已有连接的服务器，不触发配置加载或自动连接。
struct MCPConnectedServer: Equatable {
    var serverID: UUID
    var name: String
}

struct MCPResourceListing: Equatable {
    var server: MCPConnectedServer
    var resources: [MCPResource]
}

struct MCPPromptListing: Equatable {
    var server: MCPConnectedServer
    var prompts: [MCPPrompt]
}

struct MCPResourceReadResponse: Equatable {
    var server: MCPConnectedServer
    var result: MCPResourceReadResult
}

struct MCPPromptGetResponse: Equatable {
    var server: MCPConnectedServer
    var result: MCPPromptGetResult
}

/// MCPManager：MCP 功能在 PinBar 主流程中的唯一接入点。
///
/// ## 主流程接入说明
///
/// 1. 生命周期：AppDelegate 持有 `MCPManager.shared`；`applicationWillTerminate` 调用
///    `disconnectAll()` 清理 stdio 子进程与 HTTP 会话（不做清理会留下孤儿进程）。
/// 2. 设置界面（MCP 服务器列表）：
///    - 读取：`loadServers()`（首次从磁盘 mcp.json 加载进缓存；`reload()` 强制重读并清理已删除的连接）
///    - 保存：`save(_:)`（校验 + 持久化 + 自动断开被删除/禁用/修改过的连接）
///    - 启用开关：`enable(id:)` / `disable(id:)`（保存配置并连接/断开）
///    - 连接测试与工具列表：`connect(id:)`（握手 + 拉取工具）、`refreshTools(id:)`（未连接会先连接）
///    - 批量启动：`connectEnabledServers()`（逐个连接，返回失败映射，静默失败项由 UI 呈现）
/// 3. AI 对话工具流（ChatService / AIRequest.tools）：
///    - 组装请求：`allToolDefinitions() -> [AIToolDefinition]`，只包含「已连接且启用」的服务器；
///      未连接的服务器不会阻塞对话，由设置页负责提前 connect/enable。
///    - 执行调用：`executeTool(name:argumentsJSON:)`，`name` 必须来自 allToolDefinitions
///      返回的暴露名（`前缀_工具名`），argumentsJSON 必须是 JSON object 文本。
///    - 工具级错误（isError）映射为 `MCPError.toolCallFailed(server:tool:)`。
/// 4. 线程约定：所有方法都做阻塞 IO（子进程/网络/文件），不要在主线程直接调用
///    connect/refreshTools/executeTool/disconnect（stdio close 最长等待 ~1.5s）。
/// 5. 范围约束：resources/prompts 仅提供只读 list/read/get 入口；不做 sampling、
///    反向请求或 resource templates；不支持 secret 环境变量（配置层已拒绝）。
///    错误一律为 MCPError，不携带服务器响应正文、stderr 或 URL 凭证。
final class MCPManager {
    static let shared = MCPManager()

    typealias ClientFactory = (MCPServerConfig) throws -> MCPClient

    private let store: MCPConfigStore
    private let clientFactory: ClientFactory
    let authenticator: MCPAuthenticator

    private let lock = NSLock()
    private var loaded = false
    private var servers: [MCPServerConfig] = []
    private var connections: [UUID: MCPManagerConnection] = [:]
    private var cachedDefinitions: [AIToolDefinition] = []
    private var toolDirectory: [String: MCPToolCatalog.ToolReference] = [:]
    private var isTerminating = false

    /// `clientFactory` 仅供测试注入伪客户端；生产路径用默认工厂按配置创建 stdio/HTTP 传输。
    init(store: MCPConfigStore = MCPConfigStore(),
         clientFactory: ClientFactory? = nil,
         authenticator: MCPAuthenticator = MCPAuthenticator()) {
        self.store = store
        self.authenticator = authenticator
        if let clientFactory {
            self.clientFactory = clientFactory
        } else {
            self.clientFactory = { config in
                let transport: MCPTransporting
                switch config.transport {
                case .stdio:
                    transport = MCPStdioTransport(config: config, authenticator: authenticator)
                case .streamableHTTP:
                    transport = MCPStreamableHTTPTransport(
                        endpoint: try config.validatedEndpointURL(),
                        config: config,
                        authenticator: authenticator
                    )
                }
                return MCPClient(serverLabel: config.name, transport: transport)
            }
        }
    }

    // MARK: - 配置

    /// 读取全部服务器配置（首次调用时从磁盘加载）。
    @discardableResult
    func loadServers() throws -> [MCPServerConfig] {
        try ensureLoaded()
        lock.lock()
        defer { lock.unlock() }
        return servers
    }

    /// 已缓存的配置列表（不触发磁盘读取；未加载时返回空）。
    func cachedServers() -> [MCPServerConfig] {
        lock.lock()
        defer { lock.unlock() }
        return servers
    }

    /// 启用的服务器配置。
    @discardableResult
    func enabledServers() throws -> [MCPServerConfig] {
        try loadServers().filter { $0.enabled }
    }

    /// 强制从磁盘重读配置，并断开已被删除的服务器连接。
    @discardableResult
    func reload() throws -> [MCPServerConfig] {
        let list = try store.load()
        lock.lock()
        servers = list
        loaded = true
        let connectedIDs = Array(connections.keys)
        lock.unlock()
        for id in connectedIDs where !list.contains(where: { $0.id == id }) {
            disconnect(id: id)
        }
        return list
    }

    /// 校验并持久化配置；随后断开被删除、禁用或修改过的服务器连接（等待显式重连）。
    func save(_ updated: [MCPServerConfig]) throws {
        lock.lock()
        let previous = servers
        lock.unlock()
        try store.save(updated)
        // 配置已原子落盘；Keychain 清理失败不能让 UI 误以为整个保存失败或保留旧连接。
        try? reconcileRemovedSecrets(previous: previous, updated: updated)
        lock.lock()
        servers = updated
        loaded = true
        let snapshot = connections
        lock.unlock()
        for (id, connection) in snapshot {
            guard let config = updated.first(where: { $0.id == id }),
                  config.enabled,
                  config == connection.config else {
                disconnect(id: id)
                continue
            }
        }
    }


    // MARK: - 鉴权与 OAuth

    /// 保存/替换 Bearer；nil 或空字符串删除。配置本身不包含该值。
    func setBearerToken(_ token: String?, for id: UUID) throws {
        try authenticator.credentials.setBearerToken(token, for: id)
    }

    func bearerTokenExists(for id: UUID) throws -> Bool {
        if let token = try authenticator.credentials.bearerToken(for: id), !token.isEmpty {
            return true
        }
        return false
    }

    func setCustomHeaderSecret(_ value: String?, name: String, serverID: UUID) throws {
        try authenticator.credentials.setHeaderValue(value, name: name, serverID: serverID)
    }

    func customHeaderSecretExists(name: String, serverID: UUID) throws -> Bool {
        guard let value = try authenticator.credentials.headerValue(name: name, serverID: serverID) else {
            return false
        }
        return !value.isEmpty
    }

    func hasOAuthTokens(for id: UUID) throws -> Bool {
        guard let tokens = try authenticator.credentials.oauthTokens(for: id) else { return false }
        return !tokens.accessToken.isEmpty
    }

    /// 执行授权码流程。必须在后台队列调用；openURL 负责回到主线程打开浏览器。
    @discardableResult
    func authorizeOAuth(id: UUID, openURL: (URL) -> Void) throws -> MCPServerConfig {
        try loadServers()
        lock.lock()
        guard let config = servers.first(where: { $0.id == id }) else {
            lock.unlock()
            throw MCPError.serverNotFound
        }
        lock.unlock()
        guard config.transport == .streamableHTTP, config.auth.mode == .oauth else {
            throw MCPError.oauthUnsupported
        }
        var updated = config
        func persistProgress(_ oauth: MCPOAuthConfiguration) throws {
            var list = try loadServers()
            guard let index = list.firstIndex(where: { $0.id == id }) else {
                throw MCPError.serverNotFound
            }
            list[index].auth.oauth = oauth
            try save(list)
            updated = list[index]
        }
        let oauth = try authenticator.authorize(config: config, openURL: openURL,
                                               onConfigurationUpdate: persistProgress)
        updated.auth.oauth = oauth

        var list = try loadServers()
        guard let index = list.firstIndex(where: { $0.id == id }) else {
            throw MCPError.serverNotFound
        }
        list[index] = updated
        try save(list)
        return updated
    }

    /// 撤销/清除 OAuth 授权及该 server 的全部本地 MCP secret，并断开当前连接。
    func clearAuthorization(id: UUID) throws {
        try loadServers()
        lock.lock()
        guard let config = servers.first(where: { $0.id == id }) else {
            lock.unlock()
            throw MCPError.serverNotFound
        }
        lock.unlock()
        disconnect(id: id)
        var firstError: Error?
        if config.auth.mode == .oauth {
            do { try authenticator.clearAuthorization(config: config) }
            catch { firstError = error }
        }
        do { try authenticator.credentials.clear(server: config) }
        catch { if firstError == nil { firstError = error } }
        if let firstError { throw firstError }
    }

    private func reconcileRemovedSecrets(previous: [MCPServerConfig],
                                         updated: [MCPServerConfig]) throws {
        var firstError: Error?
        for old in previous {
            guard let new = updated.first(where: { $0.id == old.id }) else {
                do { try authenticator.credentials.clear(server: old) }
                catch { if firstError == nil { firstError = error } }
                continue
            }
            for key in old.secretEnvironmentKeys where !new.secretEnvironmentKeys.contains(key) {
                do {
                    try authenticator.credentials.setEnvironmentValue(nil, key: key, serverID: old.id)
                } catch { if firstError == nil { firstError = error } }
            }
            for name in old.auth.secretHeaderNames
            where !new.auth.secretHeaderNames.contains(where: { $0.lowercased() == name.lowercased() }) {
                do {
                    try authenticator.credentials.setHeaderValue(nil, name: name, serverID: old.id)
                } catch { if firstError == nil { firstError = error } }
            }
        }
        if let firstError { throw firstError }
    }

    // MARK: - 连接管理

    /// 连接指定服务器并拉取工具列表；已有连接会被先断开再重建。
    func connect(id: UUID) throws {
        try loadServers()
        lock.lock()
        let config = servers.first(where: { $0.id == id })
        lock.unlock()
        guard let config else { throw MCPError.serverNotFound }

        disconnect(id: id)
        let client = try clientFactory(config)
        do {
            try client.connect()
            let tools = try client.listTools()
            let connection = MCPManagerConnection(config: config, client: client, tools: tools)
            lock.lock()
            guard !isTerminating else {
                lock.unlock()
                client.close()
                return
            }
            connections[id] = connection
            lock.unlock()
        } catch {
            client.close()
            throw error
        }
        rebuildToolDirectory()
    }

    /// 断开并清理指定服务器的连接（幂等）。
    func disconnect(id: UUID) {
        lock.lock()
        let connection = connections.removeValue(forKey: id)
        lock.unlock()
        connection?.client.close()
        rebuildToolDirectory()
    }

    /// 断开全部连接：App 退出（termination gate）时调用。
    /// 各传输在独立后台队列并行关闭，避免多个顽固 helper 的 1.5s 上限串行累加。
    func disconnectAll() {
        lock.lock()
        let current = connections
        connections.removeAll()
        isTerminating = true
        lock.unlock()
        let group = DispatchGroup()
        for (_, connection) in current {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                connection.client.close()
                group.leave()
            }
        }
        group.wait()
        rebuildToolDirectory()
    }

    /// 启用开关：保存配置并立即连接。
    func enable(id: UUID) throws {
        try setEnabled(true, id: id)
    }

    /// 禁用开关：保存配置并断开连接。
    func disable(id: UUID) throws {
        try setEnabled(false, id: id)
    }

    func isConnected(id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return connections[id] != nil
    }

    /// 逐个连接所有启用中的服务器（App 启动/设置保存后的批量入口）。
    /// 返回失败的服务器 id → 错误映射；成功项不出现。
    @discardableResult
    func connectEnabledServers() -> [UUID: MCPError] {
        guard let list = try? loadServers() else { return [:] }
        var failures: [UUID: MCPError] = [:]
        for config in list where config.enabled {
            do {
                try connect(id: config.id)
            } catch {
                failures[config.id] = (error as? MCPError) ?? .invalidResponse
            }
        }
        return failures
    }

    // MARK: - 工具

    /// 刷新指定服务器的工具列表；未连接时先建立连接。
    @discardableResult
    func refreshTools(id: UUID) throws -> [MCPTool] {
        try loadServers()
        lock.lock()
        let isConnected = connections[id] != nil
        lock.unlock()
        if !isConnected {
            try connect(id: id)
        }
        lock.lock()
        let connection = connections[id]
        lock.unlock()
        guard let connection else { throw MCPError.serverNotFound }

        let tools = try connection.client.listTools()
        lock.lock()
        connection.tools = tools
        lock.unlock()
        rebuildToolDirectory()
        return tools
    }

    /// 汇总所有「已连接且启用」服务器的工具为 AIToolDefinition（对话请求的 tools 字段）。
    func allToolDefinitions() throws -> [AIToolDefinition] {
        try loadServers()
        rebuildToolDirectory()
        lock.lock()
        defer { lock.unlock() }
        return cachedDefinitions
    }

    /// 执行工具：暴露名反查服务器与原始工具名 → tools/call → 提取文本。
    /// 工具级错误（isError=true）抛 MCPError.toolCallFailed(server:tool:)。
    func serverName(forExposedTool exposedName: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return toolDirectory[exposedName]?.serverName
    }

    func executeTool(exposedName: String, argumentsJSON: String) throws -> String {
        try loadServers()
        lock.lock()
        let reference = toolDirectory[exposedName]
        let connection = reference.flatMap { connections[$0.serverID] }
        lock.unlock()
        guard let reference, let connection else {
            throw MCPError.toolNotFound(exposedName)
        }

        let result = try connection.client.callTool(reference.toolName, argumentsJSON: argumentsJSON)
        guard !result.isError else {
            throw MCPError.toolCallFailed(server: reference.serverName, tool: reference.toolName)
        }
        return result.text
    }

    // MARK: - Resources / Prompts（仅已连接服务器，不自动连接）

    /// 当前连接快照；按名称和 UUID 稳定排序，供调用方显式选择 server_id。
    func connectedServers() -> [MCPConnectedServer] {
        lock.lock()
        let connections = Array(self.connections.values)
        lock.unlock()
        return connections.map {
            MCPConnectedServer(serverID: $0.config.id, name: $0.config.name)
        }.sorted { lhs, rhs in
            let left = lhs.name.lowercased()
            let right = rhs.name.lowercased()
            return left == right
                ? lhs.serverID.uuidString < rhs.serverID.uuidString
                : left < right
        }
    }

    /// serverID=nil 时枚举全部当前连接服务器。任一服务器请求失败都会抛出安全错误；
    /// Agent 的跨服务器列表入口会逐台隔离失败，避免不支持该能力的服务器遮蔽其他结果。
    func listResources(serverID: UUID? = nil) throws -> [MCPResourceListing] {
        if let serverID {
            let connection = try connectedConnection(for: serverID)
            let server = MCPConnectedServer(serverID: serverID, name: connection.config.name)
            return [MCPResourceListing(server: server,
                                       resources: try connection.client.listResources())]
        }
        return try connectedServers().map { server in
            let connection = try connectedConnection(for: server.serverID)
            return MCPResourceListing(server: server,
                                      resources: try connection.client.listResources())
        }
    }

    func readResource(serverID: UUID, uri: String) throws -> MCPResourceReadResponse {
        try MCPContentInput.requireNonEmpty(uri)
        let connection = try connectedConnection(for: serverID)
        let result = try connection.client.readResource(uri: uri)
        return MCPResourceReadResponse(
            server: MCPConnectedServer(serverID: serverID, name: connection.config.name),
            result: result
        )
    }

    func listPrompts(serverID: UUID? = nil) throws -> [MCPPromptListing] {
        if let serverID {
            let connection = try connectedConnection(for: serverID)
            let server = MCPConnectedServer(serverID: serverID, name: connection.config.name)
            return [MCPPromptListing(server: server,
                                     prompts: try connection.client.listPrompts())]
        }
        return try connectedServers().map { server in
            let connection = try connectedConnection(for: server.serverID)
            return MCPPromptListing(server: server,
                                    prompts: try connection.client.listPrompts())
        }
    }

    func getPrompt(serverID: UUID, name: String, argumentsJSON: String = "") throws -> MCPPromptGetResponse {
        try MCPContentInput.requireNonEmpty(name)
        let arguments = try MCPArguments.object(from: argumentsJSON)
        // 序列化回 JSON object，确保非法参数在发起网络请求前失败；字典本身不离开本进程。
        let normalizedArguments = try String(
            data: JSONSerialization.data(withJSONObject: arguments),
            encoding: .utf8
        ) ?? "{}"
        let connection = try connectedConnection(for: serverID)
        let result = try connection.client.getPrompt(name: name,
                                                     argumentsJSON: normalizedArguments)
        return MCPPromptGetResponse(
            server: MCPConnectedServer(serverID: serverID, name: connection.config.name),
            result: result
        )
    }

    private func connectedConnection(for serverID: UUID) throws -> MCPManagerConnection {
        lock.lock()
        let connection = connections[serverID]
        lock.unlock()
        guard let connection else { throw MCPError.serverNotFound }
        return connection
    }

    // MARK: - 私有

    private func ensureLoaded() throws {
        lock.lock()
        if loaded {
            lock.unlock()
            return
        }
        lock.unlock()
        let list = try store.load()
        lock.lock()
        if !loaded {
            servers = list
            loaded = true
        }
        lock.unlock()
    }

    private func setEnabled(_ enabled: Bool, id: UUID) throws {
        try loadServers()
        lock.lock()
        var updated = servers
        lock.unlock()
        guard let index = updated.firstIndex(where: { $0.id == id }) else {
            throw MCPError.serverNotFound
        }
        updated[index].enabled = enabled
        try save(updated)
        if enabled {
            try connect(id: id)
        } else {
            disconnect(id: id)
        }
    }

    private func rebuildToolDirectory() {
        lock.lock()
        let snapshot = connections.map { ($0.key, $0.value.config, $0.value.tools) }
        lock.unlock()

        var configs: [MCPServerConfig] = []
        var toolsByServerID: [UUID: [MCPTool]] = [:]
        for (id, config, tools) in snapshot {
            configs.append(config)
            toolsByServerID[id] = tools
        }
        let (definitions, directory) = MCPToolCatalog.buildCatalog(servers: configs,
                                                                   toolsByServerID: toolsByServerID)
        lock.lock()
        cachedDefinitions = definitions
        toolDirectory = directory
        lock.unlock()
    }
}

/// 一个已建立连接的服务器会话：配置快照 + 客户端 + 最近一次工具列表。
private final class MCPManagerConnection {
    let config: MCPServerConfig
    let client: MCPClient
    var tools: [MCPTool]

    init(config: MCPServerConfig, client: MCPClient, tools: [MCPTool]) {
        self.config = config
        self.client = client
        self.tools = tools
    }
}
