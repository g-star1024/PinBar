import Foundation

/// App-wide browser registry. Panels register on the main thread; the active panel
/// is an explicit user choice rather than whichever WKWebView happens to exist.
final class BrowserAIHub {
    static let shared = BrowserAIHub()

    private var providers: [UUID: WeakBrowserProvider] = [:]
    private var activePanelID: UUID?
    private let lock = NSLock()

    private struct WeakBrowserProvider {
        weak var value: BrowserAIReadProviding?
    }

    private init() {}

    func register(_ provider: BrowserAIReadProviding, panelID: UUID) {
        lock.lock()
        providers[panelID] = WeakBrowserProvider(value: provider)
        lock.unlock()
    }

    func unregister(panelID: UUID) {
        lock.lock()
        providers.removeValue(forKey: panelID)
        if activePanelID == panelID { activePanelID = nil }
        lock.unlock()
    }

    func setActivePanel(_ panelID: UUID?) {
        lock.lock()
        activePanelID = panelID
        lock.unlock()
    }

    func activeProvider() -> BrowserAIReadProviding? {
        lock.lock()
        defer { lock.unlock() }
        if let activePanelID,
           let provider = providers[activePanelID]?.value {
            return provider
        }
        return providers.values.compactMap(\.value).first
    }

    func allProviders() -> [BrowserAIReadProviding] {
        lock.lock()
        defer { lock.unlock() }
        return providers.values.compactMap(\.value)
    }
}

/// Registers one browser panel with the hub without retaining it.
@MainActor
final class BrowserPanelRegistration {
    private let panelID = UUID()
    private weak var provider: BrowserAIReadProviding?

    init(provider: BrowserAIReadProviding) {
        self.provider = provider
        BrowserAIHub.shared.register(provider, panelID: panelID)
    }

    func didBecomeActive() {
        BrowserAIHub.shared.setActivePanel(panelID)
    }

    func invalidate() {
        BrowserAIHub.shared.unregister(panelID: panelID)
    }
}

/// Agent adapter for read-only browser tools.
final class BrowserReadTool: AgentBuiltinTool, AgentToolExecuting {
    let requiresApproval = false

    private let toolName: String
    private let hub: BrowserAIHub
    var recipeScope: AIRecipeScope?

    init(policy: AgentPathPolicy, name: String, hub: BrowserAIHub = .shared,
         recipeScope: AIRecipeScope? = nil) throws {
        toolName = name
        self.hub = hub
        self.recipeScope = recipeScope
        let properties: [String: Any]
        switch name {
        case "browser_read_page":
            properties = [
                "tab_id": ["type": "string", "description": "Optional tab id from browser_list_tabs. Defaults to the active page."],
                "include_content": ["type": "boolean", "description": "Read text, selection, links and tables. Defaults to true."]
            ]
        default:
            properties = [:]
        }
        super.init(name: name,
                   description: LT("Agent", "tool.\(name).desc"),
                   parameters: ["type": "object", "properties": properties],
                   policy: policy)
    }

    func execute(argumentsJSON: String,
                 context: AgentToolContext,
                 completion: @escaping (Result<String, AgentToolError>) -> Void) -> AgentToolCancellable? {
        let args = (try? parseArguments(argumentsJSON)) ?? [:]
        guard let provider = hub.activeProvider() else {
            completion(.failure(.readFailed(AIBrowserBridgeError.unavailable.localizedDescription)))
            return nil
        }
        if toolName == "browser_list_tabs" {
            provider.listTabs { result in
                completion(result.map { tabs in
                    let visibleTabs = self.recipeScope.map { scope in
                        tabs.filter { scope.allows(domain: $0.url?.host) }
                    } ?? tabs
                    let lines = visibleTabs.map { tab in
                        "- id: \(tab.id.uuidString) | current: \(tab.isCurrent) | title: \(tab.title) | url: \(tab.url?.absoluteString ?? "")"
                    }
                    return lines.isEmpty ? L("ai.browser.no_tabs") : lines.joined(separator: "\n")
                }.mapError { .readFailed($0.localizedDescription) })
            }
            return nil
        }

        let includeContent = args["include_content"] as? Bool ?? true
        if let idString = args["tab_id"] as? String, !idString.isEmpty {
            guard let id = UUID(uuidString: idString) else {
                completion(.failure(.invalidParameter("tab_id")))
                return nil
            }
            provider.page(tabID: id, includeContent: includeContent) { result in
                if let scope = self.recipeScope,
                   case .success(let page) = result, !scope.allows(domain: page.url?.host) {
                    completion(.failure(.readFailed(AIRecipeError.domainNotAllowed.localizedDescription)))
                    return
                }
                completion(result.map { AIBrowserContentSanitizer.promptBlock(page: $0) }
                    .mapError { .readFailed($0.localizedDescription) })
            }
        } else {
            provider.currentPage(includeContent: includeContent) { result in
                if let scope = self.recipeScope,
                   case .success(let page) = result, !scope.allows(domain: page.url?.host) {
                    completion(.failure(.readFailed(AIRecipeError.domainNotAllowed.localizedDescription)))
                    return
                }
                completion(result.map { AIBrowserContentSanitizer.promptBlock(page: $0) }
                    .mapError { .readFailed($0.localizedDescription) })
            }
        }
        return nil
    }
}
