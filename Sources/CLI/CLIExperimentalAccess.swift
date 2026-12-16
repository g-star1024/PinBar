import Foundation

/// 用户对单个 CLI 的“本机实验执行”选择。
///
/// 这些状态只影响 PinBar 是否向当前 AI 会话注册工具，不改变目录中的
/// `releaseAllowed`、`sourceInclusionAllowed` 或任何再分发结论。
/// 商业/专有排除项由 catalog 强制拒绝，不能通过 defaults 覆盖。
struct CLIExperimentalAccess {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = SpaceContext.defaults) {
        self.defaults = defaults
    }

    func isMasterEnabled() -> Bool {
        Preferences.bool(.cliExperimentalToolsEnabled, in: defaults)
    }

    func setMasterEnabled(_ enabled: Bool) {
        Preferences.set(enabled, for: .cliExperimentalToolsEnabled, in: defaults)
    }

    func enabledIDs() -> Set<String> {
        Set(Preferences.stringArray(.cliExperimentalEnabledIDs, in: defaults) ?? [])
    }

    func isEnabled(for entry: CLIAnythingCatalogEntry) -> Bool {
        guard Self.isUserSelectable(entry) else { return false }
        return enabledIDs().contains(entry.id)
    }

    func setEnabled(_ enabled: Bool, for entry: CLIAnythingCatalogEntry) {
        guard Self.isUserSelectable(entry) else { return }
        var ids = enabledIDs()
        if enabled {
            ids.insert(entry.id)
        } else {
            ids.remove(entry.id)
        }
        Preferences.set(ids.sorted(), for: .cliExperimentalEnabledIDs, in: defaults)
        if !enabled {
            var paths = executablePaths()
            paths.removeValue(forKey: entry.id)
            Preferences.set(paths, for: .cliExperimentalExecutablePaths, in: defaults)
        }
    }

    func executablePaths() -> [String: String] {
        Preferences.dictionary(.cliExperimentalExecutablePaths, in: defaults) as? [String: String] ?? [:]
    }

    func executablePath(for entry: CLIAnythingCatalogEntry) -> String? {
        guard Self.isUserSelectable(entry) else { return nil }
        return executablePaths()[entry.id]
    }

    /// 用户明确选择自己安装的可执行文件。空字符串等同于清除。
    func setExecutablePath(_ path: String?, for entry: CLIAnythingCatalogEntry) {
        guard Self.isUserSelectable(entry) else { return }
        var paths = executablePaths()
        let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            paths.removeValue(forKey: entry.id)
        } else {
            paths[entry.id] = trimmed
        }
        Preferences.set(paths, for: .cliExperimentalExecutablePaths, in: defaults)
    }

    /// 排除项永远不可选；其余条目可以进入“用户自行指定本机可执行文件”
    /// 流程，但不代表已有随包资源、版本匹配或许可证 clearance。
    static func isUserSelectable(_ entry: CLIAnythingCatalogEntry) -> Bool {
        !entry.distributionExcluded
            && entry.distributionExclusionReason == nil
            && entry.sourceReviewStatus != "excluded-commercial-license"
    }

    /// 已有固定资源且通过开发 help 探针的条目，可以直接使用 App 内副本。
    static func hasBundledExecutionCandidate(_ entry: CLIAnythingCatalogEntry) -> Bool {
        isUserSelectable(entry)
            && entry.sourceInclusionAllowed
            && entry.sourcePinned
            && entry.executableStatus == "passed-help"
            && entry.appBundlePath != nil
            && entry.versionMatches != false
    }

    /// 外部 CLI 只有在用户显式提供绝对路径后才可执行。绝不根据安装命令
    /// 自动下载、通过 shell 查找或执行 remote installer。
    static func validatedUserExecutable(at rawPath: String) -> URL? {
        guard rawPath.hasPrefix("/"), !rawPath.contains("\0") else { return nil }
        let path = AgentPathPolicy.fullyResolvedPath(rawPath)
        guard path.hasPrefix("/"), !path.isEmpty else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return URL(fileURLWithPath: path).standardizedFileURL
    }
}
