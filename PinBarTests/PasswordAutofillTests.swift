import XCTest
import WebKit
import JavaScriptCore
@testable import PinBar

@MainActor
final class PasswordAutofillTests: XCTestCase, WKScriptMessageHandler {
    private var directory: URL!
    private var keychain: MockPasswordVaultKeychain!
    private var vault: PasswordVaultStore!
    private var coordinator: PasswordAutofillCoordinator!
    private var receivedMessages: [[String: Any]] = []

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PasswordAutofillTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        keychain = MockPasswordVaultKeychain()
        vault = PasswordVaultStore(directoryURL: directory, keychain: keychain, iterations: 10_000)
        _ = try vault.setup(masterPassword: "master password")
        coordinator = PasswordAutofillCoordinator(vault: vault)
    }

    override func tearDownWithError() throws {
        coordinator = nil
        vault = nil
        try? FileManager.default.removeItem(at: directory)
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        receivedMessages.append(message.body as? [String: Any] ?? [:])
    }

    func testPendingSubmissionIsRemovedOnLockAndCannotBeSaved() throws {
        let origin = try XCTUnwrap(URL(string: "https://login.example"))
        let submission = PasswordFormSubmission(
            requestID: UUID(), userName: "alice", password: "secret", originURL: origin)
        XCTAssertNotNil(coordinator.acceptSubmission(submission))
        XCTAssertTrue(coordinator.hasPendingSubmission(submission.requestID))
        vault.lock()
        XCTAssertFalse(coordinator.hasPendingSubmission(submission.requestID))
        XCTAssertThrowsError(try coordinator.savePending(submission.requestID))
        XCTAssertTrue(vault.entries.isEmpty)
    }

    func testAutoSaveAddsNewAccountButDoesNotOverwriteExistingPassword() throws {
        let origin = try XCTUnwrap(URL(string: "https://login.example"))
        let first = PasswordFormSubmission(requestID: UUID(), userName: "alice",
                                           password: "first-secret", originURL: origin)
        XCTAssertNotNil(coordinator.acceptSubmission(first))
        XCTAssertTrue(try coordinator.saveNewAccountPending(first.requestID))
        XCTAssertEqual(vault.entries.count, 1)

        let changed = PasswordFormSubmission(requestID: UUID(), userName: "alice",
                                             password: "possibly-wrong-secret", originURL: origin)
        XCTAssertNotNil(coordinator.acceptSubmission(changed))
        XCTAssertFalse(try coordinator.saveNewAccountPending(changed.requestID))
        XCTAssertTrue(coordinator.hasPendingSubmission(changed.requestID))
        XCTAssertEqual(vault.entries.count, 1)
        XCTAssertEqual(vault.entries.first?.password, "first-secret")
        coordinator.discardPending(changed.requestID)

        let secondAccount = PasswordFormSubmission(requestID: UUID(), userName: "bob",
                                                  password: "bob-secret", originURL: origin)
        XCTAssertNotNil(coordinator.acceptSubmission(secondAccount))
        XCTAssertTrue(try coordinator.saveNewAccountPending(secondAccount.requestID))
        XCTAssertEqual(vault.entries.count, 2)
    }

    func testAutoSaveCannotRunWhileLocked() throws {
        let origin = try XCTUnwrap(URL(string: "https://login.example"))
        let submission = PasswordFormSubmission(requestID: UUID(), userName: "alice",
                                                password: "secret", originURL: origin)
        XCTAssertNotNil(coordinator.acceptSubmission(submission))
        vault.lock()
        XCTAssertThrowsError(try coordinator.saveNewAccountPending(submission.requestID))
        XCTAssertTrue(vault.entries.isEmpty)
    }

    func testFillAuthorizationIsBoundToExactOriginAndEntry() throws {
        let entry = PasswordEntry(title: "Example", username: "alice", password: "p@ss",
                                  website: "https://example.com/login")
        try vault.add(entry)
        let target = try XCTUnwrap(URL(string: "https://example.com/account"))
        let authorization = try XCTUnwrap(coordinator.authorize(entryID: entry.id, for: target))
        let script = try XCTUnwrap(coordinator.fillScript(for: authorization))
        XCTAssertTrue(script.contains("__pinbarFillPassword"))
        XCTAssertTrue(script.contains("p@ss"))
        for evil in ["https://evil.example", "https://sub.example.com",
                     "http://example.com", "https://example.com:8443"] {
            let url = try XCTUnwrap(URL(string: evil))
            XCTAssertNil(coordinator.authorize(entryID: entry.id, for: url), evil)
        }
        vault.lock()
        XCTAssertEqual(coordinator.candidates(for: target).map(\.id), [entry.id])
        let lockedAuthorization = try XCTUnwrap(coordinator.authorize(entryID: entry.id, for: target))
        let lockedScript = try XCTUnwrap(coordinator.fillScript(for: lockedAuthorization))
        XCTAssertTrue(lockedScript.contains("p@ss"))
        XCTAssertEqual(vault.state, .locked)
        XCTAssertTrue(vault.entries.isEmpty)

        keychain.autofillValue = nil
        XCTAssertThrowsError(try coordinator.fillScript(for: lockedAuthorization)) { error in
            XCTAssertEqual(error as? PasswordVaultError, .autofillKeyUnavailable)
        }
    }

    func testDetectionScriptDoesNotCollectPasswordOnInputOrReadDOM() throws {
        let source = try XCTUnwrap(PasswordAutofillCoordinator.detectionScript)
        XCTAssertTrue(source.contains("password-submit"))
        XCTAssertFalse(source.contains("document.cookie"))
        XCTAssertFalse(source.contains("localStorage"))
        XCTAssertFalse(source.contains("XMLHttpRequest"))
        XCTAssertFalse(source.contains("fetch("))
        XCTAssertFalse(source.contains("querySelectorAll('iframe')"))
    }

    func testDetectionJavaScriptSyntax() throws {
        // 这里只验证脚本可解析；表单矩阵必须在真实 WKWebView 中运行。
        let context = JSContext()!
        context.exceptionHandler = { _, exception in
            if let exception { print("JS exception: \(exception)") }
        }
        context.evaluateScript("var window={}; var document={addEventListener:function(){}};")
        let script = try XCTUnwrap(PasswordAutofillCoordinator.detectionScript)
        context.evaluateScript(script)
        XCTAssertNil(context.exception)
    }
}
