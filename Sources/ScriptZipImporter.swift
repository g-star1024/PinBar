import Foundation
import zlib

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
            return scriptLocalized("script.zip.archiveLimit", fallback: "ZIP 文件超过 100 MB 限制")
        case .fileTooLarge(let path):
            return scriptLocalizedFormat("script.zip.fileLimit", fallback: "单文件超过 50 MB 限制：%@", path)
        case .totalTooLarge:
            return scriptLocalized("script.zip.totalLimit", fallback: "解压总大小超过 200 MB 限制")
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
    static let maxFileBytes = 50 * 1024 * 1024
    static let maxTotalBytes = 200 * 1024 * 1024
    static let maxArchiveBytes = 100 * 1024 * 1024

    private struct ListedEntry {
        /// 中央目录中的序号，也用作无意义的安全临时文件名。
        let index: Int
        let path: String
        let size: UInt64
        let compressedSize: UInt64
        let localHeaderOffset: UInt64
        let crc32: UInt32
        let method: UInt16
        let flags: UInt16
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

        let userScriptEntries = listed.filter { entry in
            !entry.isDirectory && entry.path.lowercased().hasSuffix(".user.js")
        }
        let manifestEntries = listed.filter { entry in
            !entry.isDirectory && isManifestPath(entry.path)
        }
        guard !userScriptEntries.isEmpty || !manifestEntries.isEmpty else {
            throw ScriptZipImportError.noScripts
        }

        for entry in listed {
            try validatePath(entry.path)
        }
        var total = 0
        try validateExtractionSizes(userScriptEntries + manifestEntries, total: &total)

        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pinbar-script-zip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory,
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        // 只解压脚本和 manifest。@require 缓存等无关条目即使文件名超长也不会落盘。
        let initialEntries = userScriptEntries + manifestEntries
        var files = try extractEntries(archiveURL: archiveURL,
                                       entries: initialEntries,
                                       to: temporaryDirectory)

        var scheduledPaths = Set(files.map { normalizedArchivePath($0.relativePath) })
        var referenceEntries: [ListedEntry] = []
        for manifest in files where isManifestPath(manifest.relativePath) {
            guard let json = manifestJSON(from: manifest) else { continue }
            let references = manifestReferenceEntries(json: json,
                                                      manifestPath: manifest.relativePath,
                                                      listed: listed)
            for entry in references {
                let normalizedPath = normalizedArchivePath(entry.path)
                guard !scheduledPaths.contains(normalizedPath) else { continue }
                scheduledPaths.insert(normalizedPath)
                referenceEntries.append(entry)
            }
        }
        if !referenceEntries.isEmpty {
            try validateExtractionSizes(referenceEntries, total: &total)
            files.append(contentsOf: try extractEntries(archiveURL: archiveURL,
                                                        entries: referenceEntries,
                                                        to: temporaryDirectory))
        }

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

        for manifest in files where isManifestPath(manifest.relativePath) {
            guard let json = manifestJSON(from: manifest) else { continue }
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

    private static func isManifestPath(_ path: String) -> Bool {
        let lowercased = path.lowercased()
        return lowercased.hasSuffix("/manifest.json") || lowercased == "manifest.json"
    }

    private static func validateExtractionSizes(_ entries: [ListedEntry], total: inout Int) throws {
        for entry in entries where !entry.isDirectory {
            guard entry.size <= UInt64(maxFileBytes) else {
                throw ScriptZipImportError.fileTooLarge(entry.path)
            }
            guard entry.size <= UInt64(maxTotalBytes - total) else {
                throw ScriptZipImportError.totalTooLarge
            }
            total += Int(entry.size)
        }
    }

    private static func extractEntries(archiveURL: URL,
                                       entries: [ListedEntry],
                                       to directory: URL) throws -> [ExtractedFile] {
        guard !entries.isEmpty else { return [] }
        guard let archiveData = try? Data(contentsOf: archiveURL, options: .mappedIfSafe) else {
            throw ScriptZipImportError.invalidArchive
        }

        var files: [ExtractedFile] = []
        files.reserveCapacity(entries.count)
        for entry in entries where !entry.isDirectory {
            let data = try decompress(entry: entry, in: archiveData)
            guard data.count <= maxFileBytes else {
                throw ScriptZipImportError.fileTooLarge(entry.path)
            }

            // 不使用归档中的文件名落盘：不同 ZIP 会用 UTF-8、GBK、CP437 或
            // Unicode path extra field，部分 @require 缓存名还会超过 APFS 上限。
            let destination = directory.appendingPathComponent("entry-\(entry.index).dat")
            do {
                try data.write(to: destination, options: .atomic)
            } catch {
                throw ScriptZipImportError.extractionFailed(error.localizedDescription)
            }
            files.append(ExtractedFile(relativePath: entry.path,
                                       url: destination,
                                       size: data.count))
        }
        return files
    }

    private static func decompress(entry: ListedEntry, in data: Data) throws -> Data {
        guard entry.flags & 0x0001 == 0 else {
            throw ScriptZipImportError.extractionFailed("encrypted entries are not supported")
        }
        guard entry.method == 0 || entry.method == 8 else {
            throw ScriptZipImportError.extractionFailed("unsupported compression method \(entry.method)")
        }
        guard let expectedSize = Int(exactly: entry.size),
              let compressedSize = Int(exactly: entry.compressedSize),
              let localOffset = Int(exactly: entry.localHeaderOffset),
              canRead(localOffset, 30, in: data),
              readUInt32(at: localOffset, in: data) == 0x04034B50 else {
            throw ScriptZipImportError.invalidArchive
        }

        let nameLength = Int(readUInt16(at: localOffset + 26, in: data))
        let extraLength = Int(readUInt16(at: localOffset + 28, in: data))
        let dataOffset = localOffset + 30 + nameLength + extraLength
        guard canRead(dataOffset, compressedSize, in: data) else {
            throw ScriptZipImportError.invalidArchive
        }
        var compressed = data.subdata(in: dataOffset..<dataOffset + compressedSize)
        let output: Data
        switch entry.method {
        case 0:
            output = compressed
        case 8:
            output = try inflateRawDeflate(compressed, expectedSize: expectedSize)
        default:
            throw ScriptZipImportError.extractionFailed("unsupported compression method")
        }

        guard output.count == expectedSize else {
            throw ScriptZipImportError.extractionFailed("size mismatch: \(entry.path)")
        }
        let actualCRC = output.withUnsafeBytes { bytes -> UInt32 in
            guard let base = bytes.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            return UInt32(truncatingIfNeeded: crc32(0, base, uInt(output.count)))
        }
        guard actualCRC == entry.crc32 else {
            throw ScriptZipImportError.extractionFailed("CRC mismatch: \(entry.path)")
        }
        return output
    }

    private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        if expectedSize == 0 { return Data() }
        var compressed = compressed
        let compressedCount = compressed.count
        var stream = z_stream()
        let initResult = inflateInit2_(&stream, -MAX_WBITS, zlibVersion(),
                                       Int32(MemoryLayout<z_stream>.size))
        guard initResult == Z_OK else {
            throw ScriptZipImportError.extractionFailed("inflateInit failed: \(initResult)")
        }
        defer { inflateEnd(&stream) }

        var output = [UInt8](repeating: 0, count: expectedSize)
        let status = compressed.withUnsafeMutableBytes { inputBytes -> Int32 in
            stream.next_in = inputBytes.bindMemory(to: Bytef.self).baseAddress
            stream.avail_in = uInt(compressedCount)
            return output.withUnsafeMutableBytes { outputBytes -> Int32 in
                stream.next_out = outputBytes.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(expectedSize)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END,
              stream.total_in == uLong(compressedCount),
              stream.total_out == uLong(expectedSize) else {
            throw ScriptZipImportError.extractionFailed("invalid deflate stream")
        }
        return Data(output)
    }

    // MARK: - Central directory and path validation

    private static func listEntries(archiveURL: URL) throws -> [ListedEntry] {
        guard let data = try? Data(contentsOf: archiveURL, options: .mappedIfSafe),
              let eocdOffset = endOfCentralDirectoryOffset(in: data) else {
            throw ScriptZipImportError.invalidArchive
        }

        let count16 = readUInt16(at: eocdOffset + 10, in: data)
        let directoryOffset32 = readUInt32(at: eocdOffset + 16, in: data)
        var expectedCount = Int(count16)
        var directoryOffset = Int(directoryOffset32)

        if count16 == 0xFFFF || directoryOffset32 == 0xFFFFFFFF {
            guard eocdOffset >= 20 else { throw ScriptZipImportError.invalidArchive }
            let locatorOffset = eocdOffset - 20
            guard readUInt32(at: locatorOffset, in: data) == 0x07064B50 else {
                throw ScriptZipImportError.invalidArchive
            }
            let zip64Offset64 = readUInt64(at: locatorOffset + 8, in: data)
            guard let zip64Offset = Int(exactly: zip64Offset64),
                  canRead(zip64Offset, 56, in: data),
                  readUInt32(at: zip64Offset, in: data) == 0x06064B50,
                  let count = Int(exactly: readUInt64(at: zip64Offset + 32, in: data)),
                  let offset = Int(exactly: readUInt64(at: zip64Offset + 48, in: data)) else {
                throw ScriptZipImportError.invalidArchive
            }
            expectedCount = count
            directoryOffset = offset
        }

        guard expectedCount > 0 else { throw ScriptZipImportError.invalidArchive }
        guard expectedCount <= maxEntries else { throw ScriptZipImportError.tooManyEntries }

        var result: [ListedEntry] = []
        result.reserveCapacity(expectedCount)
        var offset = directoryOffset

        for entryIndex in 0..<expectedCount {
            guard canRead(offset, 46, in: data),
                  readUInt32(at: offset, in: data) == 0x02014B50 else {
                throw ScriptZipImportError.invalidArchive
            }
            let madeBy = readUInt16(at: offset + 4, in: data)
            let flags = readUInt16(at: offset + 8, in: data)
            let method = readUInt16(at: offset + 10, in: data)
            let crc32 = readUInt32(at: offset + 16, in: data)
            let compressedSize32 = readUInt32(at: offset + 20, in: data)
            let uncompressedSize32 = readUInt32(at: offset + 24, in: data)
            let nameLength = Int(readUInt16(at: offset + 28, in: data))
            let extraLength = Int(readUInt16(at: offset + 30, in: data))
            let commentLength = Int(readUInt16(at: offset + 32, in: data))
            let localHeaderOffset32 = readUInt32(at: offset + 42, in: data)
            let externalAttributes = readUInt32(at: offset + 38, in: data)
            let nameOffset = offset + 46
            let extraOffset = nameOffset + nameLength
            let commentOffset = extraOffset + extraLength
            let nextOffset = commentOffset + commentLength
            guard canRead(nameOffset, nameLength + extraLength + commentLength, in: data) else {
                throw ScriptZipImportError.invalidArchive
            }

            let nameData = data.subdata(in: nameOffset..<extraOffset)
            let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
            guard let path = String(data: nameData, encoding: .utf8)
                    ?? String(data: nameData, encoding: gb18030)
                    ?? String(data: nameData, encoding: .isoLatin1),
                  !path.isEmpty else {
                throw ScriptZipImportError.invalidArchive
            }

            var size = UInt64(uncompressedSize32)
            var compressedSize = UInt64(compressedSize32)
            var localHeaderOffset = UInt64(localHeaderOffset32)
            if uncompressedSize32 == 0xFFFFFFFF
                || compressedSize32 == 0xFFFFFFFF
                || localHeaderOffset32 == 0xFFFFFFFF {
                guard let values = zip64Values(
                    in: data, extraOffset: extraOffset, extraLength: extraLength) else {
                    throw ScriptZipImportError.invalidArchive
                }
                var valueIndex = 0
                if uncompressedSize32 == 0xFFFFFFFF {
                    guard valueIndex < values.count else { throw ScriptZipImportError.invalidArchive }
                    size = values[valueIndex]
                    valueIndex += 1
                }
                if compressedSize32 == 0xFFFFFFFF {
                    guard valueIndex < values.count else { throw ScriptZipImportError.invalidArchive }
                    compressedSize = values[valueIndex]
                    valueIndex += 1
                }
                if localHeaderOffset32 == 0xFFFFFFFF {
                    guard valueIndex < values.count else { throw ScriptZipImportError.invalidArchive }
                    localHeaderOffset = values[valueIndex]
                }
            }

            let unixMode = madeBy >> 8 == 3 ? externalAttributes >> 16 : 0
            let fileType = unixMode & 0o170000
            if fileType == 0o120000 { throw ScriptZipImportError.symlink(path) }
            if fileType != 0, fileType != 0o100000, fileType != 0o040000 {
                throw ScriptZipImportError.unsafePath(path)
            }
            let isDirectory = fileType == 0o040000
                || path.hasSuffix("/")
                || externalAttributes & 0x10 != 0
            result.append(ListedEntry(index: entryIndex,
                                      path: path,
                                      size: size,
                                      compressedSize: compressedSize,
                                      localHeaderOffset: localHeaderOffset,
                                      crc32: crc32,
                                      method: method,
                                      flags: flags,
                                      isDirectory: isDirectory))
            offset = nextOffset
        }

        guard result.count == expectedCount else { throw ScriptZipImportError.invalidArchive }
        return result
    }

    private static func endOfCentralDirectoryOffset(in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        let earliestOffset = max(0, data.count - 22 - 65_535)
        var offset = data.count - 22
        while offset >= earliestOffset {
            if readUInt32(at: offset, in: data) == 0x06054B50 {
                let commentLength = Int(readUInt16(at: offset + 20, in: data))
                if offset + 22 + commentLength == data.count { return offset }
            }
            offset -= 1
        }
        return nil
    }

    private static func zip64Values(in data: Data,
                                     extraOffset: Int,
                                     extraLength: Int) -> [UInt64]? {
        let endOffset = extraOffset + extraLength
        var offset = extraOffset
        while offset < endOffset {
            guard canRead(offset, 4, in: data), offset + 4 <= endOffset else { return nil }
            let headerID = readUInt16(at: offset, in: data)
            let length = Int(readUInt16(at: offset + 2, in: data))
            let valueOffset = offset + 4
            guard valueOffset >= 0, valueOffset + length <= endOffset else { return nil }
            if headerID == 0x0001 {
                guard length % 8 == 0 else { return nil }
                return stride(from: 0, to: length, by: 8).map {
                    readUInt64(at: valueOffset + $0, in: data)
                }
            }
            offset = valueOffset + length
        }
        return nil
    }

    private static func canRead(_ offset: Int, _ length: Int, in data: Data) -> Bool {
        offset >= 0 && length >= 0 && offset <= data.count && length <= data.count - offset
    }

    private static func readUInt16(at offset: Int, in data: Data) -> UInt16 {
        UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
    }

    private static func readUInt32(at offset: Int, in data: Data) -> UInt32 {
        UInt32(data[offset])
            | UInt32(data[offset + 1]) << 8
            | UInt32(data[offset + 2]) << 16
            | UInt32(data[offset + 3]) << 24
    }

    private static func readUInt64(at offset: Int, in data: Data) -> UInt64 {
        UInt64(readUInt32(at: offset, in: data))
            | UInt64(readUInt32(at: offset + 4, in: data)) << 32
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

    private static let manifestSourceKeys = ["code", "sourceCode", "scriptSource", "content", "js"]
    private static let manifestReferenceKeys = ["file", "filename", "filePath", "path", "scriptFile", "sourceFile"]

    private static func manifestJSON(from file: ExtractedFile) -> Any? {
        guard file.size <= 1024 * 1024,
              let data = try? Data(contentsOf: file.url),
              let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return json
    }

    private static func manifestFields(_ dictionary: [String: Any]) -> [String: Any] {
        var fields = dictionary
        if let meta = dictionary["meta"] as? [String: Any] {
            fields = fields.merging(meta) { current, _ in current }
        }
        if let metadata = dictionary["metadata"] as? [String: Any] {
            fields = fields.merging(metadata) { current, _ in current }
        }
        return fields
    }

    private static func manifestReferences(in fields: [String: Any]) -> [String] {
        var result = stringArray(fields, keys: manifestReferenceKeys) ?? []
        if let jsFiles = fields["js"] as? [Any] {
            result.append(contentsOf: jsFiles.compactMap { $0 as? String })
        } else if let jsFile = fields["js"] as? String,
                  !jsFile.contains("\n"), jsFile.lowercased().hasSuffix(".js") {
            result.append(jsFile)
        }
        if result.isEmpty,
           let inlineSource = stringValue(fields, keys: manifestSourceKeys),
           inlineSource.lowercased().hasSuffix(".js"), !inlineSource.contains("\n") {
            result.append(inlineSource)
        }
        var seen = Set<String>()
        return result.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private static func manifestReferenceEntries(json: Any,
                                                 manifestPath: String,
                                                 listed: [ListedEntry]) -> [ListedEntry] {
        let manifestDirectory = (manifestPath as NSString).deletingLastPathComponent
        var result: [ListedEntry] = []
        for dictionary in scriptDictionaries(in: json) {
            let fields = manifestFields(dictionary)
            let inlineSource = stringValue(fields, keys: manifestSourceKeys)
            // 完整 inline source 直接随 manifest 读取，只有短到像文件名的 .js 才是引用。
            if let inlineSource, looksLikeScriptSource(inlineSource) { continue }
            for reference in manifestReferences(in: fields) {
                guard let entry = resolveListedReference(reference,
                                                         manifestDirectory: manifestDirectory,
                                                         listed: listed) else { continue }
                result.append(entry)
            }
        }
        return result
    }

    private static func manifestScriptEntries(json: Any,
                                              manifestPath: String,
                                              files: [ExtractedFile],
                                              importedPaths: inout Set<String>) throws -> [ScriptZipEntry] {
        let dictionaries = scriptDictionaries(in: json)
        var entries: [ScriptZipEntry] = []
        let manifestDirectory = (manifestPath as NSString).deletingLastPathComponent
        let pathMap = Dictionary(files.map { ($0.relativePath, $0) }, uniquingKeysWith: { first, _ in first })

        for dictionary in dictionaries {
            let fields = manifestFields(dictionary)
            let name = stringValue(fields, keys: ["name", "title"])
            let inlineSource = stringValue(fields, keys: manifestSourceKeys)
            let references = manifestReferences(in: fields)

            var source: String?
            var sourcePath = manifestPath
            var resolvedPath: String?

            if let inlineSource, looksLikeScriptSource(inlineSource) {
                source = inlineSource
                sourcePath = manifestPath
            } else {
                var sources: [String] = []
                for reference in references {
                    guard let resolved = resolveReference(reference,
                                                          manifestDirectory: manifestDirectory,
                                                          pathMap: pathMap),
                          !importedPaths.contains(resolved),
                          let file = pathMap[resolved] else { continue }
                    sources.append(try readSource(file))
                    if resolvedPath == nil {
                        resolvedPath = resolved
                        sourcePath = resolved
                    }
                    importedPaths.insert(resolved)
                }
                if !sources.isEmpty { source = sources.joined(separator: "\n") }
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
            let hasSource = stringValue(dictionary, keys: manifestSourceKeys) != nil
            let hasReference = !manifestReferences(in: dictionary).isEmpty
            let hasMatches = dictionary["matches"] != nil || dictionary["match"] != nil
            if name != nil && (hasSource || hasReference || hasMatches) {
                result.append(dictionary)
            } else if name == nil && hasReference && hasMatches {
                // Chrome content_scripts 条目通常没有 name，js 是按顺序执行的文件数组。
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
        guard let candidates = referenceCandidates(reference, manifestDirectory: manifestDirectory) else {
            return nil
        }
        for candidate in candidates {
            if pathMap[candidate] != nil { return candidate }
        }
        let fileName = (reference as NSString).lastPathComponent
        return pathMap.keys.first { ($0 as NSString).lastPathComponent == fileName }
    }

    private static func resolveListedReference(_ reference: String,
                                               manifestDirectory: String,
                                               listed: [ListedEntry]) -> ListedEntry? {
        guard let candidates = referenceCandidates(reference, manifestDirectory: manifestDirectory) else {
            return nil
        }
        let files = listed.filter { !$0.isDirectory }
        for candidate in candidates {
            if let match = files.first(where: { normalizedArchivePath($0.path) == candidate }) {
                return match
            }
        }
        let fileName = (reference as NSString).lastPathComponent
        return files.first { ($0.path as NSString).lastPathComponent == fileName }
    }

    private static func referenceCandidates(_ reference: String,
                                            manifestDirectory: String) -> [String]? {
        guard !reference.contains("\\"),
              !reference.hasPrefix("/"),
              !reference.contains("\0"),
              !reference.components(separatedBy: "/").contains("..") else { return nil }
        var candidates = [reference]
        if !manifestDirectory.isEmpty {
            candidates.append((manifestDirectory as NSString).appendingPathComponent(reference))
        }
        return candidates.map(normalizedArchivePath)
    }

    private static func normalizedArchivePath(_ path: String) -> String {
        (path as NSString).standardizingPath.replacingOccurrences(of: "./", with: "")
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
            let normalized = runAt.lowercased().replacingOccurrences(of: "_", with: "-")
            script.runAtStart = normalized == "document-start"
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
