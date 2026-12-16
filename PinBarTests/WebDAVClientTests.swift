import XCTest
@testable import PinBar

final class WebDAVClientTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockWebDAVServer.reset()
    }

    override func tearDown() {
        MockWebDAVServer.reset()
        super.tearDown()
    }

    func testConnectionPropfindParsesXMLAndUsesBasicAuth() async throws {
        let dateText = "Sun, 09 Nov 2025 08:30:00 GMT"
        MockWebDAVServer.handler = { request in
            XCTAssertEqual(request.method, "PROPFIND")
            XCTAssertEqual(request.path, "/remote/dav/backups/space%20one/")
            XCTAssertEqual(request.depth, "0")
            XCTAssertEqual(request.authorization, "Basic \(Data("alice:webdav-secret".utf8).base64EncodedString())")
            XCTAssertFalse(request.url.contains("webdav-secret"))
            return .response(status: 207, body: Data("""
            <?xml version="1.0" encoding="utf-8"?>
            <d:multistatus xmlns:d="DAV:">
              <d:response>
                <d:href>/remote/dav/backups/space%20one/</d:href>
                <d:propstat><d:prop>
                  <d:getlastmodified>\(dateText)</d:getlastmodified>
                  <d:resourcetype><d:collection/></d:resourcetype>
                </d:prop></d:propstat>
              </d:response>
            </d:multistatus>
            """.utf8))
        }

        let client = try makeClient(directory: "backups/space one")
        let root = try await client.testConnection()
        XCTAssertTrue(root.isDirectory)
        XCTAssertEqual(root.relativePath, "")
        XCTAssertEqual(root.url.path.removingPercentEncoding.map { $0.hasSuffix("/") ? String($0.dropLast()): $0 }, "/remote/dav/backups/space one")
        XCTAssertNotNil(root.lastModified)
        XCTAssertEqual(MockWebDAVServer.requests.count, 1)
        XCTAssertFalse(String(describing: client).contains("webdav-secret"))
    }

    func testListDirectoryParsesHrefDatesLengthCollectionAndETag() async throws {
        MockWebDAVServer.handler = { request in
            XCTAssertEqual(request.method, "PROPFIND")
            XCTAssertEqual(request.depth, "1")
            return .response(status: 207, body: Self.multistatusFixture)
        }
        let client = try makeClient(directory: "backups")
        let resources = try await client.listDirectory()

        XCTAssertEqual(resources.count, 2)
        let archive = try XCTUnwrap(resources.first { $0.fileName == "archive file.pbc" })
        XCTAssertEqual(archive.relativePath, "archives/archive file.pbc")
        XCTAssertEqual(archive.contentLength, 12_345)
        XCTAssertFalse(archive.isDirectory)
        XCTAssertEqual(archive.etag, "\"archive-etag-7\"")
        let expectedDate = DateFormatter.webDAVTestDate.date(from: "Sun, 09 Nov 2025 08:30:00 GMT")
        XCTAssertEqual(archive.lastModified, expectedDate)

        let directory = try XCTUnwrap(resources.first { $0.isDirectory })
        XCTAssertEqual(directory.relativePath, "archives")
        XCTAssertNil(directory.contentLength)
    }

    func testCreateUploadDownloadDeleteRoundTripAndHeaders() async throws {
        let payload = Data("encrypted archive bytes".utf8) + Data([0, 1, 2])
        MockWebDAVServer.handler = { request in
            switch request.method {
            case "MKCOL":
                XCTAssertTrue(request.path == "/remote/dav/backups" || request.path.hasPrefix("/remote/dav/backups/"))
                return .response(status: 201)
            case "PUT":
                XCTAssertEqual(request.path, "/remote/dav/backups/archives/r-001.pbc")
                XCTAssertEqual(request.body, payload)
                XCTAssertEqual(request.contentLength, String(payload.count))
                XCTAssertEqual(request.ifNoneMatch, "*")
                XCTAssertEqual(request.contentType, "application/octet-stream")
                return .response(status: 201)
            case "GET":
                XCTAssertEqual(request.path, "/remote/dav/backups/archives/r-001.pbc")
                return .response(status: 200, body: payload)
            case "DELETE":
                XCTAssertEqual(request.path, "/remote/dav/backups/archives/r-001.pbc")
                return .response(status: 204)
            default:
                return .response(status: 500)
            }
        }

        let client = try makeClient(directory: "backups")
        let created = try await client.createDirectory("archives", createIntermediates: true)
        XCTAssertTrue(created)

        let putResponse = try await client.upload(
            payload,
            path: "archives/r-001.pbc",
            ifNoneMatchStar: true
        )
        XCTAssertEqual(putResponse.statusCode, 201)

        let downloaded = try await client.download("archives/r-001.pbc")
        XCTAssertEqual(downloaded, payload)

        let deleteResponse = try await client.delete("archives/r-001.pbc")
        XCTAssertEqual(deleteResponse.statusCode, 204)

        let methods = MockWebDAVServer.requests.map(\.method)
        XCTAssertEqual(methods, ["MKCOL", "MKCOL", "PUT", "GET", "DELETE"])
        XCTAssertTrue(MockWebDAVServer.requests.allSatisfy {
            $0.authorization == "Basic \(Data("alice:webdav-secret".utf8).base64EncodedString())"
            && !$0.url.contains("webdav-secret")
        })
    }

    func testUploadIfMatchSupportsOptimisticConcurrency() async throws {
        MockWebDAVServer.handler = { request in
            XCTAssertEqual(request.method, "PUT")
            XCTAssertEqual(request.ifMatch, "\"remote-revision-4\"")
            return .response(status: 204)
        }
        let client = try makeClient()
        let response = try await client.upload(Data("next".utf8), path: "manifest.json", ifMatch: "\"remote-revision-4\"")
        XCTAssertEqual(response.statusCode, 204)
    }

    func testDownloadWithETagUsesSameGETResponseWithoutPROPFIND() async throws {
        MockWebDAVServer.handler = { request in
            XCTAssertEqual(request.method, "GET")
            XCTAssertTrue(request.path.hasSuffix("/current.json"))
            return .response(status: 200,
                             headers: ["ETag": "\"get-etag-9\""],
                             body: Data("manifest".utf8))
        }
        let client = try makeClient()
        let response = try await client.downloadWithETag("manifests/current.json")
        XCTAssertEqual(response.data, Data("manifest".utf8))
        XCTAssertEqual(response.etag, "\"get-etag-9\"")
        XCTAssertEqual(MockWebDAVServer.requests.map(\.method), ["GET"])
    }

    func testHTTP401404500AndPreconditionErrorsAreMapped() async throws {
        let cases: [(status: Int, expected: PBWebDAVError)] = [
            (401, .unauthorized),
            (403, .forbidden),
            (404, .notFound),
            (405, .methodNotAllowed),
            (409, .conflict),
            (412, .preconditionFailed),
            (423, .locked),
            (500, .serverError(500)),
            (503, .serverError(503)),
            (418, .unexpectedHTTPStatus(418))
        ]

        for testCase in cases {
            MockWebDAVServer.reset()
            MockWebDAVServer.handler = { _ in .response(status: testCase.status) }
            let client = try makeClient()
            do {
                _ = try await client.download("missing.pbc")
                XCTFail("Expected HTTP \(testCase.status) to throw")
            } catch let error as PBWebDAVError {
                XCTAssertEqual(error, testCase.expected, "HTTP \(testCase.status)")
                XCTAssertFalse(error.localizedDescription.contains("webdav-secret"))
            } catch {
                XCTFail("Unexpected error \(error)")
            }
        }
    }

    func testInvalidXMLAndMissingHrefAreRejected() async throws {
        let invalidDocuments = [
            Data("this is not xml".utf8),
            Data("""
            <?xml version="1.0"?><d:multistatus xmlns:d="DAV:"><d:response>
            <d:propstat><d:prop><d:getcontentlength>not-a-number</d:getcontentlength></d:prop></d:propstat>
            </d:response></d:multistatus>
            """.utf8)
        ]

        for document in invalidDocuments {
            MockWebDAVServer.reset()
            MockWebDAVServer.handler = { _ in .response(status: 207, body: document) }
            let client = try makeClient()
            do {
                _ = try await client.propfind()
                XCTFail("Expected invalid XML to throw")
            } catch let error as PBWebDAVError {
                XCTAssertEqual(error, .invalidXML)
            }
        }
    }

    func testDeleteSendsIfMatchAndMapsPreconditionFailure() async throws {
        MockWebDAVServer.reset()
        MockWebDAVServer.handler = { request in
            XCTAssertEqual(request.method, "DELETE")
            XCTAssertEqual(request.ifMatch, #""manifest-etag-42""#)
            return .response(status: 204)
        }
        let client = try makeClient()
        _ = try await client.delete("archives/current.json", ifMatch: #""manifest-etag-42""#)
        XCTAssertEqual(MockWebDAVServer.requests.count, 1)

        MockWebDAVServer.reset()
        MockWebDAVServer.handler = { _ in .response(status: 412) }
        do {
            _ = try await client.delete("archives/current.json", ifMatch: #""old-etag""#)
            XCTFail("Expected 412")
        } catch let error as PBWebDAVError {
            XCTAssertEqual(error, .preconditionFailed)
        }
    }

    func testTimeoutCancelledAndTransportErrorsAreMapped() async throws {
        let cases: [(code: Int, expected: PBWebDAVError)] = [
            (NSURLErrorTimedOut, .timedOut),
            (NSURLErrorCancelled, .cancelled),
            (NSURLErrorCannotConnectToHost, .transport(NSURLErrorCannotConnectToHost))
        ]
        for testCase in cases {
            MockWebDAVServer.reset()
            MockWebDAVServer.handler = { _ in
                .failure(NSError(domain: NSURLErrorDomain, code: testCase.code))
            }
            let client = try makeClient()
            do {
                _ = try await client.testConnection()
                XCTFail("Expected transport failure")
            } catch let error as PBWebDAVError {
                XCTAssertEqual(error, testCase.expected)
            }
        }
    }

    func testPreCancelledRequestDoesNotTouchNetwork() async throws {
        let client = try makeClient()
        let task = Task { try await client.download("archive.pbc") }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch let error as PBWebDAVError {
            XCTAssertEqual(error, .cancelled)
        }
        XCTAssertEqual(MockWebDAVServer.requests.count, 0)
    }

    func testURLNormalizationRejectsCredentialsTraversalAndUnsupportedSchemes() throws {
        let client = try PBWebDAVClient(
            baseURL: XCTUnwrap(URL(string: "https://example.com/remote.php/dav/files/user")),
            directory: "/backups//space one/",
            credential: PBWebDAVCredential(username: "alice", password: "webdav-secret"),
            sessionConfiguration: MockWebDAVServer.configuration()
        )
        XCTAssertEqual(client.rootURL.absoluteString,
                       "https://example.com/remote.php/dav/files/user/backups/space%20one/")
        XCTAssertEqual(client.directory, "backups/space one")

        let fileURL = try client.url(for: "archives/a b/文件.pbc")
        XCTAssertEqual(fileURL.path, "/remote.php/dav/files/user/backups/space one/archives/a b/文件.pbc")
        XCTAssertEqual(fileURL.absoluteString.contains("%20"), true)
        XCTAssertFalse(fileURL.absoluteString.contains("webdav-secret"))
        XCTAssertThrowsError(try client.url(for: "../../etc/passwd")) {
            XCTAssertEqual($0 as? PBWebDAVError, .invalidPath)
        }
        XCTAssertThrowsError(try client.url(for: "%2e%2e/secret")) {
            XCTAssertEqual($0 as? PBWebDAVError, .invalidPath)
        }

        XCTAssertThrowsError(try PBWebDAVClient(
            baseURL: XCTUnwrap(URL(string: "https://alice:webdav-secret@example.com/dav")),
            directory: "",
            credential: nil
        )) {
            guard case .invalidConfiguration = $0 as? PBWebDAVError else {
                return XCTFail("Expected invalidConfiguration")
            }
        }
        XCTAssertThrowsError(try PBWebDAVClient(
            baseURL: XCTUnwrap(URL(string: "ftp://example.com/dav")),
            directory: ""
        ))
        XCTAssertThrowsError(try PBWebDAVClient(
            baseURL: XCTUnwrap(URL(string: "https://example.com/dav?token=webdav-secret")),
            directory: ""
        ))
        XCTAssertThrowsError(try PBWebDAVClient(
            baseURL: XCTUnwrap(URL(string: "https://example.com/dav")),
            directory: "../outside"
        ))
    }

    func testSafeDescriptionRemovesPasswordUserInfoQueryAndFragment() throws {
        let url = try XCTUnwrap(URL(
            string: "https://alice:webdav-secret@example.com/dav?token=webdav-secret#fragment"
        ))
        let redacted = PBWebDAVClient.redactedDescription(url)
        XCTAssertFalse(redacted.contains("webdav-secret"))
        XCTAssertFalse(redacted.contains("alice"))
        XCTAssertFalse(redacted.contains("token"))
        XCTAssertFalse(redacted.contains("fragment"))
        XCTAssertEqual(redacted, "https://example.com/dav")
    }

    // MARK: Helpers

    private func makeClient(directory: String = "") throws -> PBWebDAVClient {
        try PBWebDAVClient(
            baseURL: XCTUnwrap(URL(string: "https://dav.example.test/remote/dav/")),
            directory: directory,
            credential: PBWebDAVCredential(username: "alice", password: "webdav-secret"),
            timeout: 2,
            sessionConfiguration: MockWebDAVServer.configuration()
        )
    }

    fileprivate static var multistatusFixture: Data {
        Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <d:multistatus xmlns:d="DAV:">
          <d:response>
            <d:href>/remote/dav/backups/</d:href>
            <d:propstat><d:prop>
              <d:getlastmodified>Sun, 09 Nov 2025 08:30:00 GMT</d:getlastmodified>
              <d:resourcetype><d:collection/></d:resourcetype>
            </d:prop></d:propstat>
          </d:response>
          <d:response>
            <d:href>/remote/dav/backups/archives/</d:href>
            <d:propstat><d:prop>
              <d:resourcetype><d:collection/></d:resourcetype>
            </d:prop></d:propstat>
          </d:response>
          <d:response>
            <d:href>/remote/dav/backups/archives/archive%20file.pbc</d:href>
            <d:propstat><d:prop>
              <d:getlastmodified>Sun, 09 Nov 2025 08:30:00 GMT</d:getlastmodified>
              <d:getcontentlength>12345</d:getcontentlength>
              <d:getetag>"archive-etag-7"</d:getetag>
              <d:resourcetype/>
            </d:prop></d:propstat>
          </d:response>
        </d:multistatus>
        """.utf8)
    }
}

// MARK: - URLProtocol mock

final class MockWebDAVServer {
    struct Request {
        let method: String
        let url: String
        let path: String
        let authorization: String?
        let depth: String?
        let contentType: String?
        let contentLength: String?
        let ifNoneMatch: String?
        let ifMatch: String?
        let body: Data
    }

    struct Response {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    enum Result {
        case response(Response)
        case failure(NSError)
    }

    private static let lock = NSLock()
    private static var _requests: [Request] = []
    private static var _handler: ((Request) -> Result)?

    static var requests: [Request] {
        lock.lock()
        defer { lock.unlock() }
        return _requests
    }

    static var handler: ((Request) -> Result)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _handler
        }
        set {
            lock.lock()
            _handler = newValue
            lock.unlock()
        }
    }

    static func reset() {
        lock.lock()
        _requests.removeAll()
        _handler = nil
        lock.unlock()
    }

    static func record(_ request: Request) -> Result? {
        lock.lock()
        _requests.append(request)
        let handler = _handler
        lock.unlock()
        return handler?(request)
    }

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockWebDAVURLProtocol.self]
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return configuration
    }
}

final class MockWebDAVURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let method = request.httpMethod else {
            client?.urlProtocol(self, didFailWithError: NSError(domain: NSURLErrorDomain, code: NSURLErrorBadURL))
            return
        }
        let body = request.httpBody ?? Self.readStream(request.httpBodyStream)
        let mockRequest = MockWebDAVServer.Request(
            method: method,
            url: url.absoluteString,
            path: URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? url.path,
            authorization: request.value(forHTTPHeaderField: "Authorization"),
            depth: request.value(forHTTPHeaderField: "Depth"),
            contentType: request.value(forHTTPHeaderField: "Content-Type"),
            contentLength: request.value(forHTTPHeaderField: "Content-Length"),
            ifNoneMatch: request.value(forHTTPHeaderField: "If-None-Match"),
            ifMatch: request.value(forHTTPHeaderField: "If-Match"),
            body: body
        )

        switch MockWebDAVServer.record(mockRequest) {
        case .response(let response):
            let httpResponse = HTTPURLResponse(
                url: url,
                statusCode: response.status,
                httpVersion: "HTTP/1.1",
                headerFields: response.headers
            )!
            client?.urlProtocol(
                self,
                didReceive: httpResponse,
                cacheStoragePolicy: .notAllowed
            )
            if !response.body.isEmpty {
                client?.urlProtocol(self, didLoad: response.body)
            }
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case .none:
            client?.urlProtocol(
                self,
                didFailWithError: NSError(domain: NSURLErrorDomain, code: NSURLErrorUnknown)
            )
        }
    }

    override func stopLoading() {}

    private static func readStream(_ stream: InputStream?) -> Data {
        guard let stream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

extension MockWebDAVServer.Result {
    static func response(
        status: Int,
        headers: [String: String] = [:],
        body: Data = Data()
    ) -> MockWebDAVServer.Result {
        MockWebDAVServer.Result.response(
            MockWebDAVServer.Response(status: status, headers: headers, body: body))
    }
}

private extension DateFormatter {
    static let webDAVTestDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        return formatter
    }()
}

// MARK: - Cloud archive models and conflict policy

final class CloudArchiveModelTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_762_600_000)
    private let hashA = PBCloudArchiveHashing.sha256Hex(Data("payload-a".utf8))
    private let hashB = PBCloudArchiveHashing.sha256Hex(Data("payload-b".utf8))

    func testHashAndManifestJSONRoundTrip() throws {
        XCTAssertEqual(hashA.count, 64)
        XCTAssertTrue(PBCloudArchiveHashing.verify(Data("payload-a".utf8), expectedHash: hashA))
        XCTAssertFalse(PBCloudArchiveHashing.verify(Data("payload-x".utf8), expectedHash: hashA))

        let manifest = try makeManifest(revision: 3, contentHash: hashA.uppercased())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(manifest)
        let decoded = try JSONDecoder().decode(PBCloudArchiveManifest.self, from: data)
        XCTAssertEqual(decoded, manifest)
        XCTAssertEqual(decoded.contentHash, hashA)
        XCTAssertEqual(decoded.revision, 3)
        XCTAssertNotNil(String(data: data, encoding: .utf8)?.contains("2025-"))
    }

    func testLayoutUsesStableManifestAndImmutableRevisionArchiveNames() throws {
        let layout = try PBCloudArchiveLayout(spaceID: "space-1")
        let manifest = try makeManifest(revision: 42, contentHash: hashA)
        XCTAssertEqual(try layout.manifestPath(archiveID: "archive-main"),
                       "manifests/v1/space-1/archive-main.json")
        XCTAssertEqual(try layout.archivePath(for: manifest),
                       "archives/v1/space-1/archive-main/r00000000000000000042-\(hashA.prefix(16)).pbc")
        let directories = try layout.requiredDirectories(archiveID: "archive-main")
        XCTAssertEqual(directories.last, "archives/v1/space-1/archive-main")
        XCTAssertEqual(directories.count, 7)
        XCTAssertThrowsError(try layout.archivePath(for: makeManifest(spaceID: "other-space"))) {
            XCTAssertEqual($0 as? PBCloudArchiveModelError, .identityMismatch)
        }
    }

    func testInvalidIdentifiersRevisionsHashesAndVersionsAreRejected() throws {
        XCTAssertThrowsError(try makeManifest(spaceID: "../outside")) {
            guard case .invalidIdentifier("spaceID") = $0 as? PBCloudArchiveModelError else {
                return XCTFail("Unexpected error \($0)")
            }
        }
        XCTAssertThrowsError(try makeManifest(archiveID: "bad/id"))
        XCTAssertThrowsError(try makeManifest(revision: 0)) {
            XCTAssertEqual($0 as? PBCloudArchiveModelError, .invalidRevision)
        }
        XCTAssertThrowsError(try makeManifest(contentHash: "not-a-hash")) {
            XCTAssertEqual($0 as? PBCloudArchiveModelError, .invalidContentHash)
        }
        XCTAssertThrowsError(try makeManifest(formatVersion: 2)) {
            XCTAssertEqual($0 as? PBCloudArchiveModelError, .unsupportedManifestVersion(2))
        }
    }

    func testUploadDecisionAllowsExpectedBaseAndPreventsSilentOverwrite() throws {
        let local = try makeManifest(revision: 4, contentHash: hashB)

        let remote3 = try makeManifest(revision: 3, contentHash: hashA)
        XCTAssertEqual(try PBCloudSyncEvaluator.decide(local: local, remote: remote3, baseRevision: 3),
                       .uploadAllowed(expectedRemoteRevision: 3))
        XCTAssertEqual(try PBCloudSyncEvaluator.decide(local: local, remote: remote3, baseRevision: nil),
                       .conflict(.missingBaseRevision))

        let remote5 = try makeManifest(revision: 5, contentHash: hashA)
        XCTAssertEqual(try PBCloudSyncEvaluator.decide(local: local, remote: remote5, baseRevision: 3),
                       .remoteNewer)

        let remote4Different = try makeManifest(revision: 4, contentHash: hashA)
        XCTAssertEqual(try PBCloudSyncEvaluator.decide(local: local, remote: remote4Different, baseRevision: 3),
                       .conflict(.sameRevisionDifferentContent))

        let remote2 = try makeManifest(revision: 2, contentHash: hashA)
        XCTAssertEqual(try PBCloudSyncEvaluator.decide(local: local, remote: remote2, baseRevision: 3),
                       .conflict(.remoteRolledBackBeforeBase))

        // 基准之后其他设备已写入 revision 3；即使本地数字更大，也必须先处理分叉。
        XCTAssertEqual(try PBCloudSyncEvaluator.decide(local: local, remote: remote3, baseRevision: 2),
                       .conflict(.divergedSinceBase))

        let identicalRemote = try makeManifest(deviceID: "other-device", revision: 9, contentHash: hashB)
        XCTAssertEqual(try PBCloudSyncEvaluator.decide(local: local, remote: identicalRemote, baseRevision: 3),
                       .skipIdentical)

        let noRemote = try PBCloudSyncEvaluator.decide(local: local, remote: nil, baseRevision: nil)
        XCTAssertEqual(noRemote, .createRemote)

        let otherArchive = try makeManifest(archiveID: "other")
        XCTAssertThrowsError(try PBCloudSyncEvaluator.decide(local: local, remote: otherArchive, baseRevision: nil)) {
            XCTAssertEqual($0 as? PBCloudArchiveModelError, .identityMismatch)
        }
    }

    func testConflictCopyHasDistinctIdentityAndPreservesSourceEvidence() throws {
        let local = try makeManifest(deviceID: "mac-a", revision: 7, contentHash: hashB)
        let copy = try PBCloudArchiveNamer.conflictCopy(
            of: local,
            date: date,
            nonce: "12345678-abcd-1234-abcd-123456789012"
        )
        XCTAssertNotEqual(copy.archiveID, local.archiveID)
        XCTAssertEqual(copy.spaceID, local.spaceID)
        XCTAssertEqual(copy.revision, 1)
        XCTAssertNil(copy.previousRevision)
        XCTAssertEqual(copy.contentHash, hashB)
        XCTAssertEqual(copy.conflictSourceArchiveID, local.archiveID)
        XCTAssertEqual(copy.conflictSourceRevision, 7)
        XCTAssertTrue(copy.archiveID.contains("-conflict-mac-a-"))
        XCTAssertTrue(copy.archiveID.hasSuffix("12345678-abc"))

        let layout = try PBCloudArchiveLayout(spaceID: copy.spaceID)
        XCTAssertNotEqual(try layout.archivePath(for: copy), try layout.archivePath(for: local))
    }

    private func makeManifest(
        formatVersion: Int = PBCloudArchiveFormat.manifestVersion,
        spaceID: String = "space-1",
        archiveID: String = "archive-main",
        deviceID: String = "mac-a",
        revision: UInt64 = 1,
        contentHash: String? = nil
    ) throws -> PBCloudArchiveManifest {
        try PBCloudArchiveManifest(
            formatVersion: formatVersion,
            spaceID: spaceID,
            archiveID: archiveID,
            deviceID: deviceID,
            revision: revision,
            updatedAt: date,
            contentHash: contentHash ?? hashA,
            ciphertextHash: PBCloudArchiveHashing.sha256Hex(Data("ciphertext".utf8)),
            encryptedByteCount: 999,
            categories: ["bookmarks", "scripts"]
        )
    }
}
