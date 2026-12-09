import Foundation

/// 站点级防护豁免（v0.6.2）：
/// 对指纹敏感、一旦注入 scriptlet / 拦截资源 / 改写指纹就会白屏或报错的重型 SPA
/// （典型：x.com 的 failedScript=i18n），提供「内置 + 手动」双轨豁免。
/// 命中豁免时，广告 scriptlet、网络拦截规则、防跟踪、指纹防护、URL 参数清洗全部停用，
/// 让页面运行在与 Safari 一致的环境里。
enum SiteProtection {

    /// 内置豁免的根域：这些站点已知会被 abort scriptlet / 跟踪拦截 / 指纹改写打断 JS 模块链。
    /// 命中根域及其全部子域时默认豁免，用户仍可在本站设置里手动重新启用广告拦截。
    static let builtinSensitiveRoots: Set<String> = [
        "x.com", "twitter.com", "twimg.com"
    ]

    /// 归一化主机名：转小写、去前导 www.
    private static func bareHost(_ host: String?) -> String? {
        guard let host = host?.lowercased().trimmingCharacters(in: .whitespaces) else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// 是否命中内置敏感站点（根域或其子域）
    static func isBuiltinSensitive(host: String?) -> Bool {
        guard let bare = bareHost(host) else { return false }
        return builtinSensitiveRoots.contains { root in
            bare == root || bare.hasSuffix("." + root)
        }
    }

    /// 该站点是否应豁免全部增强防护。
    /// 优先级：用户在本站设置里的显式选择 > 内置敏感站点默认豁免 > 不豁免。
    static func isPaused(host: String?) -> Bool {
        guard let host else { return false }
        if let explicit = SiteOverrides.override(forHost: host)?.blockAds {
            // 用户显式关闭（false）= 停用防护；显式打开（true）= 即使内置敏感站也照常拦截
            return !explicit
        }
        return isBuiltinSensitive(host: host)
    }
}
