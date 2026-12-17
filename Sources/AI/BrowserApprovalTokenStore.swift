import Foundation

/// One-time, action-bound approvals. Tokens live only in memory.
final class AIBrowserApprovalTokenStore {
    private var tokens: [UUID: String] = [:]

    func issue(fingerprint: String) -> UUID {
        let token = UUID()
        tokens[token] = fingerprint
        return token
    }

    func consume(token: UUID?, fingerprint: String) -> Bool {
        guard let token, let expected = tokens[token], expected == fingerprint else { return false }
        tokens.removeValue(forKey: token)
        return true
    }

    func removeAll() { tokens.removeAll() }
}
