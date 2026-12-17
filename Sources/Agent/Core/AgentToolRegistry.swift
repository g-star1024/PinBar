import Foundation

/// Agent 工具注册表。
///
/// - 内置工具（list_directory / read_file / write_file / run_command）通过
///   `registerBuiltin` 注册，同名冲突直接失败，绝不静默覆盖；
/// - MCP / Skills 等外部工具通过 `registerExternal` 接入：名称冲突时自动改名为
///   `prefix__name`（仍冲突则追加序号），并返回实际使用的名称。
final class AgentToolRegistry {
    private let lock = NSLock()
    private var orderedTools: [AgentToolExecuting] = []
    private var toolsByName: [String: AgentToolExecuting] = [:]

    var definitions: [AIToolDefinition] {
        lock.lock()
        defer { lock.unlock() }
        return orderedTools.map { $0.definition }
    }

    var toolNames: [String] {
        lock.lock()
        defer { lock.unlock() }
        return orderedTools.map { $0.definition.name }
    }

    func tool(named name: String) -> AgentToolExecuting? {
        lock.lock()
        defer { lock.unlock() }
        return toolsByName[name]
    }

    /// 注册内置工具；同名冲突抛出错误。
    func registerBuiltin(_ tool: AgentToolExecuting) throws {
        lock.lock()
        defer { lock.unlock() }
        let name = tool.definition.name
        guard toolsByName[name] == nil else {
            throw AgentToolError.duplicateToolName(name)
        }
        toolsByName[name] = tool
        orderedTools.append(tool)
    }

    /// 注册外部工具（MCP/Skills 等）。`makeTool` 会拿到一个保证不冲突的名称，
    /// 工具必须用该名称构造 definition。返回实际注册的名称。
    @discardableResult
    func registerExternal(preferredPrefix: String,
                          baseName: String,
                          makeTool: (String) -> AgentToolExecuting) throws -> String {
        let suggested = suggestedExternalName(baseName: baseName, prefix: preferredPrefix)
        let tool = makeTool(suggested)
        try registerExternal(tool)
        return suggested
    }

    /// 注册外部工具的底层入口；工具名称必须与 suggestedExternalName 的规则一致，
    /// 否则同名冲突会直接失败。
    func registerExternal(_ tool: AgentToolExecuting) throws {
        try registerBuiltin(tool)
    }

    /// 为外部工具推荐无冲突名称：优先原名，冲突时 `prefix__name`，仍冲突则 `prefix__name_N`。
    func suggestedExternalName(baseName: String, prefix: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        let sanitizedPrefix = Self.sanitizePrefix(prefix)
        if toolsByName[baseName] == nil {
            return baseName
        }
        var candidate = "\(sanitizedPrefix)__\(baseName)"
        var counter = 2
        while toolsByName[candidate] != nil {
            candidate = "\(sanitizedPrefix)__\(baseName)_\(counter)"
            counter += 1
        }
        return candidate
    }

    /// 前缀只保留字母/数字/下划线/连字符，防止工具名出现奇怪字符。
    static func sanitizePrefix(_ prefix: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        let scalars = prefix.unicodeScalars.filter { allowed.contains($0) }
        let sanitized = String(String.UnicodeScalarView(scalars))
        return sanitized.isEmpty ? "ext" : sanitized
    }

    /// 内置工具集合（使用默认 60s 命令超时）。
    static func builtinTools(
        policy: AgentPathPolicy,
        commandExecutionMode: AgentCommandExecutionMode = .compatible,
        sandboxExecutablePath: String = AgentCommandSandbox.defaultExecutablePath
    ) -> [AgentToolExecuting] {
        [
            AgentListDirectoryTool(policy: policy),
            AgentReadFileTool(policy: policy),
            AgentWriteFileTool(policy: policy),
            AgentRunCommandTool(policy: policy,
                                executionMode: commandExecutionMode,
                                sandboxExecutablePath: sandboxExecutablePath)
        ]
    }

    /// 创建已注册全部内置工具的注册表。
    static func withBuiltins(policy: AgentPathPolicy,
                             browser: Bool = true,
                             commandExecutionMode: AgentCommandExecutionMode = .compatible,
                             sandboxExecutablePath: String = AgentCommandSandbox.defaultExecutablePath) throws -> AgentToolRegistry {
        let registry = AgentToolRegistry()
        for tool in builtinTools(policy: policy,
                                 commandExecutionMode: commandExecutionMode,
                                 sandboxExecutablePath: sandboxExecutablePath) {
            try registry.registerBuiltin(tool)
        }
        try registry.registerBuiltin(KnowledgeSearchTool(policy: policy))
        try registry.registerBuiltin(MemoryListTool(policy: policy))
        try registry.registerBuiltin(MemoryAddTool(policy: policy))
        if browser {
            try registry.registerBuiltin(BrowserReadTool(policy: policy, name: "browser_list_tabs"))
            try registry.registerBuiltin(BrowserReadTool(policy: policy, name: "browser_read_page"))
            try registry.registerBuiltin(BrowserSnapshotTool(policy: policy))
            try registry.registerBuiltin(BrowserActionTool(policy: policy))
        }
        return registry
    }
}
