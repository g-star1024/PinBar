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
        // 先注册四个固定只读入口；任何重名都走 registry 的改名/拒绝路径，绝不覆盖。
        try MCPResourceAgentTools.register(on: registry, manager: mcpManager)
        for definition in try mcpManager.allToolDefinitions() {
            let exposedName = definition.name
            try registry.registerExternal(preferredPrefix: "mcp", baseName: exposedName) { suggested in
                AgentClosureTool(
                    definition: AIToolDefinition(name: suggested,
                                                 description: definition.description,
                                                 parametersJSON: definition.parametersJSON),
                    requiresApproval: MCPToolRiskPolicy.requiresApproval(
                        name: definition.name, description: definition.description),
                    approvalSummary: "\(mcpManager.serverName(forExposedTool: exposedName) ?? "MCP") · \(definition.name)",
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

    }

    /// 外部工具（MCP / Skills）的轻量适配器：把阻塞执行闭包放到后台队列，
    /// 结果经 completion 回传（任意线程），由 Orchestrator 在主线程消费。
    final class AgentClosureTool: AgentToolExecuting {
        let definition: AIToolDefinition
        let requiresApproval: Bool
        private let approvalSummary: String?
        private let approvalSummaryProvider: ((String) -> String?)?

        private let executor: (String) throws -> String

        init(definition: AIToolDefinition,
             requiresApproval: Bool = false,
             approvalSummary: String? = nil,
             approvalSummaryProvider: ((String) -> String?)? = nil,
             executor: @escaping (String) throws -> String) {
            self.definition = definition
            self.requiresApproval = requiresApproval
            self.approvalSummary = approvalSummary
            self.approvalSummaryProvider = approvalSummaryProvider
            self.executor = executor
        }

        func execute(argumentsJSON: String,
                     context: AgentToolContext,
                     completion: @escaping (Result<String, AgentToolError>) -> Void) -> AgentToolCancellable? {
            let run = { [self] in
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
            }
            guard requiresApproval else { run(); return nil }
            let request = AgentApprovalRequest(
                toolName: definition.name,
                kind: .generic(summary: approvalSummaryProvider?(argumentsJSON)
                    ?? approvalSummary
                    ?? definition.name),
                warnings: [L("ai.mcp.approval_warning")])
            context.requestApproval(request) { decision in
                switch decision {
                case .approved: run()
                case .rejected: completion(.failure(.rejectedByUser))
                }
            }
            return nil
        }
    }

    @objc func agentSendClicked() {
        startAgentRun()
    }

    func refreshRecoveryButton() {
        let count = AgentTaskRecoveryStore.shared.resumable().count
        agentResumeButton.isHidden = count == 0
        agentResumeButton.title = count > 0
            ? String(format: L("ai.task.resume_count"), count)
            : L("ai.task.resume")
        agentResumeButton.toolTip = L("ai.task.resume_hint")
        agentResumeButton.isEnabled = agentRun == nil
    }

    @objc func recoverInterruptedTask() {
        guard let record = AgentTaskRecoveryStore.shared.resumable().first else {
            refreshRecoveryButton()
            return
        }
        let currentDirectory = agentWorkingDirectory ?? Self.defaultBrowserWorkspace()
        if let originalDirectory = record.workingDirectory,
           !Self.sameWorkingDirectory(URL(fileURLWithPath: originalDirectory), currentDirectory) {
            statusLabel.stringValue = String(format: L("ai.task.workdir_mismatch"),
                                             originalDirectory, currentDirectory.path)
            return
        }
        let alert = NSAlert()
        alert.messageText = L("ai.task.resume_confirm_title")
        let toolSummary = record.tools.suffix(12).map {
            "\($0.toolName): \($0.outcome) (round \($0.round))"
        }.joined(separator: "\n")
        let directoryNotice = record.workingDirectory.map {
            String(format: L("ai.task.workdir_confirmed"), $0)
        } ?? String(format: L("ai.task.workdir_unknown"), currentDirectory.path)
        alert.informativeText = L("ai.task.resume_confirm_message") + "\n\n"
            + directoryNotice + "\n\n"
            + (record.goal.isEmpty ? L("ai.task.goal_unavailable") : record.goal)
            + (toolSummary.isEmpty ? "" : "\n\n" + toolSummary)
        alert.addButton(withTitle: L("ai.task.resume_confirm"))
        alert.addButton(withTitle: L("ai.recipe.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let recipeID = record.recipeID {
            guard AIRecipeStore.shared.all().contains(where: { $0.id == recipeID }) else {
                statusLabel.stringValue = L("ai.task.recipe_missing")
                return
            }
        }
        pendingResume = record
        pendingRecipe = record.recipeID.flatMap { id in
            AIRecipeStore.shared.all().first { $0.id == id }
        }
        agentInputTextView.string = record.goal
        agentInputPlaceholderLabel.isHidden = true
        updateAgentControls()
        startAgentRun()
    }

    @objc func showTaskRecoveryHistory() {
        let records = AgentTaskRecoveryStore.shared.all()
        let alert = NSAlert()
        alert.messageText = L("ai.task.history_title")
        let summary = records.prefix(20).map { record in
            let toolCount = record.tools.count
            return "\(record.status.rawValue) · round \(record.round) · \(toolCount) tools · "
                + (record.goal.isEmpty ? L("ai.task.goal_unavailable_short") : record.goal)
        }.joined(separator: "\n")
        alert.informativeText = (summary.isEmpty ? L("ai.task.history_empty") : summary)
            + "\n\n" + L("ai.task.history_clear_warning")
        alert.addButton(withTitle: L("ai.task.history_clear"))
        alert.addButton(withTitle: L("ai.recipe.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let confirm = NSAlert()
        confirm.messageText = L("ai.task.history_clear_confirm_title")
        confirm.informativeText = L("ai.task.history_clear_confirm_message")
        confirm.addButton(withTitle: L("ai.task.history_clear_confirm"))
        confirm.addButton(withTitle: L("ai.recipe.cancel"))
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        do {
            try AgentTaskRecoveryStore.shared.clearFinished()
            statusLabel.stringValue = L("ai.task.history_cleared")
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
        refreshRecoveryButton()
    }

    func reviewScheduledRecipe(_ recipe: AIRecipe) {
        showAssistant()
        selectTab(.agent)
        let alert = NSAlert()
        alert.messageText = L("ai.recipe.schedule.due_title")
        alert.informativeText = String(format: L("ai.recipe.schedule.due_message"), recipe.title)
        alert.addButton(withTitle: L("ai.recipe.schedule.review"))
        alert.addButton(withTitle: L("ai.recipe.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        showAgentRecipe(recipe)
        agentInputTextView.string = recipe.goal
        agentInputPlaceholderLabel.isHidden = true
        updateAgentControls()
    }

    @objc func saveCurrentPageToKnowledge() {
        guard let provider = BrowserAIHub.shared.activeProvider() else {
            statusLabel.stringValue = L("ai.knowledge.save_page.no_page")
            return
        }
        let alert = NSAlert()
        alert.messageText = L("ai.knowledge.save_page.confirm_title")
        alert.informativeText = L("ai.knowledge.save_page.confirm_message")
        alert.addButton(withTitle: L("ai.knowledge.save_page.confirm"))
        alert.addButton(withTitle: L("ai.recipe.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        provider.currentPage(includeContent: true) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let page):
                    guard let text = page.text, !text.isEmpty else {
                        self.statusLabel.stringValue = L("ai.knowledge.save_page.empty")
                        return
                    }
                    KnowledgeIndexStore.shared.savePage(title: page.title ?? "", url: page.url, text: text)
                    self.statusLabel.stringValue = L("ai.knowledge.save_page.saved")
                case .failure(let error):
                    self.statusLabel.stringValue = error.localizedDescription
                }
            }
        }
    }

    @objc func saveCurrentTaskAsRecipe() {
        let goal = agentUserTaskText.isEmpty ? agentInputTextView.string : agentUserTaskText
        let tools = agentRequestedTools
        if let provider = BrowserAIHub.shared.activeProvider() {
            provider.currentPage(includeContent: false) { [weak self] result in
                let domain = try? result.get().url?.host
                DispatchQueue.main.async {
                    self?.openRecipeEditor(goal: goal, tools: tools, domain: domain)
                }
            }
        } else {
            openRecipeEditor(goal: goal, tools: tools, domain: nil)
        }
    }

    private func openRecipeEditor(goal: String, tools: Set<String>, domain: String?) {
        let controller = RecipeSettingsViewController()
        let toolWindow = NSWindow(contentViewController: controller)
        toolWindow.styleMask = [.titled, .closable, .resizable]
        toolWindow.isReleasedWhenClosed = false
        toolWindow.center()
        toolWindow.title = L("ai.recipe.settings.title")
        controller.beginNewRecipe(goal: goal,
                                   domains: Set([domain].compactMap { $0 }),
                                   tools: tools)
        if let parent = window {
            parent.beginSheet(toolWindow) { _ in toolWindow.orderOut(nil) }
        } else {
            toolWindow.makeKeyAndOrderFront(nil)
        }
    }

    @objc func attachPageSnapshot() {
        guard let provider = BrowserAIHub.shared.activeProvider() else { return }
        Task { @MainActor in
            do {
                let snapshot = try await PageSnapshotCapture.capture(for: provider)
                let alert = NSAlert()
                alert.messageText = L("ai.screenshot.confirm_title")
                alert.informativeText = L("ai.screenshot.confirm_message")
                let imageView = NSImageView(frame: NSRect(x: 0, y: 0, width: 420, height: 260))
                imageView.image = snapshot.image
                imageView.imageScaling = .scaleProportionallyUpOrDown
                alert.accessoryView = imageView
                alert.addButton(withTitle: L("ai.screenshot.use"))
                alert.addButton(withTitle: L("ai.recipe.cancel"))
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                self.pendingSnapshot = snapshot
                self.agentSnapshotButton.title = L("ai.screenshot.attached")
            } catch {
                NSSound.beep()
            }
        }
    }

    func startAgentRun() {
        guard agentRun == nil else { return }
        let text = agentInputTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let resume = pendingResume
        guard !text.isEmpty || resume != nil else { return }
        if let resume, text.isEmpty, resume.goal.isEmpty {
            statusLabel.stringValue = L("ai.task.goal_unavailable")
            return
        }
        if resume != nil, !text.isEmpty, AgentTaskRecoveryStore.safeGoal(text).isEmpty {
            statusLabel.stringValue = L("ai.task.goal_override_unsafe")
            return
        }
        let workingDirectory = agentWorkingDirectory ?? Self.defaultBrowserWorkspace()
        if let resume, let originalDirectory = resume.workingDirectory,
           !Self.sameWorkingDirectory(URL(fileURLWithPath: originalDirectory), workingDirectory) {
            statusLabel.stringValue = String(format: L("ai.task.workdir_mismatch"),
                                             originalDirectory, workingDirectory.path)
            pendingResume = nil
            pendingRecipe = nil
            return
        }
        let runText = resume.map {
            AgentTaskRecoveryStore.resumePrompt(for: $0, goalOverride: text)
        } ?? text
        refreshProviderState()
        guard let fallbackProfile = configStore.defaultProfile else {
            pendingResume = nil
            pendingRecipe = nil
            return
        }
        let taskKind = pendingSnapshot == nil ? AITaskKind.inferred(from: text) : .screenshot
        let routedID = AIModelRoutingStore.load().profileID(for: taskKind, fallback: fallbackProfile.id)
        let profile = configStore.profile(id: routedID) ?? fallbackProfile

        let apiKey = (try? keychain.apiKey(for: profile.id)) ?? nil
        let snapshot = pendingSnapshot

        // 注册表构建包含 MCP 磁盘读取（阻塞），放后台；构建期间禁用输入。
        agentSendButton.isEnabled = false
        agentStopButton.isEnabled = false
        agentInputTextView.isEditable = false
        agentChooseDirButton.isEnabled = false
        agentSandboxButton.isEnabled = false
        agentInputPlaceholderLabel.isHidden = true
        clearAgentTimeline()
        agentUserTaskText = resume == nil ? text : L("ai.task.resume_timeline", text)
        agentRequestedTools.removeAll()
        let activeRecipe = pendingRecipe

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                let policy = AgentPathPolicy(rootDirectory: workingDirectory)
                let registry = try AgentToolRegistry.withBuiltins(
                    policy: policy,
                    commandExecutionMode: AgentCommandSandboxSetting.mode()
                )
                if let recipe = activeRecipe {
                    let scope = AIRecipeScope(allowedDomains: recipe.allowedDomains,
                                               allowedTools: recipe.allowedTools)
                    for tool in [registry.tool(named: "browser_read_page"),
                                 registry.tool(named: "browser_list_tabs")].compactMap({ $0 as? BrowserReadTool }) {
                        tool.recipeScope = scope
                    }
                    (registry.tool(named: "browser_snapshot") as? BrowserSnapshotTool)?.recipeScope = scope
                    (registry.tool(named: "browser_act") as? BrowserActionTool)?.recipeScope = scope
                }
                try self.registerExternalTools(on: registry)
                DispatchQueue.main.async {
                    self.beginAgentRun(profile: profile,
                                       apiKey: apiKey,
                                       workingDirectory: workingDirectory,
                                       registry: registry,
                                       userText: runText,
                                       displayGoal: self.agentUserTaskText,
                                       recordGoal: text,
                                       recipe: activeRecipe,
                                       resumeOf: resume?.id,
                                       snapshot: snapshot)
                }
            } catch {
                DispatchQueue.main.async {
                    let message = (error as? LocalizedError)?.errorDescription
                        ?? String(describing: error)
                    self.appendAgentLine(LT("Assistant", "assistant.agent.registry_failed", message),
                                         color: .systemRed, bold: true)
                    // A failed preparation must not make the next unrelated send
                    // inherit this resume attempt or its Recipe restrictions.
                    self.pendingResume = nil
                    self.pendingRecipe = nil
                    self.updateAgentControls()
                }
            }
        }
    }

    static func defaultBrowserWorkspace() -> URL {
        let url = SpaceContext.dataDirectory.appendingPathComponent("AIWorkspace", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func sameWorkingDirectory(_ lhs: URL, _ rhs: URL) -> Bool {
        let canonical = { (url: URL) in
            AgentPathPolicy.fullyResolvedPath(url.standardizedFileURL.path)
        }
        return canonical(lhs) == canonical(rhs)
    }

    func beginAgentRun(profile: AIProviderProfile,
                       apiKey: String?,
                       workingDirectory: URL,
                       registry: AgentToolRegistry,
                       userText: String,
                       displayGoal: String? = nil,
                       recordGoal: String? = nil,
                       recipe: AIRecipe? = nil,
                       resumeOf: UUID? = nil,
                       snapshot: AIPageSnapshot? = nil) {
        guard agentRun == nil else { return }
        let coordinator = AgentApprovalCoordinator(container: agentApprovalContainer)
        let skillPrompt = SkillAgentTools.systemPromptExtension(coordinator: .shared, task: userText)
        let recipePrompt = recipe.map { AIRecipeStore.shared.replayPrompt($0) } ?? ""
        let scope = recipe.map { AIRecipeScope(allowedDomains: $0.allowedDomains,
                                               allowedTools: $0.allowedTools) }
        AIRecipeScope.activeNavigationScope = scope
        for provider in BrowserAIHub.shared.allProviders() {
            (provider as? BrowserViewController)?.activeAIRecipeScope = scope
        }
        let orchestrator = AgentOrchestrator(client: agentClient,
                                             profile: profile,
                                             apiKey: apiKey,
                                             workingDirectory: workingDirectory,
                                             registry: registry,
                                             approvalHandler: coordinator,
                                             supplementalSystemPrompt: skillPrompt + "\n\n" + recipePrompt,
                                             budget: AITaskBudgetStore.load(),
                                             pricing: AIModelPricingStore.pricing(for: profile),
                                             recipeScope: scope,
                                             recoveryStore: .shared,
                                             onEvent: { [weak self] event in
                                                 self?.handleAgentEvent(event)
                                             })
        agentRun = AgentRunState(orchestrator: orchestrator,
                                 approvalCoordinator: coordinator)
        agentUserTaskText = displayGoal ?? userText
        pendingRecipe = nil
        pendingResume = nil
        pendingSnapshot = nil
        agentSnapshotButton.title = L("ai.screenshot.attach")
        updateAgentControls()
        orchestrator.start(userText: userText,
                           imageData: snapshot?.pngData,
                           imageMediaType: snapshot?.mediaType,
                           recipeID: recipe?.id,
                           resumeOf: resumeOf,
                           recoveryGoal: recordGoal ?? displayGoal ?? userText)
    }

    func showAgentRecipe(_ recipe: AIRecipe) {
        showAssistant()
        selectTab(.agent)
        pendingRecipe = recipe
        pendingResume = nil
        agentInputTextView.string = recipe.goal
        agentInputPlaceholderLabel.isHidden = true
        updateAgentControls()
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

    @objc func agentSandboxToggled(_ sender: NSButton) {
        guard sender.state == .off else {
            AgentCommandSandboxSetting.setEnabled(true)
            return
        }
        guard let window else {
            sender.state = .on
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = LT("Assistant", "assistant.agent.sandbox.disable_title")
        alert.informativeText = LT("Assistant", "assistant.agent.sandbox.disable_message")
        alert.addButton(withTitle: LT("Assistant", "assistant.agent.sandbox.disable_confirm"))
        alert.addButton(withTitle: L("dialog.cancel"))
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn {
                AgentCommandSandboxSetting.setEnabled(false)
            } else {
                sender.state = .on
            }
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
        agentSandboxButton.isEnabled = !running
        refreshRecoveryButton()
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
