import Foundation

/// Model-facing structured browser action tool. It never evaluates model-supplied JS.
final class BrowserActionTool: AgentBuiltinTool, AgentToolExecuting {
    let requiresApproval = false

    private let hub: BrowserAIHub
    private let audit: AIBrowserAuditStore
    var recipeScope: AIRecipeScope?

    init(policy: AgentPathPolicy, hub: BrowserAIHub = .shared,
         audit: AIBrowserAuditStore = .shared, recipeScope: AIRecipeScope? = nil) throws {
        self.hub = hub
        self.audit = audit
        self.recipeScope = recipeScope
        let properties: [String: Any] = [
            "action": ["type": "string", "enum": AIBrowserActionKind.allCases.map(\.rawValue)],
            "snapshot_token": ["type": "string", "description": "Required for click/fill/select; from browser_snapshot."],
            "element_id": ["type": "string", "description": "Element handle from the same snapshot."],
            "url": ["type": "string", "description": "HTTP(S) URL for navigate/open_tab."],
            "value": ["type": "string", "description": "Form text or option value. Never supply passwords, codes or payment data."],
            "direction": ["type": "string", "enum": ["up", "down"]],
            "amount": ["type": "number", "description": "Scroll pixels, 100...3000."],
            "timeout": ["type": "number", "description": "Wait seconds, 0.1...10."],
            "tab_id": ["type": "string"]
        ]
        try super.init(name: "browser_act",
                       description: LT("Agent", "tool.browser_act.desc"),
                       parameters: ["type": "object", "properties": properties,
                                    "required": ["action"]],
                       policy: policy)
    }

    func execute(argumentsJSON: String, context: AgentToolContext,
                 completion: @escaping (Result<String, AgentToolError>) -> Void) -> AgentToolCancellable? {
        guard let provider = hub.activeProvider() as? BrowserAIActionProviding else {
            completion(.failure(.readFailed(AIBrowserBridgeError.unavailable.localizedDescription)))
            return nil
        }
        let args = (try? parseArguments(argumentsJSON)) ?? [:]
        guard let kindString = args["action"] as? String,
              let kind = AIBrowserActionKind(rawValue: kindString) else {
            completion(.failure(.invalidParameter("action"))); return nil
        }
        var action = AIBrowserActionRequest(kind: kind)
        action.snapshotToken = args["snapshot_token"] as? String
        action.elementID = args["element_id"] as? String
        action.value = args["value"] as? String
        action.direction = args["direction"] as? String
        action.amount = args["amount"] as? Double
        action.timeout = args["timeout"] as? Double
        action.userGoal = context.policy.rootPath
        if let urlString = args["url"] as? String { action.url = URL(string: urlString) }
        if let tabString = args["tab_id"] as? String { action.tabID = UUID(uuidString: tabString) }

        if let scope = recipeScope, ![.scroll, .wait].contains(kind) {
            if kind == .back || kind == .forward {
                completion(.failure(.readFailed(AIRecipeError.domainNotAllowed.localizedDescription)))
                return nil
            }
            if let url = action.url, !scope.allows(domain: url.host) {
                completion(.failure(.readFailed(AIRecipeError.domainNotAllowed.localizedDescription)))
                return nil
            }
        }
        provider.currentPage(includeContent: false) { pageResult in
            let domain = pageResult.value?.url?.host ?? ""
            if let scope = self.recipeScope, !scope.allows(domain: domain) {
                completion(.failure(.readFailed(AIRecipeError.domainNotAllowed.localizedDescription)))
                return
            }
            let snapshot: AIBrowserElement?
            if let token = action.snapshotToken, let elementID = action.elementID {
                snapshot = provider.cachedElement(snapshotToken: token, elementID: elementID)
            } else {
                snapshot = nil
            }
            let risk = AIBrowserActionPolicy.risk(for: action, element: snapshot)
            if risk == .forbidden {
                self.audit.record(action: action, domain: domain, outcome: "blocked_sensitive")
                completion(.failure(.readFailed(L("ai.browser.action.sensitive_blocked"))))
                return
            }

            let execute = {
                provider.perform(action) { result in
                    switch result {
                    case .success(let outcome):
                        self.audit.record(action: action, domain: domain,
                                          outcome: outcome.requiresUserTakeover ? "takeover" : "approved_success")
                        var output = outcome.message + "\n" + AIBrowserContentSanitizer.promptBlock(page: outcome.page)
                        if outcome.requiresUserTakeover {
                            output += "\nUSER_TAKEOVER_REQUIRED: stop automation and ask the user to complete verification."
                        }
                        completion(.success(output))
                    case .failure(let error):
                        self.audit.record(action: action, domain: domain, outcome: "failed")
                        completion(.failure(.readFailed(error.localizedDescription)))
                    }
                }
            }

            if risk == .read {
                execute()
                return
            }
            let request = AgentApprovalRequest(
                toolName: "browser_act",
                kind: .browserAction(summary: AIBrowserActionPolicy.approvalSummary(action, element: snapshot, domain: domain),
                                     domain: domain,
                                     detail: AIBrowserActionPolicy.auditDetail(action, element: snapshot),
                                     risk: String(risk.rawValue)),
                warnings: risk == .dangerous ? [L("ai.browser.action.dangerous_warning")] :
                    [L("ai.browser.action.approval_warning")])
            context.requestApproval(request) { decision in
                switch decision {
                case .approved:
                    let fingerprint = AIBrowserActionPolicy.fingerprint(action, domain: domain)
                    action.approvalFingerprint = fingerprint
                    action.approvalToken = (provider as? BrowserViewController)?
                        .grantAIBrowserApproval(fingerprint: fingerprint)
                    guard action.approvalToken != nil else {
                        completion(.failure(.rejectedByUser)); return
                    }
                    self.audit.record(action: action, domain: domain, outcome: "approved_once")
                    execute()
                case .rejected:
                    self.audit.record(action: action, domain: domain, outcome: "rejected")
                    completion(.failure(.rejectedByUser))
                }
            }
        }
        return nil
    }
}

final class BrowserSnapshotTool: AgentBuiltinTool, AgentToolExecuting {
    let requiresApproval = false

    private let hub: BrowserAIHub
    var recipeScope: AIRecipeScope?

    init(policy: AgentPathPolicy, hub: BrowserAIHub = .shared, recipeScope: AIRecipeScope? = nil) throws {
        self.hub = hub
        self.recipeScope = recipeScope
        try super.init(name: "browser_snapshot",
                       description: LT("Agent", "tool.browser_snapshot.desc"),
                       parameters: ["type": "object", "properties": [
                        "tab_id": ["type": "string"]
                       ]], policy: policy)
    }

    func execute(argumentsJSON: String, context: AgentToolContext,
                 completion: @escaping (Result<String, AgentToolError>) -> Void) -> AgentToolCancellable? {
        guard let provider = hub.activeProvider() as? BrowserAIActionProviding else {
            completion(.failure(.readFailed(AIBrowserBridgeError.unavailable.localizedDescription)))
            return nil
        }
        let args = (try? parseArguments(argumentsJSON)) ?? [:]
        let tabID = (args["tab_id"] as? String).flatMap(UUID.init(uuidString:))
        provider.snapshotElements(tabID: tabID) { result in
            switch result {
            case .success(let snapshot):
                if let scope = self.recipeScope, !scope.allows(domain: snapshot.url?.host) {
                    completion(.failure(.readFailed(AIRecipeError.domainNotAllowed.localizedDescription)))
                    return
                }
                let lines = snapshot.elements.prefix(120).map { element in
                    "- id=\(element.handle) | <\(element.tag)> | kind=\(element.kind) | label=\(element.label) | sensitive=\(element.sensitive) | high_risk=\(element.highRisk)"
                }
                let output = """
                snapshot_token: \(snapshot.token)
                url: \(snapshot.url?.absoluteString ?? "")
                navigation_version: \(snapshot.navigationVersion)
                \(lines.joined(separator: "\n"))
                """
                completion(.success(output))
            case .failure(let error):
                completion(.failure(.readFailed(error.localizedDescription)))
            }
        }
        return nil
    }
}

private extension Result {
    var value: Success? {
        if case .success(let value) = self { return value }
        return nil
    }
}
