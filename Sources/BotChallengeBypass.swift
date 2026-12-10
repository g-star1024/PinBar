import WebKit

/// 机器人验证（Cloudflare Turnstile/Managed Challenge、极验、reCAPTCHA、hCaptcha、
/// 阿里云盾、网易易盾等）放行中枢。
///
/// 背景：这些验证会采集一整套浏览器特征并对一致性做严格打分。PinBar 的指纹加噪、
/// 触摸模拟、跟踪/广告拦截等增强一旦作用到验证页，会制造相互矛盾的特征
/// （例如移动 UA 却跑在 macOS、canvas 读数被改写、验证遥测请求被拦），
/// 导致验证服务端无法建立可信证据，页面永久停在“正在验证…”。
///
/// 根治思路分两层：
/// ① JS 层：document-start 最早注入一个轻量检测器，其余增强脚本在验证页主动停手；
/// ② 网络层：用 WKContentRuleList 的 ignore-previous-rules，对验证/风控域名
///    无条件放行，且该列表最后挂载以压过广告拦截与防跟踪的 block 规则。
enum BotChallengeBypass {

    /// 验证/风控域名的 url-filter 正则（子串匹配，命中即放行）。
    /// 与 PrivacyBlocker.captchaAllowlistDomains 保持同源覆盖，另补 Cloudflare 挑战页。
    static let hostPatterns = [
        // Cloudflare 挑战与 Turnstile
        "challenges\\.cloudflare\\.com",
        "cloudflareinsights\\.com",
        // 腾讯防水墙 / 天御
        "captcha\\.qq\\.com", "captcha\\.gtimg\\.com",
        "pingjs\\.qq\\.com", "turing\\.captcha\\.qcloud\\.com",
        // 极验
        "geetest\\.com", "geevisit\\.com",
        // 阿里 / 阿里云盾
        "aliyuncs\\.com", "alicdn\\.com", "ynuf\\.alipay\\.com", "cf\\.aliyun\\.com",
        // 网易易盾
        "dun\\.163\\.com", "nos\\.netease\\.com", "126\\.net",
        // Google reCAPTCHA / hCaptcha
        "recaptcha\\.net", "gstatic\\.com/recaptcha", "hcaptcha\\.com"
    ]

    /// document-start 最早注入（主帧与子帧都要）。
    /// 只负责“识别当前文档是否处于验证上下文”，不修改任何浏览器特征，
    /// 因此它本身不会成为风控扣分点。其余脚本通过 window.__pinbarIsBotChallenge() 查询。
    static let detector = """
    (() => {
      if (window.__pinbarBotChallengeInstalled) return;
      window.__pinbarBotChallengeInstalled = true;
      // 命中的主机名/路径特征：覆盖独立挑战子帧与主帧挑战页两种部署形态
      const HOST_RE = /(^|\\.)(challenges\\.cloudflare\\.com|cloudflareinsights\\.com|captcha\\.qq\\.com|captcha\\.gtimg\\.com|pingjs\\.qq\\.com|turing\\.captcha\\.qcloud\\.com|geetest\\.com|geevisit\\.com|aliyuncs\\.com|alicdn\\.com|ynuf\\.alipay\\.com|cf\\.aliyun\\.com|dun\\.163\\.com|nos\\.netease\\.com|126\\.net|recaptcha\\.net|hcaptcha\\.com)$/i;
      const PATH_RE = /(^|\\/)(cdn-cgi\\/challenge|cdn-cgi\\/bm-|recaptcha|hcaptcha|turnstile|captcha|geetest|yidun|nocaptcha)/i;
      window.__pinbarIsBotChallenge = function () {
        try {
          const loc = window.location;
          if (HOST_RE.test(loc.hostname)) return true;
          if (PATH_RE.test(loc.pathname)) return true;
          // Cloudflare 托管挑战主帧会留下全局标记
          if (window._cf_chl_opt || window.turnstile) return true;
          if (document.documentElement &&
              /cf-(challenge|turnstile|captcha)|cloudflare/i.test(
                document.documentElement.className || '')) return true;
          // 站点自托管点选验证码（非第三方风控域，如 Discuz 自建点击验证）：
          // 通过 DOM 特征启发式识别。这类页面同样采集事件可信度与设备指纹，
          // 合成 touch / canvas 加噪会让服务端复核判负，因此各增强脚本也必须停手。
          // 结果缓存 500ms：DOM 扫描很轻，但每次 mousedown 都问一次仍需避免重复布局。
          const now = Date.now();
          if (window.__pinbarCaptchaDomCache && now - window.__pinbarCaptchaDomCache.t < 500) {
            return window.__pinbarCaptchaDomCache.v;
          }
          let detected = false;
          try {
            // ① 显式验证码容器/图片，各主流自建验证插件的常见命名
            if (document.querySelector(
                '[id*="captcha" i],[class*="captcha" i],[name*="captcha" i],'
                + '[id*="verify" i],[class*="verify" i],img[src*="captcha" i],'
                + 'img[src*="verify" i],canvas[class*="captcha" i]')) {
              detected = true;
            }
            // ② 点选网格：验证指令文案 + 同页多个可点击小格（点选/文字点选类）
            if (!detected) {
              const bodyText = document.body ? (document.body.innerText || '').slice(0, 2000) : '';
              if (/(请点击|点击.{0,8}(完成|验证|图形|文字|字母|数字|图标)|按顺序点击|点选)/.test(bodyText)) {
                const tiles = document.querySelectorAll(
                  '[class*="captcha" i] [class*="item" i],[class*="captcha" i] [class*="cell" i],'
                  + '[class*="verify" i] [class*="item" i],[class*="verify" i] [class*="cell" i],'
                  + '[id*="captcha" i] [class*="item" i],[id*="captcha" i] [class*="cell" i]');
                if (tiles.length >= 4) detected = true;
              }
            }
          } catch (_) {}
          window.__pinbarCaptchaDomCache = { t: now, v: detected };
          return detected;
        } catch (_) {}
        return false;
      };
      // 主帧把验证状态经 pinbar 桥回传原生：站点同源托管挑战（如 Cloudflare
      // interstitial，主帧 URL 仍是站点本身）只存在于 DOM，原生侧无法凭 URL 识别，
      // 需要该信号抑制广告规则就绪后的自动补刷，避免重置验证证据链形成死循环。
      if (window.top === window) {
        var postChallenge = function () {
          try {
            var handler = window.webkit && window.webkit.messageHandlers &&
              window.webkit.messageHandlers.pinbar;
            if (handler) {
              handler.postMessage({
                type: 'challenge-state',
                active: window.__pinbarIsBotChallenge() === true
              });
            }
          } catch (_) {}
        };
        postChallenge();
        // 托管挑战的 DOM/全局标记在 document-start 可能尚未就绪，DOM 就绪后复核一次。
        if (document.readyState === 'loading') {
          document.addEventListener('DOMContentLoaded', postChallenge, { once: true });
        }
        window.addEventListener('load', postChallenge, { once: true });
      }
    })();
    """

    /// 原生侧判定目标 URL 是否处于验证/风控上下文。
    /// 与 JS 检测器的 HOST_RE / PATH_RE 保持同源，用于在 Swift 侧决定是否抑制
    /// 广告规则就绪后的自动补刷等会打断挑战流程的动作。
    static func isChallengeURL(_ url: URL?) -> Bool {
        guard let url,
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = url.host?.lowercased() else {
            return false
        }
        if challengeHostSuffixes.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            return true
        }
        let components = url.path.split(separator: "/").map(String.init)
        if let first = components.first, challengePathMarkers.contains(first.lowercased()) {
            return true
        }
        return components.contains { component in
            challengePathMarkers.contains(component.lowercased())
        }
    }

    /// JS HOST_RE 中的纯主机名（去掉锚点与转义）。
    private static let challengeHostSuffixes = [
        "challenges.cloudflare.com",
        "cloudflareinsights.com",
        "captcha.qq.com",
        "captcha.gtimg.com",
        "pingjs.qq.com",
        "turing.captcha.qcloud.com",
        "geetest.com",
        "geevisit.com",
        "aliyuncs.com",
        "alicdn.com",
        "ynuf.alipay.com",
        "cf.aliyun.com",
        "dun.163.com",
        "nos.netease.com",
        "126.net",
        "recaptcha.net",
        "hcaptcha.com"
    ]

    /// JS PATH_RE 命中的路径段标记。
    private static let challengePathMarkers = [
        "cdn-cgi", "recaptcha", "hcaptcha", "turnstile", "captcha", "geetest", "yidun", "nocaptcha"
    ]

    /// 网络层放行规则：对验证域名执行 ignore-previous-rules，
    /// 抵消此前已编译列表里的 block / css-display-none 动作。
    /// 注意：ignore-previous-rules 只在「同一个 WKContentRuleList 内」生效，
    /// 因此这些规则必须追加进每个待编译列表 JSON 的末尾，而非单独建一个列表。
    /// - Parameter existingJSON: 已有的规则数组文本（形如 "[...]"，允许 "[]"）
    /// - Returns: 在原数组末尾追加放行规则后的合法 JSON 文本
    static func appendingExceptions(to existingJSON: String) -> String {
        let exceptions = hostPatterns.map { pattern -> String in
            "{\"trigger\":{\"url-filter\":\"\(pattern)\"},"
            + "\"action\":{\"type\":\"ignore-previous-rules\"}}"
        }
        let body = exceptions.joined(separator: ",")
        // 空数组直接返回新规则；非空则在右括号前插入逗号与新规则
        if let inner = existingJSON.first == "["
            ? existingJSON.dropFirst().last == "]"
                ? String(existingJSON.dropFirst().dropLast()) : nil
            : nil {
            let trimmed = inner.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "[\(body)]" : "[\(trimmed),\(body)]"
        }
        // 兜底：无法识别结构时不破坏原规则
        return existingJSON
    }
}
