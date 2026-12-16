import Foundation

protocol AIStreamCancelling: AnyObject {
    func cancel()
}

final class AIStreamTask: NSObject, URLSessionDataDelegate, AIStreamCancelling {
    private let provider: AIProviderHandling
    private let redactionSecrets: [String]
    private let onEvent: (AIEvent) -> Void
    private let stateLock = NSLock()
    private var terminal = false
    private var started = false

    private var session: URLSession?
    private var dataTask: URLSessionDataTask?
    private var sseParser = SSEParser()
    private var streamParser: AIStreamParsing
    private var statusCode: Int?
    private var errorBody = Data()

    init(request: URLRequest,
         provider: AIProviderHandling,
         redactionSecrets: [String],
         configuration: URLSessionConfiguration,
         onEvent: @escaping (AIEvent) -> Void) {
        self.provider = provider
        self.redactionSecrets = redactionSecrets
        self.onEvent = onEvent
        self.streamParser = provider.makeStreamParser()
        super.init()

        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "com.pinbar.ai.stream"
        let urlSession = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        session = urlSession
        dataTask = urlSession.dataTask(with: request)
    }

    func start() {
        stateLock.lock()
        guard !started, !terminal else {
            stateLock.unlock()
            return
        }
        started = true
        stateLock.unlock()
        dataTask?.resume()
    }

    func cancel() {
        guard claimTerminal() else { return }
        DispatchQueue.main.async { [onEvent] in
            onEvent(.cancelled)
        }
        dataTask?.cancel()
        session?.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession,
                    dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        statusCode = (response as? HTTPURLResponse)?.statusCode
        errorBody.removeAll(keepingCapacity: true)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !isTerminal else { return }
        if let statusCode, !(200...299).contains(statusCode) {
            if errorBody.count < 64 * 1024 {
                errorBody.append(data.prefix(64 * 1024 - errorBody.count))
            }
            return
        }

        for payload in sseParser.append(data) {
            process(payload: payload)
            if isTerminal { return }
        }
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        if isTerminal {
            session.finishTasksAndInvalidate()
            return
        }

        if let error {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorTimedOut {
                finish(.failed(AIError.timedOut), cancel: false)
            } else {
                finish(.failed(AIError.network(code: nsError.code)), cancel: false)
            }
            return
        }

        guard let statusCode else {
            finish(.failed(AIError.invalidResponse), cancel: false)
            return
        }
        guard (200...299).contains(statusCode) else {
            let message = AISensitiveData.serverMessage(from: errorBody,
                                                        secrets: redactionSecrets)
            finish(.failed(AIError.http(status: statusCode, message: message)), cancel: false)
            return
        }

        for payload in sseParser.finish() {
            process(payload: payload)
            if isTerminal { return }
        }

        do {
            let events = try streamParser.finish()
            emit(events)
            if events.contains(where: { if case .completed = $0 { return true }; return false }) {
                markCompleted()
            } else {
                finish(.failed(AIError.incompleteStream), cancel: false)
            }
        } catch let aiError as AIError {
            finish(.failed(aiError.redacted(secrets: redactionSecrets)), cancel: true)
        } catch {
            finish(.failed(AIError.parseFailed), cancel: true)
        }
    }

    private func process(payload: String) {
        do {
            let events = try streamParser.process(data: payload)
            emit(events)
            if events.contains(where: { if case .completed = $0 { return true }; return false }) {
                markCompleted()
            }
        } catch let aiError as AIError {
            finish(.failed(aiError.redacted(secrets: redactionSecrets)), cancel: true)
        } catch {
            finish(.failed(AIError.parseFailed), cancel: true)
        }
    }

    private func emit(_ events: [AIEvent]) {
        guard !events.isEmpty else { return }
        DispatchQueue.main.async { [onEvent] in
            for event in events { onEvent(event) }
        }
    }

    private func finish(_ event: AIEvent, cancel: Bool) {
        guard claimTerminal() else { return }
        DispatchQueue.main.async { [onEvent] in
            onEvent(event)
        }
        if cancel {
            dataTask?.cancel()
            session?.invalidateAndCancel()
        } else {
            session?.finishTasksAndInvalidate()
        }
    }

    private func markCompleted() {
        guard claimTerminal() else { return }
        dataTask?.cancel()
        session?.invalidateAndCancel()
    }

    private var isTerminal: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return terminal
    }

    @discardableResult
    private func claimTerminal() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !terminal else { return false }
        terminal = true
        return true
    }
}

protocol AISettingsTesting: AnyObject {
    func testConnection(profile: AIProviderProfile,
                        apiKey: String?,
                        completion: @escaping (Result<AIResponse, AIError>) -> Void)
}

final class AIClient: AISettingsTesting {
    private let configuration: URLSessionConfiguration

    init(sessionConfiguration: URLSessionConfiguration? = nil) {
        if let sessionConfiguration {
            configuration = sessionConfiguration
        } else {
            configuration = ProxySettings.makeURLSessionConfiguration(ephemeral: true)
            configuration.timeoutIntervalForRequest = 60
            configuration.timeoutIntervalForResource = 300
        }
    }

    @discardableResult
    func stream(profile: AIProviderProfile,
                apiKey: String?,
                request: AIRequest,
                onEvent: @escaping (AIEvent) -> Void) throws -> AIStreamTask {
        let provider = AIProviderFactory.provider(for: profile.kind)
        let urlRequest = try provider.makeRequest(profile: profile,
                                                  apiKey: apiKey,
                                                  request: request,
                                                  stream: true)
        let task = AIStreamTask(request: urlRequest,
                                provider: provider,
                                redactionSecrets: apiKey.map { [$0] } ?? [],
                                configuration: configuration,
                                onEvent: onEvent)
        task.start()
        return task
    }

    func testConnection(profile: AIProviderProfile,
                        apiKey: String?,
                        completion: @escaping (Result<AIResponse, AIError>) -> Void) {
        let provider = AIProviderFactory.provider(for: profile.kind)
        let request = AIRequest(
            messages: [AIMessage(role: .user, content: "ping")],
            maxTokens: 1
        )

        let urlRequest: URLRequest
        do {
            urlRequest = try provider.makeRequest(profile: profile,
                                                  apiKey: apiKey,
                                                  request: request,
                                                  stream: false)
        } catch let error as AIError {
            DispatchQueue.main.async { completion(.failure(error)) }
            return
        } catch {
            DispatchQueue.main.async { completion(.failure(.invalidRequest)) }
            return
        }

        let session = URLSession(configuration: configuration)
        let task = session.dataTask(with: urlRequest) { data, response, error in
            let finish: (Result<AIResponse, AIError>) -> Void = { result in
                DispatchQueue.main.async { completion(result) }
                session.finishTasksAndInvalidate()
            }

            if let error {
                let nsError = error as NSError
                if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorTimedOut {
                    finish(.failure(.timedOut))
                } else {
                    finish(.failure(.network(code: nsError.code)))
                }
                return
            }

            guard let httpResponse = response as? HTTPURLResponse else {
                finish(.failure(.invalidResponse))
                return
            }
            guard (200...299).contains(httpResponse.statusCode) else {
                let message = data.flatMap {
                    AISensitiveData.serverMessage(from: $0, secrets: apiKey.map { [$0] } ?? [])
                }
                finish(.failure(.http(status: httpResponse.statusCode, message: message)))
                return
            }
            guard let data, !data.isEmpty else {
                finish(.failure(.emptyResponse))
                return
            }

            do {
                let response = try provider.parseResponse(data: data)
                finish(.success(response))
            } catch let aiError as AIError {
                finish(.failure(aiError.redacted(secrets: apiKey.map { [$0] } ?? [])))
            } catch {
                finish(.failure(.parseFailed))
            }
        }
        task.resume()
    }
}
