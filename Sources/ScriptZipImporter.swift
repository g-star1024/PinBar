import Foundation

enum ScriptZipConflictMode: Int, CaseIterable {
    case skip
    case replace
    case duplicate
}

final class ScriptZipEntry {
    let sourcePath: String
    var script: UserScript
    var selected = true
    var conflictID: UUID?

    init(sourcePath: String, script: UserScript) {
        self.sourcePath = sourcePath
        self.script = script
    }

    var displayName: String {
        script.name.isEmpty ? sourcePath : script.name
    }

    var versionText: String {
        script.version?.nonEmpty ?? "—"
    }

    var matchText: String {
        let patterns = script.matchPatterns + script.includePatterns
        return patterns.isEmpty
            ? scriptLocalized("script.zip.allSites", fallback: "所有站点（空规则）")
            : patterns.joined(separator: "\n")
    }

    var permissionText: String {
        var parts: [String] = []
        if !script.connect.isEmpty {
            parts.append("@connect \(script.connect.joined(separator: ", "))")
        }
        if !script.require.isEmpty {
            parts.append("@require ×\(script.require.count)")
        }
        if !script.resource.isEmpty {
            parts.append("@resource ×\(script.resource.count)")
        }
        let grants = script.grant.filter { !$0.isEmpty && $0 != "none" }
        if !grants.isEmpty {
            parts.append("@grant \(grants.joined(separator: ", "))")
        }
        if script.noframes { parts.append("@noframes") }
        return parts.isEmpty
            ? scriptLocalized("script.zip.noPermissions", fallback: "无额外权限声明")
            : parts.joined(separator: "\n")
    }

    func refreshConflict() {
        conflictID = ScriptZipImporter.conflictingScript(for: script)?.id
    }
}

enum ScriptZipImportError: LocalizedError {
    case invalidArchive
    case unsafePath(String)
    case symlink(String)
    case tooManyEntries
    case archiveTooLarge
    case fileTooLarge(String)
    case totalTooLarge
    case extractionFailed(String)
    case noScripts

    var errorDescription: String? {
        switch self {
        case .invalidArchive:
            return scriptLocalized("script.zip.invalid", fallback: "无法读取 ZIP 中央目录，文件可能已损坏")
        case .unsafePath(let path):
            return scriptLocalizedFormat("script.zip.unsafePath", fallback: "拒绝不安全的 ZIP 路径：%@", path)
        case .symlink(let path):
            return scriptLocalizedFormat("script.zip.symlink", fallback: "ZIP 中包含符号链接，已拒绝：%@", path)
        case .tooManyEntries:
            return scriptLocalizedFormat("script.zip.entryLimit", fallback: "ZIP 条目超过 %d 个", ScriptZipImporter.maxEntries)
        case .archiveTooLarge:
            return scriptLocalized("script.zip.archiveLimit", fallback: "ZIP 文件超过 50 MB 限制")
        case .fileTooLarge(let path):
            return scriptLocalizedFormat("script.zip.fileLimit", fallback: "单文件超过 5 MB 限制：%@", path)
        case .totalTooLarge:
            return scriptLocalized("script.zip.totalLimit", fallback: "解压总大小超过 50 MB 限制")
        case .extractionFailed(let detail):
            return scriptLocalizedFormat("script.zip.extractFailed", fallback: "ZIP 解压失败：%@", detail)
        case .noScripts:
            return scriptLocalized("script.zip.noScripts", fallback: "未找到可导入的 .user.js 或 manifest 脚本源码")
        }
    }
}

/// 只读取常见脚本备份中的源码和元数据，不恢复 GM 存储、订阅或管理器设置。
enum ScriptZipImporter {
    static let maxEntries = 1000
    static let maxFileBytes = 5 * 1024 * 1024
    static let maxTotalBytes = 50 * 1024 * 1024
    static let maxArchiveBytes = 50 * 1024 * 1024
    private static let entryCountRegex = try! NSRegularExpression(
        pattern: #"number of entries:\s*([0-9]+)"#)

    private struct ListedEntry {
        let path: String
        let size: Int
        let isDirectory: Bool
    }

    private struct ExtractedFile {
        let relativePath: String
        let url: URL
        let size: Int
    }

    static func scan(archiveURL: URL) throws -> [ScriptZipEntry] {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: archiveURL.path),
              let size = attributes[.size] as? NSNumber else {
            throw ScriptZipImportError.invalidArchive
        }
        if size.uint64Value > UInt64(maxArchiveBytes) {
            throw ScriptZipImportError.archiveTooLarge
        }

        let listed = try listEntries(archiveURL: archiveURL)
        guard !listed.isEmpty else { throw ScriptZipImportError.invalidArchive }
        guard listed.count <= maxEntries else { throw ScriptZipImportError.tooManyEntries }

        var total = 0
        for entry in listed {
            try validatePath(entry.path)
            guard entry.size >= 0 else { throw ScriptZipImportError.invalidArchive }
            if !entry.isDirectory, entry.size > maxFileBytes {
                throw ScriptZipImportError.fileTooLarge(entry.path)
            }
            guard total <= maxTotalBytes - entry.size else {
                throw ScriptZipImportError.totalTooLarge
            }
            total += entry.size
        }

        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pinbar-script-zip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory,
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-qq", "-o", archiveURL.path, "-d", temporaryDirectory.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            throw ScriptZipImportError.extractionFailed(error.localizedDescription)
        }
        let outputData = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let detail = String(data: outputData, encoding: .utf8) ?? ""
            throw ScriptZipImportError.extractionFailed(detail)
        }

        let files = try extractFiles(in: temporaryDirectory)
        let userScripts = files.filter { $0.relativePath.lowercased().hasSuffix(".user.js") }
        var entries: [ScriptZipEntry] = []
        var importedPaths = Set<String>()

        for file in userScripts {
            let source = try readSource(file)
            let fallbackName = fallbackFileName(file.relativePath)
            let parsed = ScriptMetadataParser.parse(source)
            var script = UserScript(name: fallbackName, js: parsed.body, enabled: false)
            script.apply(parsed, baseURL: nil, fallbackName: fallbackName)
            let entry = ScriptZipEntry(sourcePath: file.relativePath, script: script)
            entry.refreshConflict()
            entries.append(entry)
            importedPaths.insert(file.relativePath)
        }

        for manifest in files where manifest.relativePath.lowercased().hasSuffix("/manifest.json")
            || manifest.relativePath.lowercased() == "manifest.json" {
            guard manifest.size <= 1024 * 1024,
                  let data = try? Data(contentsOf: manifest.url),
                  let json = try? JSONSerialization.jsonObject(with: data) else { continue }
            let manifestEntries = try manifestScriptEntries(
                json: json,
                manifestPath: manifest.relativePath,
                files: files,
                importedPaths: &importedPaths)
            entries.append(contentsOf: manifestEntries)
        }

        guard !entries.isEmpty else { throw ScriptZipImportError.noScripts }
        return entries
    }

    static func conflictingScript(for script: UserScript) -> UserScript? {
        let existing = ScriptStore.shared.scripts
        let identifiers = [script.sourceURL, script.downloadURL, script.updateURL]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if let match = existing.first(where: { existingScript in
            identifiers.contains(where: { candidate in
                candidate == existingScript.sourceURL
                    || candidate == existingScript.downloadURL
                    || candidate == existingScript.updateURL
            })
        }) {
            return match
        }
        return existing.first {
            $0.name.caseInsensitiveCompare(script.name) == .orderedSame
        }
    }

    // MARK: - Central directory and path validation

    private static func listEntries(archiveURL: URL) throws -> [ListedEntry] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
        process.arguments = ["-l", archiveURL.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            throw ScriptZipImportError.invalidArchive
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let output = String(data: data, encoding: .utf8) else {
            throw ScriptZipImportError.invalidArchive
        }

        let outputRange = NSRange(output.startIndex..., in: output)
        guard let countMatch = entryCountRegex.firstMatch(in: output, range: outputRange),
              let countRange = Range(countMatch.range(at: 1), in: output),
              let expectedCount = Int(output[countRange]),
              expectedCount > 0 else {
            throw ScriptZipImportError.invalidArchive
        }
        guard expectedCount <= maxEntries else {
            throw ScriptZipImportError.tooManyEntries
        }

        var result: [ListedEntry] = []
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .newlines)
            let parts = line.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: true)
            guard parts.count >= 10,
                  let size = Int(parts[3]) else { continue }
            let mode = parts[0]
            let path = String(parts[9])
            guard !path.isEmpty, !path.hasPrefix("Archive:"), !path.hasPrefix("Zip file") else {
                continue
            }
            if mode.hasPrefix("l") { throw ScriptZipImportError.symlink(path) }
            if !mode.hasPrefix("-"), !mode.hasPrefix("?"), !mode.hasPrefix("d") {
                throw ScriptZipImportError.unsafePath(path)
            }
            let isDirectory = mode.hasPrefix("d") || path.hasSuffix("/")
            result.append(ListedEntry(path: path, size: size, isDirectory: isDirectory))
        }
        guard result.count == expectedCount else {
            throw ScriptZipImportError.invalidArchive
        }
        return result
    }

    private static func validatePath(_ path: String) throws {
        if path.contains("\\") || path.hasPrefix("/") || path.contains("\0") {
            throw ScriptZipImportError.unsafePath(path)
        }
        if path.range(of: #"^[A-Za-z]:[\\/]"#, options: .regularExpression) != nil {
            throw ScriptZipImportError.unsafePath(path)
        }
        let normalized = path.hasSuffix("/") ? String(path.dropLast()) : path
        let components = normalized.components(separatedBy: "/")
        if components.contains("..") {
            throw ScriptZipImportError.unsafePath(path)
        }
    }

    private static func extractFiles(in directory: URL) throws -> [ExtractedFile] {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey
        ]
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: []) else {
            throw ScriptZipImportError.extractionFailed("NSFileManager enumerator failed")
        }

        var files: [ExtractedFile] = []
        var total = 0
        var entryCount = 0
        for case let url as URL in enumerator {
            entryCount += 1
            guard entryCount <= maxEntries else { throw ScriptZipImportError.tooManyEntries }
            guard let values = try? url.resourceValues(forKeys: keys) else {
                throw ScriptZipImportError.extractionFailed("无法读取解压条目的文件属性")
            }
            if values.isSymbolicLink == true {
                throw ScriptZipImportError.symlink(url.lastPathComponent)
            }
            if values.isDirectory == true { continue }
            guard values.isRegularFile == true else {
                throw ScriptZipImportError.unsafePath(url.lastPathComponent)
            }

            let relativePath = try relativePath(for: url, base: directory)
            let size = values.fileSize ?? 0
            guard size >= 0, size <= maxFileBytes else {
                throw ScriptZipImportError.fileTooLarge(relativePath)
            }
            guard total <= maxTotalBytes - size else {
                throw ScriptZipImportError.totalTooLarge
            }
            total += size
            files.append(ExtractedFile(relativePath: relativePath, url: url, size: size))
        }
        return files
    }

    private static func relativePath(for url: URL, base: URL) throws -> String {
        let basePath = base.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(basePath + "/") else {
            throw ScriptZipImportError.unsafePath(path)
        }
        let relativePath = String(path.dropFirst(basePath.count + 1))
        try validatePath(relativePath)
        return relativePath
    }

    private static func readSource(_ file: ExtractedFile) throws -> String {
        let data = try Data(contentsOf: file.url)
        if let source = String(data: data, encoding: .utf8) { return source }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static func fallbackFileName(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        if name.lowercased().hasSuffix(".user.js") {
            return String(name.dropLast(".user.js".count))
        }
        return (name as NSString).deletingPathExtension
    }

    // MARK: - Manifest heuristics

    private static func manifestScriptEntries(json: Any,
                                              manifestPath: String,
                                              files: [ExtractedFile],
                                              importedPaths: inout Set<String>) throws -> [ScriptZipEntry] {
        let dictionaries = scriptDictionaries(in: json)
        var entries: [ScriptZipEntry] = []
        let manifestDirectory = (manifestPath as NSString).deletingLastPathComponent
        let pathMap = Dictionary(files.map { ($0.relativePath, $0) }, uniquingKeysWith: { first, _ in first })

        for dictionary in dictionaries {
            var fields = dictionary
            if let meta = dictionary["meta"] as? [String: Any] {
                fields = fields.merging(meta) { current, _ in current }
            }
            if let metadata = dictionary["metadata"] as? [String: Any] {
                fields = fields.merging(metadata) { current, _ in current }
            }
            let name = stringValue(fields, keys: ["name", "title"])
            let inlineSource = stringValue(fields, keys: ["code", "sourceCode", "scriptSource", "content", "js"])
            let reference = stringValue(fields, keys: ["file", "filename", "filePath", "path", "scriptFile", "sourceFile"])
                ?? inlineSource.flatMap { $0.hasSuffix(".js") && !$0.contains("\n") ? $0 : nil }

            var source: String?
            var sourcePath = manifestPath
            var resolvedPath: String?

            if let inlineSource, looksLikeScriptSource(inlineSource) {
                source = inlineSource
                sourcePath = manifestPath
            } else if let reference {
                resolvedPath = resolveReference(reference,
                                                manifestDirectory: manifestDirectory,
                                                pathMap: pathMap)
                if let resolvedPath, !importedPaths.contains(resolvedPath),
                   let file = pathMap[resolvedPath] {
                    source = try readSource(file)
                    sourcePath = resolvedPath
                    importedPaths.insert(resolvedPath)
                }
            }

            guard let source else { continue }
            let parsed = ScriptMetadataParser.parse(source)
            let fallback = name?.nonEmpty ?? resolvedPath.map(fallbackFileName)
                ?? scriptLocalized("script.zip.manifestScript", fallback: "Manifest 脚本")
            var script = UserScript(name: fallback, js: parsed.body, enabled: false)
            script.apply(parsed, baseURL: nil, fallbackName: fallback)
            applyManifestFields(fields, to: &script)
            if let name, !name.isEmpty { script.name = name }

            if entries.contains(where: { $0.script.name == script.name && $0.script.js == script.js }) {
                continue
            }
            let entry = ScriptZipEntry(sourcePath: sourcePath, script: script)
            entry.refreshConflict()
            entries.append(entry)
        }
        return entries
    }

    private static func scriptDictionaries(in json: Any) -> [[String: Any]] {
        if let dictionary = json as? [String: Any] {
            var result: [[String: Any]] = []
            let name = stringValue(dictionary, keys: ["name", "title"])
            let hasSource = stringValue(dictionary, keys: ["code", "sourceCode", "scriptSource", "content", "js"]) != nil
            let hasReference = stringValue(dictionary, keys: ["file", "filename", "filePath", "path", "scriptFile", "sourceFile"]) != nil
            if name != nil && (hasSource || hasReference || dictionary["matches"] != nil || dictionary["match"] != nil) {
                result.append(dictionary)
            }
            for value in dictionary.values {
                result.append(contentsOf: scriptDictionaries(in: value))
            }
            return result
        }
        if let array = json as? [Any] {
            return array.flatMap { scriptDictionaries(in: $0) }
        }
        return []
    }

    private static func looksLikeScriptSource(_ source: String) -> Bool {
        source.contains("==UserScript==") || source.contains("\n") || source.count > 120
    }

    private static func resolveReference(_ reference: String,
                                         manifestDirectory: String,
                                         pathMap: [String: ExtractedFile]) -> String? {
        guard !reference.contains("\\"),
              !reference.hasPrefix("/"),
              !reference.contains("\0"),
              !reference.components(separatedBy: "/").contains("..") else { return nil }
        var candidates = [reference]
        if !manifestDirectory.isEmpty {
            candidates.append((manifestDirectory as NSString).appendingPathComponent(reference))
        }
        let normalized = candidates.map { path in
            (path as NSString).standardizingPath.replacingOccurrences(of: "./", with: "")
        }
        for candidate in normalized {
            if pathMap[candidate] != nil { return candidate }
        }
        let fileName = (reference as NSString).lastPathComponent
        return pathMap.keys.first { ($0 as NSString).lastPathComponent == fileName }
    }

    private static func applyManifestFields(_ fields: [String: Any], to script: inout UserScript) {
        if let version = stringValue(fields, keys: ["version"]) { script.version = version }
        if let description = stringValue(fields, keys: ["description", "desc"]) {
            script.description = description
        }
        if let updateURL = stringValue(fields, keys: ["updateURL", "updateUrl", "update_url"]) {
            script.updateURL = updateURL
        }
        if let downloadURL = stringValue(fields, keys: ["downloadURL", "downloadUrl", "download_url"]) {
            script.downloadURL = downloadURL
        }
        if let matches = stringArray(fields, keys: ["matches", "match"]) {
            script.matchPatterns = matches
        }
        if let includes = stringArray(fields, keys: ["includes", "include"]) {
            script.includePatterns = includes
        }
        if let excludes = stringArray(fields, keys: ["excludes", "exclude"]) {
            script.excludePatterns = excludes
        }
        if let excludeMatches = stringArray(fields, keys: ["excludeMatches", "exclude-match", "exclude_match"]) {
            script.excludeMatchPatterns = excludeMatches
        }
        if let connect = stringArray(fields, keys: ["connect"]) { script.connect = connect }
        if let grant = stringArray(fields, keys: ["grant", "grants"]) { script.grant = grant }
        if let require = stringArray(fields, keys: ["require", "requires"]) { script.require = require }
        if let noframes = boolValue(fields, keys: ["noframes", "noFrames"]) { script.noframes = noframes }
        if let runAt = stringValue(fields, keys: ["runAt", "run-at", "run_at"]) {
            script.runAtStart = runAt.lowercased() == "document-start"
        }
        if let resources = fields["resources"] as? [[String: Any]] {
            script.resource = resources.compactMap { resource in
                guard let name = stringValue(resource, keys: ["name"]),
                      let url = stringValue(resource, keys: ["url", "source"]) else { return nil }
                return ScriptResource(name: name, url: url)
            }
        }
    }

    private static func stringValue(_ dictionary: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = dictionary[key] as? String { return value }
            if let value = dictionary[key] as? NSNumber { return value.stringValue }
        }
        return nil
    }

    private static func stringArray(_ dictionary: [String: Any], keys: [String]) -> [String]? {
        for key in keys {
            if let value = dictionary[key] as? [String] { return value }
            if let value = dictionary[key] as? [Any] {
                return value.compactMap { $0 as? String }
            }
            if let value = dictionary[key] as? String {
                return value.components(separatedBy: .newlines)
                    .flatMap { $0.components(separatedBy: ",") }
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            }
        }
        return nil
    }

    private static func boolValue(_ dictionary: [String: Any], keys: [String]) -> Bool? {
        for key in keys {
            if let value = dictionary[key] as? Bool { return value }
            if let value = dictionary[key] as? NSNumber { return value.boolValue }
        }
        return nil
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
