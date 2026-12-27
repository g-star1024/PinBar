import XCTest
@testable import PinBar

final class ChallengeRecoveryTests: XCTestCase {

    // MARK: - 挑战页识别（真阳性）

    func testEnglishJustAMomentTitleAloneIsChallenge() {
        let signals = ChallengeRecovery.Signals(title: "Just a moment...", bodyExcerpt: "")
        XCTAssertTrue(ChallengeRecovery.isChallenge(signals))
    }

    func testChineseCloudflareInterstitialIsChallenge() {
        // 真机 sis001.com 卡住时的典型组合：CF 中文标题 + 安全验证正文 + Cloudflare 佐证。
        let signals = ChallengeRecovery.Signals(
            title: "请稍候…",
            bodyExcerpt: "正在进行安全验证… 完成后将自动继续。Performance & security by Cloudflare")
        XCTAssertTrue(ChallengeRecovery.isChallenge(signals))
    }

    func testTurnstileElementWithCheckboxPhraseIsChallenge() {
        let signals = ChallengeRecovery.Signals(
            title: "某论坛",
            bodyExcerpt: "请验证您是真人",
            hasChallengeElement: true)
        XCTAssertTrue(ChallengeRecovery.isChallenge(signals))
    }

    func testEnglishVerifyHumanWithCloudflareCorroborationIsChallenge() {
        let signals = ChallengeRecovery.Signals(
            title: "Security check",
            bodyExcerpt: "Verify you are human. This website is using a security service from Cloudflare.")
        XCTAssertTrue(ChallengeRecovery.isChallenge(signals))
    }

    // MARK: - 误报防护（真阴性）

    func testNormalForumPageIsNotChallenge() {
        let signals = ChallengeRecovery.Signals(
            title: "某论坛 - 首页",
            bodyExcerpt: "欢迎光临，今日新帖 128，登录后回复。")
        XCTAssertFalse(ChallengeRecovery.isChallenge(signals))
    }

    func testGenericHumanPhraseWithoutCloudflareIsNotChallenge() {
        // 站点自有登录/风控也可能出现「请验证您是真人」，但没有任何 CF 证据时不得切换 UA。
        let signals = ChallengeRecovery.Signals(
            title: "登录",
            bodyExcerpt: "为保护账号安全，请验证您是真人后再接收短信验证码。")
        XCTAssertFalse(ChallengeRecovery.isChallenge(signals))
    }

    func testCloudflareScriptOnOrdinaryPageIsNotChallenge() {
        // 普通页面也可能加载 cloudflareinsights 统计脚本，不能因此误判。
        let signals = ChallengeRecovery.Signals(
            title: "文章详情",
            bodyExcerpt: "正文内容…… <script src=\"https://static.cloudflareinsights.com/beacon.min.js\">")
        XCTAssertFalse(ChallengeRecovery.isChallenge(signals))
    }

    func testEmptySignalsAreNotChallenge() {
        XCTAssertFalse(ChallengeRecovery.isChallenge(ChallengeRecovery.Signals()))
    }

    // MARK: - 单向状态机

    private let challenge = ChallengeRecovery.Signals(
        title: "Just a moment...",
        bodyExcerpt: "Checking your browser before accessing example.com.")

    func testSpoofedUA_switchesOnce_thenGuidesOnce_thenSilent() {
        var state = ChallengeRecovery.State()
        let first = state.decide(host: "www.sis001.com", uaIsSpoofed: true, signals: challenge)
        XCTAssertEqual(first, .switchToNativeUA)

        // 重建后挑战仍在：只引导点击复选框，绝不第二次 reload/切换。
        let second = state.decide(host: "www.sis001.com", uaIsSpoofed: true, signals: challenge)
        XCTAssertEqual(second, .showGuidance)

        // 后续重复探测保持安静，避免 toast 骚扰与任何循环。
        let third = state.decide(host: "www.sis001.com", uaIsSpoofed: true, signals: challenge)
        XCTAssertEqual(third, .none)
    }

    func testNativeUA_neverSwitches_onlyGuidanceOnce() {
        var state = ChallengeRecovery.State()
        let first = state.decide(host: "sis001.com", uaIsSpoofed: false, signals: challenge)
        XCTAssertEqual(first, .showGuidance)
        let second = state.decide(host: "sis001.com", uaIsSpoofed: false, signals: challenge)
        XCTAssertEqual(second, .none)
    }

    func testNonChallengeDoesNotBurnRecovery() {
        var state = ChallengeRecovery.State()
        let ordinary = ChallengeRecovery.Signals(title: "论坛首页", bodyExcerpt: "帖子列表")
        XCTAssertEqual(state.decide(host: "sis001.com", uaIsSpoofed: true, signals: ordinary), .none)
        // 之后同一 host 真的跳到挑战页，仍应允许自愈切换。
        XCTAssertEqual(state.decide(host: "sis001.com", uaIsSpoofed: true, signals: challenge),
                       .switchToNativeUA)
    }

    func testHostsAreIndependentAndCaseInsensitive() {
        var state = ChallengeRecovery.State()
        XCTAssertEqual(state.decide(host: "SIS001.COM", uaIsSpoofed: true, signals: challenge),
                       .switchToNativeUA)
        // 规范化为小写后同一 host：进入引导阶段而非再次切换。
        XCTAssertEqual(state.decide(host: "sis001.com", uaIsSpoofed: true, signals: challenge),
                       .showGuidance)
        // 另一个 host 独立享有一次切换机会。
        XCTAssertEqual(state.decide(host: "other.example", uaIsSpoofed: true, signals: challenge),
                       .switchToNativeUA)
    }

    func testEmptyHostIsIgnored() {
        var state = ChallengeRecovery.State()
        XCTAssertEqual(state.decide(host: nil, uaIsSpoofed: true, signals: challenge), .none)
        XCTAssertEqual(state.decide(host: "", uaIsSpoofed: true, signals: challenge), .none)
    }

    func testResetAllowsRecoveryAgain() {
        var state = ChallengeRecovery.State()
        XCTAssertEqual(state.decide(host: "sis001.com", uaIsSpoofed: true, signals: challenge),
                       .switchToNativeUA)
        state.reset()
        XCTAssertEqual(state.decide(host: "sis001.com", uaIsSpoofed: true, signals: challenge),
                       .switchToNativeUA)
    }

    // MARK: - 探测脚本完整性

    func testProbeJavaScriptCollectsRequiredSignals() {
        let js = ChallengeRecovery.probeJavaScript
        XCTAssertTrue(js.contains("document.title"))
        XCTAssertTrue(js.contains("innerText"))
        XCTAssertTrue(js.contains("challenges.cloudflare.com"))
        XCTAssertTrue(js.contains("cf-turnstile"))
        // 只读约束：探测脚本不得包含点击/提交/跳转等副作用调用。
        for forbidden in [".click()", ".submit()", "location.href", "location.replace"] {
            XCTAssertFalse(js.contains(forbidden), "探测脚本不应包含 \(forbidden)")
        }
    }

    // MARK: - 验证循环检测器

    func testLoopDetectorBelowThresholdKeepsIgnoring() {
        var detector = ChallengeLoopDetector()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(detector.record(host: "sis001.com", at: t0), .ignore)
        XCTAssertEqual(detector.record(host: "sis001.com", at: t0.addingTimeInterval(5)), .ignore)
    }

    func testLoopDetectorRequestsRebuildExactlyOnceWithinWindow() {
        var detector = ChallengeLoopDetector()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(detector.record(host: "sis001.com", at: t0), .ignore)
        XCTAssertEqual(detector.record(host: "sis001.com", at: t0.addingTimeInterval(10)), .ignore)
        // 45 秒窗口内第 3 次挑战信号（模拟 meta-refresh 连续挑战导航）。
        XCTAssertEqual(detector.record(host: "sis001.com", at: t0.addingTimeInterval(20)),
                       .requestRebuild)
        // 同一 App 运行内同一 host 绝不再自动重建，杜绝 reload 循环。
        XCTAssertEqual(detector.record(host: "sis001.com", at: t0.addingTimeInterval(25)), .ignore)
        XCTAssertEqual(detector.record(host: "sis001.com", at: t0.addingTimeInterval(30)), .ignore)
    }

    func testLoopDetectorEventsOutsideWindowExpire() {
        var detector = ChallengeLoopDetector()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(detector.record(host: "sis001.com", at: t0), .ignore)
        XCTAssertEqual(detector.record(host: "sis001.com", at: t0.addingTimeInterval(10)), .ignore)
        // 距首次事件已超过 45s：旧事件滑出窗口，计数重新开始。
        XCTAssertEqual(detector.record(host: "sis001.com", at: t0.addingTimeInterval(60)), .ignore)
        XCTAssertEqual(detector.record(host: "sis001.com", at: t0.addingTimeInterval(65)), .ignore)
        XCTAssertEqual(detector.record(host: "sis001.com", at: t0.addingTimeInterval(70)),
                       .requestRebuild)
    }

    func testLoopDetectorHostsAreIndependentAndCaseInsensitive() {
        var detector = ChallengeLoopDetector()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        for offset in [0, 1, 2] {
            _ = detector.record(host: "SIS001.COM", at: t0.addingTimeInterval(Double(offset)))
        }
        // 大写 host 已触发并消耗唯一一次重建。
        XCTAssertEqual(detector.record(host: "sis001.com", at: t0.addingTimeInterval(3)), .ignore)
        // 其他 host 独立计数。
        XCTAssertEqual(detector.record(host: "other.example", at: t0), .ignore)
    }

    func testLoopDetectorEmptyHostIgnoredAndResetRestores() {
        var detector = ChallengeLoopDetector()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(detector.record(host: nil, at: t0), .ignore)
        XCTAssertEqual(detector.record(host: "", at: t0), .ignore)
        for offset in [0, 1, 2] {
            _ = detector.record(host: "sis001.com", at: t0.addingTimeInterval(Double(offset)))
        }
        detector.reset(host: "sis001.com")
        XCTAssertEqual(detector.record(host: "sis001.com", at: t0.addingTimeInterval(4)), .ignore)
    }

    // MARK: - 用户脚本 CF 豁免守卫

    func testUserScriptGuardCoversChallengeHostsAtDocumentStart() {
        let js = ChallengeRecovery.userScriptGuardJavaScript(runAtStart: true)
        XCTAssertTrue(js.contains("challenges.cloudflare.com"))
        XCTAssertTrue(js.contains(".cloudflare.com"))
        XCTAssertTrue(js.contains("cdn-cgi"))
        // start 版注入时机字面量为 true：域名/路径守卫命中后直接 return，
        // 不会执行到后面的 DOM 探测分支。
        XCTAssertTrue(js.contains("if (true) return false;"))
        XCTAssertTrue(js.contains("document.querySelector"))
        // 守卫必须以 return 终止外层 IIFE。
        XCTAssertTrue(js.contains("return;"))
    }

    func testUserScriptGuardAddsDomSignalsAtDocumentEnd() {
        let js = ChallengeRecovery.userScriptGuardJavaScript(runAtStart: false)
        XCTAssertTrue(js.contains("just a moment"))
        XCTAssertTrue(js.contains("请验证您是真人"))
        XCTAssertTrue(js.contains("cf-turnstile"))
        XCTAssertTrue(js.contains("document.querySelector"))
        // 注入时机字面量必须为 false（走 DOM 兜底分支）。
        XCTAssertTrue(js.contains("if (false) return false;"))
    }
}
