import Cocoa
import WebKit

extension BrowserViewController: BrowserAIActionProviding {
    private enum AssociatedKeys {
        static var cache = "pinbar.ai.pageCache"
        static var registration = "pinbar.ai.registration"
        static var snapshots = "pinbar.ai.snapshots"
        static var navigationVersion = "pinbar.ai.navigationVersion"
        static var approvalTokens = "pinbar.ai.approvalTokens"
    }

    private var aiApprovalTokens: AIBrowserApprovalTokenStore {
        if let store = objc_getAssociatedObject(self, &AssociatedKeys.approvalTokens) as? AIBrowserApprovalTokenStore {
            return store
        }
        let store = AIBrowserApprovalTokenStore()
        objc_setAssociatedObject(self, &AssociatedKeys.approvalTokens, store, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return store
    }

    func grantAIBrowserApproval(fingerprint: String) -> UUID {
        aiApprovalTokens.issue(fingerprint: fingerprint)
    }

    private var aiSnapshots: [String: AIBrowserElementSnapshot] {
        get { objc_getAssociatedObject(self, &AssociatedKeys.snapshots) as? [String: AIBrowserElementSnapshot] ?? [:] }
        set { objc_setAssociatedObject(self, &AssociatedKeys.snapshots, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    private var aiNavigationVersion: Int {
        get { objc_getAssociatedObject(self, &AssociatedKeys.navigationVersion) as? Int ?? 0 }
        set { objc_setAssociatedObject(self, &AssociatedKeys.navigationVersion, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    func aiNoteNavigation() {
        aiNavigationVersion += 1
        aiSnapshots.removeAll()
        webView.evaluateJavaScript("window.__pinbarAINavigationVersion = \(aiNavigationVersion)") { _, _ in }
    }

    private var aiPageCache: [UUID: AIBrowserPage] {
        get { objc_getAssociatedObject(self, &AssociatedKeys.cache) as? [UUID: AIBrowserPage] ?? [:] }
        set { objc_setAssociatedObject(self, &AssociatedKeys.cache, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    var aiRegistration: BrowserPanelRegistration? {
        get { objc_getAssociatedObject(self, &AssociatedKeys.registration) as? BrowserPanelRegistration }
        set { objc_setAssociatedObject(self, &AssociatedKeys.registration, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    func installAIBridge() {
        guard aiRegistration == nil else { return }
        aiRegistration = BrowserPanelRegistration(provider: self)
        if let tabID = currentTabID {
            aiPageCache[tabID] = AIBrowserPage(tabID: tabID, title: webView.title,
                                               url: effectiveCurrentURL, capturedAt: Date())
        }
    }

    func aiPanelDidBecomeActive() {
        aiRegistration?.didBecomeActive()
    }

    func uninstallAIBridge() {
        aiRegistration?.invalidate()
        aiRegistration = nil
        aiPageCache.removeAll()
    }

    func cacheCurrentPageForAI() {
        guard let tabID = currentTabID else { return }
        var page = aiPageCache[tabID] ?? AIBrowserPage(tabID: tabID)
        page.title = webView.title ?? tabs[currentTabIndex].title
        page.url = effectiveCurrentURL
        page.capturedAt = Date()
        page.isStale = false
        aiPageCache[tabID] = page
    }

    func currentPage(includeContent: Bool,
                      completion: @escaping (Result<AIBrowserPage, Error>) -> Void) {
        guard let tabID = currentTabID else {
            completion(.failure(AIBrowserBridgeError.noPage))
            return
        }
        readActivePage(tabID: tabID, includeContent: includeContent, completion: completion)
    }

    func listTabs(completion: @escaping (Result<[AIBrowserTabSummary], Error>) -> Void) {
        let summaries = tabs.enumerated().map { index, tab in
            AIBrowserTabSummary(id: tab.id,
                                title: index == currentTabIndex ? (webView.title ?? tab.title) : tab.title,
                                url: index == currentTabIndex ? effectiveCurrentURL : URL(string: tab.url),
                                isCurrent: index == currentTabIndex)
        }
        completion(.success(summaries))
    }

    func page(tabID: UUID, includeContent: Bool,
              completion: @escaping (Result<AIBrowserPage, Error>) -> Void) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else {
            completion(.failure(AIBrowserBridgeError.noPage))
            return
        }
        if index == currentTabIndex {
            readActivePage(tabID: tabID, includeContent: includeContent, completion: completion)
            return
        }
        guard var cached = aiPageCache[tabID] else {
            completion(.failure(AIBrowserBridgeError.inaccessible))
            return
        }
        cached.isStale = true
        if !includeContent {
            cached.text = nil
            cached.selectedText = nil
            cached.tables = []
            cached.links = []
        }
        completion(.success(sanitized(cached)))
    }

    private func activateTab(_ tabID: UUID, completion: @escaping (Bool) -> Void) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else {
            completion(false); return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { completion(false); return }
            self.switchTab(index, force: true)
            // restoreCurrentTab attaches the tab's saved WKWebView synchronously;
            // give WebKit one turn before evaluating its DOM.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                completion(self.currentTabID == tabID)
            }
        }
    }

    private func readActivePage(tabID: UUID, includeContent: Bool,
                                completion: @escaping (Result<AIBrowserPage, Error>) -> Void) {
        guard let url = effectiveCurrentURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            completion(.failure(AIBrowserBridgeError.inaccessible))
            return
        }
        guard includeContent else {
            var page = AIBrowserPage(tabID: tabID, title: webView.title, url: url)
            completion(.success(page))
            return
        }
        let script = Self.aiExtractionSource
        webView.evaluateJavaScript(script) { [weak self] _, error in
            guard let self else { return }
            if let error {
                self.webView.evaluateJavaScript("window.__pinbarAIExtract ? window.__pinbarAIExtract() : null") { result, secondError in
                    self.finishExtraction(tabID: tabID, url: url, result: result, error: secondError ?? error,
                                          completion: completion)
                }
                return
            }
            self.webView.evaluateJavaScript("window.__pinbarAIExtract ? window.__pinbarAIExtract() : null") { result, error in
                self.finishExtraction(tabID: tabID, url: url, result: result, error: error,
                                      completion: completion)
            }
        }
    }

    private func finishExtraction(tabID: UUID, url: URL, result: Any?, error: Error?,
                                  completion: @escaping (Result<AIBrowserPage, Error>) -> Void) {
        if let error {
            completion(.failure(AIBrowserBridgeError.executionFailed(error.localizedDescription)))
            return
        }
        guard let dictionary = result as? [String: Any] else {
            completion(.failure(AIBrowserBridgeError.inaccessible))
            return
        }
        var page = AIBrowserPage(tabID: tabID)
        page.title = dictionary["title"] as? String ?? webView.title
        page.url = URL(string: dictionary["url"] as? String ?? "") ?? url
        page.selectedText = dictionary["selection"] as? String
        page.text = dictionary["text"] as? String
        page.capturedAt = Date()
        if let links = dictionary["links"] as? [[String: Any]] {
            page.links = links.prefix(AIBrowserContentSanitizer.maxLinks).compactMap { item in
                guard let text = item["text"] as? String, let url = item["url"] as? String else { return nil }
                return AIBrowserLink(text: text, url: url)
            }
        }
        if let tables = dictionary["tables"] as? [[String: Any]] {
            page.tables = tables.prefix(AIBrowserContentSanitizer.maxTables).compactMap { item in
                let headers = item["headers"] as? [String] ?? []
                let rows = item["rows"] as? [[String]] ?? []
                return AIBrowserTable(headers: headers,
                                      rows: Array(rows.prefix(AIBrowserContentSanitizer.maxRowsPerTable)))
            }
        }
        let sanitized = self.sanitized(page)
        aiPageCache[tabID] = sanitized
        completion(.success(sanitized))
    }

    private func sanitized(_ page: AIBrowserPage) -> AIBrowserPage {
        var result = page
        var redactionCount = 0
        if let text = result.text {
            let redacted = AIBrowserContentSanitizer.redact(text)
            let capped = AIBrowserContentSanitizer.cap(redacted.0, maxBytes: AIBrowserContentSanitizer.maxTextBytes)
            result.text = capped.0
            result.truncated = capped.1
            redactionCount += redacted.1
        }
        if let selection = result.selectedText {
            let redacted = AIBrowserContentSanitizer.redact(selection)
            let capped = AIBrowserContentSanitizer.cap(redacted.0, maxBytes: AIBrowserContentSanitizer.maxSelectionBytes)
            result.selectedText = capped.0
            redactionCount += redacted.1
        }
        result.title = result.title.map { AIBrowserContentSanitizer.redact($0).0 }
        result.redactionCount = redactionCount
        return result
    }

    // MARK: - Controlled actions

    func cachedElement(snapshotToken: String, elementID: String) -> AIBrowserElement? {
        aiSnapshots[snapshotToken]?.elements.first { $0.handle == elementID }
    }

    func snapshotElements(tabID: UUID?,
                          completion: @escaping (Result<AIBrowserElementSnapshot, Error>) -> Void) {
        if let tabID, tabID != currentTabID {
            activateTab(tabID) { [weak self] success in
                guard let self, success else {
                    completion(.failure(AIBrowserBridgeError.inaccessible)); return
                }
                self.snapshotElements(tabID: tabID, completion: completion)
            }
            return
        }
        guard let currentID = currentTabID else {
            completion(.failure(AIBrowserBridgeError.inaccessible))
            return
        }
        ensureExtractionInstalled { [weak self] error in
            guard let self else { return }
            if let error { completion(.failure(error)); return }
            self.webView.evaluateJavaScript("window.__pinbarAISnapshot ? window.__pinbarAISnapshot() : null") { result, error in
                if let error {
                    completion(.failure(AIBrowserBridgeError.executionFailed(error.localizedDescription)))
                    return
                }
                guard let dict = result as? [String: Any],
                      let items = dict["elements"] as? [[String: Any]] else {
                    completion(.failure(AIBrowserBridgeError.inaccessible))
                    return
                }
                let elements = items.compactMap { item -> AIBrowserElement? in
                    guard let handle = item["handle"] as? String,
                          let tag = item["tag"] as? String,
                          let kind = item["kind"] as? String,
                          let label = item["label"] as? String else { return nil }
                    return AIBrowserElement(handle: handle, tag: tag, kind: kind, label: label,
                                             sensitive: item["sensitive"] as? Bool ?? true,
                                             highRisk: item["highRisk"] as? Bool ?? true,
                                             enabled: item["enabled"] as? Bool ?? false)
                }
                let token = UUID().uuidString
                let snapshot = AIBrowserElementSnapshot(
                    token: token, tabID: currentID,
                    url: URL(string: dict["url"] as? String ?? "") ?? self.effectiveCurrentURL,
                    navigationVersion: dict["navigationVersion"] as? Int ?? self.aiNavigationVersion,
                    elements: elements)
                self.aiSnapshots[token] = snapshot
                if self.aiSnapshots.count > 8,
                   let oldest = self.aiSnapshots.keys.first { self.aiSnapshots.removeValue(forKey: oldest) }
                completion(.success(snapshot))
            }
        }
    }

    func perform(_ action: AIBrowserActionRequest,
                 completion: @escaping (Result<AIBrowserActionResult, Error>) -> Void) {
        guard let tabID = currentTabID else {
            completion(.failure(AIBrowserBridgeError.noPage)); return
        }
        if let requestedID = action.tabID, requestedID != tabID {
            activateTab(requestedID) { [weak self] success in
                guard let self, success else {
                    completion(.failure(AIBrowserBridgeError.inaccessible)); return
                }
                self.perform(action, completion: completion)
            }
            return
        }
        let snapshot = action.snapshotToken.flatMap { aiSnapshots[$0] }
        let element = action.elementID.flatMap { id in
            snapshot?.elements.first { $0.handle == id }
        }
        if action.elementID != nil && element == nil {
            completion(.failure(AIBrowserBridgeError.invalidRequest)); return
        }
        if case .failure(let error) = AIBrowserActionPolicy.validate(action, element: element,
                                                                      currentURL: effectiveCurrentURL) {
            completion(.failure(error)); return
        }
        let risk = AIBrowserActionPolicy.risk(for: action, element: element)
        if risk == .forbidden {
            completion(.failure(AIBrowserBridgeError.inaccessible)); return
        }
        if risk > .read {
            let domain = effectiveCurrentURL?.host ?? ""
            let fingerprint = AIBrowserActionPolicy.fingerprint(action, domain: domain)
            guard action.approvalFingerprint == fingerprint,
                  aiApprovalTokens.consume(token: action.approvalToken, fingerprint: fingerprint) else {
                completion(.failure(AIBrowserBridgeError.executionFailed("approval_required"))); return
            }
        }

        switch action.kind {
        case .navigate:
            guard let url = action.url else { completion(.failure(AIBrowserBridgeError.invalidRequest)); return }
            webView.load(URLRequest(url: url))
            finishAction(action: action, message: L("ai.browser.action.navigation_started"),
                         takeover: false, completion: completion)
        case .openTab:
            newTab()
            if let url = action.url { webView.load(URLRequest(url: url)) }
            finishAction(action: action, message: L("ai.browser.action.tab_opened"),
                         takeover: false, completion: completion)
        case .closeTab:
            closeTab(currentTabIndex)
            finishAction(action: action, message: L("ai.browser.action.tab_closed"),
                         takeover: false, completion: completion)
        case .back:
            webView.goBack()
            finishAction(action: action, message: L("ai.browser.action.navigating_back"),
                         takeover: false, completion: completion)
        case .forward:
            webView.goForward()
            finishAction(action: action, message: L("ai.browser.action.navigating_forward"),
                         takeover: false, completion: completion)
        case .reload:
            webView.reload()
            finishAction(action: action, message: L("ai.browser.action.reloading"),
                         takeover: false, completion: completion)
        case .scroll:
            let direction = action.direction == "up" ? "up" : "down"
            webView.evaluateJavaScript("window.__pinbarAIScroll ? window.__pinbarAIScroll('\(direction)', \(Int(action.amount ?? 700))) : null") { _, error in
                if let error {
                    completion(.failure(AIBrowserBridgeError.executionFailed(error.localizedDescription)))
                } else {
                    self.finishAction(action: action, message: L("ai.browser.action.scrolled"),
                                      takeover: false, completion: completion)
                }
            }
        case .click, .fill, .select:
            performElementAction(action, snapshot: snapshot, completion: completion)
        case .wait:
            let delay = min(max(action.timeout ?? 1.0, 0.1), 10.0)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                self.finishAction(action: action, message: L("ai.browser.action.waited"),
                                  takeover: false, completion: completion)
            }
        }
    }

    private func performElementAction(_ action: AIBrowserActionRequest,
                                      snapshot: AIBrowserElementSnapshot?,
                                      completion: @escaping (Result<AIBrowserActionResult, Error>) -> Void) {
        guard let snapshot, let elementID = action.elementID,
              let expectedURL = snapshot.url?.absoluteString else {
            completion(.failure(AIBrowserBridgeError.invalidRequest)); return
        }
        let request: [String: Any] = [
            "action": action.kind.rawValue,
            "handle": elementID,
            "value": action.value ?? "",
            "expectedURL": expectedURL,
            "navigationVersion": snapshot.navigationVersion
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: request),
              let json = String(data: data, encoding: .utf8) else {
            completion(.failure(AIBrowserBridgeError.invalidRequest)); return
        }
        ensureExtractionInstalled { [weak self] error in
            guard let self else { return }
            if let error { completion(.failure(error)); return }
            self.webView.evaluateJavaScript("window.__pinbarAIAct ? window.__pinbarAIAct(\(json)) : null") { result, error in
                if let error {
                    completion(.failure(AIBrowserBridgeError.executionFailed(error.localizedDescription)))
                    return
                }
                guard let dict = result as? [String: Any] else {
                    completion(.failure(AIBrowserBridgeError.inaccessible)); return
                }
                if let code = dict["error"] as? String {
                    let message = dict["message"] as? String ?? code
                    if code == "user_takeover" {
                        self.finishAction(action: action, message: message, takeover: true, completion: completion)
                    } else {
                        completion(.failure(AIBrowserBridgeError.executionFailed(message)))
                    }
                    return
                }
                self.aiSnapshots.removeValue(forKey: snapshot.token)
                self.finishAction(action: action, message: L("ai.browser.action.completed"),
                                  takeover: false, completion: completion)
            }
        }
    }

    private func finishAction(action: AIBrowserActionRequest, message: String,
                              takeover: Bool,
                              completion: @escaping (Result<AIBrowserActionResult, Error>) -> Void) {
        cacheCurrentPageForAI()
        currentPage(includeContent: true) { result in
            switch result {
            case .success(let page):
                completion(.success(AIBrowserActionResult(page: page, message: message,
                                                           requiresUserTakeover: takeover)))
            case .failure:
                let page = AIBrowserPage(tabID: self.currentTabID ?? UUID(),
                                         title: self.webView.title, url: self.effectiveCurrentURL)
                completion(.success(AIBrowserActionResult(page: page, message: message,
                                                           requiresUserTakeover: takeover)))
            }
        }
    }

    private func ensureExtractionInstalled(completion: @escaping (Error?) -> Void) {
        webView.evaluateJavaScript(Self.aiExtractionSource) { _, error in completion(error) }
    }

    private static let aiExtractionSource: String = {
        guard let url = Bundle.main.url(forResource: "BrowserAIExtraction", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else {
            return "null"
        }
        return source
    }()
}
