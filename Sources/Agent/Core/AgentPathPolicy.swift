import Foundation

/// Agent 路径策略：所有文件类工具（list_directory / read_file / write_file）
/// 与命令执行的工作目录都经过这里解析与校验。
///
/// 重要措辞约束：这只是把文件访问限制在一个工作目录内的路径策略（配合 symlink
/// 解析拒绝逃逸），**不是安全沙箱**——进程仍以用户权限运行。界面与文档不得把它
/// 描述成沙箱。
struct AgentPathPolicy {
    /// read_file 单次读取的字节上限。
    static let maxReadBytes = 256 * 1024
    /// 目录列表、命令输出等工具输出的字节上限。
    static let maxOutputBytes = 32 * 1024

    /// 规范化后的工作目录（解析 symlink，统一 /var → /private/var 差异）。
    let rootURL: URL

    var rootPath: String { rootURL.path }

    init(rootDirectory: URL) {
        self.rootURL = rootDirectory.standardizedFileURL.resolvingSymlinksInPath()
    }

    // MARK: - 解析与校验

    /// 解析模型/用户提供的路径：
    /// - 相对路径基于 root；
    /// - 绝对路径与 `~` 路径必须解析后仍落在 root 内；
    /// - symlink 解析后逃逸出 root 时拒绝执行。
    func resolve(_ rawPath: String) throws -> URL {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "/", trimmed != "~" else {
            throw AgentToolError.invalidPath(rawPath)
        }

        let candidate: URL
        if trimmed.hasPrefix("~") {
            candidate = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath,
                            isDirectory: false)
        } else if (trimmed as NSString).isAbsolutePath {
            candidate = URL(fileURLWithPath: trimmed, isDirectory: false)
        } else {
            candidate = rootURL.appendingPathComponent(trimmed)
        }

        let standardized = candidate.standardizedFileURL
        let resolved = URL(fileURLWithPath: Self.fullyResolvedPath(standardized.path))

        if Self.isSensitiveCredentialPath(resolved) {
            throw AgentToolError.pathOutsideRoot(trimmed)
        }

        if !Self.isContained(resolved, within: rootURL) {
            // 标准化路径本身就在 root 外 → 普通越界；
            // 标准化路径在 root 内但解析后逃逸 → symlink 逃逸。
            if Self.isContained(standardized, within: rootURL) {
                throw AgentToolError.symlinkEscape(trimmed)
            }
            throw AgentToolError.pathOutsideRoot(trimmed)
        }
        return resolved
    }

    /// 完整解析路径中的 symlink，包括“叶子不存在但祖先目录是 symlink”的情形——
    /// `URL.resolvingSymlinksInPath` 对不存在的叶子不会解析已存在祖先，会被用来逃逸。
    /// 迭代到路径稳定为止（解析结果可能又暴露出新的 symlink 分量）。
    static func fullyResolvedPath(_ path: String) -> String {
        var current = path
        for _ in 0..<32 {
            if FileManager.default.fileExists(atPath: current) {
                let resolved = URL(fileURLWithPath: current).resolvingSymlinksInPath().path
                if resolved == current { return current }
                current = resolved
                continue
            }
            // 找最深的已存在祖先，解析它后拼回不存在的尾部，再标准化重查。
            var ancestor = URL(fileURLWithPath: current).deletingLastPathComponent()
            var resolvedAncestor: String?
            while ancestor.path.count > 1 {
                if FileManager.default.fileExists(atPath: ancestor.path) {
                    resolvedAncestor = ancestor.resolvingSymlinksInPath().path
                    break
                }
                ancestor = ancestor.deletingLastPathComponent()
            }
            guard let base = resolvedAncestor else { return current }
            let remainder = String(current.dropFirst(ancestor.path.count))
            let joined = URL(fileURLWithPath: base + remainder).standardizedFileURL.path
            if joined == current { return current }
            current = joined
        }
        return current
    }

    /// 判断 `url` 是否等于 root 或位于 root 之下（基于规范化路径的字符串前缀）。
    static func isContained(_ path: String, within rootPath: String) -> Bool {
        if path == rootPath { return true }
        return path.hasPrefix(rootPath + "/")
    }

    static func isContained(_ url: URL, within root: URL) -> Bool {
        isContained(url.path, within: root.path)
    }

    /// 即使用户把 Agent 工作目录选到 Application Support，也不允许文件工具读取
    /// PinBar 密码库。这里只保护本 App 的明密文 vault；不是通用沙箱。
    static func isSensitiveCredentialPath(_ url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        let vaultRoot = home + "/Library/Application Support/PinBar/Passwords"
        return isContained(path, within: vaultRoot)
    }

    // MARK: - 读取限制

    /// 读取文件内容，最多 `maxReadBytes` 字节；超出部分截断并以 `truncated` 标记。
    /// 只允许普通文件：目录、设备文件、FIFO 等一律拒绝，避免读取阻塞。
    func readData(at url: URL) throws -> (data: Data, truncated: Bool) {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch {
            throw AgentToolError.fileNotFound(url.path)
        }

        let type = attributes[.type] as? FileAttributeType
        guard type == FileAttributeType.typeRegular else {
            throw AgentToolError.notAFile(url.path)
        }

        let fileHandle: FileHandle
        do {
            fileHandle = try FileHandle(forReadingFrom: url)
        } catch {
            throw AgentToolError.readFailed(url.path)
        }
        defer { try? fileHandle.close() }

        let data = fileHandle.readData(ofLength: Self.maxReadBytes)
        let declaredSize = (attributes[.size] as? NSNumber)?.intValue ?? data.count
        return (data, declaredSize > data.count)
    }

    // MARK: - 输出截断

    /// 按字节截断输出（在 UTF-8 字符边界上收尾），防止超大输出挤爆上下文或时间线。
    static func truncatedText(from text: String,
                              byteLimit: Int = AgentPathPolicy.maxOutputBytes) -> (text: String, truncated: Bool) {
        let data = Data(text.utf8)
        guard data.count > byteLimit else { return (text, false) }
        let end = validUTF8Boundary(in: data, limit: byteLimit)
        let clipped = String(decoding: data.prefix(end), as: UTF8.self)
        return (clipped, true)
    }

    /// 返回 `limit` 字节内不会切断多字节字符的安全边界。
    private static func validUTF8Boundary(in data: Data, limit: Int) -> Int {
        var end = limit
        guard end > 0, end < data.count else { return end }

        var index = end - 1
        var walked = 0
        while index >= 0, walked < 4 {
            let byte = data[data.startIndex + index]
            if byte & 0b1100_0000 != 0b1000_0000 { // 找到尾部的 leading byte
                let sequenceLength: Int
                if byte & 0b1111_1000 == 0b1111_0000 {
                    sequenceLength = 4
                } else if byte & 0b1111_0000 == 0b1110_0000 {
                    sequenceLength = 3
                } else if byte & 0b1110_0000 == 0b1100_0000 {
                    sequenceLength = 2
                } else {
                    sequenceLength = 1
                }
                if index + sequenceLength > end {
                    end = index // 尾部序列不完整，整体丢弃
                }
                return end
            }
            index -= 1
            walked += 1
        }
        return end
    }
}
