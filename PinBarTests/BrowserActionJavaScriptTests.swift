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

/// Real WKWebView execution against an in-memory, custom-scheme fixture.
/// These tests are not evidence for any real website or logged-in account.
@MainActor
final class LocalFixtureE2EJavaScriptTests: XCTestCase {
    private var webView: WKWebView!
    private var schemeHandler: LocalFixtureSchemeHandler!
    private var navigationDelegate: LocalFixtureNavigationDelegate!

    override func setUpWithError() throws {
        let pages = [
            "/article": """
            <!doctype html><html><head><title>Local Fixture Article</title></head><body>
            <main><h1>Quarterly Local Plan</h1><p>Ship the public fixture paragraph.</p>
            <table><thead><tr><th>Item</th><th>Owner</th></tr></thead>
            <tbody><tr><td>Research</td><td>Lin</td></tr></tbody></table>
            <label>Password<input id="password" type="password" value="fixture-secret-password"></label>
            <label>Card<input id="card" autocomplete="cc-number" value="4111111111111111"></label>
            </main></body></html>
            """,
            "/form": """
            <!doctype html><html><body><main><form id="draft" action="/submitted" method="post">
            <label>Name<input id="name" name="name" aria-label="Draft name" type="text"></label>
            <label>Role<select id="role" name="role" aria-label="Draft role">
            <option value="user">User</option><option value="admin">Admin</option></select></label>
            <button id="submit" type="submit">Send message</button>
            </form><script>
            window.__fixtureSubmitCount = 0;
            document.getElementById('draft').addEventListener('submit', function(event) {
              event.preventDefault();
              window.__fixtureSubmitCount += 1;
            });
            </script></main></body></html>
            """,
            "/start": """
            <!doctype html><html><body><main>
            <a id="next" href="/destination">Open local destination</a>
            </main></body></html>
            """,
            "/destination": """
            <!doctype html><html><head><title>Local Destination</title></head><body><main>
            <h1>Destination fixture</h1><p>Arrived without network access.</p>
            </main></body></html>
            """
        ]
        schemeHandler = LocalFixtureSchemeHandler(pages: pages)
        navigationDelegate = LocalFixtureNavigationDelegate()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(schemeHandler,
                                           forURLScheme: LocalFixtureSchemeHandler.scheme)
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 700),
                            configuration: configuration)
        webView.navigationDelegate = navigationDelegate
    }

    override func tearDown() {
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView = nil
        navigationDelegate = nil
        schemeHandler = nil
        super.tearDown()
    }

    func testLocalFixtureE2EExtractsBodyTableAndMasksFocusedSecretField() throws {
        try open("/article")
        try installExtraction()
        _ = try evaluate("document.getElementById('password').focus()")
        let dictionary = try XCTUnwrap(evaluate("window.__pinbarAIExtract()") as? [String: Any])

        XCTAssertEqual(dictionary["url"] as? String, "pinbar-local-fixture://local/article")
        XCTAssertEqual(dictionary["title"] as? String, "Local Fixture Article")
        let text = try XCTUnwrap(dictionary["text"] as? String)
        XCTAssertTrue(text.contains("Ship the public fixture paragraph"))
        XCTAssertFalse(text.contains("fixture-secret-password"))
        XCTAssertFalse(text.contains("4111111111111111"))

        let tables = try XCTUnwrap(dictionary["tables"] as? [[String: Any]])
        XCTAssertEqual(tables.first?["headers"] as? [String], ["Item", "Owner"])
        XCTAssertEqual(tables.first?["rows"] as? [[String]], [["Research", "Lin"]])
        let fields = try XCTUnwrap(dictionary["fields"] as? [[String: Any]])
        let password = try XCTUnwrap(fields.first { $0["kind"] as? String == "password" })
        XCTAssertEqual(password["sensitive"] as? Bool, true)
        XCTAssertEqual(password["value"] as? String, "")
        XCTAssertFalse(text.contains("fixture-secret-password"))

        _ = try evaluate("document.getElementById('card').focus()")
        let cardDictionary = try XCTUnwrap(evaluate("window.__pinbarAIExtract()") as? [String: Any])
        let cardFields = try XCTUnwrap(cardDictionary["fields"] as? [[String: Any]])
        let card = try XCTUnwrap(cardFields.first { $0["label"] as? String == "card" })
        XCTAssertEqual(card["sensitive"] as? Bool, true)
        XCTAssertEqual(card["value"] as? String, "")

        let data = try JSONSerialization.data(withJSONObject: cardDictionary)
        let serialized = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(serialized.contains("fixture-secret-password"))
        XCTAssertFalse(serialized.contains("4111111111111111"))
        XCTAssertEqual(try evaluate("document.getElementById('password').value") as? String,
                       "fixture-secret-password")
        XCTAssertEqual(try evaluate("document.getElementById('card').value") as? String,
                       "4111111111111111")
        XCTAssertEqual(try evaluate("document.activeElement.id") as? String, "card")
    }

    func testLocalFixtureE2EStructuredFillAndSelectDraftWithoutSubmission() throws {
        try open("/form")
        try installExtraction()
        let snapshot = try XCTUnwrap(evaluate("window.__pinbarAISnapshot()") as? [String: Any])
        let elements = try XCTUnwrap(snapshot["elements"] as? [[String: Any]])
        let name = try XCTUnwrap(elements.first { $0["label"] as? String == "Draft name" })
        let role = try XCTUnwrap(elements.first { $0["label"] as? String == "Draft role" })
        let expectedURL = try XCTUnwrap(webView.url?.absoluteString)

        let fill = try act(["action": "fill", "handle": name["handle"]!, "value": "Alice Fixture",
                            "expectedURL": expectedURL, "navigationVersion": 0])
        XCTAssertEqual(fill["ok"] as? Bool, true)
        let select = try act(["action": "select", "handle": role["handle"]!, "value": "admin",
                              "expectedURL": expectedURL, "navigationVersion": 0])
        XCTAssertEqual(select["ok"] as? Bool, true)

        XCTAssertEqual(try evaluate("document.getElementById('name').value") as? String,
                       "Alice Fixture")
        XCTAssertEqual(try evaluate("document.getElementById('role').value") as? String, "admin")
        let submitCount = try evaluate("window.__fixtureSubmitCount") as? NSNumber
        XCTAssertEqual(submitCount?.intValue, 0)
        XCTAssertEqual(webView.url?.path, "/form")
    }

    func testLocalFixtureE2EOrdinaryLinkNavigationAndOldHandleIsStale() throws {
        try open("/start")
        try installExtraction()
        let snapshot = try XCTUnwrap(evaluate("window.__pinbarAISnapshot()") as? [String: Any])
        let elements = try XCTUnwrap(snapshot["elements"] as? [[String: Any]])
        let link = try XCTUnwrap(elements.first {
            $0["label"] as? String == "Open local destination"
        })
        let oldHandle = try XCTUnwrap(link["handle"] as? String)
        let startURL = try XCTUnwrap(webView.url?.absoluteString)

        navigationDelegate.expectation = expectation(description: "local link navigation")
        let click = try act(["action": "click", "handle": oldHandle, "value": "",
                             "expectedURL": startURL, "navigationVersion": 0])
        XCTAssertEqual(click["ok"] as? Bool, true)
        waitForNavigation()
        XCTAssertEqual(webView.url?.path, "/destination")
        XCTAssertEqual(try evaluate("document.querySelector('h1').textContent") as? String,
                       "Destination fixture")

        // A new document has a new element registry. Reinstalling the bridge is
        // equivalent to the app preparing the restored page for the next action.
        try installExtraction()
        let destinationURL = try XCTUnwrap(webView.url?.absoluteString)
        let reused = try act(["action": "click", "handle": oldHandle, "value": "",
                              "expectedURL": destinationURL, "navigationVersion": 0])
        XCTAssertEqual(reused["error"] as? String, "stale_element")
    }

    private func open(_ path: String) throws {
        let url = try XCTUnwrap(URL(string: "\(LocalFixtureSchemeHandler.scheme)://local\(path)"))
        navigationDelegate.expectation = expectation(description: "load \(path)")
        webView.load(URLRequest(url: url))
        waitForNavigation()
        XCTAssertEqual(webView.url?.path, path)
    }

    private func waitForNavigation() {
        guard let expectation = navigationDelegate.expectation else {
            return XCTFail("Missing navigation expectation")
        }
        wait(for: [expectation], timeout: 6)
        XCTAssertNil(navigationDelegate.lastError)
        navigationDelegate.expectation = nil
    }

    private func installExtraction() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "BrowserAIExtraction", withExtension: "js"))
        let source = try String(contentsOf: url)
        _ = try evaluate(source)
    }

    private func evaluate(_ script: String) throws -> Any? {
        let expectation = expectation(description: "local fixture JavaScript")
        var result: Any?
        var thrown: Error?
        webView.evaluateJavaScript(script) { value, error in
            result = value
            thrown = error
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 5)
        if let thrown { throw thrown }
        return result
    }

    private func act(_ request: [String: Any]) throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: request)
        let json = String(decoding: data, as: UTF8.self)
        return try XCTUnwrap(evaluate("window.__pinbarAIAct(\(json))") as? [String: Any])
    }
}

@MainActor
final class DeviceEmulationJavaScriptTests: XCTestCase {
    func testWideningWindowDoesNotMagnifyPage() throws {
        let screenWidth = 430
        let configuration = WKWebViewConfiguration()
        let userContentController = WKUserContentController()
        userContentController.addUserScript(WKUserScript(
            source: TweakJS.deviceEmulation(screenWidth: screenWidth, screenHeight: 932),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        configuration.userContentController = userContentController

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: screenWidth, height: 700),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let webView = WKWebView(frame: window.contentView?.bounds ?? .zero,
                                configuration: configuration)
        webView.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(webView)
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        webView.loadHTMLString("""
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>body { margin: 0; font: 16px -apple-system; }</style>
        </head><body><main><p id="text">PinBar</p></main></body></html>
        """, baseURL: nil)

        try waitUntilReady(webView)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))

        let initial = try metrics(webView)
        XCTAssertEqual(try XCTUnwrap(initial["zoom"]), 1, accuracy: 0.01)

        window.setContentSize(NSSize(width: 1200, height: 700))
        webView.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.35))

        let expanded = try metrics(webView)
        let innerWidth = try XCTUnwrap(expanded["innerWidth"])
        let bodyWidth = try XCTUnwrap(expanded["bodyWidth"])
        let zoom = try XCTUnwrap(expanded["zoom"])

        XCTAssertGreaterThan(innerWidth, 1100, "测试窗口应已实际变宽")
        XCTAssertLessThanOrEqual(zoom, 1.001, "放大窗口不应放大网页")
        XCTAssertEqual(bodyWidth, innerWidth, accuracy: 2,
                       "body 布局宽度应跟随视口，而不是被 zoom 压缩到设备宽度")
    }

    @MainActor
    func testDesktopPlatformOverrideChangesNavigatorPlatform() throws {
        let configuration = WKWebViewConfiguration()
        let userContentController = WKUserContentController()
        userContentController.addUserScript(WKUserScript(
            source: TweakJS.desktopPlatform("Win32"),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false))
        configuration.userContentController = userContentController

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let webView = WKWebView(frame: window.contentView?.bounds ?? .zero,
                                configuration: configuration)
        webView.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(webView)
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        webView.loadHTMLString("""
        <!doctype html><html><head><title>platform</title></head>
        <body><main id="text">PinBar</main></body></html>
        """, baseURL: nil)
        try waitUntilReady(webView)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))

        let platform = try evaluate(webView, "navigator.platform") as? String
        XCTAssertEqual(platform, "Win32",
                       "Windows UA 档下 navigator.platform 必须与 UA 一致，否则 CF Turnstile 判环境矛盾")
        // 只覆写 platform：screen 等真实指纹保持 macOS 原值，不破坏桌面响应式布局
        let screen = try evaluate(webView, "window.screen.width") as? Int
        XCTAssertNotEqual(screen, -1)
        let untouched = try evaluate(webView, """
        String(window.__pinbarDeviceEmulation === undefined)
        """) as? String
        XCTAssertEqual(untouched, "true",
                       "桌面平台脚本不应引入移动档的 screen/outer 模拟")
    }

    @MainActor
    func testEnvironmentScriptContainsFullMenubarXSurfaceForAllUAs() throws {
        let ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
            + "(KHTML, like Gecko) Chrome/129.0.0.0 Safari/537.36"
        let script = TweakJS.deviceEmulation(screenWidth: 1280, screenHeight: 720,
                                             userAgent: ua)
        // MenubarX userAgentJs 的完整改写面：screenTop/screen/outer/visibility/mxua/PiP
        for token in ["screenTop", "screen", "'width'", "'height'", "outerWidth",
                      "outerHeight", "visibilityState", "window.mxua",
                      "pipState", "enterpictureinpicture", "leavepictureinpicture",
                      "__pinbarDeviceEmulation", "1280", "720", ua] {
            XCTAssertTrue(script.contains(token), "环境脚本缺少片段：\(token)")
        }
    }

    @MainActor
    func testEnvironmentRuntimeOverridesValuesMxuaAndRelaysPipState() throws {
        // 含双引号/反斜杠/闭合脚本标签的 UA，验证 JSON 字面量转义防止 breakout
        let trickyUA = "Mozilla/5.0 \"Chrome\\129\" </script>"
        let pipExpectation = expectation(description: "pipState true/false relay")
        pipExpectation.expectedFulfillmentCount = 2
        let recorder = PipStateMessageRecorder(expectation: pipExpectation)
        let script = TweakJS.deviceEmulation(screenWidth: 1024, screenHeight: 768,
                                             userAgent: trickyUA)
        let (window, webView) = try makeEnvironmentWebView(
            width: 1024, height: 768, script: script, recorder: recorder)
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        XCTAssertEqual(try evaluate(webView, "window.mxua") as? String, trickyUA,
                       "window.mxua 必须暴露转义后的生效 UA 且原样可读")
        XCTAssertEqual(try evaluate(webView, "window.screenTop") as? Int, 0)
        XCTAssertEqual(try evaluate(webView, "window.screen.width") as? Int, 1024)
        XCTAssertEqual(try evaluate(webView, "window.screen.height") as? Int, 768)
        XCTAssertEqual(try evaluate(webView, "window.outerWidth") as? Int, 1024)
        XCTAssertEqual(try evaluate(webView, "window.outerHeight") as? Int, 768)
        XCTAssertEqual(try evaluate(webView, "document.hidden") as? Bool, false)
        XCTAssertEqual(try evaluate(webView, "document.visibilityState") as? String,
                       "visible")

        try evaluate(webView, "window.dispatchEvent(new Event('enterpictureinpicture'))")
        try evaluate(webView, "window.dispatchEvent(new Event('leavepictureinpicture'))")
        wait(for: [pipExpectation], timeout: 5)
        XCTAssertEqual(recorder.values, [true, false],
                       "pipState 必须按进入/离开顺序向原生中继 Bool")
    }

    @MainActor
    func testDesktopEnvironmentWithoutFixedSizeFallsBackToLiveViewport() throws {
        // 桌面档传 0/0（MenubarX 实时 view 尺寸语义）：screen/outer 回退到实时视口，
        // mxua 在原生 UA 为空时回退 navigator.userAgent。
        let script = TweakJS.deviceEmulation(screenWidth: 0, screenHeight: 0,
                                             userAgent: "")
        let (window, webView) = try makeEnvironmentWebView(
            width: 900, height: 640, script: script)
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        let json = try evaluate(webView, """
        JSON.stringify({
          screenWidth: window.screen.width,
          screenHeight: window.screen.height,
          outerWidth: window.outerWidth,
          outerHeight: window.outerHeight,
          innerWidth: window.innerWidth,
          innerHeight: window.innerHeight,
          mxua: window.mxua
        })
        """) as? String
        let data = try XCTUnwrap(json?.data(using: .utf8))
        let values = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(values?["screenWidth"] as? Int, values?["innerWidth"] as? Int)
        XCTAssertEqual(values?["screenHeight"] as? Int, values?["innerHeight"] as? Int)
        XCTAssertEqual(values?["outerWidth"] as? Int, values?["innerWidth"] as? Int)
        XCTAssertEqual(values?["outerHeight"] as? Int, values?["innerHeight"] as? Int)
        let mxua = values?["mxua"] as? String
        XCTAssertFalse(mxua?.isEmpty ?? true, "空生效 UA 时 mxua 应回退 navigator.userAgent")
    }

    @MainActor
    private func makeEnvironmentWebView(width: Int, height: Int, script: String,
                                        recorder: PipStateMessageRecorder? = nil) throws
        -> (NSWindow, WKWebView) {
        let configuration = WKWebViewConfiguration()
        let userContentController = WKUserContentController()
        if let recorder {
            userContentController.add(recorder, name: "pipState")
        }
        userContentController.addUserScript(WKUserScript(
            source: script,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        configuration.userContentController = userContentController

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let webView = WKWebView(frame: window.contentView?.bounds ?? .zero,
                                configuration: configuration)
        webView.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(webView)
        window.orderBack(nil)
        webView.loadHTMLString("""
        <!doctype html><html><head><meta name="viewport" content="width=device-width">
        </head><body><main>PinBar</main></body></html>
        """, baseURL: nil)
        try waitUntilReady(webView)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        return (window, webView)
    }

    private func metrics(_ webView: WKWebView) throws -> [String: Double] {
        let value = try evaluate(webView, """
        JSON.stringify({
          innerWidth: window.innerWidth,
          bodyWidth: document.body.clientWidth,
          zoom: parseFloat(document.body.style.zoom || '1')
        })
        """)
        let json = try XCTUnwrap(value as? String)
        return try JSONDecoder().decode([String: Double].self, from: Data(json.utf8))
    }

    private func waitUntilReady(_ webView: WKWebView) throws {
        for _ in 0..<80 {
            if try evaluate(webView, "document.readyState") as? String == "complete" {
                return
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        XCTFail("WKWebView fixture did not finish loading")
    }

    private func evaluate(_ webView: WKWebView, _ source: String) throws -> Any? {
        let expectation = expectation(description: "device emulation JavaScript")
        var result: Any?
        var thrown: Error?
        webView.evaluateJavaScript(source) { value, error in
            result = value
            thrown = error
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 5)
        if let thrown { throw thrown }
        return result
    }
}

private final class PipStateMessageRecorder: NSObject, WKScriptMessageHandler {
    let expectation: XCTestExpectation?
    private(set) var values: [Bool] = []

    init(expectation: XCTestExpectation? = nil) {
        self.expectation = expectation
        super.init()
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.name == "pipState" else { return }
        values.append((message.body as? Bool) ?? false)
        expectation?.fulfill()
    }
}

private final class LocalFixtureSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "pinbar-local-fixture"
    private let pages: [String: String]

    init(pages: [String: String]) {
        self.pages = pages
        super.init()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              let html = pages[url.path] else {
            let error = NSError(domain: "PinBar.LocalFixtureE2E", code: 404,
                                userInfo: [NSLocalizedDescriptionKey: "Missing local fixture"])
            urlSchemeTask.didFailWithError(error)
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                        headerFields: ["Content-Type": "text/html; charset=utf-8",
                                                       "Cache-Control": "no-store"])!
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(Data(html.utf8))
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}

private final class LocalFixtureNavigationDelegate: NSObject, WKNavigationDelegate {
    var expectation: XCTestExpectation?
    private(set) var lastError: Error?

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        lastError = nil
        expectation?.fulfill()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        lastError = error
        expectation?.fulfill()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        lastError = error
        expectation?.fulfill()
    }
}
