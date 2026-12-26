import Foundation

/// 机器人验证页（Cloudflare Turnstile / Managed Challenge 等）的只读识别与
/// 「单向切回原生 Safari UA」自愈决策。
///
/// 背景（2026-12-25 真机 A/B/A 证据，sis001.com，代理出口 64.120.94.207）：
/// PC 模式默认/持久化的伪装 Chrome UA 与 WKWebView 真实 WebKit 指纹不自洽时，
/// Turnstile 即使收到真人点击也会重置/失败；同一页面、同一 OCR 坐标与真实点击流程，
/// 仅把本站 UA 改为 WKWebView 原生 Safari UA（`SiteOverrides.useSafariUA`）后一次通过。
///
/// 决策严格单向：伪装 UA → 写本站 safari 覆盖并重建；之后对该 host 只做一次性引导，
/// **绝不自动切回伪装 UA**，从状态机层面杜绝 UA 乒乓/验证死循环
///（BotChallengeBypass 头注记录的历史教训）。本类型不触碰 WebView、不自动点击跨源
/// 复选框，只输出决策；页面探测 JS 也是只读的。
enum ChallengeRecovery {

    /// 页面只读探测到的信号（由 BrowserViewController 执行 probeJavaScript 后回填）。
    struct Signals: Equatable {
        var title: String
        var bodyExcerpt: String
        /// 是否存在 Cloudflare/Turnstile 挑战 DOM（跨源 iframe 元素、#challenge-form 等）。
        var hasChallengeElement: Bool
        var urlHost: String?

        init(title: String = "",
             bodyExcerpt: String = "",
             hasChallengeElement: Bool = false,
             urlHost: String? = nil) {
            self.title = title
            self.bodyExcerpt = bodyExcerpt
            self.hasChallengeElement = hasChallengeElement
            self.urlHost = urlHost
        }
    }

    enum Action: Equatable {
        /// 不是验证页，或本 host 已处理过且无需再提示。
        case none
        /// 当前为伪装 UA：写本站原生 Safari UA 覆盖并重建 WebView（每 host 仅一次）。
        case switchToNativeUA
        /// 已是原生 UA（或已完成切换）：仅提示用户点击复选框，每 host 仅一次。
        case showGuidance
    }

    /// 每 host 一次的单向状态机。值类型，由 BrowserViewController 持有。
    struct State: Equatable {
        private(set) var recoveredHosts: Set<String> = []
        private(set) var guidanceHosts: Set<String> = []

        mutating func decide(host rawHost: String?,
                             uaIsSpoofed: Bool,
                             signals: Signals) -> Action {
            guard let host = rawHost?.lowercased(),
                  !host.isEmpty,
                  ChallengeRecovery.isChallenge(signals) else {
                return .none
            }
            if recoveredHosts.contains(host) {
                // 已自愈过：切换后的引导只提示一次，之后任何重复挑战都不再 reload。
                guard !guidanceHosts.contains(host) else { return .none }
                guidanceHosts.insert(host)
                return .showGuidance
            }
            recoveredHosts.insert(host)
            if uaIsSpoofed {
                // 引导提示留给重建完成后的下一次探测，时机更贴近新挑战页。
                return .switchToNativeUA
            }
            guidanceHosts.insert(host)
            return .showGuidance
        }

        /// 清空会话状态（主要供测试与未来重置入口使用）。
        mutating func reset() {
            self = State()
        }
    }

    // MARK: - 挑战页识别（纯字符串匹配，保守优先，避免误伤普通页面）

    /// Cloudflare  interstitial 英文标题几乎只可能是 "Just a moment..."，命中即可单独判定。
    static let canonicalTitleFragments = [
        "just a moment"
    ]

    /// 验证页标题/正文中的话术片段（小写匹配）。
    static let challengeTitleFragments = [
        "稍候",
        "稍等",
        "正在进行安全验证",
        "正在验证您",
        "verify you are human",
        "please verify you are a human",
        "checking your browser",
        "正在检查您的浏览器",
        "确认您是真人",
        "请验证您是真人"
    ]

    static let challengeBodyFragments = [
        "正在进行安全验证",
        "请验证您是真人",
        "确认您是真人",
        "verify you are human",
        "complete the security check",
        "完成安全验证",
        "checking your browser before",
        "正在检查您的浏览器",
        "review the security of your connection",
        "cf-chl",
        "challenges.cloudflare.com"
    ]

    /// Cloudflare 相关性佐证：仅有「验证」字样的普通站点（如自有登录页）不算挑战页。
    static let cloudflareCorroborators = [
        "cloudflare",
        "turnstile",
        "cf-chl",
        "challenges.cloudflare.com"
    ]

    static func isChallenge(_ signals: Signals) -> Bool {
        let title = signals.title.lowercased()
        let body = signals.bodyExcerpt.lowercased()
        let combined = "\(title)\n\(body)"

        if canonicalTitleFragments.contains(where: { title.contains($0) }) {
            return true
        }
        let titleHit = challengeTitleFragments.contains { title.contains($0) }
        let bodyHit = challengeBodyFragments.contains { body.contains($0) }
        let cfHit = signals.hasChallengeElement
            || cloudflareCorroborators.contains { combined.contains($0) }
        // 标题命中验证话术且有正文/CF 佐证；或正文命中且有 CF 证据。
        // 不允许只凭一个泛化词（如「安全验证」）触发 UA 切换。
        return (titleHit && (bodyHit || cfHit)) || (bodyHit && cfHit)
    }

    /// 只读探测脚本：不点击、不修改 DOM、不发起请求。
    /// 返回 {title, body, element}；跨源 iframe 内部文本不可读，因此元素存在性单独采集。
    static let probeJavaScript = #"""
    (() => {
      const title = document.title || '';
      let body = '';
      try {
        body = ((document.body && document.body.innerText) || '').slice(0, 1500);
      } catch (e) { body = ''; }
      let element = false;
      try {
        element = !!(document.querySelector(
          'iframe[src*="challenges.cloudflare.com"],'
          + 'iframe[src*="turnstile"],'
          + 'iframe[title*="Cloudflare"],'
          + '#challenge-form,#challenge-wrapper,.cf-turnstile,'
          + '#cf-challenge-running,.cf-challenge-running'
        ));
      } catch (e) { element = false; }
      return { title: title, body: body, element: element };
    })();
    """#
}
