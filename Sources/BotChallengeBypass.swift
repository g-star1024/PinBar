/// 机器人验证（Cloudflare Turnstile/Managed Challenge、极验、reCAPTCHA、hCaptcha、
/// 阿里云盾、网易易盾等）网络层放行名单。
///
/// 本枚举自身只做网络层的被动放行：用 WKContentRuleList 的 ignore-previous-rules，
/// 对验证/风控域名无条件放行，避免广告拦截/防跟踪规则误拦验证遥测请求。
/// 该动作不改页面行为、不产生重载，因此没有 UA 乒乓或验证死循环风险。
///
/// UA 策略的演进（2026-12-25 真机 A/B/A 证据后细化）：本层仍然**不切换 UA**；
/// 但上层 `ChallengeRecovery` 允许一个严格单向的例外——当只读探测确认页面是
/// Cloudflare 挑战、且当前有效 UA 是伪装 Chrome 时，每 host 至多一次写入本站
/// 原生 Safari UA 覆盖并重建，之后绝不自动切回。切换决策/状态机/探测文案全部
/// 收口在 ChallengeRecovery，本文件不参与，避免再次出现 UA 乒乓。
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

    /// 网络层放行规则：对验证域名执行 ignore-previous-rules，
    /// 抵消此前已编译列表里的 block / css-display-none 动作。
    /// 注意：ignore-previous-rules 只在「同一个 WKContentRuleList 内」生效，
    /// 因此这些规则必须追加进每个待编译列表 JSON 的末尾，而非单独建一个列表。
    /// - Parameter existingJSON: 已有的规则数组文本（形如 "[...]"，允许 "[]"）
    /// - Returns: 在原数组末尾追加放行规则后的合法 JSON 文本
    static func appendingExceptions(to existingJSON: String) -> String {
        let exceptions = hostPatterns.map { pattern -> String in
            // 正则中的 `\.` 进入 JSON 字符串后必须写成 `\\.`。
            // 手工拼接会生成非法 JSON，并导致整份规则列表编译失败（WKErrorDomain 6）。
            let encodedPattern = pattern
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "{\"trigger\":{\"url-filter\":\"\(encodedPattern)\"},"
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
