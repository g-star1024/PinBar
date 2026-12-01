import Foundation

/// 按站点覆盖设置（P0）：每个 host 可覆盖 UA / 广告拦截开关 / 缩放；
/// 未覆盖的字段沿用全局设置。存 UserDefaults JSON。
struct SiteOverride: Codable {
    var userAgent: String?
    var blockAds: Bool?
    var zoom: Double?
    var enabled = true
}

enum SiteOverrides {

    private static let key = "pinbar.siteOverrides"
    private static let defaults = UserDefaults.standard

    private static var all: [String: SiteOverride] {
        get {
            guard let data = defaults.data(forKey: key),
                  let map = try? JSONDecoder().decode([String: SiteOverride].self, from: data)
            else { return [:] }
            return map
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    static func override(forHost host: String?) -> SiteOverride? {
        guard let host else { return nil }
        let value = all[host] ?? all[host.dropFirst(4).description]   // www. 归一
        return value?.enabled == true ? value : nil
    }

    static func set(_ value: SiteOverride?, forHost host: String) {
        var map = all
        if let value { map[host] = value } else { map.removeValue(forKey: host) }
        all = map
    }
}

/// 让 KeyPath 写 nil 可用（UA/blockAds/zoom 都是 Optional 字段）
extension SiteOverrides {
    static func clearUA(host: String) {
        mutate(host) { $0.userAgent = nil }
    }
    static func clearAds(host: String) {
        mutate(host) { $0.blockAds = nil }
    }
    static func setUA(_ ua: String?, host: String) {
        mutate(host) { $0.userAgent = ua }
    }
    static func setAds(_ block: Bool?, host: String) {
        mutate(host) { $0.blockAds = block }
    }
    static func setZoom(_ zoom: Double?, host: String) {
        mutate(host) { $0.zoom = zoom }
    }
    private static func mutate(_ host: String, _ change: (inout SiteOverride) -> Void) {
        var map = all
        var value = map[host] ?? SiteOverride()
        change(&value)
        let empty = value.userAgent == nil && value.blockAds == nil && value.zoom == nil
        if empty { map.removeValue(forKey: host) } else { map[host] = value }
        all = map
    }
}

extension SiteOverrides {
    /// 配置导入/导出（P1）
    static func exportPayload() -> Data? {
        try? JSONEncoder().encode(all)
    }
    static func importPayload(_ data: Data) -> Bool {
        guard let map = try? JSONDecoder().decode([String: SiteOverride].self, from: data)
        else { return false }
        all = map
        return true
    }
}

/// 配置传输（P1）：本站设置 + 用户脚本 + 广告白名单 打包为单个 JSON
enum ConfigTransfer {

    private struct Payload: Codable {
        var siteOverrides: Data
        var scripts: [UserScript]
        var whitelist: [String]
    }

    static func exportData() -> Data? {
        let payload = Payload(
            siteOverrides: SiteOverrides.exportPayload() ?? Data("{}".utf8),
            scripts: ScriptStore.shared.scripts,
            whitelist: AdBlocker.shared.whitelistedHosts)
        return try? JSONEncoder().encode(payload)
    }

    @discardableResult
    static func importData(_ data: Data) -> Bool {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return false }
        _ = SiteOverrides.importPayload(payload.siteOverrides)
        // 脚本按 id 合并（保留本地新增）
        var existing = ScriptStore.shared.scripts
        for script in payload.scripts where !existing.contains(where: { $0.id == script.id }) {
            existing.append(script)
        }
        ScriptStore.shared.replaceScripts(existing)
        // 白名单取并集
        let merged = Set(AdBlocker.shared.whitelistedHosts).union(payload.whitelist).sorted()
        UserDefaults.standard.set(merged, forKey: "pinbar.adBlockWhitelist")
        return true
    }
}
