import XCTest
@testable import PinBar

final class ContentRuleJSONTests: XCTestCase {
    private func decodedRules(_ json: String,
                              file: StaticString = #filePath,
                              line: UInt = #line) -> [[String: Any]]? {
        guard let data = json.data(using: .utf8) else {
            XCTFail("规则不是 UTF-8", file: file, line: line)
            return nil
        }
        do {
            let value = try JSONSerialization.jsonObject(with: data)
            guard let rules = value as? [[String: Any]] else {
                XCTFail("规则顶层不是对象数组", file: file, line: line)
                return nil
            }
            return rules
        } catch {
            XCTFail("规则 JSON 非法：\(error)", file: file, line: line)
            return nil
        }
    }

    func testEmptyRuleListAppendsValidEscapedExceptions() throws {
        let json = BotChallengeBypass.appendingExceptions(to: "[]")
        let rules = try XCTUnwrap(decodedRules(json))
        XCTAssertEqual(rules.count, BotChallengeBypass.hostPatterns.count)

        let triggers = try rules.map { try XCTUnwrap($0["trigger"] as? [String: Any]) }
        let filters = try triggers.map { try XCTUnwrap($0["url-filter"] as? String) }
        XCTAssertEqual(filters, BotChallengeBypass.hostPatterns)
        XCTAssertTrue(filters.contains("challenges\\.cloudflare\\.com"))
        XCTAssertTrue(rules.allSatisfy {
            ($0["action"] as? [String: Any])?["type"] as? String == "ignore-previous-rules"
        })
    }

    func testExistingRulesAndExceptionsRemainInSameList() throws {
        let existing = #"[{"trigger":{"url-filter":"ads\\.example\\.com"},"action":{"type":"block"}}]"#
        let json = BotChallengeBypass.appendingExceptions(to: existing)
        let rules = try XCTUnwrap(decodedRules(json))
        XCTAssertEqual(rules.count, 1 + BotChallengeBypass.hostPatterns.count)

        let firstAction = try XCTUnwrap(rules[0]["action"] as? [String: Any])
        XCTAssertEqual(firstAction["type"] as? String, "block")
        let firstTrigger = try XCTUnwrap(rules[0]["trigger"] as? [String: Any])
        XCTAssertEqual(firstTrigger["url-filter"] as? String, #"ads\.example\.com"#)

        let lastAction = try XCTUnwrap(rules.last?["action"] as? [String: Any])
        XCTAssertEqual(lastAction["type"] as? String, "ignore-previous-rules")
    }

    func testMalformedExistingJSONIsNotSilentlyRewritten() {
        let malformed = "not-a-rule-array"
        XCTAssertEqual(BotChallengeBypass.appendingExceptions(to: malformed), malformed)
    }
}
