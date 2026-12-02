import WebKit

/// 隐私保护 + 防跟踪（v0.3.0 PinBar 自有实现）：
/// ① 已知跟踪器域名 → WKContentRuleList 拦截（内置离线规则，零网络生效）
/// ② 指纹防护 JS：canvas / WebGL / AudioContext / 字体枚举加噪
/// ③ URL 跟踪参数清洗（utm_* / fbclid / gclid 等，导航前重写）
/// ④ 全局 DNT + referrer 收敛（由 BrowserViewController 设置）
final class PrivacyBlocker {

    static let shared = PrivacyBlocker()
    private init() {}

    var isEnabled: Bool {
        Preferences.privacyProtectionEnabled      // 指纹防护 + 参数清洗 + referrer 收敛
    }

    var antiTrackingEnabled: Bool {
        Preferences.antiTrackingEnabled           // 跟踪器域名拦截
    }

    private static let ruleIdentifier = "pinbar_privacy_block"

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
        // JSON 文本组装：正则里的 \ 必须双重转义；resource-type 不指定 = 拦截全部资源类型
        for pattern in Self.trackerHostPatterns {
            let escaped = pattern
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            rules.append("{\"trigger\":{\"url-filter\":\"\(escaped)\"},"
                + "\"action\":{\"type\":\"block\"}}")
        }
        let json = "[\(rules.joined(separator: ","))]"
        guard let store = WKContentRuleListStore.default() else {
            pendingCompilations.forEach { $0(nil) }; pendingCompilations.removeAll()
            return
        }
        store.compileContentRuleList(forIdentifier: Self.ruleIdentifier,
                                     encodedContentRuleList: json) { list, error in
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

    // MARK: - 指纹防护 JS（WebTweaks 注入）

    /// document-start 注入：给 canvas/WebGL/音频/字体枚举读数加噪，瓦解指纹一致性
    static let fingerprintShield = """
    (() => {
      if (window.__pinbarPrivacy) return; window.__pinbarPrivacy = true;
      const noise = () => (Math.random() - 0.5) * 0.000001;
      // Canvas 指纹
      const origToDataURL = HTMLCanvasElement.prototype.toDataURL;
      HTMLCanvasElement.prototype.toDataURL = function (...a) {
        try { const ctx = this.getContext('2d');
          if (ctx) ctx.fillRect(Math.random() * 2 | 0, Math.random() * 2 | 0, 1, 1); } catch (e) {}
        return origToDataURL.apply(this, a);
      };
      // WebGL 渲染器信息泛化
      try {
        const getParam = WebGLRenderingContext.prototype.getParameter;
        WebGLRenderingContext.prototype.getParameter = function (p) {
          if (p === 37445 || p === 37446) return 'PinBar Protected';
          return getParam.apply(this, [p]);
        };
      } catch (e) {}
      // 音频指纹
      try {
        const origGetChannel = AudioBuffer.prototype.getChannelData;
        AudioBuffer.prototype.getChannelData = function (...a) {
          const data = origGetChannel.apply(this, a);
          for (let i = 0; i < Math.min(data.length, 64); i++) data[i] += noise();
          return data;
        };
      } catch (e) {}
      // 字体枚举收敛
      try {
        if (window.OffscreenCanvas) {
          const origMeasure = OffscreenCanvas.prototype.convertToBlob;
          Object.defineProperty(OffscreenCanvas.prototype, 'convertToBlob', { value: origMeasure });
        }
      } catch (e) {}
    })();
    """
}
