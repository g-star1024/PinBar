import WebKit
import Foundation

/// AdBlock（对标 MenubarX ADBlocker）：
/// eyeo EasyList 过滤规则 → WKContentRuleList。
/// 优先复用已编译列表（启动零网络），7 天后过期再拉取更新；
/// 编译完成后回调，调用方重载页面让首屏也生效。
final class AdBlocker {

    static let shared = AdBlocker()

    private init() {
        let legacyTimestamp = SpaceContext.defaults.double(forKey: Self.timestampKey)
        store.migrateLegacySuccessTimestamp(legacyTimestamp)
    }

    var isEnabled: Bool {
        get { Preferences.bool(.adBlockEnabled) }
        set { Preferences.set(newValue, for: .adBlockEnabled) }
    }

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
        // 末尾追加机器人验证放行规则（同列表内 ignore-previous-rules 压过上面的 block）
        return BotChallengeBypass.appendingExceptions(to: "[\(rules.joined(separator: ","))]")
    }()

    /// 旧版本所有在线列表共用的缓存有效期与时间戳；现迁移为每列表独立状态。
    private static let timestampKey = "pinbar.adBlockRuleTimestamp"
    private static let whitelistKey = "pinbar.adBlockWhitelist"
    private static let maxAge: TimeInterval = 7 * 24 * 3600
    private static let userRulesIdentifier = "pinbar_user_rules_v1"

    private let store = AdblockSubscriptionStore.shared
    private let contentStore: WKContentRuleListStore? = WKContentRuleListStore.default()
    private lazy var sessionConfiguration: URLSessionConfiguration = {
        let configuration = ProxySettings.makeURLSessionConfiguration(ephemeral: true)
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 45
        configuration.urlCache = nil
        return configuration
    }()

    // MARK: - 站点白名单 / 站点开关

    var whitelistedHosts: [String] {
        SpaceContext.defaults.stringArray(forKey: Self.whitelistKey) ?? []
    }

    private func normalizedWhitelistHost(_ host: String) -> String {
        (try? AdblockDomainMatcher.normalize(host)) ?? host.lowercased()
    }

    private func whitelistPattern(_ pattern: String, matches host: String) -> Bool {
        let normalized = pattern.lowercased()
        if normalized.hasPrefix("*.") {
            let root = String(normalized.dropFirst(2))
            return host == root || host.hasSuffix("." + root)
        }
        return host == normalized
    }

    /// 白名单判断（`*.example.com` 匹配根域及所有子域）
    func isWhitelisted(host: String) -> Bool {
        let host = normalizedWhitelistHost(host)
        return whitelistedHosts.contains {
            whitelistPattern($0, matches: host)
        }
    }

    func toggleWhitelist(_ host: String) {
        let normalizedHost = normalizedWhitelistHost(host)
        var list = whitelistedHosts
        if isWhitelisted(host: normalizedHost) {
            // 移除所有覆盖当前主机的精确/通配项，避免菜单看似关闭却仍命中。
            list.removeAll { whitelistPattern($0, matches: normalizedHost) }
        } else {
            list.append(normalizedHost)
        }
        SpaceContext.defaults.set(list, forKey: Self.whitelistKey)
    }

    /// 全局开关优先；白名单始终禁用；站点覆盖可在非白名单站点显式开关。
    func shouldBlock(host: String?) -> Bool {
        guard isEnabled else { return false }
        guard let host else { return true }
        if let siteOverride = SiteOverrides.override(forHost: host)?.blockAds {
            return siteOverride && !isWhitelisted(host: host)
        }
        return !isWhitelisted(host: host)
    }

    // MARK: - 订阅与更新状态查询

    var subscriptions: [AdblockSubscription] { store.subscriptions }
    var listStates: [AdblockListState] { store.allListStates }

    func listState(forListID id: String) -> AdblockListState? {
        guard store.subscription(id: id) != nil else { return nil }
        return store.state(forListID: id)
    }

    func addCustomSubscription(name: String? = nil, urlString: String) throws -> AdblockSubscription {
        try store.addSubscription(name: name, urlString: urlString)
    }

    func setSubscriptionEnabled(_ enabled: Bool, id: String) {
        store.setSubscriptionEnabled(enabled, id: id)
    }

    func removeCustomSubscription(id: String) throws {
        try store.removeSubscription(id: id)
    }

    /// 手动立即更新所有启用中的列表；停用列表不会发起请求。
    func updateAllNow(includingDisabled: Bool = false,
                      completion: @escaping (AdblockUpdateResult) -> Void) {
        let lists = store.subscriptions.filter { includingDisabled || $0.isEnabled }
        guard !lists.isEmpty else {
            completion(AdblockUpdateResult())
            return
        }

        let group = DispatchGroup()
        var result = AdblockUpdateResult()
        for subscription in lists {
            group.enter()
            refresh(subscription, force: true) { list, error in
                if let error {
                    result.failedIDs.append(subscription.id)
                    result.failures[subscription.id] = error.localizedDescription
                    if list != nil { result.cachedFallbackIDs.append(subscription.id) }
                } else {
                    result.updatedIDs.append(subscription.id)
                }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self else {
                completion(result)
                return
            }
            // 整批更新只发一次，避免每个列表成功都触发页面重建。
            if !result.updatedIDs.isEmpty {
                NotificationCenter.default.post(name: .adblockStoreDidChange, object: self.store)
            }
            completion(result)
        }
    }

    /// 手动强制更新单个列表，包括当前已停用的列表。
    func updateSubscriptionNow(id: String,
                               completion: @escaping (Result<AdblockListState, Error>) -> Void) {
        guard let subscription = store.subscription(id: id) else {
            completion(.failure(AdblockError.listNotFound))
            return
        }
        refresh(subscription, force: true) { [weak self] list, error in
            guard let self else { return }
            if let error {
                completion(.failure(error))
            } else if list != nil {
                NotificationCenter.default.post(name: .adblockStoreDidChange, object: self.store)
                completion(.success(self.store.state(forListID: id)))
            } else {
                completion(.failure(AdblockError.contentStoreUnavailable))
            }
        }
    }

    // MARK: - 挂载规则

    /// 挂载规则到指定 controller（对后续导航生效）。
    /// - Parameter host: 当前站点。传入后会应用站点广告覆盖与白名单；nil 时只判断全局开关。
    /// 内置基础规则永久挂载（零网络）；在线列表 7 天 freshness，失败退回缓存。
    func apply(to controller: WKUserContentController,
               host: String? = nil,
               completion: (() -> Void)? = nil) {
        guard shouldBlock(host: host) else {
            completion?()
            return
        }

        for script in scriptletUserScripts(for: host) {
            controller.addUserScript(script)
        }

        let group = DispatchGroup()

        // ① 内置离线规则：只编译一次，进程内复用
        group.enter()
        Self.compileBuiltinOnce { list in
            if let list {
                DispatchQueue.main.async { controller.add(list) }
            }
            group.leave()
        }

        // ② 在线规则列表（含自定义订阅）
        for subscription in store.subscriptions where subscription.isEnabled {
            group.enter()
            loadRule(subscription) { list in
                if let list {
                    DispatchQueue.main.async { controller.add(list) }
                }
                group.leave()
            }
        }

        // ③ 用户域名拦截 + 域名 CSS 隐藏
        let userSignature = store.currentUserRulesSignature
        if !userSignature.isEmpty {
            group.enter()
            loadUserRules(signature: userSignature) { list in
                if let list {
                    DispatchQueue.main.async { controller.add(list) }
                }
                group.leave()
            }
        } else {
            store.clearUserRulesCompileFailure()
        }

        group.notify(queue: .main) { completion?() }
    }

    /// 当前站点允许广告过滤时返回有限 scriptlet 注入脚本。
    /// 脚本内部仍会按 location.hostname 匹配每条规则，并注入主框架与子框架。
    func scriptletUserScripts(for host: String?) -> [WKUserScript] {
        guard shouldBlock(host: host) else { return [] }
        guard let script = AdblockScriptletFactory.userScript(rules: store.scriptletRules) else {
            return []
        }
        return [script]
    }

    var userRulesFailureReason: String? { store.userRulesFailureReason }

    // MARK: - 在线列表加载 / 编译

    private var activeListLoads: Set<String> = []
    private var forceRequestedListIDs: Set<String> = []
    private var listCompletions: [String: [(WKContentRuleList?, Error?) -> Void]] = [:]
    /// 仅记录本进程确实拿到 WKContentRuleList 的订阅，避免把历史更新时间误报为“已加载”。
    private var loadedRuleListIDs: Set<String> = []
    private var builtinRulesAvailable = false

    var ruleReadiness: (loaded: Int, total: Int) {
        let enabledSubscriptions = store.subscriptions.filter(\.isEnabled)
        let loadedSubscriptions = enabledSubscriptions.filter {
            loadedRuleListIDs.contains($0.id)
        }.count
        return ((builtinRulesAvailable ? 1 : 0) + loadedSubscriptions,
                1 + enabledSubscriptions.count)
    }

    private func loadRule(_ subscription: AdblockSubscription,
                          completion: @escaping (WKContentRuleList?) -> Void) {
        refresh(subscription, force: false) { list, _ in completion(list) }
    }

    private func refresh(_ subscription: AdblockSubscription,
                         force: Bool,
                         completion: @escaping (WKContentRuleList?, Error?) -> Void) {
        let id = subscription.id
        if force { forceRequestedListIDs.insert(id) }
        if activeListLoads.contains(id) {
            listCompletions[id, default: []].append(completion)
            return
        }
        activeListLoads.insert(id)
        listCompletions[id] = [completion]
        store.setUpdating(true, forListID: id)

        guard let contentStore else {
            failList(subscription, cached: nil,
                     error: AdblockError.contentStoreUnavailable)
            return
        }

        contentStore.lookUpContentRuleList(forIdentifier: id) { [weak self] cached, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                let forceUpdate = self.forceRequestedListIDs.contains(id)
                if !forceUpdate, let cached, self.isFresh(subscription) {
                    self.finishList(id: id, list: cached, error: nil)
                    return
                }
                self.downloadAndCompile(subscription, cached: cached)
            }
        }
    }

    private func isFresh(_ subscription: AdblockSubscription) -> Bool {
        let legacyTimestamp = SpaceContext.defaults.double(forKey: Self.timestampKey)
        let success = store.state(forListID: subscription.id).lastSuccessAt
            ?? (subscription.isBuiltIn && legacyTimestamp > 0
                ? Date(timeIntervalSince1970: legacyTimestamp)
                : nil)
        guard let success else { return false }
        return Date().timeIntervalSince(success) < Self.maxAge
    }

    private func downloadAndCompile(_ subscription: AdblockSubscription,
                                    cached: WKContentRuleList?) {
        let id = subscription.id
        store.markAttempt(forListID: id)
        guard let normalizedURL = try? AdblockSubscriptionStore.normalizedSubscriptionURL(
            subscription.urlString
        ), let url = URL(string: normalizedURL) else {
            failList(subscription, cached: cached, error: AdblockError.invalidURL)
            return
        }

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("PinBar/1.0", forHTTPHeaderField: "User-Agent")
        if let etag = store.state(forListID: id).version, !etag.isEmpty,
           etag.rangeOfCharacter(from: .newlines) == nil {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }

        let downloader = AdblockSubscriptionDownloader(
            configuration: sessionConfiguration
        ) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    NSLog("PinBar AdBlock fetch failed for \(id): \(error.localizedDescription)")
                    self.failList(subscription, cached: cached,
                                  error: AdblockError.network(error.localizedDescription))
                    return
                }
                if let finalURL = response?.url,
                   (try? AdblockSubscriptionStore.normalizedSubscriptionURL(
                    finalURL.absoluteString)) == nil {
                    self.failList(subscription, cached: cached,
                                  error: AdblockError.invalidResponse("订阅重定向到了不安全的 URL"))
                    return
                }
                let http = response as? HTTPURLResponse
                if http?.statusCode == 304 {
                    guard let cached else {
                        self.failList(subscription, cached: nil,
                                      error: AdblockError.invalidResponse(
                                        "服务器返回 304，但本地没有可用编译缓存"))
                        return
                    }
                    let previous = self.store.state(forListID: id)
                    let etag = http?.value(forHTTPHeaderField: "ETag") ?? previous.version
                    if self.store.subscription(id: id) != nil {
                        self.store.recordSuccess(forListID: id,
                                                 ruleCount: previous.ruleCount,
                                                 version: etag)
                    }
                    self.finishList(id: id, list: cached, error: nil)
                    return
                }
                if let http, !(200...299).contains(http.statusCode) {
                    let reason = "订阅下载失败：HTTP \(http.statusCode)"
                    self.failList(subscription, cached: cached,
                                  error: AdblockError.invalidResponse(reason))
                    return
                }
                guard let data, let json = String(data: data, encoding: .utf8) else {
                    self.failList(subscription, cached: cached,
                                  error: AdblockError.invalidResponse("订阅内容不是有效的 UTF-8 文本"))
                    return
                }

                let ruleCount = AdblockRuleCompiler.ruleCount(in: data)
                let etag = http?.value(forHTTPHeaderField: "ETag")
                guard let contentStore = self.contentStore else {
                    self.failList(subscription, cached: cached,
                                  error: AdblockError.contentStoreUnavailable)
                    return
                }
                contentStore.compileContentRuleList(
                    forIdentifier: id,
                    encodedContentRuleList: BotChallengeBypass.appendingExceptions(to: json)
                ) { list, compileError in
                    DispatchQueue.main.async {
                        if let list, compileError == nil {
                            if self.store.subscription(id: id) != nil {
                                self.store.recordSuccess(forListID: id,
                                                         ruleCount: ruleCount,
                                                         version: etag)
                                // 仅内置列表更新旧全局键，避免自定义列表影响旧版 freshness。
                                if subscription.isBuiltIn {
                                    SpaceContext.defaults.set(Date().timeIntervalSince1970,
                                                              forKey: Self.timestampKey)
                                }
                            }
                            self.finishList(id: id, list: list, error: nil)
                            return
                        }

                        let reason = compileError?.localizedDescription ?? "规则编译失败"
                        NSLog("PinBar AdBlock compile failed for \(id): \(reason)")
                        let error = AdblockError.compilationFailed(reason)
                        if self.store.subscription(id: id) != nil {
                            self.store.recordFailure(forListID: id, reason: reason)
                        }
                        // 新规则编译失败：继续使用 lookUp 得到的旧编译列表。
                        self.finishList(id: id, list: cached, error: error)
                    }
                }
            }
        }
        downloader.start(with: request)
    }

    private func failList(_ subscription: AdblockSubscription,
                          cached: WKContentRuleList?,
                          error: Error) {
        let reason = error.localizedDescription
        if store.subscription(id: subscription.id) != nil {
            store.recordFailure(forListID: subscription.id, reason: reason)
        }
        finishList(id: subscription.id, list: cached, error: error)
    }

    private func finishList(id: String, list: WKContentRuleList?, error: Error?) {
        if list != nil {
            loadedRuleListIDs.insert(id)
        }
        activeListLoads.remove(id)
        forceRequestedListIDs.remove(id)
        store.setUpdating(false, forListID: id)
        let callbacks = listCompletions.removeValue(forKey: id) ?? []
        for callback in callbacks { callback(list, error) }
    }

    // MARK: - 用户规则编译

    private struct UserRuleRequest {
        let signature: String
        let json: String
        var completions: [(WKContentRuleList?) -> Void]
    }

    private var userRuleRequests: [String: UserRuleRequest] = [:]
    private var userRuleActiveSignature: String?
    private var userRuleList: WKContentRuleList?
    private var userRuleCompiledSignature: String?

    private func loadUserRules(signature: String,
                               completion: @escaping (WKContentRuleList?) -> Void) {
        if userRuleCompiledSignature == signature, let userRuleList,
           userRuleActiveSignature == nil {
            completion(userRuleList)
            return
        }
        if userRuleRequests[signature] != nil {
            userRuleRequests[signature]?.completions.append(completion)
            return
        }

        let json: String
        do {
            json = try AdblockRuleCompiler.userRulesJSON(domainRules: store.domainRules,
                                                         cssRules: store.cssRules)
        } catch {
            store.recordUserRulesCompileFailure(error.localizedDescription)
            completion(nil)
            return
        }
        userRuleRequests[signature] = UserRuleRequest(
            signature: signature, json: json, completions: [completion]
        )
        beginNextUserRuleRequest()
    }

    /// 每个签名独立排队，避免 A 编译途中改成 B 后，B 的 controller 错挂 A 的列表。
    private func beginNextUserRuleRequest() {
        guard userRuleActiveSignature == nil, !userRuleRequests.isEmpty else { return }
        let currentSignature = store.currentUserRulesSignature
        let signature = userRuleRequests[currentSignature] != nil
            ? currentSignature
            : userRuleRequests.keys.sorted().first!
        userRuleActiveSignature = signature
        guard let request = userRuleRequests[signature] else { return }

        guard let contentStore else {
            store.recordUserRulesCompileFailure(
                AdblockError.contentStoreUnavailable.localizedDescription
            )
            finishUserRuleRequest(signature: signature, list: nil)
            return
        }

        contentStore.lookUpContentRuleList(
            forIdentifier: Self.userRulesIdentifier
        ) { [weak self] cached, _ in
            DispatchQueue.main.async {
                guard let self, self.userRuleActiveSignature == signature,
                      self.userRuleRequests[signature] != nil else { return }
                if let cached, self.store.compiledUserRulesSignature == signature {
                    self.userRuleList = cached
                    self.userRuleCompiledSignature = signature
                    self.store.recordUserRulesCompileSuccess(signature: signature)
                    self.finishUserRuleRequest(signature: signature, list: cached)
                    return
                }
                self.compileUserRules(signature: signature,
                                      json: request.json,
                                      cached: cached)
            }
        }
    }

    private func compileUserRules(signature: String,
                                  json: String,
                                  cached: WKContentRuleList?) {
        guard let contentStore else {
            store.recordUserRulesCompileFailure(
                AdblockError.contentStoreUnavailable.localizedDescription
            )
            finishUserRuleRequest(signature: signature, list: cached)
            return
        }
        contentStore.compileContentRuleList(
            forIdentifier: Self.userRulesIdentifier,
            encodedContentRuleList: BotChallengeBypass.appendingExceptions(to: json)
        ) { [weak self] list, error in
            DispatchQueue.main.async {
                guard let self, self.userRuleActiveSignature == signature,
                      self.userRuleRequests[signature] != nil else { return }
                if let list, error == nil {
                    self.userRuleList = list
                    self.userRuleCompiledSignature = signature
                    self.store.recordUserRulesCompileSuccess(signature: signature)
                    self.finishUserRuleRequest(signature: signature, list: list)
                    return
                }

                let reason = error?.localizedDescription ?? "用户规则编译失败"
                NSLog("PinBar user adblock rules compile failed: \(reason)")
                self.store.recordUserRulesCompileFailure(reason)
                // 新规则失败时，仅把上一版可编译列表交给本次调用。
                self.finishUserRuleRequest(signature: signature, list: cached)
            }
        }
    }

    private func finishUserRuleRequest(signature: String, list: WKContentRuleList?) {
        guard let request = userRuleRequests.removeValue(forKey: signature) else { return }
        if userRuleActiveSignature == signature {
            userRuleActiveSignature = nil
        }
        for completion in request.completions { completion(list) }
        beginNextUserRuleRequest()
    }

    // MARK: - 内置规则编译缓存（进程级单飞）

    private static var builtinList: WKContentRuleList? {
        didSet {
            guard builtinList != nil else { return }
            DispatchQueue.main.async {
                AdBlocker.shared.builtinRulesAvailable = true
            }
        }
    }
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
            builtinCompiling = false
            builtinPending.forEach { $0(nil) }
            builtinPending.removeAll()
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
}

// MARK: - 用户规则便捷 API（供后续设置/元素选择器 UI 直接调用）

extension AdBlocker {

    var userDomainRules: [AdblockDomainRule] { store.domainRules }
    var userCSSRules: [AdblockCSSRule] { store.cssRules }
    var userScriptletRules: [AdblockScriptletRule] { store.scriptletRules }
    var elementPickerJavaScript: String { AdblockElementPicker.javaScript }

    @discardableResult
    func addDomainRule(_ domain: String) throws -> AdblockDomainRule {
        try store.addDomainRule(domain)
    }

    func removeDomainRule(id: UUID) {
        store.removeDomainRule(id: id)
    }

    func setDomainRuleEnabled(_ enabled: Bool, id: UUID) {
        store.setDomainRuleEnabled(enabled, id: id)
    }

    @discardableResult
    func addCSSRule(host: String, selector: String) throws -> AdblockCSSRule {
        try store.addCSSRule(host: host, selector: selector)
    }

    /// 元素选择器回调的落库入口：host + CSS selector → 当前域名隐藏规则。
    @discardableResult
    func hidePickedElement(host: String, selector: String) throws -> AdblockCSSRule {
        try store.addCSSRule(host: host, selector: selector)
    }

    func removeCSSRule(id: UUID) {
        store.removeCSSRule(id: id)
    }

    func setCSSRuleEnabled(_ enabled: Bool, id: UUID) {
        store.setCSSRuleEnabled(enabled, id: id)
    }

    @discardableResult
    func addScriptletRule(domain: String, name: String,
                          arguments: [String]) throws -> AdblockScriptletRule {
        try store.addScriptletRule(domain: domain, name: name, arguments: arguments)
    }

    func removeScriptletRule(id: UUID) {
        store.removeScriptletRule(id: id)
    }

    func setScriptletRuleEnabled(_ enabled: Bool, id: UUID) {
        store.setScriptletRuleEnabled(enabled, id: id)
    }
}

/// 流式限制订阅体积，避免超大响应被完整读入内存。
private final class AdblockSubscriptionDownloader: NSObject, URLSessionDataDelegate {
    private static let maximumBytes = 32 * 1024 * 1024

    private let callback: (Data?, URLResponse?, Error?) -> Void
    private let configuration: URLSessionConfiguration
    private lazy var session: URLSession = {
        URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()
    private var receivedData = Data()
    private var response: URLResponse?
    private var finished = false

    init(configuration: URLSessionConfiguration,
         completion: @escaping (Data?, URLResponse?, Error?) -> Void) {
        self.configuration = configuration
        callback = completion
        super.init()
    }

    func start(with request: URLRequest) {
        session.dataTask(with: request).resume()
    }

    private func finish(data: Data? = nil, error: Error? = nil) {
        guard !finished else { return }
        finished = true
        let payload = data ?? receivedData
        session.finishTasksAndInvalidate()
        callback(payload, response, error)
    }

    func urlSession(_ session: URLSession,
                    dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        self.response = response
        if response.expectedContentLength > Int64(Self.maximumBytes) {
            finish(error: AdblockError.invalidResponse("订阅内容超过 32 MB 大小限制"))
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession,
                    dataTask: URLSessionDataTask,
                    didReceive data: Data) {
        receivedData.append(data)
        if receivedData.count > Self.maximumBytes {
            dataTask.cancel()
            finish(error: AdblockError.invalidResponse("订阅内容超过 32 MB 大小限制"))
        }
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        finish(error: error)
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url,
              (try? AdblockSubscriptionStore.normalizedSubscriptionURL(
                url.absoluteString)) != nil else {
            task.cancel()
            finish(error: AdblockError.invalidResponse("订阅重定向到了不安全的 URL"))
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
