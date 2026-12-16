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
        bumpAuthorizationRevision()
    }

    func enabledIDs() -> Set<String> {
        Set(Preferences.stringArray(.cliExperimentalEnabledIDs, in: defaults) ?? [])
    }

    func isEnabled(for entry: CLIAnythingCatalogEntry) -> Bool {
        guard Self.isUserSelectable(entry), !isHidden(entry) else { return false }
        return enabledIDs().contains(entry.id)
    }

    /// - Parameter useBundledCandidate: 普通“启用”在有内置候选时为 true，
    ///   会清除旧的外部路径，确保按钮语义与实际执行来源一致。外部程序选择
    ///   流程传 false，以保留用户刚刚显式选择的路径。
    func setEnabled(_ enabled: Bool,
                    for entry: CLIAnythingCatalogEntry,
                    useBundledCandidate: Bool = true) {
        guard Self.isUserSelectable(entry), !isHidden(entry) else { return }
        var ids = enabledIDs()
        if enabled {
            ids.insert(entry.id)
            if useBundledCandidate && Self.hasBundledExecutionCandidate(entry) {
                var paths = executablePaths()
                paths.removeValue(forKey: entry.id)
                Preferences.set(paths, for: .cliExperimentalExecutablePaths, in: defaults)
            }
        } else {
            ids.remove(entry.id)
            var paths = executablePaths()
            paths.removeValue(forKey: entry.id)
            Preferences.set(paths, for: .cliExperimentalExecutablePaths, in: defaults)
        }
        Preferences.set(ids.sorted(), for: .cliExperimentalEnabledIDs, in: defaults)
        bumpAuthorizationRevision()
    }

    func hiddenIDs() -> Set<String> {
        Set(Preferences.stringArray(.cliExperimentalHiddenIDs, in: defaults) ?? [])
    }

    func isHidden(_ entry: CLIAnythingCatalogEntry) -> Bool {
        hiddenIDs().contains(entry.id)
    }

    /// 从“我的 CLI 列表”移除。只撤销本机授权/路径并隐藏目录条目，
    /// 不删除 App 包内 catalog、审计证据或固定资源；禁止项同样可隐藏。
    func setHidden(_ hidden: Bool, for entry: CLIAnythingCatalogEntry) {
        var hiddenIDs = hiddenIDs()
        if hidden {
            hiddenIDs.insert(entry.id)
            var enabled = enabledIDs()
            enabled.remove(entry.id)
            Preferences.set(enabled.sorted(), for: .cliExperimentalEnabledIDs, in: defaults)
            var paths = executablePaths()
            paths.removeValue(forKey: entry.id)
            Preferences.set(paths, for: .cliExperimentalExecutablePaths, in: defaults)
        } else {
            hiddenIDs.remove(entry.id)
        }
        Preferences.set(hiddenIDs.sorted(), for: .cliExperimentalHiddenIDs, in: defaults)
        bumpAuthorizationRevision()
    }

    @discardableResult
    func setEnabledBatch(_ enabled: Bool,
                         for entries: [CLIAnythingCatalogEntry]) -> [CLIAnythingCatalogEntry] {
        var changed: [CLIAnythingCatalogEntry] = []
        for entry in entries where !isHidden(entry) {
            if enabled {
                guard Self.isUserSelectable(entry), executionSourceAvailable(entry) else { continue }
                // 有内置候选时批量启用固定使用内置副本；只有无内置候选、
                // 但用户已经显式选择并验证外部程序的条目才保留 external。
                setEnabled(true, for: entry,
                           useBundledCandidate: Self.hasBundledExecutionCandidate(entry))
            } else {
                setEnabled(false, for: entry)
            }
            changed.append(entry)
        }
        return changed
    }

    func executionSourceAvailable(_ entry: CLIAnythingCatalogEntry) -> Bool {
        if let path = executablePath(for: entry) {
            return Self.validatedUserExecutable(at: path) != nil
        }
        return Self.hasBundledExecutionCandidate(entry)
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
        guard Self.isUserSelectable(entry), !isHidden(entry) else { return }
        var paths = executablePaths()
        let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            paths.removeValue(forKey: entry.id)
        } else {
            paths[entry.id] = trimmed
        }
        Preferences.set(paths, for: .cliExperimentalExecutablePaths, in: defaults)
        bumpAuthorizationRevision()
    }

    private func bumpAuthorizationRevision() {
        let key = Preferences.Key.cliExperimentalAuthorizationRevision.rawValue
        defaults.set(defaults.integer(forKey: key) &+ 1, forKey: key)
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

    /// 生成计划与审批后启动之间的授权快照。任何开关、单项状态或外部路径
    /// 变化都会产生不同 token；旧审批不能在撤销后（即使又重新启用）复活。
    func executionAuthorizationToken(for entry: CLIAnythingCatalogEntry) -> String? {
        guard Self.isUserSelectable(entry), !isHidden(entry),
              isMasterEnabled(), isEnabled(for: entry) else {
            return nil
        }
        let revision = defaults.integer(
            forKey: Preferences.Key.cliExperimentalAuthorizationRevision.rawValue
        )
        if let path = executablePath(for: entry) {
            guard Self.validatedUserExecutable(at: path) != nil else { return nil }
            return "\(revision):external:\(path)"
        }
        guard Self.hasBundledExecutionCandidate(entry) else { return nil }
        return "\(revision):bundled:\(entry.appBundlePath ?? "")"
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
