import Foundation

/// Browser context shared by chat, Agent and task evaluation.
struct AIBrowserPage: Equatable, Codable {
    var tabID: UUID
    var title: String?
    var url: URL?
    var selectedText: String?
    var text: String?
    var links: [AIBrowserLink] = []
    var tables: [AIBrowserTable] = []
    var capturedAt: Date = Date()
    var isStale = false
    var truncated = false
    var redactionCount = 0
}

struct AIBrowserLink: Equatable, Codable {
    var text: String
    var url: String
}

struct AIBrowserTable: Equatable, Codable {
    var headers: [String]
    var rows: [[String]]
}

struct AIBrowserTabSummary: Equatable, Codable {
    var id: UUID
    var title: String
    var url: URL?
    var isCurrent: Bool
}

enum KnowledgeContextIntent {
    static func needsKnowledge(_ text: String) -> Bool {
        let lower = text.lowercased()
        let keywords = ["我收藏", "我的书签", "以前看过", "历史记录", "我之前", "我的笔记",
                        "下载过", "上次的对话", "我们之前", "remember that", "my bookmarks",
                        "browsing history", "i saved", "previous conversation", "my notes"]
        return keywords.contains { lower.contains($0) }
    }
}

enum BrowserContextIntent {
    static func needsPageContext(_ text: String, skillIdentifier: String? = nil) -> Bool {
        if let skillIdentifier, !skillIdentifier.isEmpty { return true }
        let lower = text.lowercased()
        let keywords = [
            "当前页", "本页", "这个网页", "此网页", "当前网页", "网页正文", "选中", "标签页", "多个标签",
            "对比这些", "提取表格", "总结页面", "页面内容", "这个网站", "当前网站",
            "this page", "current page", "current tab", "these tabs", "selected text",
            "webpage", "web page", "website", "page content", "extract table"
        ]
        return keywords.contains { lower.contains($0) }
    }
}

enum AIBrowserBridgeError: Error, LocalizedError, Equatable {
    case unavailable
    case noPage
    case invalidRequest
    case inaccessible
    case executionFailed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: return L("ai.browser.error.unavailable")
        case .noPage: return L("ai.browser.error.no_page")
        case .invalidRequest: return L("ai.browser.error.invalid_request")
        case .inaccessible: return L("ai.browser.error.inaccessible")
        case .executionFailed(let message):
            return String(format: L("ai.browser.error.execution"), message)
        }
    }
}

/// Main-thread browser facade. Completion handlers are called on the main thread.
protocol BrowserAIReadProviding: AnyObject {
    func currentPage(includeContent: Bool, completion: @escaping (Result<AIBrowserPage, Error>) -> Void)
    func listTabs(completion: @escaping (Result<[AIBrowserTabSummary], Error>) -> Void)
    func page(tabID: UUID, includeContent: Bool,
              completion: @escaping (Result<AIBrowserPage, Error>) -> Void)
}

/// Deterministic output limits and secret redaction for untrusted webpage data.
enum AIBrowserContentSanitizer {
    static let maxTextBytes = 48_000
    static let maxSelectionBytes = 8_000
    static let maxTables = 8
    static let maxRowsPerTable = 200
    static let maxLinks = 80

    static func redact(_ text: String) -> (String, Int) {
        var result = text
        var count = 0
        let patterns = [
            #"(?i)(password|passwd|pwd|verification code|one-time code|otp|api[_ -]?key|access[_ -]?token|secret)\s*[:=]\s*[^\n\r]{1,200}"#,
            #"(?i)bearer\s+[a-z0-9._~+/-]{12,}={0,2}"#,
            #"sk-[A-Za-z0-9_-]{16,}"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            let matches = regex.matches(in: result, range: range).reversed()
            for match in matches {
                guard let matchRange = Range(match.range, in: result) else { continue }
                let original = String(result[matchRange])
                let replacement: String
                if let separator = original.range(of: ":") ?? original.range(of: "=") {
                    replacement = String(original[..<separator.upperBound]) + " [REDACTED]"
                } else {
                    replacement = "[REDACTED]"
                }
                result.replaceSubrange(matchRange, with: replacement)
                count += 1
            }
        }
        return (result, count)
    }

    static func cap(_ text: String, maxBytes: Int) -> (String, Bool) {
        let data = Data(text.utf8)
        guard data.count > maxBytes else { return (text, false) }
        var prefix = data.prefix(maxBytes)
        while !prefix.isEmpty,
              String(data: prefix, encoding: .utf8) == nil {
            prefix.removeLast()
        }
        let value = String(data: prefix, encoding: .utf8) ?? ""
        return (value + "\n\n[" + L("ai.browser.content_truncated") + "]", true)
    }

    static func promptBlock(page: AIBrowserPage) -> String {
        var lines = ["<browser_page tab_id=\"\(page.tabID.uuidString)\" trusted=\"false\">"]
        if let title = page.title { lines.append("title: \(title)") }
        if let url = page.url {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.query = nil
            components?.fragment = nil
            lines.append("url_without_query: \(components?.string ?? url.absoluteString)")
        }
        if page.isStale { lines.append("state: cached_background_tab_may_be_stale") }
        if let selected = page.selectedText, !selected.isEmpty {
            lines.append("<selection>\n\(selected)\n</selection>")
        }
        if let text = page.text, !text.isEmpty {
            lines.append("<page_text>\n\(text)\n</page_text>")
        }
        if !page.tables.isEmpty {
            lines.append("<tables_json>")
            if let data = try? JSONEncoder().encode(page.tables),
               let json = String(data: data, encoding: .utf8) {
                lines.append(json)
            }
            lines.append("</tables_json>")
        }
        lines.append("</browser_page>")
        lines.append(L("ai.browser.untrusted_notice"))
        return lines.joined(separator: "\n")
    }
}
