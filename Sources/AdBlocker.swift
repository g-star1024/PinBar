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

    // MARK: - 内置离线基础规则（v0.3.0：零网络即刻生效，与在线列表叠加）

    /// 覆盖最常见广告/弹窗域名的精简内置规则；首次启动无网络也能拦截
    private static let builtinRulesJSON: String = {
        var rules: [String] = []
        // JSON 文本组装：正则里的 \ 必须双重转义（\ → \\），随后再转义引号
        func jsonEscape(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
        }
        func block(_ filter: String) {
            let f = jsonEscape(filter)
            rules.append("{\"trigger\":{\"url-filter\":\"\(f)\",\"url-filter-is-case-sensitive\":false},\"action\":{\"type\":\"block\"}}")
        }
        func css(_ filter: String, _ selector: String) {
            let f = jsonEscape(filter)
            let s = jsonEscape(selector)
            rules.append("{\"trigger\":{\"url-filter\":\"\(f)\",\"url-filter-is-case-sensitive\":false},\"action\":{\"type\":\"css-display-none\",\"selector\":\"\(s)\"}}")
        }
        // 通用广告脚本/iframe 域
        ["googlesyndication\\.com", "googletagmanager\\.com/gtag", "doubleclick\\.net",
         "googleadservices\\.com", "adservice\\.google\\.", "pagead2\\.googlesyndication",
         "adnxs\\.com", "criteo\\.com", "criteo\\.net", "taboola\\.com", "outbrain\\.com",
         "zedo\\.com", "pubmatic\\.com", "rubiconproject\\.com", "openx\\.net",
         "smartadserver\\.com", "adcolony\\.com", "unityads\\.unity3d\\.com",
         "applovin\\.com", "ironsrc\\.com", "vungle\\.com", "chartboost\\.com",
         "cnzz\\.com", "mmstat\\.com", "alicdn\\.com/page/mtb",
         "pos\\.baidu\\.com", "cpro\\.baidu\\.com", "hm\\.baidu\\.com/hm\\.js",
         "tanx\\.com", "getui\\.com", "gogudus\\.com",
         "atm\\.youku\\.com", "pstatp\\.com/tt", "snssdk\\.com/list",
         "umi\\.ui\\.douyin", "effectivemeasure\\.net", "scorecardresearch\\.com",
         "quantserve\\.com", "hotjar\\.com", "mouseflow\\.com", "fullstory\\.com"
        ].forEach(block)
        // 常见页面广告位 CSS 隐藏
        [".*": "ins.adsbygoogle, iframe[id^='google_ads'], div[id^='div-gpt-ad'],"
            + " div[class^='ad-display'], div[id^='ad-'], .ad-banner, .ad-container,"
            + " .adsbygoogle, .ad-slot, .sponsor-box, .promoted-content"
        ].forEach { css($0.key, $0.value) }
        return "[\(rules.joined(separator: ","))]"
    }()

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

    /// 挂载规则到指定 controller（对后续导航生效）。
    /// 内置基础规则永久挂载（零网络）；在线列表 7 天 freshness，失败退回缓存。
    func apply(to controller: WKUserContentController, completion: (() -> Void)? = nil) {
        let group = DispatchGroup()

        // ① 内置离线规则：只编译一次，进程内复用
        group.enter()
        Self.compileBuiltinOnce { list in
            if let list {
                DispatchQueue.main.async { controller.add(list) }
            }
            group.leave()
        }

        // ② 在线规则列表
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

    /// 内置规则编译缓存（进程级单飞，避免每次建 WebView 重复编译）
    private static var builtinList: WKContentRuleList?
    private static var builtinCompiling = false
    private static var builtinPending: [(WKContentRuleList?) -> Void] = []

    private static func compileBuiltinOnce(_ completion: @escaping (WKContentRuleList?) -> Void) {
        if let builtinList {
            completion(builtinList)
            return
        }
        builtinPending.append(completion)
        guard !builtinCompiling else { return }
        builtinCompiling = true
        guard let store = WKContentRuleListStore.default() else {
            builtinPending.forEach { $0(nil) }; builtinPending.removeAll()
            return
        }
        store.compileContentRuleList(
            forIdentifier: "pinbar_builtin_min",
            encodedContentRuleList: builtinRulesJSON
        ) { list, error in
            DispatchQueue.main.async {
                builtinList = list
                builtinCompiling = false
                builtinPending.forEach { $0(list) }
                builtinPending.removeAll()
                if list == nil {
                    NSLog("PinBar builtin rules compile failed: "
                          + (error?.localizedDescription ?? "-"))
                }
            }
        }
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
        let session = URLSession(configuration: ProxySettings.makeURLSessionConfiguration(ephemeral: true))
        session.dataTask(with: url) { data, _, error in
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
