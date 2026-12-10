import XCTest
@testable import PinBar

final class ScriptOverlayListModelTests: XCTestCase {

    private let pageURL = URL(string: "https://example.com/news/1")!
    private let otherURL = URL(string: "https://other.org/x")!

    private func makeScript(name: String = "demo",
                            enabled: Bool = true,
                            matchPatterns: [String] = ["https://example.com/*"],
                            includePatterns: [String] = [],
                            excludeMatchPatterns: [String] = [],
                            excludePatterns: [String] = [],
                            sourceURL: String? = nil,
                            description: String? = nil) -> UserScript {
        UserScript(name: name,
                   js: "console.log(1)",
                   enabled: enabled,
                   matchPatterns: matchPatterns,
                   includePatterns: includePatterns,
                   excludeMatchPatterns: excludeMatchPatterns,
                   excludePatterns: excludePatterns,
                   sourceURL: sourceURL,
                   description: description)
    }

    func testBuildOnlyIncludesRuleMatchedScripts() {
        let matched = makeScript(name: "matched")
        let unmatched = makeScript(name: "unmatched",
                                   matchPatterns: ["https://other.org/*"])
        let model = ScriptOverlayListModel.build(
            from: [matched, unmatched],
            url: pageURL,
            toggleableIDs: [matched.id, unmatched.id])

        XCTAssertEqual(model.totalCount, 1)
        XCTAssertEqual(model.entries.first?.name, "matched")
    }

    func testDisabledScriptStillListedButNotCountedAsRunning() {
        let disabled = makeScript(name: "off", enabled: false)
        let model = ScriptOverlayListModel.build(
            from: [disabled], url: pageURL, toggleableIDs: [disabled.id])

        XCTAssertEqual(model.totalCount, 1)
        XCTAssertEqual(model.runningCount, 0)
        XCTAssertEqual(model.entries.first?.enabled, false)
    }

    func testRunningCountReflectsEnabledState() {
        let on = makeScript(name: "on")
        let off = makeScript(name: "off", enabled: false)
        let model = ScriptOverlayListModel.build(
            from: [on, off], url: pageURL,
            toggleableIDs: [on.id, off.id])

        XCTAssertEqual(model.totalCount, 2)
        XCTAssertEqual(model.runningCount, 1)
    }

    func testExcludeMatchRemovesScriptFromList() {
        let excluded = makeScript(
            name: "excluded",
            excludeMatchPatterns: ["https://example.com/news/*"])
        let model = ScriptOverlayListModel.build(
            from: [excluded], url: pageURL, toggleableIDs: [excluded.id])

        XCTAssertTrue(model.entries.isEmpty)
    }

    func testDirectoryScriptIsNotToggleable() {
        let directory = makeScript(
            name: "local",
            sourceURL: URL(fileURLWithPath: "/tmp/PinBar/scripts/local.js").absoluteString)
        let model = ScriptOverlayListModel.build(
            from: [directory], url: pageURL, toggleableIDs: [])

        XCTAssertEqual(model.totalCount, 1)
        XCTAssertEqual(model.entries.first?.canToggle, false)
        XCTAssertEqual(model.entries.first?.source, "local.js")
    }

    func testSearchFiltersByNameDetailAndSource() {
        let alpha = makeScript(name: "Alpha Helper",
                               description: "news enhancement")
        let beta = makeScript(name: "Beta Tool",
                              sourceURL: "https://example.org/beta.user.js")
        let model = ScriptOverlayListModel.build(
            from: [alpha, beta], url: pageURL,
            toggleableIDs: [alpha.id, beta.id])

        XCTAssertEqual(model.applyingSearch("alpha").map(\.name), ["Alpha Helper"])
        XCTAssertEqual(model.applyingSearch("enhancement").map(\.name), ["Alpha Helper"])
        XCTAssertEqual(model.applyingSearch("example.org").map(\.name), ["Beta Tool"])
        XCTAssertEqual(model.applyingSearch("zzz").count, 0)
        // 空查询返回全量。
        XCTAssertEqual(model.applyingSearch("  ").count, 2)
    }

    func testUnsupportedAndMissingURLProducesEmptyModel() {
        let script = makeScript()
        let aboutBlank = ScriptOverlayListModel.build(
            from: [script], url: URL(string: "about:blank"),
            toggleableIDs: [script.id])
        XCTAssertTrue(aboutBlank.entries.isEmpty)

        let missing = ScriptOverlayListModel.build(
            from: [script], url: nil, toggleableIDs: [script.id])
        XCTAssertTrue(missing.entries.isEmpty)
    }

    func testFileURLIsSupported() {
        let fileScript = makeScript(matchPatterns: ["file:///*"])
        let model = ScriptOverlayListModel.build(
            from: [fileScript],
            url: URL(fileURLWithPath: "/Users/me/page.html"),
            toggleableIDs: [fileScript.id])
        XCTAssertEqual(model.totalCount, 1)
    }
}
