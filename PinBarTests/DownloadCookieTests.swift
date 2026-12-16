import XCTest
@testable import PinBar

final class DownloadCookieTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func cookie(_ domain: String,
                        path: String = "/",
                        secure: Bool = false,
                        expires: Date? = nil) -> HTTPCookie {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .domain: domain,
            .path: path,
            .name: "session",
            .value: "secret"
        ]
        if secure { properties[.secure] = "TRUE" }
        if let expires { properties[.expires] = expires }
        return HTTPCookie(properties: properties)!
    }

    private func url(_ string: String) -> URL { URL(string: string)! }

    func testHostOnlyParentDomainDoesNotMatchChildButDomainCookieDoes() {
        let hostOnly = cookie("example.com")
        XCTAssertTrue(hostOnly.pinbarMatches(url: url("https://example.com/"), now: now))
        XCTAssertFalse(hostOnly.pinbarMatches(url: url("https://sub.example.com/"), now: now))
        XCTAssertFalse(hostOnly.pinbarMatches(url: url("https://evil-example.com/"), now: now))

        let domain = cookie(".example.com")
        XCTAssertTrue(domain.pinbarMatches(url: url("https://example.com/"), now: now))
        XCTAssertTrue(domain.pinbarMatches(url: url("https://sub.example.com/"), now: now))
        XCTAssertTrue(domain.pinbarMatches(url: url("https://a.b.example.com/"), now: now))
        XCTAssertFalse(domain.pinbarMatches(url: url("https://evil-example.com/"), now: now))
    }

    func testSecurePathAndExpirationRules() {
        let secure = cookie(".example.com", secure: true)
        XCTAssertTrue(secure.pinbarMatches(url: url("https://sub.example.com/"), now: now))
        XCTAssertFalse(secure.pinbarMatches(url: url("http://sub.example.com/"), now: now))

        let root = cookie(".example.com", path: "/")
        XCTAssertTrue(root.pinbarMatches(url: url("https://example.com/downloads/a.zip"), now: now))
        let downloads = cookie(".example.com", path: "/downloads")
        XCTAssertTrue(downloads.pinbarMatches(url: url("https://example.com/downloads"), now: now))
        XCTAssertTrue(downloads.pinbarMatches(url: url("https://example.com/downloads/a.zip"), now: now))
        XCTAssertFalse(downloads.pinbarMatches(url: url("https://example.com/downloads-other/a.zip"), now: now))
        XCTAssertFalse(downloads.pinbarMatches(url: url("https://example.com/other/a.zip"), now: now))

        let expired = cookie(".example.com", expires: now.addingTimeInterval(-1))
        XCTAssertFalse(expired.pinbarMatches(url: url("https://example.com/"), now: now))
        let valid = cookie(".example.com", expires: now.addingTimeInterval(1))
        XCTAssertTrue(valid.pinbarMatches(url: url("https://example.com/"), now: now))
    }

    func testSetCookieResponsePreservesHostOnlyVersusExplicitDomain() throws {
        let responseURL = url("https://example.com/login")
        let hostOnly = try XCTUnwrap(HTTPCookie.cookies(
            withResponseHeaderFields: ["Set-Cookie": "host=1; Path=/; HttpOnly"],
            for: responseURL
        ).first)
        let domain = try XCTUnwrap(HTTPCookie.cookies(
            withResponseHeaderFields: ["Set-Cookie": "domain=1; Path=/; Domain=example.com; HttpOnly"],
            for: responseURL
        ).first)
        XCTAssertEqual(hostOnly.domain, "example.com")
        XCTAssertEqual(domain.domain, ".example.com")
        XCTAssertFalse(hostOnly.pinbarMatches(url: url("https://sub.example.com/"), now: now))
        XCTAssertTrue(domain.pinbarMatches(url: url("https://sub.example.com/"), now: now))
    }
}
