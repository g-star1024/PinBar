import XCTest
import JavaScriptCore
@testable import PinBar

final class ScriptMatchingTests: XCTestCase {

    func testMatchHonorsSchemeHostAndPath() {
        let pattern = ["https://example.com/a/*"]
        XCTAssertTrue(matches("https://example.com/a/1", match: pattern))
        XCTAssertTrue(matches("https://example.com/a/", match: pattern))
        XCTAssertFalse(matches("https://example.com/b/1", match: pattern))
        XCTAssertFalse(matches("http://example.com/a/1", match: pattern))
        XCTAssertFalse(matches("https://example.com.evil/a/1", match: pattern))
    }

    func testWildcardSubdomainIncludesApexOnlyForWildcardForm() {
        let pattern = ["https://*.example.com/*"]
        XCTAssertTrue(matches("https://example.com/", match: pattern))
        XCTAssertTrue(matches("https://api.example.com/v1", match: pattern))
        XCTAssertFalse(matches("https://example.org/", match: pattern))

        let exact = ["https://example.com/*"]
        XCTAssertFalse(matches("https://api.example.com/", match: exact))
    }

    func testPortPatterns() {
        XCTAssertTrue(matches("http://localhost:3000/a", match: ["http://localhost:3000/*"]))
        XCTAssertFalse(matches("http://localhost:4000/a", match: ["http://localhost:3000/*"]))
        XCTAssertTrue(matches("https://example.com:8443/a", match: ["https://example.com:8443/*"]))
        XCTAssertFalse(matches("https://example.com/a", match: ["https://example.com:8443/*"]))
    }

    func testExcludeMatchAndExcludeOverrideIncludes() {
        let include = ["https://example.com/*"]
        XCTAssertFalse(matches("https://example.com/ads/page",
                                match: include,
                                excludeMatches: ["https://example.com/ads/*"]))
        XCTAssertFalse(matches("https://example.com/private",
                                match: include,
                                excludes: ["https://example.com/private*"]))
        XCTAssertTrue(matches("https://example.com/public",
                               match: include,
                               excludeMatches: ["https://example.com/ads/*"]))
    }

    func testRegexInclude() {
        let regex = [#"/^https:\/\/example\.com\/a\/[0-9]+/"#]
        XCTAssertTrue(matches("https://example.com/a/123", includes: regex))
        XCTAssertFalse(matches("https://example.com/a/user", includes: regex))
    }

    func testNoframes() {
        XCTAssertTrue(matches("https://example.com/",
                              match: ["https://example.com/*"], noframes: true, isTopFrame: true))
        XCTAssertFalse(matches("https://example.com/",
                               match: ["https://example.com/*"], noframes: true, isTopFrame: false))
        XCTAssertTrue(matches("https://example.com/",
                              match: ["https://example.com/*"], noframes: false, isTopFrame: false))
    }

    func testAllURLsAndInvalidPatterns() {
        XCTAssertTrue(matches("https://example.com/", match: ["<all_urls>"]))
        XCTAssertTrue(matches("file:///tmp/index.html", match: ["<all_urls>"]))
        XCTAssertFalse(matches("https://example.com/", match: ["not a valid match"]))
        XCTAssertFalse(matches("https://example.com/", match: ["https://"]))
    }

    func testNativeOriginCheckMatchesRulesAndFrame() {
        XCTAssertTrue(ScriptMatching.isAllowed(
            url: "https://example.com/a",
            isMainFrame: true,
            enabled: true,
            matchPatterns: ["https://example.com/*"],
            includes: [],
            excludeMatches: [],
            excludes: [],
            noframes: true))
        XCTAssertFalse(ScriptMatching.isAllowed(
            url: "https://example.com/a",
            isMainFrame: false,
            enabled: true,
            matchPatterns: ["https://example.com/*"],
            includes: [],
            excludeMatches: [],
            excludes: [],
            noframes: true))
        XCTAssertFalse(ScriptMatching.isAllowed(
            url: "https://example.com/a",
            isMainFrame: true,
            enabled: false,
            matchPatterns: ["https://example.com/*"],
            includes: [],
            excludeMatches: [],
            excludes: [],
            noframes: false))
    }

    private func matches(_ url: String,
                         match: [String] = [],
                         includes: [String] = [],
                         excludeMatches: [String] = [],
                         excludes: [String] = [],
                         noframes: Bool = false,
                         isTopFrame: Bool = true) -> Bool {
        let guardScript = ScriptMatching.guardJavaScript(
            matchPatterns: match,
            includes: includes,
            excludeMatches: excludeMatches,
            excludes: excludes,
            noframes: noframes
        )
        let urlJSON: String
        do {
            let data = try JSONSerialization.data(withJSONObject: [url])
            let array = String(data: data, encoding: .utf8)!
            urlJSON = String(array.dropFirst().dropLast())
        } catch {
            XCTFail("URL JSON encoding failed: \(error)")
            return false
        }

        let context = JSContext()!
        var scriptError: String?
        context.exceptionHandler = { _, exception in
            scriptError = exception?.toString()
        }
        let frameSetup = isTopFrame
            ? "window.top = window; window.self = window;"
            : "window.top = {}; window.self = window;"
        let source = """
        (function () {
          const location = { href: \(urlJSON) };
          const window = {};
          \(frameSetup)
          \(guardScript)
          return true;
        })()
        """
        let result = context.evaluateScript(source)
        if let scriptError {
            XCTFail("JavaScript evaluation failed: \(scriptError)")
            return false
        }
        return result?.toBool() ?? false
    }
}

final class ScriptMetadataVersionTests: XCTestCase {

    func testReleaseIsHigherThanPrerelease() {
        XCTAssertEqual(UserScript.compareVersions("1.0", "1.0-beta"), .orderedDescending)
        XCTAssertEqual(UserScript.compareVersions("1.0-beta", "1.0"), .orderedAscending)
        XCTAssertEqual(UserScript.compareVersions("1.0", "1.0-beta.2"), .orderedDescending)
    }

    func testPrereleaseIdentifiersCompareAlphabeticallyAndNumerically() {
        XCTAssertEqual(UserScript.compareVersions("1.0-alpha", "1.0-beta"), .orderedAscending)
        XCTAssertEqual(UserScript.compareVersions("1.0-beta.2", "1.0-beta.10"), .orderedAscending)
        XCTAssertEqual(UserScript.compareVersions("1.0-alpha.1", "1.0-alpha"), .orderedDescending)
        XCTAssertEqual(UserScript.compareVersions("1.0-delta", "1.0-gamma"), .orderedAscending)
    }

    func testNumericCoreStillUsesNumericComparison() {
        XCTAssertEqual(UserScript.compareVersions("1.10", "1.9"), .orderedDescending)
        XCTAssertEqual(UserScript.compareVersions("1.0", "1.0.0"), .orderedSame)
        XCTAssertEqual(UserScript.compareVersions("2024-01-01", "2024.01.01"), .orderedSame)
    }
}
