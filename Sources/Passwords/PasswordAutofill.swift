import Foundation
import WebKit

/// 网页消息只携带字段值和文档身份，不携带 DOM、Cookie 或浏览历史。
struct PasswordFormSubmission {
    let requestID: UUID
    let userName: String
    let password: String
    let originURL: URL
    let isMainFrame: Bool

    init(requestID: UUID, userName: String, password: String,
         originURL: URL, isMainFrame: Bool = true) {
        self.requestID = requestID
        self.userName = userName
        self.password = password
        self.originURL = originURL
        self.isMainFrame = isMainFrame
    }

    init?(payload: [String: Any], message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame,
              let body = payload["username"] as? String,
              let password = payload["password"] as? String,
              !password.isEmpty,
              password.count <= 4096,
              body.count <= 1024,
              let requestText = payload["requestID"] as? String,
              let requestID = UUID(uuidString: requestText) else { return nil }
        let origin = message.frameInfo.securityOrigin
        guard !origin.host.isEmpty,
              let url = URL(string: "\(origin.protocol)://\(origin.host)\(origin.port > 0 ? ":\(origin.port)" : "")") else {
            return nil
        }
        self.requestID = requestID
        self.userName = body
        self.password = password
        self.originURL = url
        self.isMainFrame = true
    }
}

/// 填充请求在 App 内重新以 webView.url 校验，不信任 JS 传来的 origin。
struct PasswordFillAuthorization {
    let entryID: UUID
    let requestID: UUID
    let targetURL: URL
}

@MainActor
final class PasswordAutofillCoordinator {
    static let bridgeName = "pinbarPasswordBridge"
    private let vault: PasswordVaultStore
    private var pendingSubmissions: [UUID: PasswordFormSubmission] = [:]
    private var lockObserver: NSObjectProtocol?

    init(vault: PasswordVaultStore = .shared) {
        self.vault = vault
        lockObserver = NotificationCenter.default.addObserver(
            forName: PasswordVaultStore.didLockNotification,
            object: vault, queue: .main
        ) { [weak self] _ in
            // queue:.main 的 block 可能稍后才调度；同步投递到主队列会造成
            // lock() 返回后 pending 仍短暂存在。通知本身在 MainActor 发出。
            MainActor.assumeIsolated {
                self?.pendingSubmissions.removeAll()
            }
        }
    }

    deinit {
        if let lockObserver { NotificationCenter.default.removeObserver(lockObserver) }
    }

    func install(into controller: WKUserContentController, handler: WKScriptMessageHandler) {
        controller.add(handler, name: Self.bridgeName)
        if let source = Self.detectionScript {
            controller.addUserScript(WKUserScript(source: source,
                                                   injectionTime: .atDocumentEnd,
                                                   forMainFrameOnly: true))
        }
    }

    /// 返回需要询问保存的提交；同一 requestID 只处理一次。
    func acceptSubmission(_ submission: PasswordFormSubmission) -> PasswordFormSubmission? {
        guard pendingSubmissions[submission.requestID] == nil else { return nil }
        pendingSubmissions[submission.requestID] = submission
        return submission
    }

    /// Automatic mode is intentionally append-only for a new account. A changed
    /// password for an existing account must be reviewed in the normal prompt.
    @discardableResult
    func saveNewAccountPending(_ requestID: UUID, title: String? = nil) throws -> Bool {
        guard vault.state == .unlocked else {
            pendingSubmissions.removeValue(forKey: requestID)
            throw PasswordVaultError.locked
        }
        guard let submission = pendingSubmissions[requestID] else {
            throw PasswordVaultError.noPendingSubmission
        }
        let existing = vault.matchingEntries(for: submission.originURL).first {
            $0.username == submission.userName
        }
        guard existing == nil else { return false }
        try savePending(requestID, title: title)
        return true
    }

    func savePending(_ requestID: UUID, title: String? = nil) throws {
        guard vault.state == .unlocked else {
            pendingSubmissions.removeValue(forKey: requestID)
            throw PasswordVaultError.locked
        }
        guard let submission = pendingSubmissions.removeValue(forKey: requestID) else {
            throw PasswordVaultError.noPendingSubmission
        }
        let origin = submission.originURL
        let existing = vault.matchingEntries(for: origin).first {
            $0.username == submission.userName
        }
        if var existing {
            existing.password = submission.password
            try vault.update(existing)
        } else {
            try vault.add(PasswordEntry(
                title: title?.isEmpty == false ? title! : (origin.host ?? origin.absoluteString),
                username: submission.userName,
                password: submission.password,
                website: origin.absoluteString
            ))
        }
    }

    func discardPending(_ requestID: UUID) {
        pendingSubmissions.removeValue(forKey: requestID)
    }

    func candidates(for url: URL?) -> [PasswordEntry] {
        guard let url, vault.state == .unlocked else { return [] }
        return vault.matchingEntries(for: url)
    }

    func hasPendingSubmission(_ requestID: UUID) -> Bool {
        pendingSubmissions[requestID] != nil
    }

    func removeAllPendingSubmissions() {
        pendingSubmissions.removeAll()
    }

    /// 只有用户在确认框选择账号后才生成授权。调用方必须再次确认当前 webView URL。
    func authorize(entryID: UUID, for currentURL: URL) -> PasswordFillAuthorization? {
        guard let entry = vault.entries.first(where: { $0.id == entryID }),
              PasswordVaultStore.siteMatches(savedWebsite: entry.website, target: currentURL) else {
            return nil
        }
        return PasswordFillAuthorization(entryID: entryID, requestID: UUID(), targetURL: currentURL)
    }

    func fillScript(for authorization: PasswordFillAuthorization) -> String? {
        guard let entry = vault.entries.first(where: { $0.id == authorization.entryID }),
              PasswordVaultStore.siteMatches(savedWebsite: entry.website,
                                             target: authorization.targetURL) else { return nil }
        let username = Self.jsString(entry.username)
        let password = Self.jsString(entry.password)
        let requestID = Self.jsString(authorization.requestID.uuidString)
        return """
        (() => {
          const result = window.__pinbarFillPassword(\(username), \(password), \(requestID));
          return result;
        })();
        """
    }

    private static func jsString(_ value: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [value], options: [.fragmentsAllowed])
        let array = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return String(array.dropFirst().dropLast())
    }

    static let detectionScript: String? = {
        guard let url = Bundle.main.url(forResource: "PasswordFormDetection", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return source
    }()
}
