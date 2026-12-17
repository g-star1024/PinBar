import Foundation
import CryptoKit

enum AIBrowserActionKind: String, Codable, Equatable, CaseIterable {
    case openTab
    case closeTab
    case navigate
    case back
    case forward
    case reload
    case scroll
    case click
    case fill
    case select
    case wait
}

enum AIBrowserRisk: Int, Comparable {
    case read = 0
    case navigation = 1
    case interaction = 2
    case dangerous = 3
    case forbidden = 4

    static func < (lhs: AIBrowserRisk, rhs: AIBrowserRisk) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct AIBrowserActionRequest {
    var kind: AIBrowserActionKind
    var tabID: UUID?
    var url: URL?
    var elementID: String?
    var value: String?
    var direction: String?
    var amount: Double?
    var timeout: TimeInterval?
    var snapshotToken: String?
    /// Set only by the Agent tool after a one-time user decision.
    var approvalToken: UUID?
    var approvalFingerprint: String?
    /// Presented for approval; never persisted as a standing permission.
    var userGoal: String = ""
}

enum AIBrowserActionPolicy {
    static let maxFillBytes = 20_000
    static let allowedSchemes: Set<String> = ["http", "https"]

    static func risk(for action: AIBrowserActionRequest,
                     element: AIBrowserElement?) -> AIBrowserRisk {
        switch action.kind {
        case .wait, .scroll:
            return .read
        case .back, .forward, .reload, .openTab, .closeTab, .navigate:
            return .navigation
        case .fill, .select, .click:
            break
        }
        guard let element else { return .interaction }
        if element.sensitive { return .forbidden }
        if element.highRisk { return .dangerous }
        return .interaction
    }

    static func validate(_ action: AIBrowserActionRequest,
                         element: AIBrowserElement?,
                         currentURL: URL?) -> Result<Void, AIBrowserBridgeError> {
        if let url = action.url {
            guard let scheme = url.scheme?.lowercased(), allowedSchemes.contains(scheme),
                  url.host != nil else {
                return .failure(.invalidRequest)
            }
            if url.user != nil || url.password != nil { return .failure(.invalidRequest) }
        }
        if action.kind == .navigate && action.url == nil { return .failure(.invalidRequest) }
        if [.click, .fill, .select].contains(action.kind) && action.elementID == nil {
            return .failure(.invalidRequest)
        }
        if action.kind == .fill {
            guard let value = action.value, value.utf8.count <= maxFillBytes else {
                return .failure(.invalidRequest)
            }
            if element?.sensitive == true { return .failure(.inaccessible) }
        }
        if let currentURL, !allowedSchemes.contains(currentURL.scheme?.lowercased() ?? "") {
            return .failure(.inaccessible)
        }
        return .success(())
    }

    static func approvalSummary(_ action: AIBrowserActionRequest,
                                element: AIBrowserElement?,
                                domain: String) -> String {
        let target = element?.label ?? action.url?.absoluteString ?? action.elementID ?? ""
        switch action.kind {
        case .navigate: return L("ai.browser.approve.navigate", target)
        case .openTab: return L("ai.browser.approve.open", target)
        case .closeTab: return L("ai.browser.approve.close_tab")
        case .click: return L("ai.browser.approve.click", target)
        case .fill: return L("ai.browser.approve.fill", target)
        case .select: return L("ai.browser.approve.select", target, action.value ?? "")
        case .back: return L("ai.browser.approve.back")
        case .forward: return L("ai.browser.approve.forward")
        case .reload: return L("ai.browser.approve.reload")
        case .scroll: return L("ai.browser.approve.scroll")
        case .wait: return L("ai.browser.approve.wait")
        }
    }

    static func fingerprint(_ action: AIBrowserActionRequest, domain: String) -> String {
        // Stable canonical representation excluding the approval token and goal.
        let url = action.url?.absoluteString ?? ""
        let valueDigest = action.value.map { value in
            SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
        } ?? ""
        return [action.kind.rawValue, action.tabID?.uuidString ?? "", url,
                action.elementID ?? "", action.snapshotToken ?? "",
                action.direction ?? "", String(action.amount ?? 0),
                valueDigest, domain].joined(separator: "|")
    }

    static func auditDetail(_ action: AIBrowserActionRequest,
                            element: AIBrowserElement?) -> String {
        // Fill values can contain personal data. Record only length and target.
        var parts = ["action=\(action.kind.rawValue)"]
        if let elementID = action.elementID { parts.append("element=\(elementID)") }
        if let label = element?.label { parts.append("label=\(label)") }
        if let url = action.url {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.query = nil
            components?.fragment = nil
            parts.append("url=\(components?.string ?? url.absoluteString)")
        }
        if action.value != nil { parts.append("value_bytes=\(action.value?.utf8.count ?? 0)") }
        return parts.joined(separator: "\n")
    }
}

struct AIBrowserElement: Equatable, Codable {
    let handle: String
    let tag: String
    let kind: String
    let label: String
    let sensitive: Bool
    let highRisk: Bool
    let enabled: Bool
}

struct AIBrowserElementSnapshot: Equatable, Codable {
    let token: String
    let tabID: UUID
    let url: URL?
    let navigationVersion: Int
    let elements: [AIBrowserElement]
}

struct AIBrowserActionResult: Equatable {
    let page: AIBrowserPage
    let message: String
    let requiresUserTakeover: Bool
}

protocol BrowserAIActionProviding: BrowserAIReadProviding {
    func cachedElement(snapshotToken: String, elementID: String) -> AIBrowserElement?
    func snapshotElements(tabID: UUID?,
                          completion: @escaping (Result<AIBrowserElementSnapshot, Error>) -> Void)
    func perform(_ action: AIBrowserActionRequest,
                 completion: @escaping (Result<AIBrowserActionResult, Error>) -> Void)
}
