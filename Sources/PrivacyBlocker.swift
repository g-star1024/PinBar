import WebKit

/// 隐私保护 + 防跟踪（v0.3.0 PinBar 自有实现）：
/// ① 已知跟踪器域名 → WKContentRuleList 拦截（内置离线规则，零网络生效），
///    验证码/风控域名通过 unless-domain 白名单永不拦截
/// ② 指纹防护 JS：canvas / AudioContext 稳定加噪（默认关闭，开启时也保持会话内自洽）
/// ③ URL 跟踪参数清洗（utm_* / fbclid / gclid 等，导航前重写）
/// 注意：不再注入 navigator.doNotTrack——强制 DNT 本身就是风控异常信号。
final class PrivacyBlocker {

    static let shared = PrivacyBlocker()
    private init() {}

    var isEnabled: Bool {
        Preferences.privacyProtectionEnabled      // 指纹防护 + 参数清洗（默认关闭）
    }

    var antiTrackingEnabled: Bool {
        Preferences.antiTrackingEnabled           // 跟踪器域名拦截
    }

    private static let ruleIdentifier = "pinbar_privacy_block"

    /// 验证码 / 风控 / 设备凭证域名白名单：即使开启防跟踪也绝不拦截。
    /// 点选、滑块等验证码依赖这些域名上报行为轨迹与设备凭证，拦截会导致服务端复核失败。
    /// 使用 WKContentRuleList 的 unless-domain，支持 * 通配子域。
    static let captchaAllowlistDomains: [String] = [
        // 腾讯防水墙 / 天御
        "*captcha.qq.com", "*t.captcha.qq.com", "*captcha.gtimg.com",
        "*ssl.captcha.qq.com", "*pingjs.qq.com", "*turing.captcha.qcloud.com",
        // 极验
        "*geetest.com", "*geevisit.com", "*static.geetest.com",
        // 阿里 / 阿里云盾 / 淘宝
        "*aliyuncs.com", "*alicdn.com", "*tbcdn.cn", "*mmstat.com",
        "*ynuf.alipay.com", "*cf.aliyun.com",
        // 网易易盾
        "*163.com", "*126.net", "*dun.163.com", "*nos.netease.com",
        // 百度
        "*baidu.com", "*bdstatic.com", "*bdimg.com",
        // Google reCAPTCHA / hCaptcha / Cloudflare Turnstile
        "*recaptcha.net", "*gstatic.com", "*google.com",
        "*hcaptcha.com", "*challenges.cloudflare.com"
    ]

    /// 常见跟踪 / 数据分析域名（内置子集，够轻量且离线可用）
    private static let trackerHostPatterns: [String] = [
        "google-analytics\\.com", "analytics\\.google\\.com", "googletagmanager\\.com/gtag/js",
        "connect\\.facebook\\.net", "facebook\\.com/tr", "pixel\\.facebook\\.com",
        "b97\\.scorecardresearch\\.com", "sb\\.scorecardresearch\\.com",
        "hotjar\\.io", "static\\.hotjar\\.com", "mixpanel\\.com", "segment\\.io", "segment\\.com/analytics",
        "amplitude\\.com", "fullstory\\.com", "mouseflow\\.com", "clarity\\.ms",
        "matomo\\.cloud", "matomo\\.php", "piwik\\.org", "yandex\\.ru/metrika",
        "top100\\.ru", "cnzz\\.com", "hum\\.humstat\\.com", "umeng\\.com", "umeng\\.co",
        "appsflyer\\.com", "adjust\\.com", "branch\\.io", "kochava\\.com",
        "sentry\\.io/api", "bugsnag\\.com", "track\\.aliyun\\.com", "glis\\.paipai",
        "beacon\\.qq\\.com", "report\\.qq\\.com", "tcss\\.qq\\.com",
        "hm\\.baidu\\.com", "ma\\.baidu\\.com", "eclick\\.baidu\\.com"
    ]

    /// 需从 URL 中清洗的常见跟踪参数前缀 / 全名
    private static let trackingParamNames: Set<String> = [
        "fbclid", "gclid", "gbraid", "wbraid", "dclid", "msclkid", "twclid",
        "yclid", "igshid", "mc_cid", "mc_eid", "_ga", "_gl", "spm", "scm",
        "clickid", "ttclid", "bd_vid", "soodle_id", "ref_src", "ref_url"
    ]
    private static let trackingParamPrefixes = ["utm_", "hsa_", "pk_", "mtm_", "otr_"]

    private var compiledList: WKContentRuleList?
    private var pendingCompilations: [(WKContentRuleList?) -> Void] = []

    // MARK: - 跟踪器域名拦截规则

    /// 将拦截规则挂到 controller（仅当防跟踪开启）
    func apply(to controller: WKUserContentController) {
        guard antiTrackingEnabled else { return }
        compileIfNeeded { [weak controller] list in
            guard let list, let controller else { return }
            controller.add(list)
        }
    }

    private func compileIfNeeded(_ completion: @escaping (WKContentRuleList?) -> Void) {
        if let compiledList { completion(compiledList); return }
        pendingCompilations.append(completion)
        if pendingCompilations.count > 1 { return }

        var rules: [String] = []
        // 白名单域名 JSON 数组：每条 block 规则都用 unless-domain 排除验证码/风控域名
        let allowlistJSON = "[" + Self.captchaAllowlistDomains
            .map { "\"" + $0.replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
            .joined(separator: ",") + "]"
        // JSON 文本组装：正则里的 \ 必须双重转义；resource-type 不指定 = 拦截全部资源类型
        for pattern in Self.trackerHostPatterns {
            let escaped = pattern
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            rules.append("{\"trigger\":{\"url-filter\":\"\(escaped)\","
                + "\"unless-domain\":\(allowlistJSON)},"
                + "\"action\":{\"type\":\"block\"}}")
        }
        // 末尾追加机器人验证放行规则（同列表 ignore-previous-rules，与 unless-domain 双保险）
        let finalJSON = BotChallengeBypass.appendingExceptions(to: "[\(rules.joined(separator: ","))]")
        guard let store = WKContentRuleListStore.default() else {
            pendingCompilations.forEach { $0(nil) }; pendingCompilations.removeAll()
            return
        }
        store.compileContentRuleList(forIdentifier: Self.ruleIdentifier,
                                     encodedContentRuleList: finalJSON) { list, error in
            DispatchQueue.main.async {
                self.compiledList = list
                self.pendingCompilations.forEach { $0(list) }
                self.pendingCompilations.removeAll()
                if list == nil {
                    NSLog("PinBar privacy rules compile failed: "
                          + (error?.localizedDescription ?? "-"))
                }
            }
        }
    }

    // MARK: - URL 跟踪参数清洗

    /// 移除 URL 中的跟踪参数；无变化时返回原串
    func cleanURL(_ raw: String) -> String {
        guard isEnabled, var components = URLComponents(string: raw),
              let queryItems = components.queryItems, !queryItems.isEmpty else { return raw }
        let filtered = queryItems.filter { item in
            let name = item.name.lowercased()
            if Self.trackingParamNames.contains(name) { return false }
            return !Self.trackingParamPrefixes.contains { name.hasPrefix($0) }
        }
        guard filtered.count != queryItems.count else { return raw }
        components.queryItems = filtered.isEmpty ? nil : filtered
        return components.url?.absoluteString ?? raw
    }

    // MARK: - 指纹防护 JS（WebTweaks 注入，默认关闭）

    /// document-start 注入：给 canvas / 音频读数加噪。
    /// 关键原则——加噪必须「自洽」：
    /// ① 使用页面级稳定种子的确定性 PRNG，同一次访问内多次采样结果一致，
    ///    避免随机噪声导致指纹前后矛盾（这本身就是机器人信号，会被验证码风控判负）；
    /// ② 不再覆写 WebGL 厂商/渲染器：返回真实 GPU 信息，杜绝 "PinBar Protected"
    ///    这类真机不可能出现的字符串，保证与 UA、平台特征一致。
    static let fingerprintShield = """
    (() => {
      if (window.__pinbarPrivacy) return;
      // 机器人验证页（Cloudflare/Turnstile 等）一律不加噪：任何 canvas/音频改写都会
      // 破坏其设备可信证据链，导致验证永久转圈。检测器在本脚本之前已注入。
      if (window.__pinbarIsBotChallenge && window.__pinbarIsBotChallenge()) return;
      window.__pinbarPrivacy = true;
      // 页面级一次性种子 + 确定性 PRNG（mulberry32），全程读数稳定
      let seed = (Date.now() ^ ((Math.random() * 0xffffffff) >>> 0)) >>> 0;
      const rand = () => {
        seed |= 0; seed = (seed + 0x6D2B79F5) | 0;
        let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
        t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
        return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
      };
      const noise = () => (rand() - 0.5) * 0.000001;
      // Canvas 指纹：固定的 1px 偏移在本页内恒定，读数可复现
      const dx = rand() * 2 | 0, dy = rand() * 2 | 0;
      const origToDataURL = HTMLCanvasElement.prototype.toDataURL;
      HTMLCanvasElement.prototype.toDataURL = function (...a) {
        // 验证上下文可能在本脚本之后才出现（站点自托管点选验证码靠 DOM 启发式识别）：
        // 一旦命中检测器，回退原生读数，避免 canvas 噪声污染验证码设备凭证。
        if (window.__pinbarIsBotChallenge && window.__pinbarIsBotChallenge()) {
          return origToDataURL.apply(this, a);
        }
        try { const ctx = this.getContext('2d');
          if (ctx) ctx.fillRect(dx, dy, 1, 1); } catch (e) {}
        return origToDataURL.apply(this, a);
      };
      // 音频指纹：确定性加噪，本页内同一缓冲结果一致
      try {
        const origGetChannel = AudioBuffer.prototype.getChannelData;
        AudioBuffer.prototype.getChannelData = function (...a) {
          if (window.__pinbarIsBotChallenge && window.__pinbarIsBotChallenge()) {
            return origGetChannel.apply(this, a);
          }
          const data = origGetChannel.apply(this, a);
          for (let i = 0; i < Math.min(data.length, 64); i++) data[i] += noise();
          return data;
        };
      } catch (e) {}
    })();
    """
}
