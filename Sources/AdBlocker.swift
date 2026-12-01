import WebKit

/// AdBlock（对标 MenubarX ADBlocker）：
/// eyeo EasyList 过滤规则 → WKContentRuleList。
/// 优先复用已编译列表（启动零网络），7 天后过期再拉取更新；
/// 编译完成后回调，调用方重载页面让首屏也生效。
final class AdBlocker {

    static let shared = AdBlocker()
    private init() {}

    var isEnabled: Bool {
        get { Preferences.bool(.adBlockEnabled) }
        set { Preferences.set(newValue, for: .adBlockEnabled) }
    }

    private static let ruleLists: [(id: String, url: String)] = [
        ("easylist_min",
         "https://gitlab.com/eyeo/filterlists/contentblockerlists/-/raw/master/easylist_min_content_blocker.json"),
        ("easylist_china",
         "https://gitlab.com/eyeo/filterlists/contentblockerlists/-/raw/master/easylist+easylistchina-minified.json")
    ]

    /// 规则缓存有效期：一周（对标 MenubarX kUpdateRuleListTimestamp）
    private static let timestampKey = "pinbar.adBlockRuleTimestamp"
    private static let whitelistKey = "pinbar.adBlockWhitelist"
    private static let maxAge: TimeInterval = 7 * 24 * 3600

    private let store: WKContentRuleListStore? = WKContentRuleListStore.default()

    // MARK: - 站点白名单

    var whitelistedHosts: [String] {
        UserDefaults.standard.stringArray(forKey: Self.whitelistKey) ?? []
    }

    /// 白名单判断（`*.example.com` 匹配所有子域）
    func isWhitelisted(host: String) -> Bool {
        whitelistedHosts.contains { pattern in
            if pattern == host { return true }
            if pattern.hasPrefix("*.") {
                let suffix = String(pattern.dropFirst(1))   // ".example.com"
                return host.hasSuffix(suffix) || host == String(pattern.dropFirst(2))
            }
            return false
        }
    }

    func toggleWhitelist(_ host: String) {
        var list = whitelistedHosts
        if let index = list.firstIndex(of: host) {
            list.remove(at: index)
        } else {
            list.append(host)
        }
        UserDefaults.standard.set(list, forKey: Self.whitelistKey)
    }

    /// 当前站点是否应启用拦截
    func shouldBlock(host: String?) -> Bool {
        guard isEnabled else { return false }
        guard let host else { return true }
        return !isWhitelisted(host: host)
    }

    /// 挂载规则到指定 controller（对后续导航生效）
    func apply(to controller: WKUserContentController, completion: (() -> Void)? = nil) {
        let group = DispatchGroup()
        for rule in Self.ruleLists {
            group.enter()
            loadRule(identifier: rule.id, urlString: rule.url) { list in
                if let list {
                    DispatchQueue.main.async { controller.add(list) }
                }
                group.leave()
            }
        }
        group.notify(queue: .main) { completion?() }
    }

    // MARK: - 加载 / 编译

    private func loadRule(identifier: String, urlString: String,
                          completion: @escaping (WKContentRuleList?) -> Void) {
        guard let store else { completion(nil); return }
        store.lookUpContentRuleList(forIdentifier: identifier) { [weak self] cached, _ in
            guard let self else { completion(nil); return }
            let stamp = UserDefaults.standard.double(forKey: Self.timestampKey)
            let isFresh = stamp > 0 && Date().timeIntervalSince1970 - stamp < Self.maxAge
            if let cached, isFresh {
                completion(cached)
                return
            }
            self.downloadAndCompile(identifier: identifier,
                                    urlString: urlString,
                                    cached: cached,
                                    completion: completion)
        }
    }

    private func downloadAndCompile(identifier: String, urlString: String,
                                    cached: WKContentRuleList?,
                                    completion: @escaping (WKContentRuleList?) -> Void) {
        guard let url = URL(string: urlString) else {
            completion(cached)
            return
        }
        guard let store else { completion(cached); return }
        URLSession.shared.dataTask(with: url) { data, _, error in
            guard error == nil, let data,
                  let json = String(data: data, encoding: .utf8) else {
                NSLog("PinBar AdBlock fetch failed: \(urlString)")
                completion(cached)   // 网络失败时退回旧规则
                return
            }
            store.compileContentRuleList(
                forIdentifier: identifier,
                encodedContentRuleList: json
            ) { list, compileError in
                guard let list, compileError == nil else {
                    NSLog("PinBar AdBlock compile failed: "
                          + (compileError?.localizedDescription ?? "-"))
                    completion(cached)
                    return
                }
                UserDefaults.standard.set(Date().timeIntervalSince1970,
                                          forKey: Self.timestampKey)
                completion(list)
            }
        }.resume()
    }
}
