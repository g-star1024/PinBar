import WebKit

/// 用户脚本模型（对标 MenubarX ScriptModel：JS/CSS 各一段 + 独立开关）
struct UserScript: Codable {
    var id = UUID()
    var name: String
    var js: String = ""
    var css: String = ""
    var enabled = true
    /// true = documentStart（页面开始前注入）；false = documentEnd
    var runAtStart = false
    /// host 通配模式（支持 *），空 = 所有站点。来源 @match/@include
    var matchPatterns: [String] = []
    /// 安装来源（greasyfork / openuserjs / 任意 user.js），用于更新检查
    var sourceURL: String?
    var installedAt = Date()
    var updatedAt: Date?
}

/// 脚本仓库 v2（对标 MenubarX ScriptModel/EditScript）：
/// - JSON 持久化（Application Support/PinBar/scripts.json）
/// - URL 直接安装：greasyfork.org/.../scripts/{id} → update.greasyfork.org/{id}.user.js
///   openuserjs.org/scripts/{a}/{b} → openuserjs.org/install/{a}/{b}.user.js
/// - 元数据解析 @name/@match/@include/@run-at
/// - 注入采用「运行时 host 自门控」包裹：一份 WebView 配置即可按站点生效
final class ScriptStore {

    static let shared = ScriptStore()
    static let bridgeName = "pinbar"

    private(set) var scripts: [UserScript] = []
    private let fileURL: URL
    private var session: URLSession

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PinBar", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent("scripts.json")
        if let data = try? Data(contentsOf: fileURL),
           let list = try? JSONDecoder().decode([UserScript].self, from: data) {
            scripts = list
        }
        let config = ProxySettings.makeURLSessionConfiguration(ephemeral: true)
        config.timeoutIntervalForRequest = 15
        session = URLSession(configuration: config)
        NotificationCenter.default.addObserver(
            forName: ProxySettings.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            let config = ProxySettings.makeURLSessionConfiguration(ephemeral: true)
            config.timeoutIntervalForRequest = 15
            self?.session = URLSession(configuration: config)
        }
    }

    func save() {
        if let data = try? JSONEncoder().encode(scripts) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    /// 整表替换（配置导入用）
    func replaceScripts(_ list: [UserScript]) {
        scripts = list
        save()
        NotificationCenter.default.post(name: .pinbarWebConfigChanged, object: nil)
    }

    // MARK: - 增删改

    func upsert(_ script: UserScript) {
        if let index = scripts.firstIndex(where: { $0.id == script.id }) {
            scripts[index] = script
        } else {
            scripts.append(script)
        }
        save()
        NotificationCenter.default.post(name: .pinbarWebConfigChanged, object: nil)
    }

    func remove(_ id: UUID) {
        let oldCount = scripts.count
        scripts.removeAll { $0.id == id }
        guard scripts.count != oldCount else { return }
        save()
        NotificationCenter.default.post(name: .pinbarWebConfigChanged, object: nil)
    }

    // MARK: - URL 安装 / 更新

    /// 支持直接 .user.js 地址，以及 GreasyFork / OpenUserJS / UserScript Zone 页面地址。
    static func normalizeInstallURL(_ urlString: String) -> URL? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard var components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host?.lowercased(), !host.isEmpty else { return nil }
        components.scheme = scheme

        // 兼容旧版本错误保存的 update.www.greasyfork.org。
        if host == "update.www.greasyfork.org" {
            components.host = "update.greasyfork.org"
        }
        // OpenUserJS 页面路径可以直接、稳定地映射到安装路径。
        if host == "openuserjs.org" || host == "www.openuserjs.org" {
            let parts = components.path.split(separator: "/").map(String.init)
            if parts.count >= 3, parts[0] == "scripts" {
                components.host = "openuserjs.org"
                components.path = "/install/\(parts[1])/\(parts[2]).user.js"
                components.query = nil
            }
        }
        return components.url
    }

    func install(from urlString: String,
                 completion: @escaping (UserScript?, String?) -> Void) {
        guard let url = Self.normalizeInstallURL(urlString) else {
            completion(nil, "无效 URL")
            return
        }
        fetchScriptSource(url) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .failure(let error):
                    completion(nil, error.message)
                case .success(let source):
                    let parsed = Self.parseMetadata(source)
                    var script: UserScript
                    if let existing = self.scripts.first(where: {
                        $0.sourceURL == url.absoluteString
                    }) {
                        script = existing
                        script.js = parsed.body
                        script.css = ""
                        script.name = parsed.meta["name"] ?? existing.name
                        script.runAtStart = parsed.runAtStart
                        script.matchPatterns = parsed.patterns
                        script.updatedAt = Date()
                    } else {
                        script = UserScript(
                            name: parsed.meta["name"] ?? url.host ?? "Script",
                            js: parsed.body,
                            css: "",
                            runAtStart: parsed.runAtStart,
                            matchPatterns: parsed.patterns,
                            sourceURL: url.absoluteString)
                    }
                    self.upsert(script)
                    completion(script, nil)
                }
            }
        }
    }

    /// 全部检查更新，返回实际更新数量与失败数量。
    func updateAll(completion: @escaping (Int, Int) -> Void) {
        let pending = scripts.filter { $0.sourceURL != nil }
        guard !pending.isEmpty else { completion(0, 0); return }
        let group = DispatchGroup()
        var updated = 0
        var failed = 0
        let queue = DispatchQueue(label: "pinbar.script.update")
        for script in pending {
            guard let urlString = script.sourceURL, let url = Self.normalizeInstallURL(urlString) else {
                failed += 1
                continue
            }
            group.enter()
            fetchScriptSource(url) { [weak self] result in
                switch result {
                case .failure:
                    queue.sync { failed += 1 }
                case .success(let source):
                    let parsed = ScriptStore.parseMetadata(source)
                    queue.sync {
                        guard let self,
                              let index = self.scripts.firstIndex(where: { $0.id == script.id }) else { return }
                        let current = self.scripts[index]
                        let name = parsed.meta["name"] ?? current.name
                        guard current.js != parsed.body || current.name != name
                                || current.runAtStart != parsed.runAtStart
                                || current.matchPatterns != parsed.patterns else { return }
                        self.scripts[index].js = parsed.body
                        self.scripts[index].name = name
                        self.scripts[index].runAtStart = parsed.runAtStart
                        self.scripts[index].matchPatterns = parsed.patterns
                        self.scripts[index].updatedAt = Date()
                        updated += 1
                    }
                }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            if updated > 0 {
                self?.save()
                NotificationCenter.default.post(name: .pinbarWebConfigChanged, object: nil)
            }
            completion(updated, failed)
        }
    }

    /// 脚本拉取错误（Result 的 Failure 需 Error 类型）
    enum FetchError: Error {
        case downloadFailed
        case notAScript
        case httpStatus(Int)

        var message: String {
            switch self {
            case .downloadFailed: return "下载失败，请检查网络与脚本地址"
            case .notAScript: return "页面中未找到有效的 UserScript 安装链接或元数据"
            case .httpStatus(let code): return "脚本下载失败（HTTP \(code)）"
            }
        }
    }

    private static func isHTML(_ text: String) -> Bool {
        let head = text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500).lowercased()
        return head.hasPrefix("<!doctype html") || head.hasPrefix("<html")
    }

    /// 从脚本详情页提取真实 .user.js 地址，优先官方更新/安装链接。
    private static func installURL(in html: String, pageURL: URL) -> URL? {
        let pattern = #"(?i)["']([^"']+\.user\.js(?:\?[^"']*)?)["']"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(html.startIndex..., in: html)
        var candidates: [URL] = []
        for match in regex.matches(in: html, range: range) {
            guard match.numberOfRanges > 1,
                  let linkRange = Range(match.range(at: 1), in: html) else { continue }
            let link = String(html[linkRange]).replacingOccurrences(of: "&amp;", with: "&")
            guard let url = URL(string: link, relativeTo: pageURL)?.absoluteURL,
                  let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  url != pageURL, !candidates.contains(url) else { continue }
            if url.host?.contains("update.greasyfork.org") == true
                || url.host?.contains("update.sleazyfork.org") == true
                || url.path.contains("/install/") {
                return url
            }
            candidates.append(url)
        }
        return candidates.first
    }

    private func fetchScriptSource(_ url: URL, resolveHTML: Bool = true,
                                   completion: @escaping (Result<String, FetchError>) -> Void) {
        session.dataTask(with: url) { data, response, error in
            guard error == nil, let data else {
                completion(.failure(.downloadFailed))
                return
            }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                completion(.failure(.httpStatus(http.statusCode)))
                return
            }
            guard let text = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .isoLatin1), !text.isEmpty else {
                completion(.failure(.downloadFailed))
                return
            }
            if Self.isHTML(text) {
                let pageURL = response?.url ?? url
                if resolveHTML, let installURL = Self.installURL(in: text, pageURL: pageURL) {
                    self.fetchScriptSource(installURL, resolveHTML: false, completion: completion)
                } else {
                    completion(.failure(.notAScript))
                }
                return
            }
            guard text.contains("==UserScript==") else {
                completion(.failure(.notAScript))
                return
            }
            completion(.success(text))
        }.resume()
    }

    // MARK: - userscript 元数据解析

    struct ParsedMeta {
        var meta: [String: String]   // name / description 等单值键
        var patterns: [String]
        var runAtStart: Bool
        var body: String
    }

    static func parseMetadata(_ source: String) -> ParsedMeta {
        var meta: [String: String] = [:]
        var patterns: [String] = []
        var runAtStart = false
        var body = source
        var inBlock = false
        var outLines: [String] = []
        let blockKeys = ["match", "include"]

        for line in source.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("// ==UserScript==") { inBlock = true; continue }
            if trimmed.hasPrefix("// ==/UserScript==") { inBlock = false; continue }
            if inBlock, trimmed.hasPrefix("//") {
                let content = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
                guard content.hasPrefix("@") else { continue }
                let body = content.dropFirst()
                let spaceIndex = body.firstIndex(where: { $0 == " " || $0 == "\t" })
                let key = String(body[body.startIndex..<(spaceIndex ?? body.endIndex)]).lowercased()
                let value = spaceIndex.map {
                    String(body[body.index(after: $0)...]).trimmingCharacters(in: .whitespaces)
                } ?? ""
                if blockKeys.contains(key), !value.isEmpty {
                    patterns.append(value)
                } else if key == "run-at" {
                    runAtStart = value.contains("document-start")
                } else if !value.isEmpty, meta[key] == nil {
                    meta[key] = value
                }
            } else if !inBlock {
                outLines.append(line)
            }
        }
        body = outLines.joined(separator: "\n")
        return ParsedMeta(meta: meta, patterns: patterns, runAtStart: runAtStart, body: body)
    }

    /// host 通配（支持 *，可带 scheme 与 path，仅取 host 部分）→ JS 正则源
    static func hostPatternRegex(_ pattern: String) -> String? {
        var p = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if p == "<all_urls>" { return "^.*$" }
        if let range = p.range(of: "://") { p = String(p[range.upperBound...]) }
        if let slash = p.firstIndex(of: "/") { p = String(p[..<slash]) }
        let matchesRoot = p.hasPrefix("*.")
        if matchesRoot { p = String(p.dropFirst(2)) }
        guard !p.isEmpty else { return nil }
        var escaped = ""
        for character in p {
            escaped += character == "*"
                ? ".*"
                : NSRegularExpression.escapedPattern(for: String(character))
        }
        return "^" + (matchesRoot ? "(?:.+\\.)?" : "") + escaped + "$"
    }

    // MARK: - 注入（运行时 host 自门控）

    /// 生成门控守卫 JS：patterns 为 JS 正则源数组
    private static func guardJS(patterns: [String]) -> String {
        guard !patterns.isEmpty else { return "" }
        let list = patterns.compactMap { hostPatternRegex($0) }
            .map { $0.replacingOccurrences(of: "'", with: "\\'") }
        let array = "[" + list.map { "'\($0)'" }.joined(separator: ", ") + "]"
        // 有匹配规则但全部无效时禁止注入，不能退化为允许所有站点。
        return "const patterns = \(array); const host = location.host; "
            + "const ok = patterns.some(p => "
            + "{ try { return new RegExp(p).test(host); } catch (e) { return false; } }); "
            + "if (!ok) return; "
    }

    /// 构建全部生效的 WKUserScript（含文件夹遗留脚本）
    func injectedScripts() -> [WKUserScript] {
        var result: [WKUserScript] = []
        for script in scripts where script.enabled {
            if !script.js.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let safeName = script.name.replacingOccurrences(of: "'", with: "\\'")
                let wrapped = "(() => { " + Self.guardJS(patterns: script.matchPatterns)
                    + "try {\n" + script.js
                    + "\n} catch (e) { window.webkit?.messageHandlers?.\(Self.bridgeName)?"
                    + ".postMessage({ type: 'script-error', script: '" + safeName + "', "
                    + "message: String(e) }); } })();"
                result.append(WKUserScript(
                    source: wrapped,
                    injectionTime: script.runAtStart ? .atDocumentStart : .atDocumentEnd,
                    forMainFrameOnly: false))
            }
            if !script.css.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let escaped = script.css
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "`", with: "\\`")
                    .replacingOccurrences(of: "$", with: "\\$")
                let wrapped = "(() => { " + Self.guardJS(patterns: script.matchPatterns)
                    + "const css = `\(escaped)`; const apply = () => { "
                    + "const s = document.createElement('style'); s.textContent = css; "
                    + "(document.head || document.documentElement).appendChild(s); }; "
                    + "if (document.head) { apply(); } else { "
                    + "document.addEventListener('DOMContentLoaded', apply, { once: true }); } })();"
                result.append(WKUserScript(
                    source: wrapped,
                    injectionTime: .atDocumentEnd,
                    forMainFrameOnly: true))
            }
        }
        result.append(contentsOf: ScriptManager.userScripts())
        return result
    }
}

/// WKScriptMessageHandler 弱引用盒：userContentController 持有 handler，
/// 用它持有弱目标避免 controller→BrowserViewController 保留环
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {

    weak var target: WKScriptMessageHandler?

    init(target: WKScriptMessageHandler) {
        self.target = target
        super.init()
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
