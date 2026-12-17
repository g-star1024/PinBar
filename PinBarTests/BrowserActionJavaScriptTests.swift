import XCTest
import WebKit
@testable import PinBar

@MainActor
final class BrowserActionJavaScriptTests: XCTestCase {
    private var webView: WKWebView!

    override func setUpWithError() throws {
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        let html = """
        <html><body><main>
        <input id="name" aria-label="Your name" type="text">
        <input id="password" aria-label="Password" type="password">
        <select id="role" aria-label="Role"><option value="user">User</option><option value="admin">Admin</option></select>
        <button id="more">Learn more</button>
        <button id="send">Send message</button>
        <div id="output"></div>
        <script>
        document.getElementById('name').addEventListener('input', e => document.getElementById('output').textContent = e.target.value);
        document.getElementById('more').addEventListener('click', () => document.getElementById('output').textContent = 'clicked');
        </script></main></body></html>
        """
        webView.loadHTMLString(html, baseURL: URL(string: "https://fixture.invalid/form"))
        let loaded = expectation(description: "load")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { loaded.fulfill() }
        wait(for: [loaded], timeout: 4)
        try install()
    }

    override func tearDown() {
        webView = nil
        super.tearDown()
    }

    func testSnapshotFillSelectAndClickWithFreshHandle() throws {
        let snapshot = try evaluate("window.__pinbarAISnapshot()") as? [String: Any]
        let elements = try XCTUnwrap(snapshot?["elements"] as? [[String: Any]])
        let name = try XCTUnwrap(elements.first { ($0["label"] as? String) == "Your name" })
        let nameHandle = try XCTUnwrap(name["handle"] as? String)
        XCTAssertEqual(name["sensitive"] as? Bool, false)

        let fill = try act(["action": "fill", "handle": nameHandle, "value": "Alice",
                            "expectedURL": "https://fixture.invalid/form", "navigationVersion": 0])
        XCTAssertEqual(fill["ok"] as? Bool, true)
        let output = try evaluate("document.getElementById('output').textContent") as? String
        XCTAssertEqual(output, "Alice")

        let selectElement = try XCTUnwrap(elements.first { ($0["label"] as? String) == "Role" })
        let selectHandle = try XCTUnwrap(selectElement["handle"] as? String)
        let select = try act(["action": "select", "handle": selectHandle, "value": "admin",
                              "expectedURL": "https://fixture.invalid/form", "navigationVersion": 0])
        XCTAssertEqual(select["ok"] as? Bool, true)
        let role = try evaluate("document.getElementById('role').value") as? String
        XCTAssertEqual(role, "admin")

        let more = try XCTUnwrap(elements.first { ($0["label"] as? String) == "Learn more" })
        let click = try act(["action": "click", "handle": more["handle"]!, "value": "",
                             "expectedURL": "https://fixture.invalid/form", "navigationVersion": 0])
        XCTAssertEqual(click["ok"] as? Bool, true)
    }

    func testSensitiveFieldAndChangedURLAreRejected() throws {
        let snapshot = try evaluate("window.__pinbarAISnapshot()") as? [String: Any]
        let elements = try XCTUnwrap(snapshot?["elements"] as? [[String: Any]])
        let password = try XCTUnwrap(elements.first { ($0["label"] as? String) == "Password" })
        let result = try act(["action": "fill", "handle": password["handle"]!, "value": "not-allowed",
                              "expectedURL": "https://fixture.invalid/form", "navigationVersion": 0])
        XCTAssertEqual(result["error"] as? String, "sensitive_field")

        let name = try XCTUnwrap(elements.first { ($0["label"] as? String) == "Your name" })
        let changed = try act(["action": "click", "handle": name["handle"]!, "value": "",
                               "expectedURL": "https://fixture.invalid/other", "navigationVersion": 0])
        XCTAssertEqual(changed["error"] as? String, "page_changed")
    }

    private func install() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "BrowserAIExtraction", withExtension: "js"))
        let source = try String(contentsOf: url)
        _ = try evaluate(source)
    }

    private func evaluate(_ script: String) throws -> Any? {
        let expectation = expectation(description: "javascript")
        var result: Any?
        var thrown: Error?
        webView.evaluateJavaScript(script) { value, error in
            result = value
            thrown = error
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 4)
        if let thrown { throw thrown }
        return result
    }

    private func act(_ request: [String: Any]) throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: request)
        let json = String(decoding: data, as: UTF8.self)
        return try XCTUnwrap(evaluate("window.__pinbarAIAct(\(json))") as? [String: Any])
    }
}
