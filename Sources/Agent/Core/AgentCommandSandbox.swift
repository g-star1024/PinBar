import Foundation
import Darwin

/// run_command 的执行边界。工具默认保持兼容模式，App 生产入口使用显式安全设置。
enum AgentCommandExecutionMode: Equatable {
    case compatible
    case workspaceIsolated
}

enum AgentCommandSandboxSetting {
    static let enabledKey = "assistant.agent.commandSandboxEnabled"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: enabledKey) != nil else { return true }
        return defaults.bool(forKey: enabledKey)
    }

    static func setEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: enabledKey)
    }

    static func mode(defaults: UserDefaults = .standard) -> AgentCommandExecutionMode {
        isEnabled(defaults: defaults) ? .workspaceIsolated : .compatible
    }
}

/// 仅包装 run_command 的 Seatbelt 配置，不代表主 App 或其他 Agent 工具已沙箱化。
struct AgentCommandSandbox {
    typealias Mode = AgentCommandExecutionMode

    static let defaultExecutablePath = "/usr/bin/sandbox-exec"

    let mode: Mode
    let executableURL: URL

    init(mode: Mode = .compatible,
         executableURL: URL = URL(fileURLWithPath: defaultExecutablePath)) {
        self.mode = mode
        self.executableURL = executableURL
    }

    init(mode: Mode = .compatible, executablePath: String) {
        self.init(mode: mode, executableURL: URL(fileURLWithPath: executablePath))
    }

    func makeLaunchPlan(command: String, rootURL: URL) throws -> AgentCommandLaunchPlan {
        guard mode == .workspaceIsolated else {
            return AgentCommandLaunchPlan(
                executableURL: URL(fileURLWithPath: "/bin/zsh"),
                arguments: ["-c", command],
                workingDirectoryURL: rootURL,
                isIsolated: false
            )
        }

        // 不允许静默退回 /bin/zsh。即使审批尚未发生，也先明确失败。
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            throw AgentToolError.commandLaunchFailed(
                "sandbox-exec is unavailable at \(executableURL.path); "
                    + "workspaceIsolated commands cannot run without it."
            )
        }

        let canonicalRoot = Self.canonicalRootURL(rootURL)
        return AgentCommandLaunchPlan(
            executableURL: executableURL,
            arguments: ["-p", try Self.profile(rootURL: canonicalRoot), "/bin/zsh", "-c", command],
            workingDirectoryURL: canonicalRoot,
            isIsolated: true
        )
    }

    /// 生成默认拒绝的窄文件/网络规则。工作区祖先只给目录元数据权限用于路径解析，
    /// 不授予目录列举或文件读取；系统目录也只开放命令运行所需的只读部分。
    static func profile(rootURL: URL) throws -> String {
        let root = canonicalRootURL(rootURL)
        guard root.path != "/" else {
            throw AgentToolError.commandLaunchFailed(
                "workspaceIsolated does not allow the filesystem root as its working directory."
            )
        }

        var rules = [
            "(version 1)",
            "(deny default)",
            "(deny network*)",
            "(allow process-fork)",
            "(allow process-exec)",
            "(allow signal (target self))",
            "(allow sysctl-read)"
        ]
        var permittedAncestors = Set<String>()

        func quote(_ path: String) throws -> String {
            // 防止工作区路径中的引号/反斜杠逃逸字符串并注入 SBPL 规则。
            guard !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else {
                throw AgentToolError.commandLaunchFailed(
                    "workspaceIsolated cannot quote a working directory containing control characters."
                )
            }
            let escaped = path
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }

        func allowAncestors(of path: String) throws {
            var ancestor = URL(fileURLWithPath: path).deletingLastPathComponent()
            while true {
                let ancestorPath = ancestor.path
                if permittedAncestors.insert(ancestorPath).inserted {
                    if ancestorPath == "/" {
                        // 根目录仅用于路径解析；允许列举根目录不会暴露用户文件。
                        rules.append("(allow file-read* (literal \"/\"))")
                    } else {
                        rules.append("(allow file-read-metadata (literal \(try quote(ancestorPath))))")
                    }
                }
                if ancestorPath == "/" { break }
                let parent = ancestor.deletingLastPathComponent()
                if parent.path == ancestorPath { break }
                ancestor = parent
            }
        }

        func allowSystemReadSubpath(_ path: String) throws {
            try allowAncestors(of: path)
            rules.append("(allow file-read* (subpath \(try quote(path))))")
        }

        func allowSystemReadLiteral(_ path: String) throws {
            try allowAncestors(of: path)
            rules.append("(allow file-read* (literal \(try quote(path))))")
        }

        for path in [
            "/bin",
            "/sbin",
            "/usr/bin",
            "/usr/sbin",
            "/usr/lib",
            "/usr/libexec",
            "/usr/share",
            "/System/Library",
            "/private/var/db/timezone",
            "/private/etc/paths.d",
            "/private/etc/ssl"
        ] {
            try allowSystemReadSubpath(path)
        }

        for path in [
            "/private/etc/zshenv",
            "/private/etc/zprofile",
            "/private/etc/zshrc",
            "/private/etc/zlogin",
            "/private/etc/zshrc_Apple_Terminal",
            "/private/etc/profile",
            "/private/etc/bashrc",
            "/private/etc/passwd",
            "/private/etc/group",
            "/private/etc/localtime",
            "/private/etc/services",
            "/private/etc/protocols",
            "/private/etc/hosts",
            "/private/etc/resolv.conf",
            "/private/etc/paths"
        ] {
            try allowSystemReadLiteral(path)
        }

        for path in ["/dev/null", "/dev/zero", "/dev/urandom", "/dev/random"] {
            // 不开放整个 /dev subpath，尤其避免经 /dev/fd 访问继承的文件描述符。
            try allowSystemReadLiteral(path)
            rules.append("(allow file-write* (literal \(try quote(path))))")
        }

        try allowAncestors(of: root.path)
        rules.append("(allow file-read* file-write* (literal \(try quote(root.path))))")
        rules.append("(allow file-read* file-write* (subpath \(try quote(root.path))))")
        return rules.joined(separator: "\n")
    }

    static func canonicalRootURL(_ rootURL: URL) -> URL {
        let standardized = rootURL.standardizedFileURL
        guard let resolved = realpath(standardized.path, nil) else { return standardized }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved))
    }
}

struct AgentCommandLaunchPlan {
    let executableURL: URL
    let arguments: [String]
    let workingDirectoryURL: URL
    let isIsolated: Bool
}
