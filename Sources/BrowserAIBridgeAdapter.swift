import Cocoa
import WebKit

extension BrowserViewController: BrowserAIReadProviding {
    private enum AssociatedKeys {
        static var cache = "pinbar.ai.pageCache"
        static var registration = "pinbar.ai.registration"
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

    private static let aiExtractionSource: String = {
        guard let url = Bundle.main.url(forResource: "BrowserAIExtraction", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else {
            return "null"
        }
        return source
    }()
}
