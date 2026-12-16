import Foundation
import Security

/// WebDAV Basic Auth 凭据。不要把本类型编码进备份或 UserDefaults。
/// WebDAV 密码可以由调用方存入 Keychain；它与备份加密密码是两个不同秘密。
public struct PBWebDAVCredential: Equatable {
    public let username: String
    public let password: String

    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }
}

extension PBWebDAVCredential: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "PBWebDAVCredential(username: \(username), password: <redacted>)"
    }

    public var debugDescription: String { description }
}

public enum PBWebDAVDepth: String {
    case zero = "0"
    case one = "1"
}

public struct PBWebDAVResource: Equatable {
    /// 服务端返回并解析为绝对地址的 href。
    public let url: URL
    /// 相对于配置的备份目录；若 href 在目录之外，则为带前导 `/` 的完整路径。
    public let relativePath: String
    public let lastModified: Date?
    public let contentLength: Int64?
    public let isDirectory: Bool
    public let etag: String?

    public init(
        url: URL,
        relativePath: String,
        lastModified: Date? = nil,
        contentLength: Int64? = nil,
        isDirectory: Bool = false,
        etag: String? = nil
    ) {
        self.url = url
        self.relativePath = relativePath
        self.lastModified = lastModified
        self.contentLength = contentLength
        self.isDirectory = isDirectory
        self.etag = etag
    }

    public var fileName: String {
        url.lastPathComponent
    }
}

public enum PBWebDAVError: Error, Equatable, LocalizedError {
    case invalidConfiguration(String)
    case invalidPath
    case notDirectory
    case invalidResponse
    case invalidXML
    case unauthorized
    case forbidden
    case notFound
    case methodNotAllowed
    case conflict
    case preconditionFailed
    case locked
    case serverError(Int)
    case unexpectedHTTPStatus(Int)
    case timedOut
    case cancelled
    case transport(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let reason):
            return "Invalid WebDAV configuration: \(reason)"
        case .invalidPath:
            return "The WebDAV path is invalid."
        case .notDirectory:
            return "A WebDAV collection path refers to a file, not a directory."
        case .invalidResponse:
            return "The WebDAV server returned an invalid response."
        case .invalidXML:
            return "The WebDAV multistatus response is invalid XML."
        case .unauthorized:
            return "WebDAV authentication failed (401)."
        case .forbidden:
            return "WebDAV access was forbidden (403)."
        case .notFound:
            return "The requested WebDAV resource was not found (404)."
        case .methodNotAllowed:
            return "The WebDAV method is not allowed (405)."
        case .conflict:
            return "The WebDAV request conflicts with the current server state (409)."
        case .preconditionFailed:
            return "The remote WebDAV resource changed or already exists (412)."
        case .locked:
            return "The WebDAV resource is locked (423)."
        case .serverError(let status):
            return "The WebDAV server failed with HTTP \(status)."
        case .unexpectedHTTPStatus(let status):
            return "The WebDAV server returned unexpected HTTP \(status)."
        case .timedOut:
            return "The WebDAV request timed out."
        case .cancelled:
            return "The WebDAV request was cancelled."
        case .transport(let code):
            return "The WebDAV network request failed (URL error \(code))."
        }
    }
}

/// 轻量 WebDAV 客户端，覆盖备份所需的 PROPFIND/MKCOL/PUT/GET/DELETE。
///
/// - 所有远程路径都相对于 `baseURL + directory`，不允许 `.`/`..` 越出根目录。
/// - Basic Auth 只放在 Authorization 请求头，绝不放入 URL。
/// - 默认使用 ephemeral URLSession，不持久化 cookie、URLCredential 或缓存。
/// - 不在错误文本中包含 URL、响应体或密码。
/// - 自签名证书不会被无条件信任；只有调用方提供明确的 trust evaluator 并返回 true
///   时才接受服务端信任挑战。evaluator 应由上层“查看并信任证书”的用户流程驱动。
public final class PBWebDAVClient {
    public typealias ServerTrustEvaluator = (SecTrust, String) -> Bool

    public let baseURL: URL
    public let directory: String
    public let rootURL: URL
    public let timeout: TimeInterval

    private let credential: PBWebDAVCredential?
    private let session: URLSession
    private let rootPath: String
    private let delegate: PBWebDAVSessionDelegate?

    public convenience init(
        baseURL: URL,
        directory: String = "",
        username: String?,
        password: String?,
        timeout: TimeInterval = 30,
        sessionConfiguration: URLSessionConfiguration? = nil,
        serverTrustEvaluator: ServerTrustEvaluator? = nil
    ) throws {
        switch (username, password) {
        case (nil, nil):
            try self.init(
                baseURL: baseURL,
                directory: directory,
                credential: nil,
                timeout: timeout,
                sessionConfiguration: sessionConfiguration,
                serverTrustEvaluator: serverTrustEvaluator
            )
        case let (username?, password?):
            try self.init(
                baseURL: baseURL,
                directory: directory,
                credential: PBWebDAVCredential(username: username, password: password),
                timeout: timeout,
                sessionConfiguration: sessionConfiguration,
                serverTrustEvaluator: serverTrustEvaluator
            )
        default:
            throw PBWebDAVError.invalidConfiguration("username and password must be provided together")
        }
    }

    public init(
        baseURL: URL,
        directory: String = "",
        credential: PBWebDAVCredential? = nil,
        timeout: TimeInterval = 30,
        sessionConfiguration: URLSessionConfiguration? = nil,
        serverTrustEvaluator: ServerTrustEvaluator? = nil
    ) throws {
        guard timeout > 0, timeout.isFinite else {
            throw PBWebDAVError.invalidConfiguration("timeout must be greater than zero")
        }
        let normalized = try PBWebDAVClient.normalizedURLs(baseURL: baseURL, directory: directory)
        self.baseURL = normalized.base
        self.directory = normalized.directory
        self.rootURL = normalized.root
        self.rootPath = normalized.rootPath
        self.credential = credential
        self.timeout = timeout

        let configuration = sessionConfiguration ?? URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = max(timeout * 4, 60)
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil

        if let evaluator = serverTrustEvaluator {
            let sessionDelegate = PBWebDAVSessionDelegate(evaluator: evaluator)
            self.delegate = sessionDelegate
            self.session = URLSession(
                configuration: configuration,
                delegate: sessionDelegate,
                delegateQueue: nil
            )
        } else {
            self.delegate = nil
            self.session = URLSession(configuration: configuration)
        }
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    /// 规范化服务器 URL 与远程目录。拒绝 URL 内凭据、query 和 fragment。
    public static func normalizedURLs(
        baseURL: URL,
        directory: String
    ) throws -> (base: URL, root: URL, directory: String, rootPath: String) {
        guard let components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw PBWebDAVError.invalidConfiguration("base URL cannot be parsed")
        }
        guard let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else {
            throw PBWebDAVError.invalidConfiguration("base URL must be an absolute HTTP(S) URL")
        }
        guard components.user == nil, components.password == nil else {
            throw PBWebDAVError.invalidConfiguration("credentials must not be embedded in the URL")
        }
        guard components.query == nil, components.fragment == nil else {
            throw PBWebDAVError.invalidConfiguration("base URL must not contain a query or fragment")
        }

        let baseSegments = try pathSegments(from: components.percentEncodedPath, alreadyEncoded: true)
        let directorySegments = try pathSegments(from: directory, alreadyEncoded: false)
        let allSegments = baseSegments + directorySegments
        let basePath = "/" + baseSegments.map(encodePathSegment).joined(separator: "/")
        let rootPath = allSegments.isEmpty
            ? "/"
            : "/" + allSegments.map(encodePathSegment).joined(separator: "/") + "/"

        var baseComponents = components
        baseComponents.scheme = scheme
        baseComponents.percentEncodedPath = baseSegments.isEmpty ? "/" : basePath + "/"
        baseComponents.query = nil
        baseComponents.fragment = nil
        guard let normalizedBase = baseComponents.url else {
            throw PBWebDAVError.invalidConfiguration("base URL cannot be normalized")
        }

        var rootComponents = components
        rootComponents.scheme = scheme
        rootComponents.percentEncodedPath = rootPath
        rootComponents.query = nil
        rootComponents.fragment = nil
        guard let root = rootComponents.url else {
            throw PBWebDAVError.invalidConfiguration("remote directory cannot be normalized")
        }
        let normalizedDirectory = directorySegments.joined(separator: "/")
        let decodedRootPath = allSegments.isEmpty ? "/" : "/" + allSegments.joined(separator: "/") + "/"
        return (normalizedBase, root, normalizedDirectory, decodedRootPath)
    }

    /// 可安全写入日志的远端地址：移除用户信息、query 和 fragment。
    public var safeDescription: String {
        Self.redactedDescription(rootURL)
    }

    public static func redactedDescription(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return "<unparseable-url>"
        }
        components.user = nil
        components.password = nil
        components.percentEncodedQuery = nil
        components.fragment = nil
        return components.string ?? "<redacted-url>"
    }

    /// 返回远程相对路径对应的绝对 URL。
    public func url(for path: String? = nil) throws -> URL {
        guard let path else { return rootURL }
        let segments = try PBWebDAVClient.pathSegments(from: path, alreadyEncoded: false)
        guard !segments.isEmpty else { return rootURL }
        var components = URLComponents(url: rootURL, resolvingAgainstBaseURL: false)
        let basePath = components?.percentEncodedPath ?? "/"
        components?.percentEncodedPath = basePath + segments.map(PBWebDAVClient.encodePathSegment).joined(separator: "/")
        guard let url = components?.url else { throw PBWebDAVError.invalidPath }
        return url
    }

    /// PROPFIND Depth: 0，可用于连接测试。返回目录自身。
    @discardableResult
    public func testConnection() async throws -> PBWebDAVResource {
        let resources = try await propfind(nil, depth: .zero)
        let comparableRoot = PBWebDAVClient.trimTrailingSlash(rootPath)
        guard let root = resources.first(where: {
            PBWebDAVClient.trimTrailingSlash($0.url.path.removingPercentEncoding ?? $0.url.path) == comparableRoot
        }) ?? resources.first else {
            throw PBWebDAVError.invalidResponse
        }
        return root
    }

    /// PROPFIND。默认返回 Depth: 1 的全部响应（包括目标自身）。
    public func propfind(
        _ path: String? = nil,
        depth: PBWebDAVDepth = .one
    ) async throws -> [PBWebDAVResource] {
        let url = try url(for: path)
        var request = try makeRequest(method: "PROPFIND", url: url)
        request.setValue(depth.rawValue, forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.propfindBody
        let (data, response) = try await send(request)
        try validate(response: response, data: data)
        return try PBWebDAVResponseParser.parse(
            data: data,
            requestURL: url,
            rootPath: rootPath
        )
    }

    /// 列出目录的直接子项，不包含目录自身。
    public func listDirectory(_ path: String? = nil) async throws -> [PBWebDAVResource] {
        let targetURL = try url(for: path)
        let targetPath = PBWebDAVClient.trimTrailingSlash(
            targetURL.path.removingPercentEncoding ?? targetURL.path
        )
        let resources = try await propfind(path, depth: .one)
        return resources.filter {
            PBWebDAVClient.trimTrailingSlash(
                $0.url.path.removingPercentEncoding ?? $0.url.path
            ) != targetPath
        }
    }

    /// 创建目录。逐级创建父目录；已存在的目录视为成功并返回 false。
    @discardableResult
    public func createDirectory(
        _ path: String? = nil,
        createIntermediates: Bool = true
    ) async throws -> Bool {
        if path == nil {
            return try await createDirectorySegments(
                PBWebDAVClient.pathSegments(from: directory, alreadyEncoded: false),
                prefix: baseURL,
                createIntermediates: createIntermediates
            )
        }

        let relativeSegments = try PBWebDAVClient.pathSegments(from: path ?? "", alreadyEncoded: false)
        guard !relativeSegments.isEmpty else { return false }
        // 先确保配置根目录存在，再创建其内部目录。
        _ = try await createDirectory(nil, createIntermediates: true)
        let parent = rootURL
        return try await createDirectorySegments(
            relativeSegments,
            prefix: parent,
            createIntermediates: createIntermediates
        )
    }

    /// PUT 上传。`ifNoneMatchStar` 可防止首次创建时覆盖同名远端文件；
    /// `ifMatch` 可传入先前 PROPFIND 得到的 ETag 做乐观并发控制。
    @discardableResult
    public func upload(
        _ data: Data,
        path: String,
        contentType: String = "application/octet-stream",
        ifNoneMatchStar: Bool = false,
        ifMatch: String? = nil
    ) async throws -> HTTPURLResponse {
        let url = try url(for: path)
        var request = try makeRequest(method: "PUT", url: url)
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue(String(data.count), forHTTPHeaderField: "Content-Length")
        if ifNoneMatchStar {
            request.setValue("*", forHTTPHeaderField: "If-None-Match")
        }
        if let ifMatch {
            request.setValue(ifMatch, forHTTPHeaderField: "If-Match")
        }
        request.httpBody = data
        let (responseData, response) = try await send(request)
        try validate(response: response, data: responseData)
        return response
    }

    public func download(_ path: String) async throws -> Data {
        try await downloadWithETag(path).data
    }

    /// GET 的数据与 ETag 来自同一个响应，供乐观并发控制使用；
    /// 不能把另一次 PROPFIND 得到的 ETag 与这次 GET 的清单内容拼接。
    public func downloadWithETag(_ path: String) async throws -> (data: Data, etag: String?) {
        let url = try url(for: path)
        let request = try makeRequest(method: "GET", url: url)
        let (data, response) = try await send(request)
        try validate(response: response, data: data)
        let etag = response.value(forHTTPHeaderField: "ETag")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (data, etag?.isEmpty == false ? etag : nil)
    }

    @discardableResult
    public func delete(_ path: String, ifMatch: String? = nil) async throws -> HTTPURLResponse {
        let url = try url(for: path)
        var request = try makeRequest(method: "DELETE", url: url)
        if let ifMatch {
            request.setValue(ifMatch, forHTTPHeaderField: "If-Match")
        }
        let (data, response) = try await send(request)
        try validate(response: response, data: data)
        return response
    }

    // MARK: - Request construction

    private func makeRequest(method: String, url: URL) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("PinBar-CloudBackup/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        if let credential {
            let token = Data("\(credential.username):\(credential.password)".utf8).base64EncodedString()
            request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private static let propfindBody = Data("""
    <?xml version="1.0" encoding="utf-8"?>
    <d:propfind xmlns:d="DAV:">
      <d:prop>
        <d:getlastmodified/>
        <d:getcontentlength/>
        <d:resourcetype/>
        <d:getetag/>
      </d:prop>
    </d:propfind>
    """.utf8)

    private func createDirectorySegments(
        _ segments: [String],
        prefix: URL,
        createIntermediates: Bool
    ) async throws -> Bool {
        guard !segments.isEmpty else { return false }
        let segmentsToCreate = createIntermediates ? segments : [segments[segments.count - 1]]
        if !createIntermediates && segments.count > 1 {
            // 非递归模式下仍从根构造完整 URL，但只发送最后一级 MKCOL。
            var url = prefix
            for segment in segments.dropLast() {
                url.appendPathComponent(segment)
            }
            return try await mkcol(url)
        }

        var current = prefix
        var didCreateAny = false
        for segment in segmentsToCreate {
            current.appendPathComponent(segment)
            do {
                if try await mkcol(current) { didCreateAny = true }
            } catch let error as PBWebDAVError where error == .methodNotAllowed {
                let resource = try? await propfindAtAbsoluteURL(current, depth: .zero)
                if let resource, resource.isDirectory {
                    continue
                }
                throw PBWebDAVError.notDirectory
            }
        }
        return didCreateAny
    }

    private func mkcol(_ url: URL) async throws -> Bool {
        let request = try makeRequest(method: "MKCOL", url: url)
        let (data, response) = try await send(request)
        try validate(response: response, data: data)
        return true
    }

    private func propfindAtAbsoluteURL(_ url: URL, depth: PBWebDAVDepth) async throws -> PBWebDAVResource? {
        var request = try makeRequest(method: "PROPFIND", url: url)
        request.setValue(depth.rawValue, forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.propfindBody
        let (data, response) = try await send(request)
        try validate(response: response, data: data)
        return try PBWebDAVResponseParser.parse(data: data, requestURL: url, rootPath: rootPath).first
    }

    private func validate(response: HTTPURLResponse, data: Data) throws {
        guard (200..<300).contains(response.statusCode) else {
            throw Self.httpError(for: response.statusCode)
        }
        _ = data // 错误响应体绝不写入日志；成功响应由调用方解析。
    }

    private static func httpError(for status: Int) -> PBWebDAVError {
        switch status {
        case 401: return .unauthorized
        case 403: return .forbidden
        case 404: return .notFound
        case 405: return .methodNotAllowed
        case 409: return .conflict
        case 412: return .preconditionFailed
        case 423: return .locked
        case 500...599: return .serverError(status)
        default: return .unexpectedHTTPStatus(status)
        }
    }

    // MARK: - Path normalization

    private static func pathSegments(from path: String, alreadyEncoded: Bool) throws -> [String] {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard !trimmed.contains("\\") else { throw PBWebDAVError.invalidPath }
        let decoded: String
        if alreadyEncoded {
            guard let value = trimmed.removingPercentEncoding else {
                throw PBWebDAVError.invalidPath
            }
            decoded = value
        } else {
            // 允许调用方传入已编码路径；先解码可避免把 `%20` 再编码成 `%2520`。
            guard let value = trimmed.removingPercentEncoding else {
                throw PBWebDAVError.invalidPath
            }
            decoded = value
        }

        var segments: [String] = []
        for raw in decoded.components(separatedBy: "/") {
            if raw.isEmpty || raw == "." { continue }
            if raw == ".." { throw PBWebDAVError.invalidPath }
            if raw.contains("\0") { throw PBWebDAVError.invalidPath }
            segments.append(raw)
        }
        return segments
    }

    private static let pathAllowedCharacters: CharacterSet = {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        return allowed
    }()

    private static func encodePathSegment(_ segment: String) -> String {
        segment.addingPercentEncoding(withAllowedCharacters: pathAllowedCharacters) ?? ""
    }

    fileprivate static func trimTrailingSlash(_ path: String) -> String {
        var value = path
        while value.count > 1, value.hasSuffix("/") {
            value.removeLast()
        }
        return value
    }

    // MARK: - URLSession + cancellation

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard !Task.isCancelled else { throw PBWebDAVError.cancelled }
        let box = PBWebDAVTaskBox()
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request) { data, response, error in
                    if let error {
                        continuation.resume(throwing: Self.transportError(error))
                        return
                    }
                    guard let httpResponse = response as? HTTPURLResponse else {
                        continuation.resume(throwing: PBWebDAVError.invalidResponse)
                        return
                    }
                    continuation.resume(returning: (data ?? Data(), httpResponse))
                }
                box.attach(task)
            }
        }, onCancel: {
            box.cancel()
        })
    }

    private static func transportError(_ error: Error) -> Error {
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else {
            return PBWebDAVError.transport(nsError.code)
        }
        switch nsError.code {
        case NSURLErrorCancelled:
            return PBWebDAVError.cancelled
        case NSURLErrorTimedOut:
            return PBWebDAVError.timedOut
        default:
            return PBWebDAVError.transport(nsError.code)
        }
    }
}

private final class PBWebDAVTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var cancelled = false

    func attach(_ task: URLSessionDataTask) {
        lock.lock()
        self.task = task
        let shouldCancel = cancelled
        lock.unlock()
        if shouldCancel {
            task.cancel()
        } else {
            task.resume()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let task = task
        lock.unlock()
        task?.cancel()
    }
}

private final class PBWebDAVSessionDelegate: NSObject, URLSessionDelegate {
    private let evaluator: PBWebDAVClient.ServerTrustEvaluator

    init(evaluator: @escaping PBWebDAVClient.ServerTrustEvaluator) {
        self.evaluator = evaluator
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        let host = challenge.protectionSpace.host
        if evaluator(trust, host) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

// MARK: - multistatus XML

private enum PBWebDAVResponseParser {
    static func parse(data: Data, requestURL: URL, rootPath: String) throws -> [PBWebDAVResource] {
        let delegate = MultistatusParserDelegate(requestURL: requestURL, rootPath: rootPath)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        guard parser.parse(), delegate.sawMultistatus else {
            throw PBWebDAVError.invalidXML
        }
        if let parseError = parser.parserError {
            throw parseError
        }
        return try delegate.resources()
    }
}

private final class MultistatusParserDelegate: NSObject, XMLParserDelegate {
    private let requestURL: URL
    private let rootPath: String
    private var responses: [Response] = []
    private var current: Response?
    private var currentElement: String?
    private var currentText = ""
    private var sawResponse = false
    private(set) var sawMultistatus = false

    init(requestURL: URL, rootPath: String) {
        self.requestURL = requestURL
        self.rootPath = rootPath
    }

    struct Response {
        var href: String?
        var lastModified: String?
        var contentLength: String?
        var isDirectory = false
        var etag: String?
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = Self.localName(qName ?? elementName)
        if name == "multistatus" {
            sawMultistatus = true
        } else if name == "response" {
            current = Response()
            sawResponse = true
        }
        guard current != nil else { return }
        if name == "collection" {
            current?.isDirectory = true
        }
        if ["href", "getlastmodified", "getcontentlength", "getetag"].contains(name) {
            currentElement = name
            currentText = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard currentElement != nil else { return }
        currentText.append(string)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = Self.localName(qName ?? elementName)
        guard current != nil else { return }
        if let active = currentElement, active == name {
            let value = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "href": current?.href = value
            case "getlastmodified": current?.lastModified = value
            case "getcontentlength": current?.contentLength = value
            case "getetag": current?.etag = value
            default: break
            }
            currentElement = nil
            currentText = ""
        }
        if name == "response" {
            if let response = current {
                responses.append(response)
            }
            current = nil
            currentElement = nil
            currentText = ""
        }
    }

    func resources() throws -> [PBWebDAVResource] {
        try responses.map { response in
            guard let hrefText = response.href, !hrefText.isEmpty else {
                throw PBWebDAVError.invalidXML
            }
            guard let url = URL(string: hrefText, relativeTo: requestURL)?.absoluteURL,
                  let scheme = url.scheme, (scheme == "http" || scheme == "https"),
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  components.user == nil, components.password == nil else {
                throw PBWebDAVError.invalidXML
            }
            let decodedPath = url.path.removingPercentEncoding ?? url.path
            let normalizedRoot = PBWebDAVClient.trimTrailingSlash(rootPath)
            let normalizedHref = PBWebDAVClient.trimTrailingSlash(decodedPath)
            let relativePath: String
            if normalizedHref == normalizedRoot {
                relativePath = ""
            } else if decodedPath.hasPrefix(rootPath) {
                relativePath = PBWebDAVClient.trimTrailingSlash(
                    String(decodedPath.dropFirst(rootPath.count))
                )
            } else {
                relativePath = decodedPath
            }

            var length: Int64?
            if let text = response.contentLength, !text.isEmpty {
                guard let parsed = Int64(text), parsed >= 0 else {
                    throw PBWebDAVError.invalidXML
                }
                length = parsed
            }
            return PBWebDAVResource(
                url: url,
                relativePath: relativePath,
                lastModified: response.lastModified.flatMap(Self.parseLastModified),
                contentLength: length,
                isDirectory: response.isDirectory,
                etag: response.etag?.isEmpty == false ? response.etag : nil
            )
        }
    }

    private static func localName(_ name: String) -> String {
        guard let colon = name.lastIndex(of: ":") else { return name }
        return String(name[name.index(after: colon)...])
    }

    private static func parseLastModified(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in [
            "EEE, dd MMM yyyy HH:mm:ss z",
            "EEEE, dd-MMM-yy HH:mm:ss z",
            "EEE MMM d HH:mm:ss yyyy"
        ] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return date }
        }
        return ISO8601DateFormatter().date(from: value)
    }
}

extension PBWebDAVClient: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String { "PBWebDAVClient(\(safeDescription))" }
    public var debugDescription: String { description }
}
