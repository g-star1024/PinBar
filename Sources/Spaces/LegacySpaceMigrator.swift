import Foundation
import CryptoKit

enum LegacyMigrationError: Error, Equatable, LocalizedError {
    case destinationAlreadyExists(URL)
    case conflictingLegacySources(String)
    case unsafeSymbolicLink(URL)
    case sourceChangedSinceBackup(String)
    case backupVerificationFailed(String)
    case invalidDefaultsSnapshot

    var errorDescription: String? {
        switch self {
        case .destinationAlreadyExists(let url):
            return "Migration refused to overwrite existing default-space data: \(url.path)"
        case .conflictingLegacySources(let path):
            return "Multiple legacy files map to the same default-space asset: \(path)"
        case .unsafeSymbolicLink(let url):
            return "Symbolic links are not supported during migration: \(url.path)"
        case .sourceChangedSinceBackup(let path):
            return "Legacy data changed after the safety backup; create a new backup: \(path)"
        case .backupVerificationFailed(let path):
            return "Migration backup verification failed: \(path)"
        case .invalidDefaultsSnapshot:
            return "The supplied UserDefaults dictionary is not a valid property list."
        }
    }
}

struct LegacyMigrationOptions: Equatable {
    /// 是否把旧资产复制到 default 的新 `Assets/` 布局。default 的实际根目录不变，
    /// 旧文件也不会被移动或删除，因此主流程在切换到新布局前仍可直接读取原位置。
    var copiesAssetsIntoDefaultLayout: Bool
    /// 额外需要纳入安全备份的旧根目录相对路径，例如 `HomeBackground.png`。
    /// 不允许绝对路径、`..`；当前不支持符号链接。
    var additionalBackupPaths: [String]

    init(copiesAssetsIntoDefaultLayout: Bool = false,
         additionalBackupPaths: [String] = []) {
        self.copiesAssetsIntoDefaultLayout = copiesAssetsIntoDefaultLayout
        self.additionalBackupPaths = additionalBackupPaths
    }
}

struct LegacyMigrationResult: Equatable {
    let space: PinBarSpace
    let backupDirectoryURL: URL
    let copiedFileCount: Int
    let reusedExistingMarker: Bool
    let reusedVerifiedBackup: Bool
}

/// 旧版全局数据到固定 default 空间的非破坏迁移器。
///
/// 真实旧路径（已核对当前 Sources）：
/// - `PinBar/scripts.json`：ScriptStore 的脚本元数据/源码；
/// - `PinBar/scripts/`：ScriptManager 直接扫描的 `.js` / `.css`；
/// - `PinBar/script-assets/<script-id>/`、`PinBar/gm-storage/`：脚本资源与 GM 数据；
/// - `PinBar/Skills/`：用户技能及 `skills.json`；
/// - `PinBar/AI/config.json`：AIConfigStore 的真实配置文件（不是 `ai_config.json`）；
/// - `PinBar/Agent/mcp.json`：MCPConfigStore 的真实配置文件；
/// - `PinBar/AI/conversations/`：ConversationStore 的真实会话目录；
/// - 为兼容任务描述/历史版本，也识别根目录 `ai_config.json`、`mcp.json`、
///   `AI/mcp.json` 和根目录 `conversations/`。
///
/// 书签、站点覆盖、标签会话和其他偏好仍由调用方以 UserDefaults dictionary 提供。
/// 本类不读取或修改 `UserDefaults.standard`，只把快照存入备份及
/// `Data/Preferences/LegacyUserDefaults.plist`。主流程负责把该 dictionary 导入
/// `com.pinbar.app`（default 兼容 suite）或新的 space suite。
///
/// 安全顺序：登记/确认 default → 序列化并校验 defaults → 创建并校验备份 →
/// 预检目标冲突 → 幂等复制 → 原子写 migrated marker。任何失败都不会写 marker；
/// 所有源文件保持原位，已存在且不同的 default 目标不会被覆盖。
final class LegacySpaceMigrator {
    struct Marker: Codable, Equatable {
        static let currentVersion = 1
        var schemaVersion: Int
        var spaceID: SpaceID
        var migratedAt: Date
        var defaultsSHA256: String
        var backupManifestSHA256: String
        var copiedFileCount: Int
    }

    private struct BackupFileEntry: Codable, Equatable {
        var sourcePath: String
        var byteCount: Int64
        var sha256: String
    }

    private struct BackupManifest: Codable, Equatable {
        var schemaVersion: Int
        var createdAt: Date
        var defaultsSHA256: String
        var files: [BackupFileEntry]
    }

    private struct SourceFile {
        let sourcePath: String
        let url: URL
        let byteCount: Int64
        let sha256: String
    }

    private struct PlannedCopy {
        let entry: BackupFileEntry
        /// 相对于 default 根目录的目标路径。
        let destinationRelativePath: String
    }

    let legacyRootURL: URL
    let registry: SpaceRegistry
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(registry: SpaceRegistry,
         legacyRootURL: URL? = nil,
         fileManager: FileManager = .default) throws {
        self.registry = registry
        self.fileManager = fileManager
        self.legacyRootURL = (legacyRootURL ?? registry.pinBarRootURL).standardizedFileURL
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        SpaceDateCoding.configure(encoder)
        self.encoder = encoder
        let decoder = JSONDecoder()
        SpaceDateCoding.configure(decoder)
        self.decoder = decoder
    }

    /// - Parameter backupDirectoryURL: 调用方指定的本地备份**目录**。成功后包含
    ///   `backup-manifest.json`、`defaults/UserDefaults.plist` 和 `files/<旧相对路径>`。
    ///   已存在且完整匹配的备份可在重试时复用；非本迁移器目录不会被覆盖。
    func migrateIfNeeded(defaultsSnapshot: [String: Any],
                         backupDirectoryURL: URL,
                         options: LegacyMigrationOptions = .init()) throws -> LegacyMigrationResult {
        let space = registry.defaultSpace
        let markerURL = SpacePaths.migrationMarkerURL(pinBarRootURL: registry.pinBarRootURL)
        if let marker = try existingMarker(at: markerURL) {
            guard marker.schemaVersion == Marker.currentVersion,
                  marker.spaceID == SpaceID.defaultSpaceID else {
                throw SpaceError.unsupportedLegacyMarkerVersion(marker.schemaVersion)
            }
            return LegacyMigrationResult(space: space,
                                         backupDirectoryURL: backupDirectoryURL,
                                         copiedFileCount: marker.copiedFileCount,
                                         reusedExistingMarker: true,
                                         reusedVerifiedBackup: false)
        }

        // registry init 已保证 default 存在；这里只确保布局，不切换 currentSpace。
        try registry.ensureDirectoryLayout(for: space)

        guard PropertyListSerialization.isValidPropertyList(defaultsSnapshot) else {
            throw LegacyMigrationError.invalidDefaultsSnapshot
        }
        let defaultsData = try PropertyListSerialization.data(
            fromPropertyList: defaultsSnapshot, format: .binary, options: 0)
        let defaultsHash = Self.sha256(defaultsData)

        let sourceFiles = try collectSourceFiles(options: options)
        let backup = try prepareBackup(at: backupDirectoryURL,
                                       defaultsData: defaultsData,
                                       defaultsHash: defaultsHash,
                                       sourceFiles: sourceFiles)

        let plannedCopies: [PlannedCopy]
        if options.copiesAssetsIntoDefaultLayout {
            plannedCopies = try planCopies(sourceFiles: sourceFiles)
        } else {
            plannedCopies = []
        }
        let copiedCount = try copyIntoDefault(plannedCopies: plannedCopies,
                                              backupDirectoryURL: backupDirectoryURL)

        let manifestData = try Data(contentsOf: backupDirectoryURL
            .appendingPathComponent("backup-manifest.json"))
        let marker = Marker(schemaVersion: Marker.currentVersion,
                            spaceID: space.id,
                            migratedAt: Date(),
                            defaultsSHA256: defaultsHash,
                            backupManifestSHA256: Self.sha256(manifestData),
                            copiedFileCount: copiedCount)
        let markerData = try encoder.encode(marker)
        try SpaceAtomicFileWriter.write(markerData, to: markerURL, fileManager: fileManager)

        return LegacyMigrationResult(space: space,
                                     backupDirectoryURL: backupDirectoryURL,
                                     copiedFileCount: copiedCount,
                                     reusedExistingMarker: false,
                                     reusedVerifiedBackup: backup)
    }

    // MARK: - Marker

    private func existingMarker(at url: URL) throws -> Marker? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        do {
            return try decoder.decode(Marker.self, from: data)
        } catch {
            throw SpaceError.registryCorrupted
        }
    }

    // MARK: - Source discovery

    private func defaultBackupPaths() -> [String] {
        [
            "scripts.json",
            "scripts",
            "script-assets",
            "gm-storage",
            "Skills",
            "AI",
            "Agent/mcp.json",
            "ai_config.json",
            "mcp.json",
            "conversations",
            "adblock-enhancements.json",
            "downloads.json"
        ]
    }

    private func collectSourceFiles(options: LegacyMigrationOptions) throws -> [SourceFile] {
        var paths = defaultBackupPaths()
        paths.append(contentsOf: options.additionalBackupPaths)
        var seenPaths = Set<String>()
        var files: [SourceFile] = []

        for rawPath in paths {
            let relativePath = try SpacePaths.standardizedRelativePath(rawPath)
            guard !seenPaths.contains(relativePath) else { continue }
            seenPaths.insert(relativePath)
            let sourceURL = legacyRootURL.appendingPathComponent(relativePath)
            guard fileManager.fileExists(atPath: sourceURL.path) else { continue }
            try collect(at: sourceURL, relativePath: relativePath, into: &files)
        }

        // 例如递归备份 `AI` 与显式 `AI/mcp.json` 会遇到同一文件；按相对路径去重。
        var unique: [String: SourceFile] = [:]
        for file in files {
            if let previous = unique[file.sourcePath], previous.sha256 != file.sha256 {
                throw LegacyMigrationError.backupVerificationFailed(file.sourcePath)
            }
            unique[file.sourcePath] = file
        }
        return unique.values.sorted { $0.sourcePath < $1.sourcePath }
    }

    private func collect(at url: URL, relativePath: String, into files: inout [SourceFile]) throws {
        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        if attributes[.type] as? FileAttributeType == .typeSymbolicLink {
            throw LegacyMigrationError.unsafeSymbolicLink(url)
        }
        if attributes[.type] as? FileAttributeType == .typeRegular {
            let data = try Data(contentsOf: url)
            files.append(SourceFile(sourcePath: relativePath,
                                    url: url,
                                    byteCount: Int64(data.count),
                                    sha256: Self.sha256(data)))
            return
        }
        guard attributes[.type] as? FileAttributeType == .typeDirectory else { return }
        let children = try fileManager.contentsOfDirectory(at: url,
                                                           includingPropertiesForKeys: [.isSymbolicLinkKey],
                                                           options: [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for child in children {
            try collect(at: child,
                        relativePath: relativePath + "/" + child.lastPathComponent,
                        into: &files)
        }
    }

    // MARK: - Backup

    private func prepareBackup(at destination: URL,
                               defaultsData: Data,
                               defaultsHash: String,
                               sourceFiles: [SourceFile]) throws -> Bool {
        if fileManager.fileExists(atPath: destination.path) {
            let reused = try verifyReusableBackup(at: destination,
                                                  defaultsHash: defaultsHash,
                                                  sourceFiles: sourceFiles)
            return reused
        }

        let parent = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(
            ".pinbar-backup-\(UUID().uuidString).tmp", isDirectory: true)
        do {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staging.path)
            let filesRoot = staging.appendingPathComponent("files", isDirectory: true)
            let defaultsRoot = staging.appendingPathComponent("defaults", isDirectory: true)
            try fileManager.createDirectory(at: filesRoot, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: defaultsRoot, withIntermediateDirectories: true)
            let defaultsURL = defaultsRoot.appendingPathComponent("UserDefaults.plist")
            try defaultsData.write(to: defaultsURL, options: .atomic)
            try? fileManager.setAttributes([.posixPermissions: 0o600],
                                           ofItemAtPath: defaultsURL.path)

            var entries: [BackupFileEntry] = []
            for source in sourceFiles {
                let entry = BackupFileEntry(sourcePath: source.sourcePath,
                                            byteCount: source.byteCount,
                                            sha256: source.sha256)
                let output = filesRoot.appendingPathComponent(source.sourcePath)
                try fileManager.createDirectory(at: output.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
                try fileManager.copyItem(at: source.url, to: output)
                try? fileManager.setAttributes([.posixPermissions: 0o600],
                                                ofItemAtPath: output.path)
                let copiedData = try Data(contentsOf: output)
                guard copiedData.count == source.byteCount,
                      Self.sha256(copiedData) == source.sha256 else {
                    throw LegacyMigrationError.backupVerificationFailed(source.sourcePath)
                }
                entries.append(entry)
            }

            let manifest = BackupManifest(schemaVersion: 1,
                                          createdAt: Date(),
                                          defaultsSHA256: defaultsHash,
                                          files: entries)
            let manifestData = try encoder.encode(manifest)
            try SpaceAtomicFileWriter.write(
                manifestData,
                to: staging.appendingPathComponent("backup-manifest.json"),
                fileManager: fileManager)
            try fileManager.moveItem(at: staging, to: destination)
            return false
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
    }

    private func verifyReusableBackup(at destination: URL,
                                      defaultsHash: String,
                                      sourceFiles: [SourceFile]) throws -> Bool {
        let manifestURL = destination.appendingPathComponent("backup-manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? decoder.decode(BackupManifest.self, from: data),
              manifest.schemaVersion == 1,
              manifest.defaultsSHA256 == defaultsHash else {
            throw SpaceError.invalidBackupManifest
        }
        let expected = Dictionary(uniqueKeysWithValues: sourceFiles.map {
            ($0.sourcePath, $0.sha256)
        })
        let recorded = Dictionary(uniqueKeysWithValues: manifest.files.map {
            ($0.sourcePath, $0.sha256)
        })
        guard expected == recorded else {
            for (path, hash) in expected where recorded[path] != hash {
                throw LegacyMigrationError.sourceChangedSinceBackup(path)
            }
            for path in recorded.keys where expected[path] == nil {
                throw LegacyMigrationError.sourceChangedSinceBackup(path)
            }
            throw SpaceError.invalidBackupManifest
        }
        for entry in manifest.files {
            let url = destination.appendingPathComponent("files/\(entry.sourcePath)")
            let data = try Data(contentsOf: url)
            guard data.count == entry.byteCount,
                  Self.sha256(data) == entry.sha256 else {
                throw LegacyMigrationError.backupVerificationFailed(entry.sourcePath)
            }
        }
        let defaultsURL = destination.appendingPathComponent("defaults/UserDefaults.plist")
        let defaultsData = try Data(contentsOf: defaultsURL)
        guard Self.sha256(defaultsData) == defaultsHash else {
            throw LegacyMigrationError.backupVerificationFailed("defaults/UserDefaults.plist")
        }
        return true
    }

    // MARK: - Copy into default layout

    private func planCopies(sourceFiles: [SourceFile]) throws -> [PlannedCopy] {
        var grouped: [String: [PlannedCopy]] = [:]
        for source in sourceFiles {
            guard let mapped = destinationRelativePath(for: source.sourcePath) else { continue }
            grouped[mapped, default: []].append(
                PlannedCopy(entry: BackupFileEntry(sourcePath: source.sourcePath,
                                                   byteCount: source.byteCount,
                                                   sha256: source.sha256),
                            destinationRelativePath: mapped))
        }

        var selected: [PlannedCopy] = []
        for (destination, candidates) in grouped {
            let highestPriority = candidates.map { sourcePriority($0.entry.sourcePath) }.min() ?? 0
            let preferred = candidates.filter {
                sourcePriority($0.entry.sourcePath) == highestPriority
            }
            let hashes = Set(preferred.map(\.entry.sha256))
            guard hashes.count <= 1, let winner = preferred.first else {
                throw LegacyMigrationError.conflictingLegacySources(destination)
            }
            selected.append(winner)
        }
        return selected.sorted { $0.destinationRelativePath < $1.destinationRelativePath }
    }

    private func sourcePriority(_ path: String) -> Int {
        if path == "Agent/mcp.json" { return 0 }
        if path == "AI/config.json" || path.hasPrefix("AI/conversations/") { return 0 }
        if path == "AI/mcp.json" { return 1 }
        if path == "mcp.json" || path == "ai_config.json" || path.hasPrefix("conversations/") { return 2 }
        return 0
    }

    private func destinationRelativePath(for sourcePath: String) -> String? {
        if sourcePath == "scripts.json" {
            return "Assets/Scripts/scripts.json"
        }
        if sourcePath.hasPrefix("scripts/") {
            return "Assets/Scripts/" + String(sourcePath.dropFirst("scripts/".count))
        }
        if sourcePath.hasPrefix("script-assets/") || sourcePath.hasPrefix("gm-storage/") {
            return "Assets/Scripts/" + sourcePath
        }
        if sourcePath.hasPrefix("Skills/") {
            return "Assets/" + sourcePath
        }
        if sourcePath == "AI/config.json" || sourcePath == "ai_config.json" {
            return "Assets/AI/config.json"
        }
        if sourcePath == "Agent/mcp.json" || sourcePath == "AI/mcp.json" || sourcePath == "mcp.json" {
            return "Assets/MCP/mcp.json"
        }
        if sourcePath.hasPrefix("AI/conversations/") {
            return "Assets/Conversations/" + String(sourcePath.dropFirst("AI/conversations/".count))
        }
        if sourcePath.hasPrefix("conversations/") {
            return "Assets/Conversations/" + String(sourcePath.dropFirst("conversations/".count))
        }
        if sourcePath.hasPrefix("AI/") {
            return "Assets/AI/" + String(sourcePath.dropFirst("AI/".count))
        }
        return nil
    }

    private func copyIntoDefault(plannedCopies: [PlannedCopy],
                                 backupDirectoryURL: URL) throws -> Int {
        let defaultRoot = registry.pinBarRootURL
        let defaultsDestination = defaultRoot
            .appendingPathComponent("Data/Preferences/LegacyUserDefaults.plist")
        let defaultsBackup = backupDirectoryURL
            .appendingPathComponent("defaults/UserDefaults.plist")

        // 先检查所有目标和父路径，尽量在写入前暴露冲突；已有相同文件视为上次可重试进度。
        var allDestinations = plannedCopies.map(\.destinationRelativePath)
        allDestinations.append("Data/Preferences/LegacyUserDefaults.plist")
        for relative in allDestinations {
            let destination = defaultRoot.appendingPathComponent(relative)
            if fileManager.fileExists(atPath: destination.path) {
                if let expected = expectedHash(for: relative,
                                               plannedCopies: plannedCopies,
                                               defaultsBackup: defaultsBackup),
                   let data = try? Data(contentsOf: destination),
                   Self.sha256(data) == expected {
                    continue
                }
                throw LegacyMigrationError.destinationAlreadyExists(destination)
            }
            try ensureNoExistingFileBlockingParent(of: destination, root: defaultRoot)
        }

        var copied = 0
        for plan in plannedCopies {
            let destination = defaultRoot.appendingPathComponent(plan.destinationRelativePath)
            if fileManager.fileExists(atPath: destination.path) {
                let existing = try Data(contentsOf: destination)
                guard Self.sha256(existing) == plan.entry.sha256 else {
                    throw LegacyMigrationError.destinationAlreadyExists(destination)
                }
                continue
            }
            let source = backupDirectoryURL.appendingPathComponent("files/\(plan.entry.sourcePath)")
            try copyVerifiedFile(from: source,
                                 to: destination,
                                 expectedHash: plan.entry.sha256)
            copied += 1
        }

        if !fileManager.fileExists(atPath: defaultsDestination.path) {
            let expected = try Self.sha256(Data(contentsOf: defaultsBackup))
            try copyVerifiedFile(from: defaultsBackup,
                                 to: defaultsDestination,
                                 expectedHash: expected)
            copied += 1
        }
        return copied
    }

    /// 先复制到目标目录的临时文件并校验，再 rename；失败不会留下半截正式目标。
    private func copyVerifiedFile(from source: URL,
                                  to destination: URL,
                                  expectedHash: String) throws {
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(),
                                        withIntermediateDirectories: true)
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(
            ".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try fileManager.copyItem(at: source, to: temporary)
            let data = try Data(contentsOf: temporary)
            guard Self.sha256(data) == expectedHash else {
                throw LegacyMigrationError.backupVerificationFailed(destination.lastPathComponent)
            }
            try? fileManager.setAttributes([.posixPermissions: 0o600],
                                           ofItemAtPath: temporary.path)
            if fileManager.fileExists(atPath: destination.path) {
                let existing = try Data(contentsOf: destination)
                guard Self.sha256(existing) == expectedHash else {
                    throw LegacyMigrationError.destinationAlreadyExists(destination)
                }
                try fileManager.removeItem(at: temporary)
            } else {
                try fileManager.moveItem(at: temporary, to: destination)
            }
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
    }

    private func expectedHash(for relativePath: String,
                              plannedCopies: [PlannedCopy],
                              defaultsBackup: URL) -> String? {
        if relativePath == "Data/Preferences/LegacyUserDefaults.plist" {
            return try? Self.sha256(Data(contentsOf: defaultsBackup))
        }
        return plannedCopies.first { $0.destinationRelativePath == relativePath }?.entry.sha256
    }

    private func ensureNoExistingFileBlockingParent(of destination: URL, root: URL) throws {
        var parent = destination.deletingLastPathComponent()
        let rootPath = root.standardizedFileURL.path
        while parent.path.hasPrefix(rootPath), parent.path != rootPath {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: parent.path, isDirectory: &isDirectory),
               !isDirectory.boolValue {
                throw LegacyMigrationError.destinationAlreadyExists(parent)
            }
            parent = parent.deletingLastPathComponent()
        }
    }

    // MARK: - Hash

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private extension PropertyListSerialization {
    static func isValidPropertyList(_ value: [String: Any]) -> Bool {
        PropertyListSerialization.propertyList(value, isValidFor: .binary)
    }
}
