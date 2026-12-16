import Cocoa
import WebKit

extension Notification.Name {
    /// 下载列表或条目状态发生变化
    static let pinbarDownloadsDidChange = Notification.Name("pinbar.downloadsDidChange")
    /// 下载字节数发生变化（已做约 10 Hz 合并）
    static let pinbarDownloadsDidUpdateProgress = Notification.Name("pinbar.downloadsDidUpdateProgress")
    /// 请求打开下载管理器；直接调用 DownloadManager.shared.showManager() 更可靠
    static let pinbarShowDownloadManager = Notification.Name("pinbar.showDownloadManager")
}

enum DownloadState: String, Codable {
    case waiting
    case downloading
    case completed
    case failed
    case cancelled
}

final class DownloadItem {
    let id: UUID
    var fileName: String
    var sourceURL: URL?
    var responseURL: URL?
    var destinationURL: URL?
    var totalBytes: Int64
    var completedBytes: Int64
    var state: DownloadState
    var errorDescription: String?
    var mimeType: String?
    let createdAt: Date
    var finishedAt: Date?

    /// 仅保存在内存中，不写入 downloads.json
    var resumeData: Data?
    var originalRequest: URLRequest?
    weak var webView: WKWebView?
    var isRedownload = false
    /// 当前下载尝试的代际；取消或重新开始时递增，用于丢弃旧 WKDownload 回调。
    var generation = 0

    init(id: UUID = UUID(),
         fileName: String,
         sourceURL: URL?,
         responseURL: URL? = nil,
         destinationURL: URL? = nil,
         totalBytes: Int64 = 0,
         completedBytes: Int64 = 0,
         state: DownloadState = .waiting,
         errorDescription: String? = nil,
         mimeType: String? = nil,
         createdAt: Date = Date(),
         finishedAt: Date? = nil) {
        self.id = id
        self.fileName = fileName
        self.sourceURL = sourceURL
        self.responseURL = responseURL
        self.destinationURL = destinationURL
        self.totalBytes = totalBytes
        self.completedBytes = completedBytes
        self.state = state
        self.errorDescription = errorDescription
        self.mimeType = mimeType
        self.createdAt = createdAt
        self.finishedAt = finishedAt
    }

    var isActive: Bool {
        state == .waiting || state == .downloading
    }

    var fractionCompleted: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(completedBytes) / Double(totalBytes)))
    }

    var fileExists: Bool {
        guard let destinationURL else { return false }
        return FileManager.default.fileExists(atPath: destinationURL.path)
    }

    var canRetry: Bool {
        guard state == .failed || state == .cancelled,
              let sourceURL,
              let scheme = sourceURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return false }
        return true
    }
}

private struct DownloadAttemptToken {
    let itemID: UUID
    let generation: Int
    /// 用于识别 ObjectIdentifier 复用；下载对象释放后弱引用自动变 nil。
    weak var downloadObject: AnyObject?
}

private struct DownloadHistoryEntry: Codable {
    let id: UUID
    var fileName: String
    var sourceURL: URL?
    var responseURL: URL?
    var destinationURL: URL?
    var totalBytes: Int64
    var completedBytes: Int64
    var state: DownloadState
    var errorDescription: String?
    var mimeType: String?
    var createdAt: Date
    var finishedAt: Date?

    init(item: DownloadItem) {
        id = item.id
        fileName = item.fileName
        sourceURL = item.sourceURL
        responseURL = item.responseURL
        destinationURL = item.destinationURL
        totalBytes = item.totalBytes
        completedBytes = item.completedBytes
        state = item.state
        errorDescription = item.errorDescription
        mimeType = item.mimeType
        createdAt = item.createdAt
        finishedAt = item.finishedAt
    }
}

final class DownloadManager: NSObject {
    static let shared = DownloadManager()

    private(set) var items: [DownloadItem] = []

    private let storageURL: URL
    private var downloadToItem: [ObjectIdentifier: DownloadAttemptToken] = [:]
    private var activeDownloadObjects: [UUID: Any] = [:]
    private var progressObservations: [UUID: [NSKeyValueObservation]] = [:]
    private var reservedDestinations: Set<URL> = []
    private var progressFlushWorkItem: DispatchWorkItem?
    private var openNotificationObserver: NSObjectProtocol?
    private var managerWindowController: DownloadManagerWindowController?
    private lazy var legacySession: URLSession = {
        let configuration = URLSessionConfiguration.default
        // 不使用全局 shared cookie jar；请求 cookie 来自当前空间的 WKWebsiteDataStore。
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
    }()

    private override init() {
        let fileManager = FileManager.default
        let directory = SpaceContext.dataDirectory
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        storageURL = directory.appendingPathComponent("downloads.json")
        super.init()

        loadHistory()

        openNotificationObserver = NotificationCenter.default.addObserver(
            forName: .pinbarShowDownloadManager,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.showManager()
        }
    }

    deinit {
        if let openNotificationObserver {
            NotificationCenter.default.removeObserver(openNotificationObserver)
        }
        progressFlushWorkItem?.cancel()
        progressObservations.values.flatMap { $0 }.forEach { $0.invalidate() }
    }

    // MARK: - Public entries

    func showManager() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.showManager() }
            return
        }
        if managerWindowController == nil {
            managerWindowController = DownloadManagerWindowController(manager: self)
        }
        managerWindowController?.present()
    }

    func showDownloadsFolder() {
        NSWorkspace.shared.open(Self.downloadsDirectory)
    }

    func cancel(_ id: UUID) {
        guard let item = item(id), item.isActive else { return }
        if activeDownloadObjects[item.id] is URLSessionDownloadTask {
            cancelLegacyDownload(item)
        } else if #available(macOS 11.3, *) {
            cancelActiveDownload(item)
        } else {
            cancelLegacyDownload(item)
        }
    }

    func retry(_ id: UUID) {
        guard let item = item(id), item.canRetry else { return }
        if #available(macOS 11.3, *),
           let webView = item.webView,
           webView.navigationDelegate is BrowserViewController {
            startRedownload(item)
        } else {
            startLegacyRedownload(item)
        }
    }

    func openFile(_ id: UUID) {
        guard let item = item(id), item.state == .completed, item.fileExists,
              let url = item.destinationURL else { return }
        NSWorkspace.shared.open(url)
    }

    func revealInFinder(_ id: UUID) {
        guard let item = item(id), item.fileExists,
              let url = item.destinationURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func remove(_ id: UUID) {
        guard let item = item(id), !item.isActive else { return }
        items.removeAll { $0.id == id }
        persistHistory()
        postChange()
    }

    func clearHistory() {
        guard items.contains(where: { !$0.isActive }) else { return }
        items.removeAll { !$0.isActive }
        persistHistory()
        postChange()
    }

    static var downloadsDirectory: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }

    static func uniqueDestination(directory: URL = downloadsDirectory, filename: String) -> URL {
        let lastComponent = (filename as NSString).lastPathComponent
        let cleaned = lastComponent
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safeName = cleaned.isEmpty || cleaned == "." || cleaned == ".." ? "download" : cleaned
        let ext = (safeName as NSString).pathExtension
        let base = (safeName as NSString).deletingPathExtension
        let fileManager = FileManager.default

        var candidate = directory.appendingPathComponent(safeName)
        var index = 2
        while fileManager.fileExists(atPath: candidate.path) {
            let numbered = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            candidate = directory.appendingPathComponent(numbered)
            index += 1
        }
        return candidate
    }

    // MARK: - History

    private func loadHistory() {
        guard let data = try? Data(contentsOf: storageURL),
              let entries = try? JSONDecoder().decode([DownloadHistoryEntry].self, from: data) else {
            return
        }

        var hasInterruptedItems = false
        items = entries.map { entry in
            var state = entry.state
            var errorDescription = entry.errorDescription
            var finishedAt = entry.finishedAt
            if state == .waiting || state == .downloading {
                // 重启后不把上次的活动任务伪装成可继续下载。
                state = .failed
                errorDescription = L("downloads.interrupted")
                finishedAt = Date()
                hasInterruptedItems = true
            }
            return DownloadItem(
                id: entry.id,
                fileName: entry.fileName,
                sourceURL: entry.sourceURL,
                responseURL: entry.responseURL,
                destinationURL: entry.destinationURL,
                totalBytes: entry.totalBytes,
                completedBytes: entry.completedBytes,
                state: state,
                errorDescription: errorDescription,
                mimeType: entry.mimeType,
                createdAt: entry.createdAt,
                finishedAt: finishedAt
            )
        }
        if hasInterruptedItems {
            persistHistory()
        }
    }

    private func persistHistory() {
        // 活动任务也要立即落盘；启动时会把它们标记为中断，而不是凭空消失。
        let entries = items.map(DownloadHistoryEntry.init(item:))
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(entries) else { return }
        try? data.write(to: storageURL, options: .atomic)
    }

    private func pruneDeallocatedMappings() {
        let deadKeys = downloadToItem.compactMap { key, token in
            token.downloadObject == nil ? key : nil
        }
        deadKeys.forEach { downloadToItem.removeValue(forKey: $0) }
    }

    // MARK: - Progress and notifications

    fileprivate func item(_ id: UUID) -> DownloadItem? {
        items.first { $0.id == id }
    }

    fileprivate func postChange() {
        NotificationCenter.default.post(name: .pinbarDownloadsDidChange, object: self)
    }

    private func scheduleProgressNotification() {
        guard progressFlushWorkItem == nil else { return }
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.progressFlushWorkItem = nil
            self.persistHistory()
            NotificationCenter.default.post(
                name: .pinbarDownloadsDidUpdateProgress,
                object: self
            )
        }
        progressFlushWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: workItem)
    }

    fileprivate func invalidateProgressObservations(_ id: UUID) {
        progressObservations.removeValue(forKey: id)?.forEach { $0.invalidate() }
    }

    fileprivate func releaseReservation(for item: DownloadItem) {
        if let destinationURL = item.destinationURL {
            reservedDestinations.remove(destinationURL)
        }
    }

    fileprivate func makeUniqueDestination(filename: String) -> URL {
        let directory = Self.downloadsDirectory
        let lastComponent = (filename as NSString).lastPathComponent
        let cleaned = lastComponent
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safeName = cleaned.isEmpty || cleaned == "." || cleaned == ".." ? "download" : cleaned
        let nsName = safeName as NSString
        let ext = nsName.pathExtension
        let stem = nsName.deletingPathExtension
        let fileManager = FileManager.default

        var candidate = directory.appendingPathComponent(safeName)
        var index = 2
        // 同时检查磁盘和本次会话已分配但尚未落盘的路径，避免并发下载重名。
        while fileManager.fileExists(atPath: candidate.path)
                || reservedDestinations.contains(candidate) {
            let numbered = ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
            candidate = directory.appendingPathComponent(numbered)
            index += 1
        }
        reservedDestinations.insert(candidate)
        return candidate
    }
}

// MARK: - WKDownload integration (macOS 11.3+)

@available(macOS 11.3, *)
extension DownloadManager {

    func attach(_ download: WKDownload, webView: WKWebView?, sourceURL: URL?) {
        pruneDeallocatedMappings()
        let item: DownloadItem
        let token: DownloadAttemptToken
        if let existingToken = storedToken(for: download) {
            // 条目可能已被用户移除，或这是旧尝试的延迟回调；都不能重新创建条目。
            guard let existing = self.item(existingToken.itemID),
                  existing.generation == existingToken.generation,
                  existing.isActive else { return }
            item = existing
            token = existingToken
        } else {
            let requestURL = sourceURL ?? download.originalRequest?.url
            let preferredName: String
            if let lastComponent = requestURL?.lastPathComponent, !lastComponent.isEmpty {
                preferredName = lastComponent
            } else {
                preferredName = "download"
            }
            item = DownloadItem(fileName: preferredName, sourceURL: requestURL)
            items.append(item)
            token = beginAttempt(for: item, download: download)
            downloadToItem[ObjectIdentifier(download)] = token
        }

        bind(download, to: item, token: token, webView: webView, sourceURL: sourceURL)
        persistHistory()
        postChange()
    }

    /// 在 decideDestination 中同步生成并保留唯一 URL，再异步回调 WKDownload。
    /// 返回 false 表示这是已取消旧尝试的回调，不应更新当前条目的状态或 toast。
    @discardableResult
    func decideDestination(for download: WKDownload,
                          response: URLResponse,
                          suggestedFilename: String,
                          completionHandler: @escaping (URL) -> Void) -> Bool {
        let rawName = suggestedFilename.isEmpty ? "download" : suggestedFilename
        let item: DownloadItem
        let token: DownloadAttemptToken

        if let existingToken = storedToken(for: download) {
            guard let existing = self.item(existingToken.itemID),
                  existing.generation == existingToken.generation,
                  existing.isActive else {
                // 旧下载或已删除条目不能覆盖当前尝试；给一个临时目录目标，避免污染下载文件夹。
                let staleDestination = self.staleDestinationURL()
                DispatchQueue.main.async {
                    completionHandler(staleDestination)
                }
                return false
            }
            item = existing
            token = existingToken
        } else {
            let source = response.url ?? download.originalRequest?.url
            item = DownloadItem(fileName: rawName, sourceURL: source)
            items.append(item)
            token = beginAttempt(for: item, download: download)
            downloadToItem[ObjectIdentifier(download)] = token
            bind(download, to: item, token: token, webView: nil, sourceURL: source)
        }

        if let previousDestination = item.destinationURL {
            reservedDestinations.remove(previousDestination)
        }

        let destination = makeUniqueDestination(filename: rawName)
        item.fileName = (rawName as NSString).lastPathComponent
        item.responseURL = response.url
        item.mimeType = response.mimeType
        if item.sourceURL == nil {
            item.sourceURL = response.url ?? download.originalRequest?.url
        }
        item.destinationURL = destination
        if response.expectedContentLength > 0 {
            item.totalBytes = response.expectedContentLength
        }
        if item.state == .waiting {
            item.state = .downloading
        }
        persistHistory()
        postChange()

        DispatchQueue.main.async {
            completionHandler(destination)
        }
        return true
    }

    @discardableResult
    func downloadDidFinish(_ download: WKDownload) -> Bool {
        guard let item = currentItem(for: download), item.isActive else { return false }

        let progress = download.progress
        if progress.totalUnitCount > 0 {
            item.totalBytes = progress.totalUnitCount
        }
        if item.totalBytes > 0 {
            item.completedBytes = max(item.completedBytes, item.totalBytes)
        } else {
            item.completedBytes = max(item.completedBytes, progress.completedUnitCount)
        }
        item.state = .completed
        item.errorDescription = nil
        item.finishedAt = Date()
        item.resumeData = nil
        invalidateProgressObservations(item.id)
        activeDownloadObjects[item.id] = nil
        releaseReservation(for: item)
        progressFlushWorkItem?.cancel()
        progressFlushWorkItem = nil
        persistHistory()
        postChange()
        return true
    }

    /// 返回是否应展示失败 toast；旧尝试、用户取消或已完成时不展示。
    @discardableResult
    func downloadDidFail(_ download: WKDownload, error: Error, resumeData: Data?) -> Bool {
        guard let item = currentItem(for: download), item.isActive else { return false }

        item.resumeData = resumeData
        item.originalRequest = download.originalRequest ?? item.originalRequest

        let nsError = error as NSError
        let isCancellation = nsError.code == NSURLErrorCancelled
        item.state = isCancellation ? .cancelled : .failed
        item.errorDescription = isCancellation ? nil : error.localizedDescription
        item.finishedAt = Date()
        let progressTotal = download.progress.totalUnitCount
        if progressTotal > 0 {
            item.totalBytes = progressTotal
        }
        item.completedBytes = max(item.completedBytes, download.progress.completedUnitCount)
        invalidateProgressObservations(item.id)
        activeDownloadObjects[item.id] = nil
        releaseReservation(for: item)
        progressFlushWorkItem?.cancel()
        progressFlushWorkItem = nil
        persistHistory()
        postChange()
        return item.state == .failed
    }

    // MARK: WKDownload internals

    private func beginAttempt(for item: DownloadItem,
                              download: AnyObject? = nil) -> DownloadAttemptToken {
        item.generation += 1
        return DownloadAttemptToken(
            itemID: item.id,
            generation: item.generation,
            downloadObject: download
        )
    }

    private func storedToken(for download: WKDownload) -> DownloadAttemptToken? {
        let key = ObjectIdentifier(download)
        guard let token = downloadToItem[key] else { return nil }
        if let trackedDownload = token.downloadObject, trackedDownload === download {
            return token
        }
        // 旧对象已释放且地址被新 WKDownload 复用，不能沿用旧 item/generation。
        downloadToItem.removeValue(forKey: key)
        return nil
    }

    private func currentItem(for download: WKDownload) -> DownloadItem? {
        guard let token = storedToken(for: download),
              let item = item(token.itemID),
              item.generation == token.generation else {
            return nil
        }
        return item
    }

    private func bind(_ download: WKDownload,
                      to item: DownloadItem,
                      token: DownloadAttemptToken,
                      webView: WKWebView?,
                      sourceURL: URL?) {
        if let webView = webView ?? download.webView {
            item.webView = webView
        }
        if let sourceURL, item.sourceURL == nil {
            item.sourceURL = sourceURL
        }
        if let request = download.originalRequest {
            item.originalRequest = request
            if item.sourceURL == nil {
                item.sourceURL = request.url
            }
        }

        var token = token
        token.downloadObject = download
        downloadToItem[ObjectIdentifier(download)] = token
        activeDownloadObjects[item.id] = download
        observeProgress(download, item: item, generation: token.generation)
    }

    private func staleDestinationURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("pinbar-cancelled-\(UUID().uuidString)")
    }

    private func observeProgress(_ download: WKDownload,
                                 item: DownloadItem,
                                 generation: Int) {
        invalidateProgressObservations(item.id)

        let progress = download.progress
        item.totalBytes = progress.totalUnitCount > 0 ? progress.totalUnitCount : item.totalBytes
        item.completedBytes = max(item.completedBytes, progress.completedUnitCount)

        let completedObservation = progress.observe(\.completedUnitCount, options: [.new]) {
            [weak self, weak item, weak progress] _, change in
            guard let self, let item else { return }
            let completed = change.newValue ?? progress?.completedUnitCount ?? item.completedBytes
            let total = progress?.totalUnitCount ?? item.totalBytes
            self.progressChanged(
                itemID: item.id,
                generation: generation,
                completed: completed,
                total: total
            )
        }
        let totalObservation = progress.observe(\.totalUnitCount, options: [.new]) {
            [weak self, weak item, weak progress] _, change in
            guard let self, let item else { return }
            let total = change.newValue ?? progress?.totalUnitCount ?? item.totalBytes
            let completed = progress?.completedUnitCount ?? item.completedBytes
            self.progressChanged(
                itemID: item.id,
                generation: generation,
                completed: completed,
                total: total
            )
        }
        progressObservations[item.id] = [completedObservation, totalObservation]
    }

    private func progressChanged(itemID: UUID,
                                 generation: Int,
                                 completed: Int64,
                                 total: Int64) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.applyProgress(
                    itemID: itemID,
                    generation: generation,
                    completed: completed,
                    total: total
                )
            }
        } else {
            applyProgress(itemID: itemID, generation: generation, completed: completed, total: total)
        }
    }

    private func applyProgress(itemID: UUID,
                               generation: Int,
                               completed: Int64,
                               total: Int64) {
        guard let item = item(itemID),
              item.generation == generation,
              item.isActive else { return }
        if total > 0 {
            item.totalBytes = total
        }
        item.completedBytes = max(item.completedBytes, completed)
        if item.state == .waiting {
            item.state = .downloading
            postChange()
        }
        scheduleProgressNotification()
    }

    private func cancelActiveDownload(_ item: DownloadItem) {
        let download = activeDownloadObjects[item.id] as? WKDownload
        if let progress = download?.progress {
            if progress.totalUnitCount > 0 {
                item.totalBytes = progress.totalUnitCount
            }
            item.completedBytes = max(item.completedBytes, progress.completedUnitCount)
        }

        // 立即让旧尝试的所有回调失效；用户随后马上重试也不会污染新尝试。
        item.generation += 1
        item.state = .cancelled
        item.errorDescription = nil
        item.finishedAt = Date()
        activeDownloadObjects[item.id] = nil
        invalidateProgressObservations(item.id)
        progressFlushWorkItem?.cancel()
        progressFlushWorkItem = nil
        releaseReservation(for: item)
        persistHistory()
        postChange()

        download?.cancel { _ in }
    }

    private func startRedownload(_ item: DownloadItem) {
        guard let webView = item.webView, let sourceURL = item.sourceURL else { return }

        var request: URLRequest
        if let originalRequest = item.originalRequest,
           let scheme = originalRequest.url?.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            request = originalRequest
        } else {
            request = URLRequest(url: sourceURL)
        }
        if request.url == nil {
            request.url = sourceURL
        }
        // 这是从头重新下载，不发送断点续传范围头，也不显示“继续”。
        request.setValue(nil, forHTTPHeaderField: "Range")
        request.setValue(nil, forHTTPHeaderField: "If-Range")

        releaseReservation(for: item)
        let token = beginAttempt(for: item)
        item.state = .waiting
        item.completedBytes = 0
        item.totalBytes = 0
        item.errorDescription = nil
        item.finishedAt = nil
        item.resumeData = nil
        item.destinationURL = nil
        item.isRedownload = true
        invalidateProgressObservations(item.id)
        progressFlushWorkItem?.cancel()
        progressFlushWorkItem = nil
        activeDownloadObjects[item.id] = nil
        persistHistory()
        postChange()

        webView.startDownload(using: request) { [weak self, weak item] download in
            guard let self, let item else {
                download.cancel { _ in }
                return
            }
            guard item.generation == token.generation, item.isActive else {
                // startDownload 回调返回前又发生了取消或重试，这个对象属于旧尝试。
                download.cancel { _ in }
                return
            }

            self.bind(
                download,
                to: item,
                token: token,
                webView: webView,
                sourceURL: sourceURL
            )
            if let browserViewController = webView.navigationDelegate as? BrowserViewController {
                // 必须在 startDownload 的 completionHandler 内设置 delegate，避免漏掉首个回调。
                download.delegate = browserViewController
            } else {
                download.cancel { _ in }
                self.invalidateProgressObservations(item.id)
                self.activeDownloadObjects[item.id] = nil
                item.state = .failed
                item.errorDescription = L("downloads.retry_unavailable")
                item.finishedAt = Date()
                self.persistHistory()
                self.postChange()
            }
        }
    }
}

// MARK: - macOS 11.0 URLSession fallback

extension DownloadManager {

    /// 11.0 没有 WKDownload；仅处理 HTTP(S) 响应，cookie 沿用 WKWebView 的共享 cookie。
    func startLegacyDownload(url: URL, webView: WKWebView?) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
        let rawName = url.lastPathComponent.isEmpty ? "download" : url.lastPathComponent
        let item = DownloadItem(fileName: rawName, sourceURL: url)
        item.webView = webView
        item.state = .waiting
        item.generation += 1
        items.append(item)
        persistHistory()
        postChange()

        let launch: () -> Void = { [weak self, weak item] in
            guard let self, let item, item.isActive else { return }
            var request = URLRequest(url: url)
            request.setValue(nil, forHTTPHeaderField: "Range")
            item.originalRequest = request
            self.launchLegacyTask(for: item, request: request)
        }

        // launchLegacyTask 会从当前空间的 cookie store 按 URL 精确筛选；
        // 不再把整批 Cookie 写入全局 HTTPCookieStorage.shared，避免跨空间残留。
        launch()
    }

    fileprivate func cancelLegacyDownload(_ item: DownloadItem) {
        let task = activeDownloadObjects[item.id] as? URLSessionDownloadTask
        task?.cancel()
        item.generation += 1
        item.state = .cancelled
        item.errorDescription = nil
        item.finishedAt = Date()
        activeDownloadObjects[item.id] = nil
        progressFlushWorkItem?.cancel()
        progressFlushWorkItem = nil
        releaseReservation(for: item)
        item.destinationURL = nil
        persistHistory()
        postChange()
    }

    private func startLegacyRedownload(_ item: DownloadItem) {
        guard let sourceURL = item.sourceURL else { return }
        var request = item.originalRequest ?? URLRequest(url: sourceURL)
        if request.url == nil { request.url = sourceURL }
        request.setValue(nil, forHTTPHeaderField: "Range")
        request.setValue(nil, forHTTPHeaderField: "If-Range")

        releaseReservation(for: item)
        item.generation += 1
        item.state = .waiting
        item.completedBytes = 0
        item.totalBytes = 0
        item.errorDescription = nil
        item.finishedAt = nil
        item.resumeData = nil
        item.destinationURL = nil
        item.isRedownload = true
        activeDownloadObjects[item.id] = nil
        progressFlushWorkItem?.cancel()
        progressFlushWorkItem = nil
        persistHistory()
        postChange()
        launchLegacyTask(for: item, request: request)
    }

    private func launchLegacyTask(for item: DownloadItem, request: URLRequest) {
        let generation = item.generation
        let url = request.url
        SpaceContext.makeWebsiteDataStore().httpCookieStore.getAllCookies { [weak self] cookies in
            DispatchQueue.main.async {
                guard let self,
                      let current = self.items.first(where: { $0.id == item.id }),
                      current.generation == generation else { return }
                var request = request
                if let url {
                    let matching = cookies.filter { $0.pinbarMatches(url: url) }
                    let headers = HTTPCookie.requestHeaderFields(with: matching)
                    for (key, value) in headers {
                        if request.value(forHTTPHeaderField: key) == nil {
                            request.setValue(value, forHTTPHeaderField: key)
                        }
                    }
                }
                let task = self.legacySession.downloadTask(with: request)
                task.taskDescription = "\(item.id.uuidString)|\(generation)"
                self.activeDownloadObjects[item.id] = task
                task.resume()
                self.postChange()
                self.legacyToast(for: current, text: "↓ \(current.fileName)")
            }
        }
    }

    private func legacyContext(for task: URLSessionTask) -> (DownloadItem, Int)? {
        guard let description = task.taskDescription else { return nil }
        let parts = description.split(separator: "|")
        guard parts.count == 2,
              let id = UUID(uuidString: String(parts[0])),
              let generation = Int(parts[1]),
              let item = item(id),
              item.generation == generation,
              item.isActive else { return nil }
        return (item, generation)
    }

    private func failLegacyDownload(_ item: DownloadItem, error: Error?) {
        guard item.isActive else { return }
        item.state = .failed
        item.errorDescription = error?.localizedDescription
            ?? L("downloads.retry_unavailable")
        item.finishedAt = Date()
        activeDownloadObjects[item.id] = nil
        progressFlushWorkItem?.cancel()
        progressFlushWorkItem = nil
        releaseReservation(for: item)
        item.destinationURL = nil
        persistHistory()
        postChange()
        legacyToast(for: item, text: L("download.failed") + " " + (error?.localizedDescription ?? ""))
    }

    private func legacyToast(for item: DownloadItem, text: String) {
        guard let browser = item.webView?.navigationDelegate as? BrowserViewController else { return }
        DispatchQueue.main.async {
            browser.showToastMessage(text)
        }
    }
}

extension DownloadManager: URLSessionDownloadDelegate {

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard let (item, generation) = legacyContext(for: downloadTask) else { return }
        if totalBytesExpectedToWrite > 0 {
            item.totalBytes = totalBytesExpectedToWrite
        }
        item.completedBytes = max(item.completedBytes, totalBytesWritten)
        if item.state == .waiting {
            item.state = .downloading
            postChange()
        }
        if generation == item.generation {
            scheduleProgressNotification()
        }
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let (item, _) = legacyContext(for: downloadTask) else { return }
        if let response = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(response.statusCode) {
            let error = NSError(
                domain: "PinBar.Download",
                code: response.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "HTTP \(response.statusCode)"]
            )
            failLegacyDownload(item, error: error)
            return
        }

        let response = downloadTask.response
        let rawName = response?.suggestedFilename ?? item.fileName
        let destination = makeUniqueDestination(filename: rawName)
        item.destinationURL = destination
        do {
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            failLegacyDownload(item, error: error)
            return
        }

        let fileSize = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if let expected = response?.expectedContentLength, expected > 0 {
            item.totalBytes = expected
        }
        item.completedBytes = Int64(fileSize)
        item.fileName = destination.lastPathComponent
        item.responseURL = response?.url ?? item.sourceURL
        item.mimeType = response?.mimeType
        item.state = .completed
        item.finishedAt = Date()
        item.errorDescription = nil
        activeDownloadObjects[item.id] = nil
        progressFlushWorkItem?.cancel()
        progressFlushWorkItem = nil
        releaseReservation(for: item)
        persistHistory()
        postChange()
        legacyToast(for: item, text: L("download.done"))
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        guard let error, let (item, _) = legacyContext(for: task) else { return }
        failLegacyDownload(item, error: error)
    }
}


extension HTTPCookie {
    /// 仅用于旧版显式下载请求的 Cookie 选择。
    /// 系统会把 Set-Cookie 的显式 Domain 规范化成前导点；没有前导点的是 host-only。
    /// 手工构造的测试 Cookie 也遵循这一表示，不猜测额外的私有属性。
    func pinbarMatches(url: URL, now: Date = Date()) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty else { return false }
        if let expiresDate, expiresDate <= now { return false }
        if isSecure && scheme != "https" { return false }

        let rawDomain = domain.lowercased()
        let isDomainCookie = rawDomain.hasPrefix(".")
        let cookieDomain = isDomainCookie ? String(rawDomain.dropFirst()) : rawDomain
        guard !cookieDomain.isEmpty else { return false }
        if isDomainCookie {
            guard host == cookieDomain || host.hasSuffix("." + cookieDomain) else { return false }
        } else {
            guard host == cookieDomain else { return false }
        }

        let requestPath = url.path.isEmpty ? "/" : url.path
        let cookiePath = path.isEmpty ? "/" : path
        guard requestPath.hasPrefix("/"), cookiePath.hasPrefix("/") else { return false }
        if requestPath == cookiePath { return true }
        if cookiePath.hasSuffix("/") { return requestPath.hasPrefix(cookiePath) }
        return requestPath.hasPrefix(cookiePath + "/")
    }
}
