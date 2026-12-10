import Foundation

/// 脚本管理弹层中的单行视图数据。
struct ScriptOverlayEntry: Equatable {
    let id: UUID
    let name: String
    let detail: String
    let source: String
    /// 脚本自身的真实启用状态（与规则是否命中相互独立）。
    let enabled: Bool
    /// 目录脚本的启停无法持久化，禁用开关；库脚本可切换。
    let canToggle: Bool
}

/// 当前页脚本弹层的纯逻辑模型：只负责规则匹配、计数与搜索过滤，
/// 不依赖 AppKit / ScriptStore 单例，便于单元测试。
struct ScriptOverlayListModel: Equatable {
    let entries: [ScriptOverlayEntry]

    var runningCount: Int {
        entries.filter(\.enabled).count
    }

    var totalCount: Int {
        entries.count
    }

    /// 搜索框过滤：空查询返回全量，否则按名称/描述/来源做大小写不敏感包含匹配。
    func applyingSearch(_ query: String) -> [ScriptOverlayEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return entries }
        let needle = trimmed.lowercased()
        return entries.filter { entry in
            entry.name.lowercased().contains(needle)
                || entry.detail.lowercased().contains(needle)
                || entry.source.lowercased().contains(needle)
        }
    }

    /// 依据当前页 URL 过滤出规则命中的脚本。
    /// - Parameters:
    ///   - scripts: 库脚本与目录脚本合并后的全量脚本。
    ///   - url: 当前 WebView 的页面 URL。
    ///   - toggleableIDs: 可持久化启停的库脚本 id 集合；不在集合内的视为目录脚本。
    static func build(from scripts: [UserScript],
                      url: URL?,
                      toggleableIDs: Set<UUID>) -> ScriptOverlayListModel {
        guard let url, isSupportedScheme(url) else {
            return ScriptOverlayListModel(entries: [])
        }
        let href = url.absoluteString
        let entries = scripts.compactMap { script -> ScriptOverlayEntry? in
            // 强制 enabled:true 判断“规则是否命中当前页”，真实开关态另读 script.enabled，
            // 这样被用户停用的脚本仍会出现在列表里，方便重新开启。
            let matched = ScriptMatching.isAllowed(
                url: href,
                isMainFrame: true,
                enabled: true,
                matchPatterns: script.matchPatterns,
                includes: script.includePatterns,
                excludeMatches: script.excludeMatchPatterns,
                excludes: script.excludePatterns,
                noframes: script.noframes)
            guard matched else { return nil }
            return ScriptOverlayEntry(
                id: script.id,
                name: script.name,
                detail: script.description?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    ? script.description! : "",
                source: sourceLabel(for: script),
                enabled: script.enabled,
                canToggle: toggleableIDs.contains(script.id))
        }
        return ScriptOverlayListModel(entries: entries)
    }

    /// 弹层只展示普通网页与本地 file 页面的脚本，about/blank 等内部页面不展示。
    private static func isSupportedScheme(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https" || scheme == "file"
    }

    /// 来源文案：库脚本展示版本或域名，目录脚本展示文件名，具体本地化在控制器层完成。
    private static func sourceLabel(for script: UserScript) -> String {
        guard let sourceURL = script.sourceURL, let url = URL(string: sourceURL) else {
            return ""
        }
        if url.isFileURL {
            return url.lastPathComponent
        }
        return url.host ?? url.absoluteString
    }
}
