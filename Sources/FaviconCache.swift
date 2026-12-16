import Cocoa

extension Notification.Name {
    /// favicon 抓取完成（object = host），状态栏图标据此刷新
    static let pinbarFaviconLoaded = Notification.Name("pinbarFaviconLoaded")
}

/// Favicon 抓取与缓存（蓝图 W4）：
/// - 内存 NSCache（arm64 64MB / Intel 稳定档减半）
/// - 磁盘缓存 Application Support/PinBar/favicons（跨启动复用）
/// - 抓取顺序：已知路径 → 首页 <link rel="icon"> 解析
/// - 全部失败回调 nil，调用方回退字母徽章
/// 注意：load/warm 涉及请求合并状态，须在主线程调用（所有调用点均为 UI 代码）。
final class FaviconCache {

    static let shared = FaviconCache()

    private let memory = NSCache<NSString, NSImage>()
    private var session: URLSession
    private let diskDirectory: URL?
    private var fetching: Set<String> = []
    private var diskLoading: Set<String> = []
    private var failedAt: [String: Date] = [:]
    private var pending: [String: [(NSImage?) -> Void]] = [:]
    private let diskIOQueue = DispatchQueue(label: "com.pinbar.favicon.disk", qos: .utility)
    private struct QueuedRequest {
        let url: URL
        let completion: (Data?, URLResponse?, Error?) -> Void
    }
    private var queuedRequests: [QueuedRequest] = []
    private var activeRequestCount = 0
    private let maxConcurrentRequests = 8
    private let failureRetryInterval: TimeInterval = 10 * 60

    private init() {
        // Intel 稳定档内存预算减半（蓝图 §05）
        memory.totalCostLimit = Perf.tier == .performance ? 64 * 1024 * 1024 : 32 * 1024 * 1024
        memory.countLimit = 600

        let config = ProxySettings.makeURLSessionConfiguration(ephemeral: true)
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
                + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
        ]
        session = URLSession(configuration: config)

        let fm = FileManager.default
        if let base = try? fm.url(for: .applicationSupportDirectory,
                                  in: .userDomainMask,
                                  appropriateFor: nil,
                                  create: true) {
            let dir = SpaceContext.dataDirectory.appendingPathComponent("favicons-v3", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            diskDirectory = dir
        } else {
            diskDirectory = nil
        }

        NotificationCenter.default.addObserver(
            forName: ProxySettings.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            let config = ProxySettings.makeURLSessionConfiguration(ephemeral: true)
            config.timeoutIntervalForRequest = 8
            config.timeoutIntervalForResource = 12
            config.httpAdditionalHeaders = [
                "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
                    + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
            ]
            self?.session = URLSession(configuration: config)
            self?.failedAt.removeAll()
        }
    }

    // MARK: - 对外接口

    /// 同步取已缓存图标（内存 → 磁盘），不发起网络请求
    func cached(for urlString: String) -> NSImage? {
        guard let host = Self.host(of: urlString) else { return nil }
        if let image = memory.object(forKey: host as NSString) { return image }
        let image = diskURL(for: host).flatMap { NSImage(contentsOf: $0) }
        if let image { memory.setObject(image, forKey: host as NSString, cost: Self.cost(of: image)) }
        return image
    }

    /// 异步加载：内存立即回调，磁盘后台解码，网络请求合并。
    func load(for urlString: String, completion: @escaping (NSImage?) -> Void) {
        guard let host = Self.host(of: urlString) else { completion(nil); return }
        if let image = memory.object(forKey: host as NSString) {
            completion(image)
            return
        }

        pending[host, default: []].append(completion)
        if let failed = failedAt[host],
           Date().timeIntervalSince(failed) < failureRetryInterval {
            let completions = pending.removeValue(forKey: host) ?? []
            completions.forEach { $0(nil) }
            return
        }
        guard !fetching.contains(host), !diskLoading.contains(host) else { return }
        diskLoading.insert(host)
        guard let url = diskURL(for: host) else {
            diskLoading.remove(host)
            beginNetworkFetch(host: host, pageURLString: urlString)
            return
        }

        diskIOQueue.async { [weak self] in
            let image = NSImage(contentsOf: url)
            DispatchQueue.main.async {
                guard let self else { return }
                self.diskLoading.remove(host)
                if let image {
                    self.memory.setObject(image, forKey: host as NSString,
                                          cost: Self.cost(of: image))
                    let completions = self.pending.removeValue(forKey: host) ?? []
                    completions.forEach { $0(image) }
                } else {
                    self.beginNetworkFetch(host: host, pageURLString: urlString)
                }
            }
        }
    }

    private func beginNetworkFetch(host: String, pageURLString: String) {
        guard !fetching.contains(host) else { return }
        fetching.insert(host)
        startFetch(host: host, pageURLString: pageURLString)
    }

    private func dataTask(with url: URL,
                          completion: @escaping (Data?, URLResponse?, Error?) -> Void) {
        DispatchQueue.main.async {
            self.queuedRequests.append(QueuedRequest(url: url, completion: completion))
            self.drainRequestQueue()
        }
    }

    private func drainRequestQueue() {
        while activeRequestCount < maxConcurrentRequests, !queuedRequests.isEmpty {
            let request = queuedRequests.removeFirst()
            activeRequestCount += 1
            var urlRequest = URLRequest(url: request.url)
            urlRequest.timeoutInterval = 8
            session.dataTask(with: urlRequest) { [weak self] data, response, error in
                request.completion(data, response, error)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.activeRequestCount -= 1
                    self.drainRequestQueue()
                }
            }.resume()
        }
    }

    /// 仅预热缓存，不关心结果（用于页面加载完成、状态栏图标首次渲染）
    func warm(_ urlString: String) {
        load(for: urlString) { _ in }
    }

    static func host(of urlString: String) -> String? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let host = URL(string: trimmed)?.host, !host.isEmpty { return host.lowercased() }
        // 用户可能只输入域名（无 scheme）
        if !trimmed.contains("://"),
           let host = URL(string: "https://\(trimmed)")?.host, !host.isEmpty {
            return host.lowercased()
        }
        return nil
    }

    // MARK: - 抓取流程

    private func startFetch(host: String, pageURLString: String) {
        discoverIconURLs(pageURLString: pageURLString) { [weak self] links in
            guard let self else { return }
            var direct = links
            direct.append(contentsOf: [
                "https://\(host)/apple-touch-icon.png",
                "https://\(host)/apple-touch-icon-precomposed.png",
                "https://\(host)/favicon.ico",
                "http://\(host)/favicon.ico"
            ].compactMap { URL(string: $0) })
            direct = Self.uniqueURLs(direct)

            self.fetchBest(urls: direct) { [weak self] image in
                guard let self else { return }
                if let image {
                    self.finish(host: host, image: image)
                    return
                }

                // 第三方服务只作为最后兜底，避免其缺省地球图标抢先于站点真实图标。
                let domain = host.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? host
                guard let fallback = URL(string:
                    "https://www.google.com/s2/favicons?domain=\(domain)&sz=256") else {
                    self.finish(host: host, image: nil)
                    return
                }
                self.fetchBest(urls: [fallback]) { [weak self] image in
                    self?.finish(host: host, image: image)
                }
            }
        }
    }

    /// 并发下载有限数量的站点声明及已知路径，按实际位图像素而非响应顺序选图。
    private func fetchBest(urls: [URL], completion: @escaping (NSImage?) -> Void) {
        let candidates = Array(urls.prefix(10))
        guard !candidates.isEmpty else { completion(nil); return }

        let lock = NSLock()
        let group = DispatchGroup()
        var images = [NSImage?](repeating: nil, count: candidates.count)

        for (index, url) in candidates.enumerated() {
            group.enter()
            dataTask(with: url) { data, response, _ in
                defer { group.leave() }
                guard let data, data.count <= 2_000_000,
                      let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode),
                      let image = Self.normalizedImage(from: data) else { return }
                lock.lock()
                images[index] = image
                lock.unlock()
            }
        }

        group.notify(queue: .global(qos: .userInitiated)) {
            let best = images.compactMap { $0 }.enumerated().max { lhs, rhs in
                Self.quality(of: lhs.element) < Self.quality(of: rhs.element)
            }?.element
            completion(best)
        }
    }

    static func quality(of image: NSImage) -> Int {
        let size = pixelSize(of: image)
        return min(size.width, size.height)
    }

    static func bestImage(in images: [NSImage]) -> NSImage? {
        images.max { quality(of: $0) < quality(of: $1) }
    }

    private static func pixelSize(of image: NSImage) -> (width: Int, height: Int) {
        let bitmapReps = image.representations.compactMap { $0 as? NSBitmapImageRep }
        if let rep = bitmapReps.max(by: {
            min($0.pixelsWide, $0.pixelsHigh) < min($1.pixelsWide, $1.pixelsHigh)
        }) {
            return (max(1, rep.pixelsWide), max(1, rep.pixelsHigh))
        }
        return (max(1, Int(image.size.width)), max(1, Int(image.size.height)))
    }

    private static func normalizedImage(from data: Data) -> NSImage? {
        guard let source = NSImage(data: data), source.size.width > 0, source.size.height > 0 else {
            return nil
        }
        let bitmapReps = source.representations.compactMap { $0 as? NSBitmapImageRep }
        guard let rep = bitmapReps.max(by: {
            min($0.pixelsWide, $0.pixelsHigh) < min($1.pixelsWide, $1.pixelsHigh)
        }), let cgImage = rep.cgImage else {
            return source
        }
        return NSImage(cgImage: cgImage,
                       size: NSSize(width: rep.pixelsWide, height: rep.pixelsHigh))
    }

    private static func uniqueURLs(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.filter { seen.insert($0.absoluteString).inserted }
    }

    /// 拉取首页 HTML 并解析 <link rel="…icon…" href="…">
    private func discoverIconURLs(pageURLString: String,
                                  completion: @escaping ([URL]) -> Void) {
        guard let pageURL = URL(string: pageURLString),
              let scheme = pageURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            completion([])
            return
        }
        dataTask(with: pageURL) { [weak self] data, _, _ in
            guard let data, !data.isEmpty else { completion([]); return }
            // 只解析前 400KB，避免大页面浪费内存
            let text = String(decoding: data.prefix(400_000), as: UTF8.self)
            let icons = Self.parseIconLinks(text, base: pageURL)
            guard let manifestURL = Self.parseManifestLink(text, base: pageURL) else {
                completion(icons)
                return
            }
            self?.dataTask(with: manifestURL) { manifestData, _, _ in
                guard let manifestData, manifestData.count <= 1_000_000 else {
                    completion(icons)
                    return
                }
                completion(icons + Self.parseManifestIcons(manifestData, base: manifestURL))
            }
        }
    }

    static func parseIconLinks(_ html: String, base: URL) -> [URL] {
        guard let tagRegex = try? NSRegularExpression(pattern: "<link\\b[^>]*>",
                                                      options: .caseInsensitive) else {
            return []
        }
        let ns = html as NSString
        var urls: [URL] = []
        let range = NSRange(location: 0, length: ns.length)
        for match in tagRegex.matches(in: html, range: range) {
            let tag = ns.substring(with: match.range)
            guard let rel = attribute("rel", in: tag)?.lowercased(),
                  rel.contains("icon") else { continue }
            guard let href = attribute("href", in: tag),
                  let url = URL(string: href, relativeTo: base)?.absoluteURL,
                  Self.isHTTPURL(url) else { continue }
            if !urls.contains(url) { urls.append(url) }
        }
        return urls
    }

    static func parseManifestLink(_ html: String, base: URL) -> URL? {
        guard let tagRegex = try? NSRegularExpression(pattern: "<link\\b[^>]*>",
                                                      options: .caseInsensitive) else {
            return nil
        }
        let ns = html as NSString
        let range = NSRange(location: 0, length: ns.length)
        for match in tagRegex.matches(in: html, range: range) {
            let tag = ns.substring(with: match.range)
            guard let rel = attribute("rel", in: tag)?.lowercased(),
                  rel.split(whereSeparator: { $0 == " " || $0 == "\t" }).contains("manifest"),
                  let href = attribute("href", in: tag),
                  let url = URL(string: href, relativeTo: base)?.absoluteURL,
                  isHTTPURL(url) else { continue }
            return url
        }
        return nil
    }

    static func parseManifestIcons(_ data: Data, base: URL) -> [URL] {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let manifest = object as? [String: Any],
              let icons = manifest["icons"] as? [[String: Any]] else { return [] }
        var urls: [URL] = []
        for item in icons.prefix(10) {
            guard let src = item["src"] as? String,
                  let url = URL(string: src, relativeTo: base)?.absoluteURL,
                  isHTTPURL(url), !urls.contains(url) else { continue }
            urls.append(url)
        }
        return urls
    }

    private static func isHTTPURL(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased())
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: "\(name)\\s*=\\s*[\"']([^\"']+)[\"']",
            options: .caseInsensitive) else { return nil }
        let ns = tag as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = regex.firstMatch(in: tag, range: range),
              match.numberOfRanges > 1 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    private func finish(host: String, image: NSImage?) {
        DispatchQueue.main.async {
            self.fetching.remove(host)
            if image == nil {
                self.failedAt[host] = Date()
            } else {
                self.failedAt.removeValue(forKey: host)
            }
            let completions = self.pending.removeValue(forKey: host) ?? []
            if let image {
                self.memory.setObject(image, forKey: host as NSString, cost: Self.cost(of: image))
                if let url = self.diskURL(for: host) {
                    self.diskIOQueue.async { Self.writePNG(image, to: url) }
                }
                NotificationCenter.default.post(name: .pinbarFaviconLoaded, object: host)
            }
            completions.forEach { $0(image) }
        }
    }

    // MARK: - 磁盘缓存

    private func diskURL(for host: String) -> URL? {
        guard let diskDirectory else { return nil }
        let safe = host.replacingOccurrences(of: "[^A-Za-z0-9._-]",
                                             with: "_",
                                             options: .regularExpression)
        return diskDirectory.appendingPathComponent(safe + ".png")
    }

    private static func writePNG(_ image: NSImage, to url: URL) {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: url, options: .atomic)
    }

    private static func cost(of image: NSImage) -> Int {
        Int(max(image.size.width, 1) * max(image.size.height, 1) * 4)
    }
}
