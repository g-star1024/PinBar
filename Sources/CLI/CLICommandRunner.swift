import Foundation

enum CLIRiskLevel: String, Codable {
    case readOnly
    case writes
    case high
    case unknown

    /// 上游静态扫描的 low 只代表未命中危险 API，不能据此把第三方命令
    /// 当作已证明的只读操作。只有显式 readOnly 才可能进入只读例外。
    static func from(catalogRisk rawValue: String) -> CLIRiskLevel {
        switch rawValue.lowercased() {
        case "readonly", "read-only": return .readOnly
        case "medium": return .writes
        case "high": return .high
        default: return .unknown
        }
    }
}

struct CLICommandSpec: Equatable {
    let executableURL: URL
    let arguments: [String]
    let workingDirectory: URL
    let risk: CLIRiskLevel
    let requiresNetwork: Bool
    let environment: [String: String]

    init(executableURL: URL, arguments: [String], workingDirectory: URL,
         risk: CLIRiskLevel, requiresNetwork: Bool = false,
         environment: [String: String] = [:]) {
        self.executableURL = executableURL
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.risk = risk
        self.requiresNetwork = requiresNetwork
        self.environment = environment
    }

    var displayCommand: String {
        ([executableURL.path] + arguments).map(Self.shellPreviewQuote).joined(separator: " ")
    }

    private static func shellPreviewQuote(_ value: String) -> String {
        guard value.range(of: #"^[A-Za-z0-9_./:=@+,%-]+$"#, options: .regularExpression) != nil else {
            return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        return value
    }
}

struct CLIExecutionRecord: Codable, Equatable {
    let id: UUID
    let toolID: String
    let startedAt: Date
    let finishedAt: Date
    let exitCode: Int32
    let timedOut: Bool
    let cancelled: Bool
    let risk: String
    let decision: String
    let commandPreview: String
    let workingDirectory: String
    let outputSummary: String
}

enum CLICommandError: Error, Equatable, LocalizedError {
    case invalidExecutable
    case invalidWorkingDirectory
    case pathOutsideWorkspace
    case highRiskApprovalRequired
    case authorizationRevoked
    case rejected
    case launchFailed(String)
    case timedOut
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidExecutable: return "CLI 可执行文件无效。"
        case .invalidWorkingDirectory: return "工作目录无效。"
        case .pathOutsideWorkspace: return "路径超出当前授权工作目录。"
        case .highRiskApprovalRequired: return "高风险命令需要逐次确认。"
        case .authorizationRevoked: return "授权已变更或撤销，本次命令未启动。"
        case .rejected: return "用户已拒绝执行。"
        case .launchFailed(let message): return "CLI 启动失败：\(message)"
        case .timedOut: return "CLI 执行超时，进程组已终止。"
        case .cancelled: return "CLI 已取消，进程组已终止。"
        }
    }
}

/// CLI 权限中心。只读命令也必须位于授权目录；网络、凭据和未知风险一律逐次确认。
@MainActor
final class CLIPermissionPolicy {
    private(set) var authorizedRoots: [URL]
    private let sessionID: UUID

    init(authorizedRoots: [URL], sessionID: UUID = UUID()) {
        self.authorizedRoots = authorizedRoots.map {
            URL(fileURLWithPath: AgentPathPolicy.fullyResolvedPath($0.path)).standardizedFileURL
        }
        self.sessionID = sessionID
    }

    /// 返回是否需要逐次确认。工作目录越界或指向 PinBar 凭据库时直接拒绝，
    /// 即使用户批准也不执行。绝对路径、父目录和疑似网络参数会提升为需确认；
    /// 批准后仅代表本次命令获得显式授权，不形成目录级永久豁免。
    func authorize(spec: CLICommandSpec) throws -> Bool {
        let root = URL(fileURLWithPath: AgentPathPolicy.fullyResolvedPath(spec.workingDirectory.path))
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw CLICommandError.invalidWorkingDirectory
        }
        guard authorizedRoots.contains(where: { AgentPathPolicy.isContained(root, within: $0) }) else {
            throw CLICommandError.pathOutsideWorkspace
        }
        guard !AgentPathPolicy.isSensitiveCredentialPath(root) else {
            throw CLICommandError.pathOutsideWorkspace
        }
        if spec.risk != .readOnly || spec.requiresNetwork { return true }
        // 路径类参数必须确认；普通文件名、--help 等可走只读例外。
        return spec.arguments.contains { Self.requiresExplicitApproval($0) }
    }

    static func requiresExplicitApproval(_ argument: String) -> Bool {
        if argument.hasPrefix("/") || argument.hasPrefix("~")
            || argument == "." || argument == ".."
            || argument.hasPrefix("./") || argument.hasPrefix("../")
            || argument.contains("/../") || argument.hasSuffix("/..") {
            return true
        }
        if argument.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*://"#, options: .regularExpression) != nil {
            return true
        }
        if argument.range(of: #"(?i)^(--?(?:url|host|endpoint|base-url|proxy|token|password|api-key)(?:=|$))"#,
                          options: .regularExpression) != nil {
            return true
        }
        return false
    }

    /// CLI 的 `working_directory` 参数只接受当前工作区内的相对目录。
    func validatePath(_ rawPath: String, root: URL) throws -> URL {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("/"), !trimmed.hasPrefix("~"),
              !trimmed.split(separator: "/").contains(".."),
              trimmed.range(of: "\0") == nil else {
            throw CLICommandError.pathOutsideWorkspace
        }
        let policy = AgentPathPolicy(rootDirectory: root)
        let resolved: URL
        do {
            resolved = try policy.resolve(trimmed)
        } catch AgentToolError.invalidPath(let path) {
            throw AgentToolError.invalidPath(CLIAuditLog.redact(path))
        } catch AgentToolError.pathOutsideRoot(let path) {
            throw AgentToolError.pathOutsideRoot(CLIAuditLog.redact(path))
        } catch AgentToolError.symlinkEscape(let path) {
            throw AgentToolError.symlinkEscape(CLIAuditLog.redact(path))
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw CLICommandError.invalidWorkingDirectory
        }
        return resolved
    }
}

/// 审计不记录完整环境变量、stdin 或原始命令中的疑似密钥。
actor CLIAuditLog {
    static let shared = CLIAuditLog()
    private let fileURL: URL?
    private var records: [CLIExecutionRecord] = []

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let directory = support.appendingPathComponent("PinBar/CLI", isDirectory: true)
            try? FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try? FileManager.default.setAttributes([.posixPermissions: 0o700],
                                                   ofItemAtPath: directory.path)
            self.fileURL = directory.appendingPathComponent("audit.jsonl")
        }
    }

    func append(_ record: CLIExecutionRecord) {
        records.append(record)
        if let directory = fileURL?.deletingLastPathComponent() {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700],
                                                   ofItemAtPath: directory.path)
        }
        guard let fileURL,
              let data = try? JSONEncoder.cliAudit.encode(record) else { return }
        var line = data
        line.append(0x0a)
        if FileManager.default.fileExists(atPath: fileURL.path),
           let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: fileURL, options: [.atomic, .completeFileProtectionUnlessOpen])
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600],
                                               ofItemAtPath: fileURL.path)
    }

    func recent(limit: Int = 100) -> [CLIExecutionRecord] {
        Array(records.suffix(limit))
    }

    static func redact(_ text: String) -> String {
        var result = text
        // 替换串只保留整个匹配中应保留的前缀。`$1` 在不同 pattern 中可能
        // 指向完整前缀或仅指向 key 名，因此统一使用单独的 prefix 捕获组。
        let patterns = [
            (#"(?i)(authorization\s*:\s*bearer\s+)[^\s\"']+"#, "$1[REDACTED]"),
            (#"(?i)((?:api[_-]?key|access[_-]?token|token|secret|password|passwd)\s*[=:]\s*)[^\s\"',}]+"#, "$1[REDACTED]"),
            (#"(?i)(--?(?:api[_-]?key|access[_-]?token|token|secret|password|passwd)(?:=|\s+))(?:\"[^\"]*\"|'[^']*'|[^\s\"',}]+)"#, "$1[REDACTED]"),
            (#"(?i)(\"[A-Za-z0-9_-]*?(?:api[_-]?key|access[_-]?token|refresh[_-]?token|id[_-]?token|authorization|token|secret|password|passwd)\"\s*:\s*\")[^\"]*(\"?)"#, "$1[REDACTED]$2"),
            (#"(?i)(\"[A-Za-z0-9_-]*?(?:api[_-]?key|access[_-]?token|refresh[_-]?token|id[_-]?token|authorization|token|secret|password|passwd)\"\s*:\s*)[^\s\",}]+"#, "$1[REDACTED]"),
            (#"(?i)sk-[A-Za-z0-9_-]{8,}"#, "[REDACTED]")
        ]
        for (pattern, template) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(
                in: result, range: range,
                withTemplate: template
            )
        }
        return result
    }
}

private extension JSONEncoder {
    static var cliAudit: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var cliAudit: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
