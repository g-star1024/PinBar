import Foundation

enum MCPToolRiskPolicy {
    private static let readPrefixes = ["read", "get", "list", "search", "query", "fetch", "lookup", "find"]
    private static let riskyTerms = [
        "delete", "remove", "destroy", "write", "create", "update", "edit", "send", "post",
        "publish", "execute", "run", "shell", "command", "payment", "pay", "purchase", "order",
        "transfer", "authorize", "approve", "oauth", "token", "secret", "password", "install",
        "upload", "share", "grant", "permission", "merge", "deploy", "删除", "发送", "支付",
        "授权", "执行", "写入", "创建", "更新", "发布", "上传"
    ]

    /// Unknown external tools fail closed: only explicitly read-shaped names and
    /// descriptions are exempt from the one-time approval prompt.
    static func requiresApproval(name: String, description: String?) -> Bool {
        let nameLower = name.lowercased()
        if riskyTerms.contains(where: { nameLower.contains($0) }) { return true }
        let components = nameLower.split(separator: "_").map(String.init)
        let readShaped = components.contains { part in
            readPrefixes.contains { part.hasPrefix($0) }
        }
        let descriptionLower = (description ?? "").lowercased()
        let descriptionRisky = riskyTerms.contains { descriptionLower.contains($0) }
        if readShaped && !descriptionRisky { return false }
        if descriptionRisky { return true }
        return true
    }
}
