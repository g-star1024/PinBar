import Cocoa

// MARK: - Agent 工具注册 / 发送 / 停止 / 工作目录

extension AIAssistantWindowController {

    /// 把 MCP 工具与 Skills 工具注册进 registry。
    ///
    /// - MCP：`allToolDefinitions()`（已连接且启用的 server），执行闭包按原始暴露名反查
    ///   MCPManager；与内置/技能工具重名时由 `registerExternal` 自动改名，改名后定义与
    ///   执行仍指向同一原始工具。
    /// - Skills：`SkillAgentTools.toolDefinitions()` 两个工具，执行时按原始名派发到
    ///   `SkillAgentTools.handle`；技能内容一律按不可信数据处理，绝不自动执行。
    /// - MCP 工具的执行是阻塞网络/子进程调用，统一在工具执行器内部的后台队列运行。
    func registerExternalTools(on registry: AgentToolRegistry) throws {
        let mcpManager = MCPManager.shared
        for definition in try mcpManager.allToolDefinitions() {
            let exposedName = definition.name
            try registry.registerExternal(preferredPrefix: "mcp", baseName: exposedName) { suggested in
                AgentClosureTool(
                    definition: AIToolDefinition(name: suggested,
                                                 description: definition.description,
                                                 parametersJSON: definition.parametersJSON),
                    executor: { argumentsJSON in
                        try mcpManager.executeTool(exposedName: exposedName, argumentsJSON: argumentsJSON)
                    })
            }
        }

        for definition in try SkillAgentTools.toolDefinitions() {
            let baseName = definition.name
            try registry.registerExternal(preferredPrefix: "skill", baseName: baseName) { suggested in
                AgentClosureTool(
                    definition: AIToolDefinition(name: suggested,
                                                 description: definition.description,
                                                 parametersJSON: definition.parametersJSON),
                    executor: { argumentsJSON in
                        try SkillAgentTools.handle(name: baseName,
                                                   argumentsJSON: argumentsJSON,
                                                   coordinator: SkillCoordinator.shared)
                    })
            }
        }

        if Preferences.bool(.cliExperimentalToolsEnabled) {
            try registerCLITools(on: registry)
        }
    }

    func registerCLITools(on registry: AgentToolRegistry) throws {
        let access = CLIExperimentalAccess()
        guard access.isMasterEnabled() else { return }
        for entry in CLIAnythingCatalog.entries where access.isEnabled(for: entry) {
            if let tool = CLIAnythingTool(entry: entry, access: access) {
                try registry.registerExternal(tool)
            }
        }
    }

    /// 外部工具（MCP / Skills）的轻量适配器：把阻塞执行闭包放到后台队列，
    /// 结果经 completion 回传（任意线程），由 Orchestrator 在主线程消费。
    final class AgentClosureTool: AgentToolExecuting {
        let definition: AIToolDefinition
        let requiresApproval = false

        private let executor: (String) throws -> String

        init(definition: AIToolDefinition,
             executor: @escaping (String) throws -> String) {
            self.definition = definition
            self.executor = executor
        }

        func execute(argumentsJSON: String,
                     context: AgentToolContext,
                     completion: @escaping (Result<String, AgentToolError>) -> Void) -> AgentToolCancellable? {
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                do {
                    completion(.success(try executor(argumentsJSON)))
                } catch {
                    let message = (error as? LocalizedError)?.errorDescription
                        ?? String(describing: error)
                    if (error as? SkillError) == .invalidArguments
                        || (error as? MCPError) == .invalidArguments {
                        completion(.failure(.invalidArguments(message)))
                    } else {
                        completion(.failure(.readFailed(message)))
                    }
                }
            }
            return nil
        }
    }

    @objc func agentSendClicked() {
        startAgentRun()
    }

    func startAgentRun() {
        guard agentRun == nil else { return }
        let text = agentInputTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let workingDirectory = agentWorkingDirectory else {
            appendAgentLine(LT("Assistant", "assistant.agent.workdir_required"),
                            color: .systemOrange)
            return
        }
        refreshProviderState()
        guard let profile = configStore.defaultProfile else { return }
        let apiKey = (try? keychain.apiKey(for: profile.id)) ?? nil

        // 注册表构建包含 MCP 磁盘读取（阻塞），放后台；构建期间禁用输入。
        agentSendButton.isEnabled = false
        agentStopButton.isEnabled = false
        agentInputTextView.isEditable = false
        agentChooseDirButton.isEnabled = false
        agentInputPlaceholderLabel.isHidden = true
        clearAgentTimeline()
        agentUserTaskText = text

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                let policy = AgentPathPolicy(rootDirectory: workingDirectory)
                let registry = try AgentToolRegistry.withBuiltins(policy: policy)
                try self.registerExternalTools(on: registry)
                DispatchQueue.main.async {
                    self.beginAgentRun(profile: profile,
                                       apiKey: apiKey,
                                       workingDirectory: workingDirectory,
                                       registry: registry,
                                       userText: text)
                }
            } catch {
                DispatchQueue.main.async {
                    let message = (error as? LocalizedError)?.errorDescription
                        ?? String(describing: error)
                    self.appendAgentLine(LT("Assistant", "assistant.agent.registry_failed", message),
                                         color: .systemRed, bold: true)
                    self.updateAgentControls()
                }
            }
        }
    }

    func beginAgentRun(profile: AIProviderProfile,
                       apiKey: String?,
                       workingDirectory: URL,
                       registry: AgentToolRegistry,
                       userText: String) {
        guard agentRun == nil else { return }
        let coordinator = AgentApprovalCoordinator(container: agentApprovalContainer)
        let orchestrator = AgentOrchestrator(client: agentClient,
                                             profile: profile,
                                             apiKey: apiKey,
                                             workingDirectory: workingDirectory,
                                             registry: registry,
                                             approvalHandler: coordinator,
                                             onEvent: { [weak self] event in
                                                 self?.handleAgentEvent(event)
                                             })
        agentRun = AgentRunState(orchestrator: orchestrator,
                                 approvalCoordinator: coordinator)
        updateAgentControls()
        orchestrator.start(userText: userText)
    }

    @objc func agentStopClicked() {
        guard let run = agentRun else { return }
        agentStopButton.isEnabled = false
        run.orchestrator.cancel()
    }

    @objc func agentChooseDirectoryClicked() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.message = LT("Assistant", "assistant.agent.workdir.panel_message")
        panel.directoryURL = agentWorkingDirectory
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.agentWorkingDirectory = url
            self?.updateAgentControls()
        }
    }

    func canSendAgentTask() -> Bool {
        configStore.defaultProfile != nil
            && agentWorkingDirectory != nil
            && !agentInputTextView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func compactWorkingDirectory(_ url: URL, maxComponents: Int = 2) -> String {
        let path = url.standardizedFileURL.path
        let home = NSHomeDirectory()
        let relative = path == home ? "~" : path.hasPrefix(home + "/")
            ? "~/" + path.dropFirst(home.count + 1)
            : path
        let components = relative.split(separator: "/", omittingEmptySubsequences: true)
        guard components.count > maxComponents else { return relative }
        return "…/" + components.suffix(maxComponents).joined(separator: "/")
    }

    func updateAgentControls() {
        let running = agentRun != nil
        agentSendButton.isEnabled = !running && canSendAgentTask()
        agentStopButton.isHidden = !running
        agentStopButton.isEnabled = running
        agentSendButton.alphaValue = 1
        agentInputTextView.isEditable = !running
        agentChooseDirButton.isEnabled = !running
        agentInputPlaceholderLabel.isHidden = running || !agentInputTextView.string.isEmpty
        if let directory = agentWorkingDirectory {
            agentWorkdirPathLabel.stringValue = Self.compactWorkingDirectory(directory)
            agentWorkdirPathLabel.toolTip = directory.path
        } else {
            agentWorkdirPathLabel.stringValue = LT("Assistant", "assistant.agent.workdir.none")
            agentWorkdirPathLabel.toolTip = nil
        }
    }
}
