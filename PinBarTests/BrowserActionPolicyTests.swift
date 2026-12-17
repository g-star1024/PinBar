import XCTest
@testable import PinBar

final class BrowserActionPolicyTests: XCTestCase {
    private let normal = AIBrowserElement(handle: "e1", tag: "button", kind: "button",
                                          label: "Learn more", sensitive: false,
                                          highRisk: false, enabled: true)
    private let dangerous = AIBrowserElement(handle: "e2", tag: "button", kind: "submit",
                                             label: "Send message", sensitive: false,
                                             highRisk: true, enabled: true)
    private let secret = AIBrowserElement(handle: "e3", tag: "input", kind: "password",
                                          label: "Password", sensitive: true,
                                          highRisk: true, enabled: true)

    func testRiskLevels() {
        var scroll = AIBrowserActionRequest(kind: .scroll)
        XCTAssertEqual(AIBrowserActionPolicy.risk(for: scroll, element: nil), .read)
        scroll.kind = .navigate
        XCTAssertEqual(AIBrowserActionPolicy.risk(for: scroll, element: nil), .navigation)
        let click = AIBrowserActionRequest(kind: .click, elementID: "e1")
        XCTAssertEqual(AIBrowserActionPolicy.risk(for: click, element: normal), .interaction)
        XCTAssertEqual(AIBrowserActionPolicy.risk(for: click, element: dangerous), .dangerous)
        XCTAssertEqual(AIBrowserActionPolicy.risk(for: click, element: secret), .forbidden)
    }

    func testURLAndInputValidation() throws {
        var navigate = AIBrowserActionRequest(kind: .navigate)
        XCTAssertThrowsError(try validate(navigate))
        navigate.url = URL(string: "javascript:alert(1)")
        XCTAssertThrowsError(try validate(navigate))
        navigate.url = URL(string: "https://user:pass@example.com")
        XCTAssertThrowsError(try validate(navigate))
        navigate.url = URL(string: "https://example.com/path")
        XCTAssertNoThrow(try validate(navigate))

        var fill = AIBrowserActionRequest(kind: .fill, elementID: "e3", value: "secret")
        XCTAssertThrowsError(try validate(fill, element: secret))
        fill = AIBrowserActionRequest(kind: .fill, elementID: "e1", value: String(repeating: "x", count: 21_000))
        XCTAssertThrowsError(try validate(fill, element: normal))
    }

    func testApprovalFingerprintBindsValueAndTargetWithoutEmbeddingSecret() {
        let first = AIBrowserActionRequest(kind: .fill, elementID: "e1", value: "Alice")
        var changed = first
        changed.value = "Mallory"
        let firstFingerprint = AIBrowserActionPolicy.fingerprint(first, domain: "example.com")
        let changedFingerprint = AIBrowserActionPolicy.fingerprint(changed, domain: "example.com")
        XCTAssertNotEqual(firstFingerprint, changedFingerprint)
        XCTAssertFalse(firstFingerprint.contains("Alice"))
        XCTAssertNotEqual(AIBrowserActionPolicy.fingerprint(first, domain: "other.test"),
                          AIBrowserActionPolicy.fingerprint(first, domain: "example.com"))
    }

    func testAuditDoesNotContainFillValueOrURLQuery() {
        var action = AIBrowserActionRequest(kind: .fill, elementID: "e1",
                                            value: "very-private-value")
        action.url = URL(string: "https://example.com/form?token=secret")
        let detail = AIBrowserActionPolicy.auditDetail(action, element: normal)
        XCTAssertFalse(detail.contains("very-private-value"))
        XCTAssertFalse(detail.contains("token=secret"))
        XCTAssertTrue(detail.contains("value_bytes=18"))
    }

    func testApprovalTokensAreOneTimeAndBoundToFingerprint() {
        let store = AIBrowserApprovalTokenStore()
        let token = store.issue(fingerprint: "action-a")
        XCTAssertFalse(store.consume(token: UUID(), fingerprint: "action-a"))
        XCTAssertFalse(store.consume(token: token, fingerprint: "action-b"))
        XCTAssertTrue(store.consume(token: token, fingerprint: "action-a"))
        XCTAssertFalse(store.consume(token: token, fingerprint: "action-a"),
                       "A consumed token cannot be replayed")
    }

    func testAuditStorePersistsOutcomeButNotValue() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("audit-\(UUID()).json")
        let store = AIBrowserAuditStore(fileURL: url)
        let action = AIBrowserActionRequest(kind: .fill, elementID: "e1", value: "private")
        store.record(action: action, domain: "example.com", outcome: "approved_once")
        let expectation = expectation(description: "async write")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { expectation.fulfill() }
        wait(for: [expectation], timeout: 2)
        let events = store.events()
        XCTAssertEqual(events.first?.outcome, "approved_once")
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(text.contains("private"))
        try? FileManager.default.removeItem(at: url)
    }

    private func validate(_ action: AIBrowserActionRequest,
                          element: AIBrowserElement? = nil) throws {
        if case .failure(let error) = AIBrowserActionPolicy.validate(
            action, element: element, currentURL: URL(string: "https://example.com")) {
            throw error
        }
    }
}
