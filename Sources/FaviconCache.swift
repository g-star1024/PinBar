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
    private var pending: [String: [(NSImage?) -> Void]] = [:]

    private init() {
        // Intel 稳定档内存预算减半（蓝图 §05）
        memory.totalCostLimit = Perf.tier == .performance ? 64 * 1024 * 1024 : 32 * 1024 * 1024
        memory.countLimit = 200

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
            let dir = base.appendingPathComponent("PinBar/favicons-v2", isDirectory: true)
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
        }
    }

    // MARK: - 对外接口

    /// 同步取已缓存图标（内存 → 磁盘），不发起网络请求
    func cached(for urlString: String) -> NSImage? {
        guard let host = Self.host(of: urlString) else { return nil }
        if let image = memory.object(forKey: host as NSString) { return image }
        guard let url = diskURL(for: host), let image = NSImage(contentsOf: url) else { return nil }
        memory.setObject(image, forKey: host as NSString, cost: Self.cost(of: image))
        return image
    }

    /// 异步加载：命中缓存立即回调；否则抓取（同一 host 并发请求自动合并）
    func load(for urlString: String, completion: @escaping (NSImage?) -> Void) {
        guard let host = Self.host(of: urlString) else { completion(nil); return }
        if let image = cached(for: urlString) { completion(image); return }

        if fetching.contains(host) {
            pending[host, default: []].append(completion)
            return
        }
        fetching.insert(host)
        pending[host] = [completion]
        startFetch(host: host, pageURLString: urlString)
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
        let domain = host.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? host
        let guesses = [
            "https://\(host)/apple-touch-icon.png",
            "https://www.google.com/s2/favicons?domain=\(domain)&sz=128",
            "https://\(host)/favicon.ico",
            "http://\(host)/favicon.ico"
        ].compactMap { URL(string: $0) }

        attempt(urls: guesses) { [weak self] image in
            guard let self else { return }
            if let image {
                self.finish(host: host, image: image)
                return
            }
            // 已知路径失败 → 解析首页 <link rel="icon">
            self.discoverIconURLs(pageURLString: pageURLString) { [weak self] links in
                guard let self else { return }
                self.attempt(urls: links) { [weak self] image in
                    self?.finish(host: host, image: image)
                }
            }
        }
    }

    /// 依次尝试候选 URL，首个成功解码的图片胜出
    private func attempt(urls: [URL], completion: @escaping (NSImage?) -> Void) {
        guard let url = urls.first else { completion(nil); return }
        session.dataTask(with: url) { [weak self] data, _, _ in
            if let data, let image = NSImage(data: data),
               image.size.width > 0, image.size.height > 0 {
                completion(image)
            } else {
                self?.attempt(urls: Array(urls.dropFirst()), completion: completion)
            }
        }.resume()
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
        var request = URLRequest(url: pageURL)
        request.timeoutInterval = 8
        session.dataTask(with: request) { data, _, _ in
            guard let data, !data.isEmpty else { completion([]); return }
            // 只解析前 400KB，避免大页面浪费内存
            let text = String(decoding: data.prefix(400_000), as: UTF8.self)
            completion(Self.parseIconLinks(text, base: pageURL))
        }.resume()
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
                  let url = URL(string: href, relativeTo: base)?.absoluteURL else { continue }
            if !urls.contains(url) { urls.append(url) }
        }
        return urls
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
            let completions = self.pending.removeValue(forKey: host) ?? []
            if let image {
                self.memory.setObject(image, forKey: host as NSString, cost: Self.cost(of: image))
                if let url = self.diskURL(for: host) { Self.writePNG(image, to: url) }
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
