import Foundation
import WebKit
import CryptoKit

final class ScriptStore {
    static let shared = ScriptStore()
    static let bridgeName = "pinbar"
    static let configChangedNotification = Notification.Name("pinbar.webConfigChanged")
    private static let assetWarningsKey = "pinbarAssetWarnings"
    private static let assetFailuresKey = "pinbarAssetFailures"

    private(set) var scripts: [UserScript] = []
    private(set) var lastLoadError: String?
    private let fileURL: URL
    private let session: URLSession
    private let maxScriptBytes = 5 * 1024 * 1024
    private let maxRequireBytes = 1 * 1024 * 1024
    private let maxResourceBytes = 2 * 1024 * 1024
    private let maxAssetTotalBytes = 8 * 1024 * 1024
    private let maxAssetCount = 20

    private convenience init() {
        let directory = SpaceContext.dataDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.init(fileURL: directory.appendingPathComponent("scripts.json"))
    }

    internal init(fileURL: URL) {
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        self.fileURL = fileURL
        let configuration = ProxySettings.makeURLSessionConfiguration(ephemeral: true)
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 45
        session = URLSession(configuration: configuration)
        load()
    }

    // MARK: - Persistence

    /// 「用户脚本注入时机默认后移到 document-end」一次性迁移标记前缀。
    /// 按脚本文件路径分别记录，保证每个空间的 scripts.json 只迁移一次，
    /// 迁移之后用户在编辑器里手动改回 document-start 不会被再次覆盖。
    private static let endTimingMigrationKeyPrefix = "pinbar.scripts.endTimingMigration.v1."

    func load() {
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            scripts = []
            lastLoadError = nil
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            scripts = try JSONDecoder().decode([UserScript].self, from: data)
            lastLoadError = nil
            applyEndTimingMigrationIfNeeded()
        } catch {
            scripts = []
            lastLoadError = error.localizedDescription
        }
    }

    /// 历史版本的用户脚本可能默认 document-start；按用户要求统一一次性后移到
    /// 页面加载完成后（document-end）。纯变换逻辑见
    /// `migrateToDocumentEndByDefault(_:)`，本方法只负责一次性标记与落盘。
    private func applyEndTimingMigrationIfNeeded(defaults: UserDefaults = .standard) {
        let digest = SHA256.hash(data: Data(fileURL.path.utf8))
            .map { String(format: "%02x", $0) }.joined()
        let key = Self.endTimingMigrationKeyPrefix + digest
        guard !defaults.bool(forKey: key) else { return }
        defaults.set(true, forKey: key)
        guard Self.migrateToDocumentEndByDefault(&scripts) else { return }
        save()
    }

    /// 把仍声明 document-start 的脚本统一改为 document-end；返回是否发生变更。
    @discardableResult
    static func migrateToDocumentEndByDefault(_ scripts: inout [UserScript]) -> Bool {
        var changed = false
        for index in scripts.indices where scripts[index].runAtStart {
            scripts[index].runAtStart = false
            changed = true
        }
        return changed
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(scripts) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    func upsert(_ script: UserScript) {
        if let index = scripts.firstIndex(where: { $0.id == script.id }) {
            scripts[index] = script
        } else {
            scripts.append(script)
        }
        save()
        NotificationCenter.default.post(name: Self.configChangedNotification, object: nil)
    }

    func replaceScripts(_ newScripts: [UserScript]) {
        let oldIDs = Set(scripts.map(\.id))
        let newIDs = Set(newScripts.map(\.id))
        for removedID in oldIDs.subtracting(newIDs) {
            ScriptGM.shared.revokeConnectGrants(for: removedID)
        }
        scripts = newScripts
        save()
        NotificationCenter.default.post(name: Self.configChangedNotification, object: nil)
    }

    func setEnabled(_ enabled: Bool, for ids: Set<UUID>) {
        for index in scripts.indices where ids.contains(scripts[index].id) {
            scripts[index].enabled = enabled
        }
        save()
        NotificationCenter.default.post(name: Self.configChangedNotification, object: nil)
    }

    func remove(_ id: UUID) {
        remove([id])
    }

    func remove(_ ids: Set<UUID>) {
        scripts.removeAll { ids.contains($0.id) }
        for id in ids {
            ScriptGMStorage.shared.removeValues(for: id)
            ScriptGM.shared.revokeConnectGrants(for: id)
        }
        save()
        NotificationCenter.default.post(name: Self.configChangedNotification, object: nil)
    }

    // MARK: - Install

    func install(from urlString: String, completion: @escaping (UserScript?, String?) -> Void) {
        guard let url = Self.normalizedHTTPURL(urlString) else {
            completion(nil, scriptLocalized("script.install.invalidURL", fallback: "请输入有效的 http(s) 地址"))
            return
        }

        fetchUserScript(from: url, depth: 0) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(nil, error.localizedDescription)
            case .success(let downloaded):
                let parsed = ScriptMetadataParser.parse(downloaded.source)
                let fallbackName = url.deletingPathExtension().lastPathComponent
                let existing = self.scripts.first(where: {
                    $0.sourceURL == url.absoluteString || $0.downloadURL == url.absoluteString
                })
                var script = existing ?? UserScript(name: fallbackName, sourceURL: url.absoluteString)
                script.js = parsed.body
                script.apply(parsed, baseURL: downloaded.finalURL, fallbackName: fallbackName)
                if existing == nil {
                    script.enabled = true
                    script.installedAt = Date()
                } else {
                    script.updatedAt = Date()
                }

                self.fetchAssets(for: script, previous: existing) { requireAssets, resourceAssets, warnings, failedURLs in
                    script.requireAssets = requireAssets
                    script.resourceAssets = resourceAssets
                    self.storeAssetFailures(failedURLs, into: &script)
                    self.upsert(script)
                    let warning = warnings.isEmpty ? nil : warnings.joined(separator: "\n")
                    completion(script, warning)
                }
            }
        }
    }

    // MARK: - Updates

    func updateAll(completion: @escaping (Int, Int) -> Void) {
        updateAllDetailed { updated, failed, _ in completion(updated, failed) }
    }

    func updateAllDetailed(completion: @escaping (Int, Int, [String]) -> Void) {
        let pending = scripts.filter { $0.canUpdate }
        guard !pending.isEmpty else {
            completion(0, 0, [])
            return
        }

        let group = DispatchGroup()
        var updated = 0
        var failed = 0
        var warnings: [String] = []

        for script in pending {
            group.enter()
            checkUpdate(for: script) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .failure(let error):
                        failed += 1
                        warnings.append(scriptLocalizedFormat(
                            "script.update.failed",
                            fallback: "“%@”更新失败：%@",
                            script.name, error.localizedDescription))
                    case .success(let maybeUpdated):
                        if var updatedScript = maybeUpdated,
                           let index = self.scripts.firstIndex(where: { $0.id == updatedScript.id }) {
                            if let assetWarnings = updatedScript.metadata.removeValue(forKey: Self.assetWarningsKey) {
                                warnings.append(contentsOf: assetWarnings)
                            }
                            self.scripts[index] = updatedScript
                            updated += 1
                        }
                    }
                    group.leave()
                }
            }
        }

        group.notify(queue: .main) {
            if updated > 0 {
                self.save()
                NotificationCenter.default.post(name: Self.configChangedNotification, object: nil)
            }
            completion(updated, failed, warnings)
        }
    }

    private func checkUpdate(for original: UserScript,
                             completion: @escaping (Result<UserScript?, Error>) -> Void) {
        let sourceBase = URL(string: original.sourceURL ?? "")
        guard let checkString = original.updateCheckURL,
              let resolvedCheckString = UserScript.resolved(checkString, relativeTo: sourceBase),
              let checkURL = Self.normalizedHTTPURL(resolvedCheckString) else {
            completion(.failure(ScriptStoreError.invalidURL))
            return
        }

        fetchUserScript(from: checkURL, depth: 0) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let checkDownloaded):
                let remote = ScriptMetadataParser.parse(checkDownloaded.source)
                if let comparison = UserScript.compareVersions(remote.meta["version"], original.version),
                   comparison == .orderedAscending {
                    completion(.success(nil))
                    return
                }
                let bothVersionsPresent = original.version?.nonEmpty != nil && remote.meta["version"]?.nonEmpty != nil
                let comparison = UserScript.compareVersions(remote.meta["version"], original.version)
                if bothVersionsPresent, comparison == .orderedSame {
                    guard self.needsAssetRepair(original) else {
                        completion(.success(nil))
                        return
                    }
                    self.repairAssets(for: original, completion: completion)
                    return
                }

                let newer = comparison == .orderedDescending
                let metadataOnly = remote.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let downloadString = remote.meta["downloadurl"]
                    ?? original.downloadURL
                    ?? (metadataOnly && newer ? original.sourceURL : nil)
                let downloadURL = downloadString.flatMap { URL(string: $0, relativeTo: checkDownloaded.finalURL)?.absoluteURL }
                if let downloadURL,
                   (newer || metadataOnly),
                   downloadURL.absoluteString != checkDownloaded.finalURL.absoluteString {
                    self.fetchUserScript(from: downloadURL, depth: 0) { downloadResult in
                        switch downloadResult {
                        case .failure(let error): completion(.failure(error))
                        case .success(let downloaded):
                            self.finishUpdate(original: original,
                                              source: downloaded.source,
                                              finalURL: downloaded.finalURL,
                                              completion: completion)
                        }
                    }
                } else {
                    if metadataOnly, !newer, downloadURL == nil {
                        completion(.success(nil))
                        return
                    }
                    if metadataOnly, !original.js.isEmpty, downloadURL == nil {
                        completion(.failure(ScriptStoreError.metadataOnlyWithoutDownload))
                        return
                    }
                    self.finishUpdate(original: original,
                                      source: checkDownloaded.source,
                                      finalURL: checkDownloaded.finalURL,
                                      completion: completion)
                }
            }
        }
    }

    private func finishUpdate(original: UserScript,
                              source: String,
                              finalURL: URL,
                              completion: @escaping (Result<UserScript?, Error>) -> Void) {
        let parsed = ScriptMetadataParser.parse(source)
        if parsed.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !original.js.isEmpty {
            completion(.failure(ScriptStoreError.emptyDownloadedScript))
            return
        }

        var candidate = original
        candidate.js = parsed.body
        candidate.apply(parsed, baseURL: finalURL, fallbackName: original.name)
        if candidate.sourceURL == nil { candidate.sourceURL = finalURL.absoluteString }
        candidate.updatedAt = original.updatedAt

        if candidate == original, !needsAssetRepair(original) {
            completion(.success(nil))
            return
        }

        fetchAssets(for: candidate, previous: original) { requireAssets, resourceAssets, warnings, failedURLs in
            candidate.requireAssets = requireAssets
            candidate.resourceAssets = resourceAssets
            if warnings.isEmpty {
                candidate.metadata.removeValue(forKey: Self.assetWarningsKey)
            } else {
                candidate.metadata[Self.assetWarningsKey] = warnings
            }
            self.storeAssetFailures(failedURLs, into: &candidate)
            candidate.updatedAt = Date()
            completion(.success(candidate))
        }
    }

    private func repairAssets(for original: UserScript,
                              completion: @escaping (Result<UserScript?, Error>) -> Void) {
        var candidate = original
        fetchAssets(for: original, previous: original, onlyMissing: true) {
            requireAssets, resourceAssets, warnings, failedURLs in
            candidate.requireAssets = requireAssets
            candidate.resourceAssets = resourceAssets
            if warnings.isEmpty {
                candidate.metadata.removeValue(forKey: Self.assetWarningsKey)
            } else {
                candidate.metadata[Self.assetWarningsKey] = warnings
            }
            self.storeAssetFailures(failedURLs, into: &candidate)
            completion(.success(candidate))
        }
    }

    private func needsAssetRepair(_ script: UserScript) -> Bool {
        let requires = Array(script.require.prefix(maxAssetCount))
        let resources = Array(script.resource.prefix(maxAssetCount))
        let declaredURLs = Set(requires + resources.map(\.url))
        guard !declaredURLs.isEmpty else { return false }

        let failedURLs = Set(script.metadata[Self.assetFailuresKey] ?? [])
        if !failedURLs.isDisjoint(with: declaredURLs) { return true }
        if let warnings = script.metadata[Self.assetWarningsKey], !warnings.isEmpty { return true }

        for urlString in requires {
            guard let asset = script.requireAssets.first(where: { $0.url == urlString }),
                  Self.assetFileExists(scriptID: script.id, asset: asset) else { return true }
        }
        for resource in resources {
            guard let asset = script.resourceAssets[resource.name],
                  asset.url == resource.url,
                  Self.assetFileExists(scriptID: script.id, asset: asset) else { return true }
        }
        return false
    }

    private func storeAssetFailures(_ failedURLs: [String], into script: inout UserScript) {
        let uniqueURLs = Array(Set(failedURLs)).sorted()
        if uniqueURLs.isEmpty {
            script.metadata.removeValue(forKey: Self.assetFailuresKey)
        } else {
            script.metadata[Self.assetFailuresKey] = uniqueURLs
        }
    }

    // MARK: - Dependencies

    private func fetchAssets(for script: UserScript,
                             previous: UserScript?,
                             onlyMissing: Bool = false,
                             completion: @escaping ([ScriptAsset], [String: ScriptAsset], [String], [String]) -> Void) {
        let requires = Array(script.require.prefix(maxAssetCount))
        let resources = Array(script.resource.prefix(maxAssetCount))
        guard !requires.isEmpty || !resources.isEmpty else {
            completion([], [:], [], [])
            return
        }

        let group = DispatchGroup()
        var requireByURL: [String: ScriptAsset] = [:]
        var resourceByName: [String: ScriptAsset] = [:]
        var warnings: [String] = []
        var failedURLs: [String] = []
        var totalBytes = 0
        let previouslyFailedURLs = Set(previous?.metadata[Self.assetFailuresKey] ?? [])
        let retryAllAfterWarning = onlyMissing
            && !(previous?.metadata[Self.assetWarningsKey] ?? []).isEmpty

        func canReuseCachedAsset(url: String, asset: ScriptAsset?) -> Bool {
            guard onlyMissing,
                  !retryAllAfterWarning,
                  !previouslyFailedURLs.contains(url),
                  let asset,
                  Self.assetFileExists(scriptID: script.id, asset: asset) else { return false }
            return true
        }

        func handleResult(url: String,
                          result: Result<(Data, HTTPURLResponse?), Error>,
                          maxBytes: Int,
                          previousAsset: ScriptAsset?,
                          assign: @escaping (ScriptAsset) -> Void) {
            switch result {
            case .success((let data, let response)):
                guard data.count <= maxBytes else {
                    warnings.append(scriptLocalizedFormat("script.asset.tooLarge", fallback: "依赖过大：%@", url))
                    failedURLs.append(url)
                    if let previousAsset { assign(previousAsset) }
                    return
                }
                guard totalBytes + data.count <= maxAssetTotalBytes else {
                    warnings.append(scriptLocalizedFormat("script.asset.totalLimit", fallback: "依赖总大小超限：%@", url))
                    failedURLs.append(url)
                    if let previousAsset { assign(previousAsset) }
                    return
                }
                totalBytes += data.count
                let fileName = Self.assetFileName(for: url)
                if Self.writeAsset(data, scriptID: script.id, fileName: fileName) {
                    let asset = ScriptAsset(url: url,
                                            file: fileName,
                                            mimeType: response?.mimeType)
                    assign(asset)
                } else {
                    warnings.append(scriptLocalizedFormat("script.asset.writeFailed", fallback: "依赖缓存写入失败：%@", url))
                    failedURLs.append(url)
                    if let previousAsset { assign(previousAsset) }
                }
            case .failure(let error):
                warnings.append(scriptLocalizedFormat(
                    "script.asset.fetchFailed",
                    fallback: "依赖下载失败：%@（%@）", url, error.localizedDescription))
                failedURLs.append(url)
                if let previousAsset { assign(previousAsset) }
            }
        }

        for urlString in requires {
            guard let url = Self.normalizedHTTPURL(urlString) else {
                warnings.append(scriptLocalizedFormat("script.asset.invalid", fallback: "无效 @require：%@", urlString))
                failedURLs.append(urlString)
                continue
            }
            let previousAsset = previous?.requireAssets.first { $0.url == urlString }
            if canReuseCachedAsset(url: urlString, asset: previousAsset) {
                requireByURL[urlString] = previousAsset
                continue
            }
            group.enter()
            fetchData(from: url, maxBytes: maxRequireBytes) { result in
                handleResult(url: urlString, result: result, maxBytes: self.maxRequireBytes,
                             previousAsset: previousAsset) { asset in
                    requireByURL[urlString] = asset
                }
                group.leave()
            }
        }

        for resource in resources {
            guard let url = Self.normalizedHTTPURL(resource.url) else {
                warnings.append(scriptLocalizedFormat("script.asset.invalidResource",
                                                       fallback: "无效 @resource：%@", resource.url))
                failedURLs.append(resource.url)
                continue
            }
            let previousAsset = previous?.resourceAssets[resource.name]
            let matchingPreviousAsset = previousAsset?.url == resource.url ? previousAsset : nil
            if canReuseCachedAsset(url: resource.url, asset: matchingPreviousAsset) {
                resourceByName[resource.name] = matchingPreviousAsset
                continue
            }
            group.enter()
            fetchData(from: url, maxBytes: maxResourceBytes) { result in
                handleResult(url: resource.url, result: result, maxBytes: self.maxResourceBytes,
                             previousAsset: matchingPreviousAsset) { asset in
                    resourceByName[resource.name] = asset
                }
                group.leave()
            }
        }

        if script.require.count > maxAssetCount || script.resource.count > maxAssetCount {
            warnings.append(scriptLocalized("script.asset.countLimit", fallback: "依赖数量超过 20，多余项目未下载"))
        }

        group.notify(queue: .main) {
            var requireAssets: [ScriptAsset] = []
            var seen = Set<String>()
            for urlString in script.require where seen.insert(urlString).inserted {
                if let asset = requireByURL[urlString] { requireAssets.append(asset) }
            }
            var resourceAssets: [String: ScriptAsset] = [:]
            for resource in script.resource {
                if let asset = resourceByName[resource.name] {
                    resourceAssets[resource.name] = asset
                }
            }
            completion(requireAssets, resourceAssets, warnings, failedURLs)
        }
    }

    private static func assetFileExists(scriptID: UUID, asset: ScriptAsset) -> Bool {
        guard let url = assetURL(scriptID: scriptID, asset: asset) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    private static func assetFileName(for url: String) -> String {
        let digest = SHA256.hash(data: Data(url.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func assetDirectory(for scriptID: UUID) -> URL {
        return SpaceContext.dataDirectory.appendingPathComponent("script-assets/\(scriptID.uuidString)", isDirectory: true)
    }

    static func assetURL(scriptID: UUID, asset: ScriptAsset) -> URL? {
        let name = asset.file
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              name == (name as NSString).lastPathComponent else { return nil }
        return assetDirectory(for: scriptID).appendingPathComponent(name)
    }

    private static func assetURL(scriptID: UUID, fileName: String) -> URL? {
        guard !fileName.isEmpty, !fileName.contains("/") else { return nil }
        return assetDirectory(for: scriptID).appendingPathComponent(fileName)
    }

    private static func writeAsset(_ data: Data, scriptID: UUID, fileName: String) -> Bool {
        let directory = assetDirectory(for: scriptID)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent(fileName), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Injection

    /// scripts.json 中的脚本优先；目录脚本只是本次注入的临时补充，绝不写回 scripts。
    /// 完全相同的源码视为同一脚本，避免用户把同一文件同时放入目录和脚本库后执行两次。
    var scriptsForInjection: [UserScript] {
        let storedJS = Set(scripts.compactMap { $0.js.isEmpty ? nil : $0.js })
        let storedCSS = Set(scripts.compactMap { $0.css.isEmpty ? nil : $0.css })
        var seenIDs = Set(scripts.map(\.id))
        let directoryScripts = ScriptManager.directoryScripts().filter { script in
            guard seenIDs.insert(script.id).inserted else { return false }
            if !script.js.isEmpty && storedJS.contains(script.js) { return false }
            if !script.css.isEmpty && storedCSS.contains(script.css) { return false }
            return true
        }
        return scripts + directoryScripts
    }

    func injectionScript(id: UUID) -> UserScript? {
        if let script = scripts.first(where: { $0.id == id }) { return script }
        return ScriptManager.directoryScripts().first(where: { $0.id == id })
    }

    func injectedScripts() -> [WKUserScript] {
        var result: [WKUserScript] = []
        for script in scriptsForInjection where script.enabled {
            let guardJS = ScriptMatching.guardJavaScript(
                matchPatterns: script.matchPatterns,
                includes: script.includePatterns,
                excludeMatches: script.excludeMatchPatterns,
                excludes: script.excludePatterns,
                noframes: script.noframes)

            var requireJS = ""
            var seenRequireURLs = Set<String>()
            for requiredURL in script.require where seenRequireURLs.insert(requiredURL).inserted {
                guard let asset = script.requireAssets.first(where: { $0.url == requiredURL }),
                      let url = Self.assetURL(scriptID: script.id, asset: asset),
                      let source = try? String(contentsOf: url, encoding: .utf8) else {
                    let message = scriptLocalizedFormat(
                        "script.require.missing",
                        fallback: "@require 缓存缺失或无法读取：%@", requiredURL)
                    requireJS += "\nthrow new Error(\(Self.jsString(message)));\n"
                    continue
                }
                requireJS += "\n;\n" + source
            }

            let bootstrap = ScriptGM.shared.bootstrapSource(for: script)
            // CF 验证页/挑战帧豁免：避免全站脚本在挑战文档与跨源验证帧里执行，
            // 与验证页的 meta-refresh 循环叠加（sis001.com 真机教训）。
            let challengeGuard = ChallengeRecovery.userScriptGuardJavaScript(
                runAtStart: script.runAtStart)
            let source = """
            (() => {
            \(guardJS)
            \(challengeGuard)
            \(bootstrap)
            try {
            \(requireJS)
            \(script.js)
            } catch (error) {
            console.error('[PinBar] userscript error:', error);
            try {
              window.webkit?.messageHandlers?.pinbar?.postMessage({
                type: 'script-error', name: \(Self.jsString(script.name)),
                message: String(error && error.message ? error.message : error)
              });
            } catch (_) {}
            }
            })();
            """
            result.append(WKUserScript(source: source,
                                        injectionTime: script.runAtStart ? .atDocumentStart : .atDocumentEnd,
                                        forMainFrameOnly: script.noframes,
                                        in: ScriptGM.contentWorld(for: script.id)))

            if !script.css.isEmpty {
                // CSS 恒为 document-start，使用 start 版守卫（仅挑战域名/路径豁免）。
                let cssChallengeGuard = ChallengeRecovery.userScriptGuardJavaScript(runAtStart: true)
                let cssSource = """
                (() => {
                \(guardJS)
                \(cssChallengeGuard)
                const style = document.createElement('style');
                style.textContent = \(Self.jsString(script.css));
                const parent = document.head || document.documentElement;
                if (parent) parent.appendChild(style);
                else document.addEventListener('DOMContentLoaded', () => {
                  (document.head || document.documentElement).appendChild(style);
                }, { once: true });
                })();
                """
                result.append(WKUserScript(source: cssSource,
                                            injectionTime: .atDocumentStart,
                                            forMainFrameOnly: script.noframes,
                                            in: ScriptGM.contentWorld(for: script.id)))
            }
        }
        return result
    }

    static func parseMetadata(_ source: String) -> ScriptParsedMetadata {
        ScriptMetadataParser.parse(source)
    }

    private static func jsString(_ value: String) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let text = String(data: data, encoding: .utf8) else { return "\"\"" }
        return text
    }

    // MARK: - Downloading

    private struct DownloadedUserScript {
        let source: String
        let finalURL: URL
    }

    private func fetchUserScript(from url: URL,
                                 depth: Int,
                                 completion: @escaping (Result<DownloadedUserScript, Error>) -> Void) {
        fetchData(from: url, maxBytes: maxScriptBytes) { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success((let data, let response)):
                let finalURL = response?.url ?? url
                guard let source = String(data: data, encoding: .utf8)
                        ?? String(data: data, encoding: .isoLatin1) else {
                    completion(.failure(ScriptStoreError.invalidEncoding))
                    return
                }
                if source.contains("==UserScript==") {
                    completion(.success(DownloadedUserScript(source: source, finalURL: finalURL)))
                    return
                }
                if depth == 0,
                   let destination = Self.userScriptLink(inHTML: source, baseURL: finalURL) {
                    self.fetchUserScript(from: destination, depth: depth + 1, completion: completion)
                    return
                }
                completion(.failure(ScriptStoreError.notUserScript))
            }
        }
    }

    private func fetchData(from url: URL,
                           maxBytes: Int,
                           completion: @escaping (Result<(Data, HTTPURLResponse?), Error>) -> Void) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 20
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) PinBar",
                         forHTTPHeaderField: "User-Agent")
        let task = session.dataTask(with: request) { data, response, error in
            DispatchQueue.main.async {
                if let error {
                    completion(.failure(error))
                    return
                }
                if let http = response as? HTTPURLResponse,
                   !(200...299).contains(http.statusCode) {
                    completion(.failure(ScriptStoreError.httpStatus(http.statusCode)))
                    return
                }
                if let expected = response?.expectedContentLength, expected > maxBytes {
                    completion(.failure(ScriptStoreError.tooLarge))
                    return
                }
                let data = data ?? Data()
                guard data.count <= maxBytes else {
                    completion(.failure(ScriptStoreError.tooLarge))
                    return
                }
                completion(.success((data, response as? HTTPURLResponse)))
            }
        }
        task.resume()
    }

    private static func normalizedHTTPURL(_ value: String) -> URL? {
        var raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("greasyfork.org/") { raw = "https://" + raw }
        guard var components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.host?.isEmpty == false else { return nil }

        if components.host?.hasSuffix("greasyfork.org") == true,
           components.path.contains("/scripts/"),
           !components.path.hasSuffix(".user.js") {
            components.path += ".user.js"
        }
        return components.url
    }

    private static func userScriptLink(inHTML html: String, baseURL: URL) -> URL? {
        let pattern = #"href\s*=\s*["']([^"']+\.user\.js(?:\?[^"']*)?)["']"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        guard let match = regex.firstMatch(in: html, options: [], range: range),
              let linkRange = Range(match.range(at: 1), in: html) else { return nil }
        let link = String(html[linkRange])
        return URL(string: link, relativeTo: baseURL)?.absoluteURL
    }
}

private enum ScriptStoreError: LocalizedError {
    case invalidURL
    case invalidEncoding
    case notUserScript
    case tooLarge
    case httpStatus(Int)
    case metadataOnlyWithoutDownload
    case emptyDownloadedScript

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return scriptLocalized("script.error.invalidURL", fallback: "无效的下载地址")
        case .invalidEncoding:
            return scriptLocalized("script.error.encoding", fallback: "脚本编码无法识别")
        case .notUserScript:
            return scriptLocalized("script.error.notUserScript", fallback: "下载内容不是用户脚本")
        case .tooLarge:
            return scriptLocalized("script.error.tooLarge", fallback: "下载内容超过大小限制")
        case .httpStatus(let code):
            return scriptLocalizedFormat("script.error.http", fallback: "HTTP \(code)", code)
        case .metadataOnlyWithoutDownload:
            return scriptLocalized("script.error.metadataOnly", fallback: "更新地址仅含元数据，但未提供 @downloadURL")
        case .emptyDownloadedScript:
            return scriptLocalized("script.error.empty", fallback: "更新内容没有脚本主体，已阻止覆盖")
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?

    init(target: WKScriptMessageHandler) {
        self.target = target
        super.init()
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
