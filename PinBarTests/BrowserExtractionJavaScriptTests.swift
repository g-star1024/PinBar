import XCTest
import WebKit
@testable import PinBar

final class BrowserExtractionJavaScriptTests: XCTestCase {
    @MainActor
    func testExtractionReadsDOMAndOmitsSensitiveFieldValues() throws {
        let sourceURL = try XCTUnwrap(Bundle.main.url(forResource: "BrowserAIExtraction", withExtension: "js"))
        let source = try String(contentsOf: sourceURL)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let html = """
        <html><head><title>Fixture Article</title></head><body>
        <main><h1>Quarterly Plan</h1><p>Ship the browser assistant.</p>
        <table><thead><tr><th>Item</th><th>Owner</th></tr></thead>
        <tbody><tr><td>Research</td><td>Lin</td></tr></tbody></table>
        <label>Password<input id="pw" type="password" value="do-not-read"></label>
        <label>Card<input id="card" autocomplete="cc-number" value="4111111111111111"></label>
        </main></body></html>
        """
        let loaded = expectation(description: "loaded")
        webView.loadHTMLString(html, baseURL: URL(string: "https://fixture.invalid/"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { loaded.fulfill() }
        wait(for: [loaded], timeout: 5)

        let evaluated = expectation(description: "extracted")
        var result: [String: Any]?
        webView.evaluateJavaScript(source + "\nwindow.__pinbarAIExtract()") { value, error in
            XCTAssertNil(error)
            result = value as? [String: Any]
            evaluated.fulfill()
        }
        wait(for: [evaluated], timeout: 5)
        let dictionary = try XCTUnwrap(result)
        XCTAssertEqual(dictionary["title"] as? String, "Fixture Article")
        let text = try XCTUnwrap(dictionary["text"] as? String)
        XCTAssertTrue(text.contains("Ship the browser assistant"))
        XCTAssertFalse(text.contains("do-not-read"))
        XCTAssertFalse(text.contains("4111111111111111"))
        let tables = try XCTUnwrap(dictionary["tables"] as? [[String: Any]])
        XCTAssertEqual(tables.first?["headers"] as? [String], ["Item", "Owner"])
        XCTAssertEqual(tables.first?["rows"] as? [[String]], [["Research", "Lin"]])
        let fields = dictionary["fields"] as? [[String: Any]] ?? []
        XCTAssertTrue(fields.allSatisfy { ($0["value"] as? String)?.isEmpty == true })
    }
}
