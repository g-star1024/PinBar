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
}
