import XCTest
import WebKit
import Network
@testable import PinBar

/// 仅监听 127.0.0.1 的临时 HTTP 服务；不访问第三方登录站点。
private final class LoopbackHTTPServer {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "pinbar.password.test.http")
    private(set) var port: UInt16 = 0
    private let html: [String: String]

    init(html: [String: String]) { self.html = html }

    func start() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        var startError: Error?
        listener.stateUpdateHandler = { (state: NWListener.State) in
            switch state {
            case .ready: ready.signal()
            case .failed(let error): startError = error; ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.start(queue: queue)
        ready.wait()
        if let startError { throw startError }
        port = listener.port?.rawValue ?? 0
        XCTAssertNotEqual(port, 0)
        self.listener = listener
    }

    func stop() { listener?.cancel(); listener = nil }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self, let data,
                  let request = String(data: data, encoding: .utf8),
                  let path = request.split(separator: " ").dropFirst().first else {
                connection.cancel(); return
            }
            let body = self.html[String(path)] ?? "not found"
            let status = self.html[String(path)] == nil ? "404 Not Found" : "200 OK"
            let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }
}

@MainActor
final class PasswordWebMatrixTests: XCTestCase, WKScriptMessageHandler {
    private struct PasswordObservation {
        let password: String?
        let frameInfo: WKFrameInfo
        let acceptedByProductionGuard: Bool
    }

    private var server: LoopbackHTTPServer!
    private var frameServer: LoopbackHTTPServer!
    private var webView: WKWebView!
    private var received: [[String: Any]] = []
    private var receivedFrameInfos: [WKFrameInfo] = []
    private var passwordObservations: [PasswordObservation] = []
    private var messageExpectation: XCTestExpectation?
    private var expectedMessageType: String?
    private var expectedPassword: String?

    override func setUpWithError() throws {
        frameServer = LoopbackHTTPServer(html: [
            "/frame": Self.page(id: "cross-origin-load-frame", form: """
                <form id="frameForm"><input id="fu" name="username" value="frame-user">
                <input id="fp" type="password" value="frame-load-secret">
                <button id="fs" type="submit">Frame</button></form>
                <script>
                setTimeout(() => {
                  window.webkit.messageHandlers.pinbarPasswordBridge.postMessage({
                    type: 'frame-load-done',
                    passwordReads: window.__pinbarTestPasswordValueReads ?? -1
                  });
                }, 500);
                </script>
                """),
            "/submitframe": Self.page(id: "cross-origin-submit-frame", form: """
                <form id="frameForm"><input id="fu" name="username">
                <input id="fp" type="password"><button id="fs" type="submit">Frame</button></form>
                <script>
                (() => {
                  const result = {
                    type: 'frame-submit-done',
                    parentDocumentAccessed: false,
                    parentBridgeCalled: false,
                    directBridgeCalled: false,
                    detectionInstalled: false,
                    submitClicked: false
                  };
                  try {
                    result.parentDocumentTitle = window.parent.document.title;
                    result.parentDocumentAccessed = true;
                  } catch (error) {
                    result.parentDocumentError = error.name || String(error);
                  }
                  try {
                    const parentBridge = window.parent.webkit.messageHandlers.pinbarPasswordBridge;
                    parentBridge.postMessage({
                      type: 'password-submit',
                      isMainFrame: true,
                      requestID: '00000000-0000-4000-8000-000000000001',
                      username: 'parent-attack',
                      password: 'parent-bridge-secret'
                    });
                    result.parentBridgeCalled = true;
                  } catch (error) {
                    result.parentBridgeError = error.name || String(error);
                  }
                  try {
                    window.webkit.messageHandlers.pinbarPasswordBridge.postMessage({
                      type: 'password-submit',
                      isMainFrame: true,
                      requestID: '00000000-0000-4000-8000-000000000002',
                      username: 'direct-frame-attack',
                      password: 'direct-frame-secret'
                    });
                    result.directBridgeCalled = true;
                  } catch (error) {
                    result.directBridgeError = error.name || String(error);
                  }
                  let attempts = 0;
                  const submit = () => {
                    result.detectionInstalled = !!window.__pinbarPasswordDetectionInstalled;
                    if (!result.detectionInstalled && attempts++ < 100) {
                      setTimeout(submit, 20);
                      return;
                    }
                    document.getElementById('fu').value = 'cross-user';
                    document.getElementById('fp').value = 'cross-frame-secret';
                    document.getElementById('fs').click();
                    result.submitClicked = true;
                    setTimeout(() => {
                      result.submitEvents = window.__pinbarTestSubmitCount || 0;
                      result.passwordReads = window.__pinbarTestPasswordValueReads ?? -1;
                      window.webkit.messageHandlers.pinbarPasswordBridge.postMessage(result);
                    }, 500);
                  };
                  submit();
                })();
                </script>
                """)
        ])
        try frameServer.start()
        let crossOrigin = "http://127.0.0.1:\(frameServer.port)"

        let pages: [String: String] = [
            "/login": Self.page(id: "standard", form: """
                <form id="f"><input id="u" name="username" autocomplete="username">
                <input id="p" type="password" autocomplete="current-password">
                <button id="s" type="submit">Sign in</button></form>
                """),
            "/spa": Self.page(id: "spa", form: """
                <div id="f"><input id="u" name="email" autocomplete="username">
                <input id="p" type="password"><button id="s">Continue</button></div>
                """),
            "/multistep": Self.page(id: "multistep", form: """
                <form id="f"><input id="u" name="email"><button id="next" type="button">Next</button>
                <div id="passwordStep" hidden><input id="p" type="password">
                <button id="s" type="submit">Sign in</button></div></form>
                """),
            "/sameorigin": Self.page(id: "sameorigin", form: """
                <form id="main"><input id="u" name="username" value="main-user">
                <input id="p" type="password" value="same-origin-main-secret"></form>
                <iframe src="/sameoriginframe" width="320" height="180"></iframe>
                """),
            "/sameoriginframe": Self.page(id: "sameoriginframe", form: """
                <form id="frameForm"><input id="fu" name="username" value="frame-user">
                <input id="fp" type="password" value="same-origin-frame-secret">
                <button id="fs" type="submit">Frame</button></form>
                <script>
                setTimeout(() => {
                  window.webkit.messageHandlers.pinbarPasswordBridge.postMessage({
                    type: 'same-origin-frame-load-done',
                    sameOrigin: window.parent.location.origin === window.location.origin,
                    passwordReads: window.__pinbarTestPasswordValueReads ?? -1
                  });
                }, 300);
                </script>
                """),
            "/crossorigin": Self.page(id: "crossorigin", form: """
                <form id="main"><input id="u" name="username" value="main-user">
                <input id="p" type="password" value="main-load-secret"></form>
                <iframe id="child" src="\(crossOrigin)/frame" width="320" height="180"></iframe>
                """),
            "/crossoriginsubmit": Self.page(id: "crossoriginsubmit", form: """
                <form id="main"><input id="u" name="username" value="main-user">
                <input id="p" type="password" value="main-load-secret">
                <button id="ms" type="submit">Main sign in</button></form>
                <iframe id="child" src="\(crossOrigin)/submitframe" width="320" height="180"></iframe>
                """)
        ]
        server = LoopbackHTTPServer(html: pages)
        try server.start()
        XCTAssertNotEqual(server.port, frameServer.port)

        let config = WKWebViewConfiguration()
        let controller = WKUserContentController()
        controller.add(self, name: PasswordAutofillCoordinator.bridgeName)
        controller.addUserScript(WKUserScript(source: Self.testPasswordReadProbe,
                                              injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false))
        let source = try XCTUnwrap(PasswordAutofillCoordinator.detectionScript)
        // 测试刻意注入所有 frame，才能验证子 frame 真实提交也会被原生守卫拒绝。
        // 生产 PasswordAutofillCoordinator.install 仍只向 main frame 注入。
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd,
                                               forMainFrameOnly: false))
        config.userContentController = controller
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 700), configuration: config)
    }

    override func tearDownWithError() throws {
        webView?.configuration.userContentController.removeAllScriptMessageHandlers()
        webView = nil
        server?.stop()
        server = nil
        frameServer?.stop()
        frameServer = nil
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        XCTAssertTrue(Thread.isMainThread)
        let body = message.body as? [String: Any] ?? [:]
        let type = body["type"] as? String
        received.append(body)
        receivedFrameInfos.append(message.frameInfo)

        var acceptedPassword = false
        if type == "password-submit" {
            // 直接走生产初始化器；不得为测试另写一套 frame 判断。
            let submission = PasswordFormSubmission(payload: body, message: message)
            acceptedPassword = submission != nil
            passwordObservations.append(PasswordObservation(
                password: body["password"] as? String,
                frameInfo: message.frameInfo,
                acceptedByProductionGuard: acceptedPassword
            ))
        }

        let typeMatches = expectedMessageType == nil || expectedMessageType == type
        let passwordMatches = expectedPassword == nil
            || body["password"] as? String == expectedPassword
        let guardAllowsMessage = type != "password-submit" || acceptedPassword
        if let expectation = messageExpectation, typeMatches, passwordMatches, guardAllowsMessage {
            expectation.fulfill()
            messageExpectation = nil
            expectedMessageType = nil
            expectedPassword = nil
        }
    }

    private func expectMessage(type: String, password: String? = nil,
                               description: String) -> XCTestExpectation {
        let expectation = expectation(description: description)
        messageExpectation = expectation
        expectedMessageType = type
        expectedPassword = password
        return expectation
    }

    private func messageIndex(type: String) throws -> Int {
        try XCTUnwrap(received.firstIndex { $0["type"] as? String == type })
    }

    private func assertMainFrameOrigin(_ frameInfo: WKFrameInfo,
                                       file: StaticString = #filePath,
                                       line: UInt = #line) {
        XCTAssertTrue(frameInfo.isMainFrame, file: file, line: line)
        XCTAssertEqual(frameInfo.securityOrigin.host, "127.0.0.1", file: file, line: line)
        XCTAssertEqual(frameInfo.securityOrigin.port, Int(server.port), file: file, line: line)
    }

    private func assertCrossOriginFrame(_ frameInfo: WKFrameInfo,
                                        file: StaticString = #filePath,
                                        line: UInt = #line) {
        XCTAssertFalse(frameInfo.isMainFrame, file: file, line: line)
        let origin = frameInfo.securityOrigin
        XCTAssertEqual(origin.protocol, "http", file: file, line: line)
        XCTAssertEqual(origin.host, "127.0.0.1", file: file, line: line)
        XCTAssertEqual(origin.port, Int(frameServer.port), file: file, line: line)
        XCTAssertNotEqual(origin.port, Int(server.port), file: file, line: line)
        XCTAssertEqual(frameInfo.request.url?.host, "127.0.0.1", file: file, line: line)
        XCTAssertEqual(frameInfo.request.url?.port, Int(frameServer.port), file: file, line: line)
        XCTAssertEqual(webView.url?.host, "127.0.0.1", file: file, line: line)
        XCTAssertEqual(webView.url?.port, Int(server.port), file: file, line: line)
    }

    private func evaluateMainFrameInt(_ expression: String) throws -> Int {
        let done = expectation(description: "evaluate main-frame integer")
        var result: Int?
        var evaluationError: Error?
        webView.evaluateJavaScript(expression) { value, error in
            result = value as? Int
            evaluationError = error
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertNil(evaluationError)
        return try XCTUnwrap(result)
    }

    private func load(_ path: String) throws {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)\(path)"))
        let loaded = expectation(description: "load \(path)")
        let delegate = NavigationDelegate { loaded.fulfill() }
        webView.navigationDelegate = delegate
        webView.load(URLRequest(url: url))
        wait(for: [loaded], timeout: 10)
        webView.navigationDelegate = nil
        // 保留 delegate 到导航结束；局部对象此时可释放。
        withExtendedLifetime(delegate) {}
    }

    func testStandardSpaAndVisibleMultiStepSubmitReportOnlyMainFrame() throws {
        try load("/login")
        var submitted = expectMessage(type: "password-submit", password: "secret",
                                      description: "standard message")
        webView.evaluateJavaScript("document.getElementById('u').value='alice';document.getElementById('p').value='secret';document.getElementById('s').click()")
        wait(for: [submitted], timeout: 5)
        XCTAssertEqual(received.last?["username"] as? String, "alice")
        XCTAssertEqual(received.last?["password"] as? String, "secret")
        XCTAssertEqual(try XCTUnwrap(passwordObservations.last).acceptedByProductionGuard, true)

        try load("/spa")
        submitted = expectMessage(type: "password-submit", password: "spa-pass",
                                  description: "spa message")
        webView.evaluateJavaScript("document.getElementById('u').value='spa@example.com';document.getElementById('p').value='spa-pass';document.getElementById('s').click()")
        wait(for: [submitted], timeout: 5)
        XCTAssertEqual(received.last?["password"] as? String, "spa-pass")

        try load("/multistep")
        submitted = expectMessage(type: "password-submit", password: "multi-pass",
                                   description: "multi-step message")
        webView.evaluateJavaScript("document.getElementById('passwordStep').hidden=false;document.getElementById('u').value='multi';document.getElementById('p').value='multi-pass';document.getElementById('s').click()")
        wait(for: [submitted], timeout: 5)
        XCTAssertEqual(received.last?["password"] as? String, "multi-pass")
    }

    func testSameOriginLoad() throws {
        let loadedFrame = expectMessage(type: "same-origin-frame-load-done",
                                        description: "same-origin frame loaded")
        try load("/sameorigin")
        wait(for: [loadedFrame], timeout: 8)

        let index = try messageIndex(type: "same-origin-frame-load-done")
        let frameInfo = receivedFrameInfos[index]
        XCTAssertFalse(frameInfo.isMainFrame)
        XCTAssertEqual(frameInfo.securityOrigin.host, "127.0.0.1")
        XCTAssertEqual(frameInfo.securityOrigin.port, Int(server.port))
        XCTAssertEqual(received[index]["sameOrigin"] as? Bool, true)
        XCTAssertEqual(received[index]["passwordReads"] as? Int, 0)
        XCTAssertTrue(passwordObservations.isEmpty, "同 origin iframe 仅加载也不得上报密码")
        XCTAssertEqual(try evaluateMainFrameInt("window.__pinbarTestPasswordValueReads ?? -1"), 0)
    }

    func testCrossOriginLoad() throws {
        let loadedFrame = expectMessage(type: "frame-load-done",
                                        description: "cross-origin frame loaded")
        try load("/crossorigin")
        wait(for: [loadedFrame], timeout: 8)

        let index = try messageIndex(type: "frame-load-done")
        // 同 host、同 scheme、不同非默认端口也是真实 cross-origin。
        assertCrossOriginFrame(receivedFrameInfos[index])
        XCTAssertEqual(received[index]["passwordReads"] as? Int, 0)
        XCTAssertTrue(passwordObservations.isEmpty, "跨源 iframe 仅加载不应读取或发送密码")
        XCTAssertFalse(received.contains { $0["type"] as? String == "password-submit" })
        XCTAssertFalse(received.contains { $0["password"] != nil })
        XCTAssertEqual(try evaluateMainFrameInt("window.__pinbarTestPasswordValueReads ?? -1"), 0)
    }

    func testCrossOriginSubmitRejected() throws {
        let finished = expectMessage(type: "frame-submit-done",
                                     description: "cross-origin frame exercise finished")
        try load("/crossoriginsubmit")
        wait(for: [finished], timeout: 12)

        let resultIndex = try messageIndex(type: "frame-submit-done")
        assertCrossOriginFrame(receivedFrameInfos[resultIndex])
        let result = received[resultIndex]
        XCTAssertEqual(result["parentDocumentAccessed"] as? Bool, false)
        XCTAssertNotNil(result["parentDocumentError"], "父文档必须受同源策略保护")
        XCTAssertEqual(result["parentBridgeCalled"] as? Bool, false)
        XCTAssertNotNil(result["parentBridgeError"], "子 frame 不得取得主 frame 的 JavaScript bridge")
        XCTAssertEqual(result["directBridgeCalled"] as? Bool, true)
        XCTAssertEqual(result["detectionInstalled"] as? Bool, true)
        XCTAssertEqual(result["submitClicked"] as? Bool, true)
        XCTAssertGreaterThanOrEqual(result["submitEvents"] as? Int ?? 0, 1)

        // 真实 frame submit 与带 isMainFrame:true 的伪造消息都必须到达原生侧，
        // 且全部只能由 WKScriptMessage.frameInfo 判定为子 frame 并拒绝。
        XCTAssertTrue(passwordObservations.contains { $0.password == "cross-frame-secret" },
                      "应观测到 frame 内真实提交，否则没有覆盖守卫")
        XCTAssertTrue(passwordObservations.contains { $0.password == "direct-frame-secret" },
                      "应观测到子 frame 直接伪造消息，否则没有覆盖 main-frame 守卫")
        XCTAssertTrue(received.contains {
            $0["password"] as? String == "direct-frame-secret"
                && $0["isMainFrame"] as? Bool == true
        }, "伪造消息必须携带 isMainFrame:true，验证原生侧不信任网页声明")
        XCTAssertFalse(passwordObservations.contains { $0.password == "parent-bridge-secret" },
                       "跨源 frame 不应调用到主 frame bridge")
        for observation in passwordObservations {
            XCTAssertFalse(observation.frameInfo.isMainFrame)
            assertCrossOriginFrame(observation.frameInfo)
            XCTAssertFalse(observation.acceptedByProductionGuard,
                           "WKFrameInfo 非 main frame 时必须拒绝，忽略网页伪造字段")
        }

        // 正对照：同一跨源页面的主 frame 合法提交仍被生产守卫接受。
        let mainSubmitted = expectMessage(type: "password-submit", password: "main-accepted-secret",
                                          description: "main-frame control submission")
        let clicked = expectation(description: "click main-frame submit")
        var clickError: Error?
        webView.evaluateJavaScript("document.getElementById('u').value='main-user';document.getElementById('p').value='main-accepted-secret';document.getElementById('ms').click();") { _, error in
            clickError = error
            clicked.fulfill()
        }
        wait(for: [clicked], timeout: 5)
        XCTAssertNil(clickError)
        wait(for: [mainSubmitted], timeout: 5)
        let mainObservation = try XCTUnwrap(passwordObservations.last {
            $0.password == "main-accepted-secret"
        })
        XCTAssertTrue(mainObservation.acceptedByProductionGuard)
        assertMainFrameOrigin(mainObservation.frameInfo)
    }

    func testFillJavaScriptDispatchesInputAndDoesNotSubmit() throws {
        try load("/login")
        let script = """
        window.__pinbarFillPassword('alice','fill-secret','request');
        JSON.stringify({u:document.getElementById('u').value,p:document.getElementById('p').value});
        """
        let done = expectation(description: "fill")
        webView.evaluateJavaScript(script) { value, error in
            XCTAssertNil(error)
            let json = value as? String
            XCTAssertTrue(json?.contains("fill-secret") == true)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertFalse(received.contains { $0["type"] as? String == "password-submit" },
                       "填充本身不得触发表单提交/保存消息")
    }

    /// 仅测试探针：统计密码 value getter，并阻止真实表单导航以保留 frame 取证环境。
    /// 不参与 App 的采集、Origin 或 main-frame 安全判断。
    private static let testPasswordReadProbe = """
    (() => {
      window.__pinbarTestPasswordValueReads = 0;
      window.__pinbarTestSubmitCount = 0;
      const inputPrototype = HTMLInputElement.prototype;
      const descriptor = Object.getOwnPropertyDescriptor(inputPrototype, 'value');
      if (descriptor && descriptor.get && descriptor.set) {
        Object.defineProperty(inputPrototype, 'value', {
          configurable: true,
          enumerable: descriptor.enumerable,
          get() {
            if (this.getAttribute('type') === 'password') {
              window.__pinbarTestPasswordValueReads += 1;
            }
            return descriptor.get.call(this);
          },
          set(value) { descriptor.set.call(this, value); }
        });
      }
      document.addEventListener('submit', event => {
        window.__pinbarTestSubmitCount += 1;
        event.preventDefault();
      }, true);
    })();
    """

    private static func page(id: String, form: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><title>\(id)</title></head>
        <body data-page="\(id)">\(form)</body></html>
        """
    }
}

private final class NavigationDelegate: NSObject, WKNavigationDelegate {
    private let onFinish: () -> Void
    init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onFinish() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { onFinish() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { onFinish() }
}
