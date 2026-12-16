import Foundation
import Darwin

/// 本地加密快照、恢复事务与 WebDAV 版本传输。
///
/// 安全边界：
/// - 只收集明确列出的配置文件，不递归整个空间目录；
/// - 备份密码只作为方法参数存在，不写入 defaults / sidecar / Keychain；
/// - WebDAV 密码使用独立 service 的 Keychain account，不复用 MCP server secret；
/// - 恢复先解密、校验并写入 staging，再替换目标；覆盖当前空间前强制创建安全快照。
final class BackupVault {
    static let format = "PinBarLocalBackup"
    static let payloadVersion = 1
    static let manifestVersion = 1
    static let restartRequiredKey = "pinbar.backup.restartRequired"
    static let restartSpaceIDKey = "pinbar.backup.restartSpaceID"
    static let restartSnapshotIDKey = "pinbar.backup.restartSnapshotID"

    private static let webdavSettingsKey = "pinbar.backup.webdav.settings.v1"
    private static let deviceIDKey = "pinbar.backup.deviceID.v1"
    private static let cloudBaseRevisionKey = "pinbar.backup.webdav.baseRevision.v1"
    private static let localRevisionKey = "pinbar.backup.localRevision.v1"
    private static let localStatusKey = "pinbar.backup.status.local.v1"
    private static let cloudStatusKey = "pinbar.backup.status.cloud.v1"
    private static let localScheduleKey = "pinbar.backup.localSchedule.v1"
    private static let keychainService = "com.pinbar.app.backup"
    private static let archiveID = "full-v1"
    private static let coreAsset = "core.json"
    private static let restorableDirectories: Set<String> = [
        "Skills", "Workspaces", "AI/conversations", "script-assets"
    ]


    /// 与 BackupManager.preferenceKeyWhitelist 保持一致；恢复外部备份时也必须重新过滤，
    /// 不能信任备份包里的 preferences plist。
    private static let preferenceWhitelist: Set<String> = [
        "pinbar.homeURL", "pinbar.pinned", "pinbar.userAgent", "pinbar.restoreLastSession",
        "pinbar.webOpacity", "pinbar.zoomLevel", "pinbar.adBlockEnabled",
        "pinbar.locationOverride", "pinbar.location.siteOverrides.v1", "pinbar.location.default.v1",
        "pinbar.panelWidth", "pinbar.panelHeight",
        "pinbar.hoverToOpen", "pinbar.darkMode", "pinbar.autoClearCache",
        "pinbar.clearCacheOnQuit", "pinbar.periodicCacheCleanupDays", "pinbar.autoDestroy",
        "pinbar.hideURLBar", "pinbar.permissionCamera", "pinbar.permissionMic",
        "pinbar.quickSearchEngine", "pinbar.openNewTabInPanel", "pinbar.openNewTabInBrowser",
        "pinbar.openBookmarksInNewTab", "pinbar.iconRounded", "pinbar.allowInspector",
        "pinbar.devicePreset", "pinbar.themeID", "pinbar.homeBackgroundMode",
        "pinbar.homeBackgroundColor", "pinbar.homeBackgroundImagePath",
        "pinbar.homeBackgroundOpacity", "pinbar.homeBackgroundBlur",
        "pinbar.homeWallpaperID", "pinbar.privacyProtection", "pinbar.antiTracking",
        "pinbar.mobileOptimize", "pinbar.proxyEnabled", "pinbar.proxyType",
        "pinbar.proxyHost", "pinbar.proxyPort", "pinbar.proxyUser",
        "pinbar.aiFloatingButton", "pinbar.aiFloatingPosition.x",
        "pinbar.aiFloatingPosition.y", "pinbar.scriptToolbarButton",
        "pinbar.shortcut.global.v1", "pinbar.shortcut.sites.v1",
        ExternalAppPolicy.storageKeyForBackup,
        "pinbar.websitePermissionRules.v1",
        "pinbar.gm.allowedConnectHosts.v1"
    ]

    enum SnapshotKind: String, Codable {
        case manual
        case scheduled
        case preRestore
    }

    struct Manifest: Codable, Equatable {
        var manifestVersion: Int
        var id: String
        var spaceID: String
        var createdAt: Date
        var appVersion: String?
        var revision: UInt64
        var archiveFile: String
        var byteCount: Int64
        var sha256: String
        var plaintextSHA256: String
        var categories: [String]
        var kind: SnapshotKind
    }

    struct Snapshot {
        let manifest: Manifest
        let directoryURL: URL

        var id: String { manifest.id }
        var createdAt: Date { manifest.createdAt }
        var revision: UInt64 { manifest.revision }
        var categories: [String] { manifest.categories }
        var archiveURL: URL { directoryURL.appendingPathComponent(manifest.archiveFile) }
        var manifestURL: URL {
            directoryURL.appendingPathComponent("\(manifest.archiveFile).json")
        }
    }

    struct VerificationResult {
        let archiveBytes: Int64
        let plaintextBytes: Int
        let assetCount: Int
    }

    private struct OpenedArchive {
        let envelope: Envelope
        let plaintextSHA256: String
    }

    struct RestorePreview {
        let snapshot: Snapshot
        let categories: [String]
        let assetCount: Int
        let warnings: [String]
        let canOverwriteCurrentSpace: Bool
    }

    struct RestoreItemResult {
        enum Outcome: String { case restored, skipped }
        let item: String
        let outcome: Outcome
    }

    struct RestoreResult {
        let snapshot: Snapshot
        let safetySnapshot: Snapshot?
        let warnings: [String]
        let items: [RestoreItemResult]
        let restartRequired: Bool

        var restoredCount: Int { items.filter { $0.outcome == .restored }.count }
        var skippedCount: Int { items.filter { $0.outcome == .skipped }.count }
    }

    enum Schedule: String, Codable, CaseIterable {
        case off
        case daily
        case weekly

        var interval: TimeInterval? {
            switch self {
            case .off: return nil
            case .daily: return 24 * 60 * 60
            case .weekly: return 7 * 24 * 60 * 60
            }
        }

        func nextScheduledDate(after now: Date, succeeded: Bool) -> Date? {
            guard let interval else { return nil }
            return now.addingTimeInterval(succeeded ? interval : 15 * 60)
        }
    }

    struct WebDAVConfiguration: Codable, Equatable {
        var baseURL: String
        var directory: String
        var username: String
        var schedule: Schedule
        var retentionCount: Int

        init(baseURL: String = "",
             directory: String = "PinBar/Backups",
             username: String = "",
             schedule: Schedule = .off,
             retentionCount: Int = 7) {
            self.baseURL = baseURL
            self.directory = directory
            self.username = username
            self.schedule = schedule
            self.retentionCount = max(1, retentionCount)
        }
    }

    struct WebDAVRemoteSnapshot: Identifiable {
        let path: String
        let fileName: String
        let revision: UInt64?
        let size: Int64?
        let lastModified: Date?
        let manifest: Manifest?
        let cloudManifest: PBCloudArchiveManifest?

        init(path: String, fileName: String, revision: UInt64?, size: Int64?,
             lastModified: Date?, manifest: Manifest?,
             cloudManifest: PBCloudArchiveManifest? = nil) {
            self.path = path
            self.fileName = fileName
            self.revision = revision
            self.size = size
            self.lastModified = lastModified
            self.manifest = manifest
            self.cloudManifest = cloudManifest
        }

        var id: String { path }
    }

    enum ConflictResolution {
        case keepBoth
        case downloadRemote
        case overwriteLocal
    }

    enum UploadResult {
        case uploaded(PBCloudArchiveManifest)
        case skippedIdentical(PBCloudArchiveManifest)
        case keptBoth(PBCloudArchiveManifest)
        case downloadedRemote(Snapshot)
    }

    struct OperationStatus: Codable, Equatable {
        var lastSuccessAt: Date?
        var lastFailureAt: Date?
        var lastFailureMessage: String?
        var lastAttemptAt: Date?
        var nextScheduledAt: Date?
    }

    enum VaultError: Error, LocalizedError {
        case invalidPassword
        case invalidManifest(String)
        case archiveMissing
        case checksumMismatch
        case unsupportedPayload(Int)
        case invalidPayload(String)
        case unsafePath(String)
        case spaceMismatch(expected: String, actual: String)
        case overwriteRequiresSameSpace
        case restoreFailed(String)
        case noSnapshots
        case invalidRetention
        case invalidWebDAVConfiguration(String)
        case remoteManifestInvalid
        case uploadConflict(PBCloudUploadDecision, PBCloudArchiveManifest?)
        case remoteArchiveMissing
        case assetTooLarge
        case readOnlyRemoteSpace
        case remoteRevisionRequired
        case remoteManifestChanged
        case operationLockFailed(String)

        var errorDescription: String? {
            switch self {
            case .invalidPassword:
                return "备份密码不能为空。"
            case .invalidManifest(let reason):
                return "备份清单无效：\(reason)"
            case .archiveMissing:
                return "加密备份文件不存在。"
            case .checksumMismatch:
                return "备份字节数或 SHA-256 与清单不一致，文件可能已损坏或被修改。"
            case .unsupportedPayload(let version):
                return "不支持的本地备份版本 \(version)。"
            case .invalidPayload(let reason):
                return "备份内容无效：\(reason)"
            case .unsafePath(let path):
                return "备份包含不安全的路径：\(path)"
            case .spaceMismatch(let expected, let actual):
                return "备份属于空间 \(actual)，当前空间为 \(expected)。请合并为新空间，不能覆盖当前空间。"
            case .overwriteRequiresSameSpace, .readOnlyRemoteSpace:
                return "当前正在只读浏览其他空间；请切回原空间后再删除远端版本。"
            case .remoteRevisionRequired:
                return "无法取得远端清单的 ETag/版本凭证。为避免覆盖其他设备的更新，本次上传已中止；请重新读取远端状态后再试。"
            case .remoteManifestChanged:
                return "删除前检测到其他设备已更新云端清单；本次未删除任何备份，请刷新后重试。"
            case .restoreFailed(let reason):
                return "恢复已中止并尝试回滚：\(reason)"
            case .noSnapshots:
                return "请先选择一个本地快照。"
            case .invalidRetention:
                return "保留份数必须大于零。"
            case .invalidWebDAVConfiguration(let reason):
                return "WebDAV 配置无效：\(reason)"
            case .remoteManifestInvalid:
                return "远端备份清单无法解析。"
            case .uploadConflict:
                return "远端存在不同版本或分叉，需要选择保留两者、下载远端或仍上传本地。"
            case .remoteArchiveMissing:
                return "远端清单指向的加密档案不存在。"
            case .assetTooLarge:
                return "用户技能或工作区超过 200 MB 的备份上限。"
            case .operationLockFailed(let reason):
                return "无法串行执行本地备份操作：\(reason)"
            }
        }
    }

    private struct Envelope: Codable {
        var format: String
        var version: Int
        var id: String
        var spaceID: String
        var createdAt: Date
        var revision: UInt64
        var appVersion: String?
        var categories: [String]
        var directories: [String]
        var assets: [String: Data]
    }

    let dataDirectory: URL
    let backupsDirectory: URL
    let spaceID: String
    /// 仅用于只读浏览其他空间的远端版本；上传始终使用 spaceID。
    var remoteSpaceIDOverride: String?
    let archiveID: String
    let iterations: Int
    private let allowsInsecureKDF: Bool

    private let defaults: UserDefaults
    private let globalDefaults: UserDefaults
    private let fileManager: FileManager
    private let coreExporter: (() throws -> Data)?
    private let coreImporter: ((Data, Bool) -> Bool)?
    private let webDAVClientFactory: (() throws -> PBWebDAVClient)?
    private let keychain: MCPSecretStoring
    private let registryRootURL: URL
    private let operationLock: BackupVaultFileLock
    private let maxDirectoryAssetBytes: Int64 = 200 * 1024 * 1024
    static let backupDidRollbackNotification = Notification.Name("pinbarBackupDidRollback")

    init(dataDirectory: URL? = nil,
         defaults: UserDefaults? = nil,
         globalDefaults: UserDefaults? = nil,
         spaceID: String? = nil,
         registryRootURL: URL? = nil,
         iterations: Int? = nil,
         archiveID: String = BackupVault.archiveID,
         keychain: MCPSecretStoring? = nil,
         coreExporter: (() throws -> Data)? = nil,
         coreImporter: ((Data, Bool) -> Bool)? = nil,
         webDAVClientFactory: (() throws -> PBWebDAVClient)? = nil,
         fileManager: FileManager = .default) {
        let directory = (dataDirectory ?? SpaceContext.dataDirectory).standardizedFileURL
        self.dataDirectory = directory
        self.backupsDirectory = directory.appendingPathComponent("Backups", isDirectory: true)
        self.defaults = defaults ?? SpaceContext.defaults
        self.globalDefaults = globalDefaults ?? .standard
        self.spaceID = spaceID ?? SpaceContext.spaceID
        self.iterations = iterations ?? PBBackupCrypto.productionIterations
        self.allowsInsecureKDF = iterations.map { $0 < PBBackupCrypto.productionIterations } ?? false
        self.archiveID = archiveID
        self.keychain = keychain ?? MCPKeychainStore(service: Self.keychainService)
        self.coreExporter = coreExporter
        self.coreImporter = coreImporter
        self.webDAVClientFactory = webDAVClientFactory
        self.fileManager = fileManager
        self.operationLock = BackupVaultFileLock(
            lockURL: directory.appendingPathComponent("Backups/.operation.lock"),
            fileManager: fileManager
        )

        if let registryRootURL {
            self.registryRootURL = registryRootURL.standardizedFileURL
        } else if directory.lastPathComponent.lowercased() == self.spaceID.lowercased(),
                  directory.deletingLastPathComponent().lastPathComponent == "Spaces" {
            self.registryRootURL = directory
                .deletingLastPathComponent()
                .deletingLastPathComponent()
        } else {
            self.registryRootURL = directory
        }
    }

    // MARK: - Local creation / listing / verification

    @discardableResult
    func createSnapshot(password: String,
                        kind: SnapshotKind = .manual,
                        coreDataOverride: Data? = nil) throws -> Snapshot {
        try withOperationLock {
            try createSnapshotLocked(password: password,
                                     kind: kind,
                                     coreDataOverride: coreDataOverride)
        }
    }

    private func createSnapshotLocked(password: String,
                                      kind: SnapshotKind,
                                      coreDataOverride: Data?) throws -> Snapshot {
        guard !password.isEmpty else { throw VaultError.invalidPassword }
        try fileManager.createDirectory(
            at: backupsDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let id = UUID().uuidString.lowercased()
        let createdAt = Date()
        let revision = nextLocalRevision()
        let payload = try collectPayload(
            id: id,
            createdAt: createdAt,
            revision: revision,
            coreDataOverride: coreDataOverride
        )
        let encrypted = try encrypt(payload, password: password)
        let archiveFile = "\(id).pbc"
        let archiveURL = backupsDirectory.appendingPathComponent(archiveFile)
        let manifest = Manifest(
            manifestVersion: Self.manifestVersion,
            id: id,
            spaceID: spaceID,
            createdAt: createdAt,
            appVersion: Self.appVersion,
            revision: revision,
            archiveFile: archiveFile,
            byteCount: Int64(encrypted.count),
            sha256: PBCloudArchiveHashing.sha256Hex(encrypted),
            plaintextSHA256: PBCloudArchiveHashing.sha256Hex(payload),
            categories: Self.allCategories,
            kind: kind
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let manifestData = try encoder.encode(manifest)
        try SpaceAtomicFileWriter.write(encrypted, to: archiveURL, fileManager: fileManager)
        do {
            try SpaceAtomicFileWriter.write(
                manifestData,
                to: archiveURL.appendingPathExtension("json"),
                fileManager: fileManager
            )
        } catch {
            try? fileManager.removeItem(at: archiveURL)
            throw error
        }
        defaults.set(revision + 1, forKey: Self.localRevisionKey)
        defaults.synchronize()
        let snapshot = Snapshot(manifest: manifest, directoryURL: backupsDirectory)
        // 刚创建的档案始终保留；其余按用户设置淘汰。恢复前安全快照同样受保护，
        // 避免一次计划任务立即删掉用户撤销恢复所需的依据。
        try? applyRetentionLocked(keeping: retentionCount, excluding: [id])
        return snapshot
    }

    func listSnapshots() throws -> [Snapshot] {
        guard fileManager.fileExists(atPath: backupsDirectory.path) else { return [] }
        let urls = try fileManager.contentsOfDirectory(
            at: backupsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var snapshots: [Snapshot] = []
        for url in urls where url.lastPathComponent.hasSuffix(".pbc.json") {
            let data = try Data(contentsOf: url)
            let manifest = try decoder.decode(Manifest.self, from: data)
            try validateManifestIdentity(manifest)
            snapshots.append(Snapshot(manifest: manifest, directoryURL: backupsDirectory))
        }
        return snapshots.sorted {
            if $0.createdAt == $1.createdAt { return $0.revision > $1.revision }
            return $0.createdAt > $1.createdAt
        }
    }

    func latestSnapshot() throws -> Snapshot? {
        try listSnapshots().first
    }

    /// 无密码时只校验加密文件字节数和 SHA-256；提供密码后还会解密并核对内部元数据。
    @discardableResult
    func verify(_ snapshot: Snapshot, password: String? = nil) throws -> VerificationResult {
        let data = try verifiedArchiveData(snapshot)
        if let password {
            let plaintext = try decrypt(data, password: password)
            let opened = try openArchiveData(
                data,
                expectedManifest: snapshot.manifest,
                password: password
            )
            return VerificationResult(
                archiveBytes: Int64(data.count),
                plaintextBytes: plaintext.count,
                assetCount: opened.envelope.assets.count
            )
        }
        return VerificationResult(archiveBytes: Int64(data.count), plaintextBytes: 0, assetCount: 0)
    }

    func delete(_ snapshot: Snapshot) throws {
        try withOperationLock { try deleteLocked(snapshot) }
    }

    private func deleteLocked(_ snapshot: Snapshot) throws {
        try validateManifestIdentity(snapshot.manifest)
        try? fileManager.removeItem(at: snapshot.archiveURL)
        try fileManager.removeItem(at: snapshot.manifestURL)
    }

    /// 保留最新的 count 份；返回被删除的快照。数量包含恢复前安全快照。
    @discardableResult
    func applyRetention(keeping count: Int, excluding protectedIDs: Set<String> = []) throws -> [Snapshot] {
        try withOperationLock {
            try applyRetentionLocked(keeping: count, excluding: protectedIDs)
        }
    }

    private func applyRetentionLocked(keeping count: Int,
                                      excluding protectedIDs: Set<String>) throws -> [Snapshot] {
        guard count > 0 else { throw VaultError.invalidRetention }
        let snapshots = try listSnapshots()
        var retained = 0
        var removed: [Snapshot] = []
        for snapshot in snapshots {
            if protectedIDs.contains(snapshot.id) { continue }
            if retained < count {
                retained += 1
                continue
            }
            try deleteLocked(snapshot)
            removed.append(snapshot)
        }
        return removed
    }

    // MARK: - Restore

    func restorePreview(_ snapshot: Snapshot, password: String) throws -> RestorePreview {
        let envelope = try open(snapshot, password: password)
        let canOverwrite = snapshot.manifest.spaceID == spaceID
        var warnings: [String] = []
        if !canOverwrite {
            warnings.append("快照属于其他空间；覆盖当前空间已禁止，请使用“合并为新空间”。")
        }
        if envelope.spaceID != snapshot.manifest.spaceID {
            warnings.append("加密包与 sidecar 的空间信息不一致。")
        }
        return RestorePreview(
            snapshot: snapshot,
            categories: envelope.categories,
            assetCount: envelope.assets.count,
            warnings: warnings,
            canOverwriteCurrentSpace: canOverwrite
        )
    }

    /// 覆盖当前空间。调用方应在成功后提示并重启；本方法不会自行终止 App。
    @discardableResult
    func restore(_ snapshot: Snapshot, password: String) throws -> RestoreResult {
        try withOperationLock {
            try restoreLocked(snapshot, password: password)
        }
    }

    private func restoreLocked(_ snapshot: Snapshot, password: String) throws -> RestoreResult {
        guard snapshot.manifest.spaceID == spaceID else {
            throw VaultError.overwriteRequiresSameSpace
        }
        let envelope = try open(snapshot, password: password)
        let coreCategories = Set(BackupManager.Category.allCases)
        if let core = envelope.assets[Self.coreAsset], coreImporter == nil {
            guard BackupManager.canImportDataForRestore(core) else {
                throw VaultError.restoreFailed("核心配置格式无效或包含无法解码的偏好/标签数据")
            }
        }
        let affectedKeys = BackupManager.restoreAffectedDefaultsKeys
        let oldDefaults = snapshotDefaults(keys: affectedKeys)
        let safety = try createSnapshotLocked(password: password, kind: .preRestore,
                                              coreDataOverride: nil)
        let staging = try stage(envelope)
        let transaction = backupsDirectory.appendingPathComponent(
            ".restore-\(UUID().uuidString)", isDirectory: true
        )
        try fileManager.createDirectory(at: transaction, withIntermediateDirectories: true)
        let backupRoot = transaction.appendingPathComponent("old", isDirectory: true)
        try fileManager.createDirectory(at: backupRoot, withIntermediateDirectories: true)

        var changes: [FileChange] = []
        var restoredItems: [RestoreItemResult] = []
        var didCommitCore = false
        do {
            for directory in envelope.directories where Self.restorableDirectories.contains(directory) {
                restoredItems.append(RestoreItemResult(item: directory, outcome: .restored))
                try replaceDirectory(
                    directory,
                    staging: staging,
                    backupRoot: backupRoot,
                    changes: &changes
                )
            }
            canonicalizeLegacyAIConfig(in: staging, envelope: envelope)
            for relative in ["AI/config.json", "Agent/mcp.json"] where envelope.assets[relative] != nil || (relative == "AI/config.json" && envelope.assets["ai/config.json"] != nil) {
                restoredItems.append(RestoreItemResult(item: relative, outcome: .restored))
                try replaceFile(
                    relative,
                    staging: staging,
                    backupRoot: backupRoot,
                    changes: &changes
                )
            }

            // BackupManager 会通过当前单例写 scripts.json / adblock 文件；
            // 先把这些可变文件纳入同一回滚事务。
            for relative in ["scripts.json", "adblock-enhancements.json"] {
                try backupOnlyFile(relative, backupRoot: backupRoot, changes: &changes)
            }

            guard let core = envelope.assets[Self.coreAsset] else {
                throw VaultError.restoreFailed("核心配置缺失")
            }
            didCommitCore = true
            let imported = if let coreImporter {
                coreImporter(core, true)
            } else {
                BackupManager.importData(core, categories: coreCategories, replace: true)
            }
            guard imported else { throw VaultError.restoreFailed("核心配置无法解码") }
            restoredItems.append(RestoreItemResult(item: Self.coreAsset, outcome: .restored))
            defaults.synchronize()

            try? WorkspaceStore.shared.reload()
            try? SkillManager.shared.scan()

            let warnings = BackupManager.lastImportWarnings
            setRestartMarker(snapshot: snapshot)
            defaults.set(Date(), forKey: "pinbar.backup.lastRestoreAt")
            defaults.synchronize()
            try? fileManager.removeItem(at: transaction)
            try? fileManager.removeItem(at: staging)
            return RestoreResult(
                snapshot: snapshot,
                safetySnapshot: safety,
                warnings: warnings,
                items: restoredItems,
                restartRequired: true
            )
        } catch {
            // 先回滚文件，再恢复 defaults，最后通知单例重载；顺序不能反过来，
            // 否则内存管理器可能在旧文件尚未归位时收到刷新通知。
            let rolledBack = rollback(changes)
            if didCommitCore {
                restoreDefaultsSnapshot(oldDefaults, keys: affectedKeys)
            }
            defaults.synchronize()
            try? fileManager.removeItem(at: staging)
            if rolledBack {
                try? fileManager.removeItem(at: transaction)
                if coreImporter == nil, spaceID == SpaceContext.spaceID {
                    BookmarkManager.shared.load()
                    ScriptStore.shared.load()
                    NotificationCenter.default.post(name: .pinbarBookmarksChanged, object: nil)
                    NotificationCenter.default.post(name: ScriptStore.configChangedNotification, object: nil)
                    NotificationCenter.default.post(name: Self.backupDidRollbackNotification, object: nil)
                    NotificationCenter.default.post(name: .pinbarPreferencesDidImport, object: nil)
                    NotificationCenter.default.post(name: .pinbarTabSessionDidImport, object: nil)
                    NotificationCenter.default.post(name: .pinbarWebConfigChanged, object: nil)
                }
            } else {
                throw VaultError.restoreFailed(
                    "恢复失败，且部分旧文件未能自动回滚。旧文件已保留在 \(transaction.path)；请勿删除该目录，并联系支持。原始错误：\(error.localizedDescription)"
                )
            }
            if let vaultError = error as? VaultError { throw vaultError }
            throw VaultError.restoreFailed(error.localizedDescription)
        }
    }

    /// 不切换当前空间；在新空间自己的 suite 和目录中导入。
    @discardableResult
    func mergeAsNewSpace(_ snapshot: Snapshot, password: String, name: String? = nil) throws -> String {
        try withOperationLock {
            try mergeAsNewSpaceLocked(snapshot, password: password, name: name)
        }
    }

    private func mergeAsNewSpaceLocked(_ snapshot: Snapshot, password: String, name: String?) throws -> String {
        let envelope = try open(snapshot, password: password)
        let registry = try SpaceRegistry(pinBarRootURL: registryRootURL)
        let archivedSpaceName = (try? JSONSerialization.jsonObject(
            with: envelope.assets["space.json"] ?? Data()
        ) as? [String: Any])?["name"] as? String
        let spaceName = name?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            ?? archivedSpaceName?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            ?? "Restored \(Self.displayDate(snapshot.createdAt))"
        let space = try registry.createSpace(name: spaceName)
        let targetRoot = try registry.rootURL(for: space.id)
        let staging = try stage(envelope)
        let targetDefaults = UserDefaults(suiteName: space.userDefaultsSuiteName)
            ?? UserDefaults(suiteName: SpaceContext.suiteName(for: space.id))!

        do {
            try applyCoreToNewSpace(envelope.assets[Self.coreAsset], defaults: targetDefaults, root: targetRoot)
            for directory in envelope.directories where Self.restorableDirectories.contains(directory) {
                let source = staging.appendingPathComponent(directory, isDirectory: true)
                let destination = targetRoot.appendingPathComponent(directory, isDirectory: true)
                guard fileManager.fileExists(atPath: source.path) else { continue }
                if fileManager.fileExists(atPath: destination.path) {
                    try fileManager.removeItem(at: destination)
                }
                try fileManager.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try fileManager.moveItem(at: source, to: destination)
            }
            canonicalizeLegacyAIConfig(in: staging, envelope: envelope)
            for relative in ["AI/config.json", "Agent/mcp.json"] where envelope.assets[relative] != nil || (relative == "AI/config.json" && envelope.assets["ai/config.json"] != nil) {
                let source = staging.appendingPathComponent(relative)
                let destination = targetRoot.appendingPathComponent(relative)
                try fileManager.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try fileManager.moveItem(at: source, to: destination)
            }
            targetDefaults.synchronize()
            try? fileManager.removeItem(at: staging)
            return space.id
        } catch {
            targetDefaults.removePersistentDomain(forName: space.userDefaultsSuiteName)
            SpaceSecretCleanup.deleteSecrets(forSpaceID: space.id)
            try? registry.deleteSpace(id: space.id)
            try? fileManager.removeItem(at: staging)
            throw VaultError.restoreFailed(error.localizedDescription)
        }
    }

    func clearRestartMarker() {
        globalDefaults.removeObject(forKey: Self.restartRequiredKey)
        globalDefaults.removeObject(forKey: Self.restartSpaceIDKey)
        globalDefaults.removeObject(forKey: Self.restartSnapshotIDKey)
        globalDefaults.synchronize()
    }

    var requiresRestartAfterRestore: Bool {
        globalDefaults.bool(forKey: Self.restartRequiredKey)
    }

    // MARK: - WebDAV configuration and keychain

    func loadWebDAVConfiguration() -> WebDAVConfiguration {
        guard let data = defaults.data(forKey: Self.webdavSettingsKey),
              let value = try? JSONDecoder().decode(WebDAVConfiguration.self, from: data) else {
            return WebDAVConfiguration()
        }
        return value
    }

    func saveWebDAVConfiguration(_ configuration: WebDAVConfiguration) throws {
        if !configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let url = URL(string: configuration.baseURL),
                  (url.scheme == "https" || url.scheme == "http"), url.host != nil else {
                throw VaultError.invalidWebDAVConfiguration("需要完整的 HTTP(S) 服务器地址。")
            }
            _ = try PBWebDAVClient.normalizedURLs(baseURL: url, directory: configuration.directory)
        }
        guard configuration.retentionCount > 0 else { throw VaultError.invalidRetention }
        let data = try JSONEncoder().encode(configuration)
        defaults.set(data, forKey: Self.webdavSettingsKey)
        defaults.synchronize()
    }

    func saveWebDAVPassword(_ password: String?) throws {
        let account = "webdav.\(spaceID).password"
        try keychain.writeString(password?.isEmpty == true ? nil : password, account: account)
    }

    func webDAVPassword() throws -> String? {
        try keychain.readString(account: "webdav.\(spaceID).password")
    }

    func makeWebDAVClient(password: String? = nil) throws -> PBWebDAVClient {
        if let webDAVClientFactory { return try webDAVClientFactory() }
        let configuration = loadWebDAVConfiguration()
        guard let baseURL = URL(string: configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              !configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw VaultError.invalidWebDAVConfiguration("请先填写服务器地址。")
        }
        let username = configuration.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = try password ?? (username.isEmpty ? nil : webDAVPassword())
        if username.isEmpty, secret == nil || secret?.isEmpty == true {
            return try PBWebDAVClient(
                baseURL: baseURL,
                directory: configuration.directory,
                serverTrustEvaluator: PBWebDAVTrustPrompt.evaluate
            )
        }
        guard !username.isEmpty else {
            throw VaultError.invalidWebDAVConfiguration("密码存在时必须填写账号。")
        }
        return try PBWebDAVClient(
            baseURL: baseURL,
            directory: configuration.directory,
            username: username,
            password: secret ?? "",
            serverTrustEvaluator: PBWebDAVTrustPrompt.evaluate
        )
    }

    func testWebDAVConnection(password: String? = nil) async throws {
        let client = try makeWebDAVClient(password: password)
        _ = try await client.testConnection()
    }

    // MARK: - WebDAV versions / conflict / upload

    func listRemoteSnapshots(password: String? = nil,
                             expectedSpaceID: String? = nil) async throws -> [WebDAVRemoteSnapshot] {
        let client = try makeWebDAVClient(password: password)
        let selectedSpaceID = expectedSpaceID ?? remoteSpaceIDOverride ?? spaceID
        let layout = try PBCloudArchiveLayout(spaceID: selectedSpaceID)
        var byPath: [String: WebDAVRemoteSnapshot] = [:]

        // 1) 空间内所有设备/冲突副本的当前 manifest。
        let manifestDirectory = layout.manifestDirectory()
        do {
            let manifests = try await client.listDirectory(manifestDirectory)
            for resource in manifests where !resource.isDirectory && resource.fileName.hasSuffix(".json") {
                let path = "\(manifestDirectory)/\(resource.fileName)"
                do {
                    let data = try await client.download(path)
                    let cloud = try JSONDecoder().decode(PBCloudArchiveManifest.self, from: data)
                    guard cloud.spaceID == layout.spaceID else { continue }
                    let archivePath = try layout.archivePath(for: cloud)
                    byPath[archivePath] = WebDAVRemoteSnapshot(
                        path: archivePath,
                        fileName: (archivePath as NSString).lastPathComponent,
                        revision: cloud.revision,
                        size: cloud.encryptedByteCount ?? resource.contentLength,
                        lastModified: cloud.updatedAt,
                        manifest: nil,
                        cloudManifest: cloud
                    )
                } catch {
                    // 单个损坏 manifest 不应让其余版本全部不可见；损坏项可由上传校验报告。
                    continue
                }
            }
        } catch let error as PBWebDAVError where error == .notFound {
            // 旧服务器可能只有 archive 目录；下方回退列出本机历史。
        }

        // 2) 本机 archiveID 下的历史 revision（当前 manifest 只指向最新一份）。
        let directory = try layout.archiveDirectory(archiveID: archiveID)
        do {
            let resources = try await client.listDirectory(directory)
            for resource in resources where resource.fileName.hasSuffix(".pbc") {
                let fileName = resource.fileName
                let path = "\(directory)/\(fileName)"
                if byPath[path] == nil {
                    byPath[path] = WebDAVRemoteSnapshot(
                        path: path,
                        fileName: fileName,
                        revision: Self.remoteRevision(from: fileName),
                        size: resource.contentLength,
                        lastModified: resource.lastModified,
                        manifest: nil
                    )
                }
            }
        } catch let error as PBWebDAVError where error == .notFound {
            // manifests 已列出的版本仍然有效。
        }

        return byPath.values.sorted {
            if let left = $0.revision, let right = $1.revision, left != right { return left > right }
            return ($0.lastModified ?? .distantPast) > ($1.lastModified ?? .distantPast)
        }
    }

    /// 上传前读取当前 manifest，并用现有 evaluator 判断是否允许。
    /// resolution=nil 时遇到分叉会抛出 uploadConflict，由 UI 询问用户后带明确选择重试。
    func upload(
        _ snapshot: Snapshot,
        password: String,
        resolution: ConflictResolution? = nil
    ) async throws -> UploadResult {
        let envelope = try open(snapshot, password: password)
        let archiveData = try verifiedArchiveData(snapshot)
        let client = try makeWebDAVClient()
        let layout = try PBCloudArchiveLayout(spaceID: spaceID)
        let remote = try await fetchRemoteManifest(client: client, layout: layout)
        let base = defaults.object(forKey: Self.cloudBaseRevisionKey) as? UInt64
        let localCloud = try makeCloudManifest(snapshot.manifest, revision: snapshot.revision)
        let decision = try PBCloudSyncEvaluator.decide(
            local: localCloud,
            remote: remote?.manifest,
            baseRevision: base
        )

        switch decision {
        case .skipIdentical:
            if let remoteManifest = remote?.manifest {
                try await verifyRemoteArchiveForSkip(
                    remoteManifest: remoteManifest,
                    client: client,
                    layout: layout,
                    password: password
                )
                defaults.set(remoteManifest.revision, forKey: Self.cloudBaseRevisionKey)
                defaults.synchronize()
                return .skippedIdentical(remoteManifest)
            }
            return .skippedIdentical(localCloud)
        case .createRemote, .uploadAllowed:
            let cloud = try await performUpload(
                snapshot: snapshot,
                cloudManifest: localCloud,
                archiveData: archiveData,
                envelope: envelope,
                client: client,
                layout: layout,
                expectedETag: remote?.etag,
                create: remote == nil
            )
            return .uploaded(cloud)
        case .remoteNewer, .conflict:
            guard let resolution else {
                throw VaultError.uploadConflict(decision, remote?.manifest)
            }
            switch resolution {
            case .downloadRemote:
                guard let remoteManifest = remote?.manifest else {
                    throw VaultError.remoteArchiveMissing
                }
                let downloaded = try await downloadCurrent(
                    remoteManifest: remoteManifest,
                    client: client,
                    layout: layout,
                    password: password
                )
                return .downloadedRemote(downloaded)
            case .keepBoth:
                let copy = try PBCloudArchiveNamer.conflictCopy(of: localCloud, date: Date())
                let uploaded = try await performUpload(
                    snapshot: snapshot,
                    cloudManifest: copy,
                    archiveData: archiveData,
                    envelope: envelope,
                    client: client,
                    layout: layout,
                    expectedETag: nil,
                    create: true
                )
                return .keptBoth(uploaded)
            case .overwriteLocal:
                let nextRevision = max(
                    localCloud.revision,
                    (remote?.manifest.revision ?? 0) + 1,
                    (base ?? 0) + 1
                )
                let forced = try localCloud.withRevision(
                    nextRevision,
                    previous: remote?.manifest.revision,
                    updatedAt: Date(),
                    contentHash: localCloud.contentHash,
                    ciphertextHash: localCloud.ciphertextHash,
                    encryptedByteCount: localCloud.encryptedByteCount
                )
                let uploaded = try await performUpload(
                    snapshot: snapshot,
                    cloudManifest: forced,
                    archiveData: archiveData,
                    envelope: envelope,
                    client: client,
                    layout: layout,
                    expectedETag: remote?.etag,
                    create: remote == nil
                )
                return .uploaded(uploaded)
            }
        }
    }

    func downloadRemote(_ remote: WebDAVRemoteSnapshot,
                        password: String,
                        expectedSpaceID: String? = nil) async throws -> Snapshot {
        let selectedSpaceID = expectedSpaceID ?? remoteSpaceIDOverride ?? spaceID
        let layout = try PBCloudArchiveLayout(spaceID: selectedSpaceID)
        try validate(remote: remote, layout: layout)
        let client = try makeWebDAVClient()
        let data = try await client.download(remote.path)
        if let size = remote.size, size != Int64(data.count) {
            throw VaultError.checksumMismatch
        }
        let sha = PBCloudArchiveHashing.sha256Hex(data)
        if let expectedCipher = remote.cloudManifest?.ciphertextHash,
           !expectedCipher.isEmpty,
           expectedCipher.lowercased() != sha {
            throw VaultError.checksumMismatch
        }
        var manifest: Manifest?
        do {
            let metadata = try await client.download(remote.path + ".json")
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let parsed = try? decoder.decode(Manifest.self, from: metadata),
               parsed.sha256 == sha, parsed.byteCount == Int64(data.count) {
                manifest = parsed
            }
        } catch let error as PBWebDAVError where error == .notFound {
            manifest = nil
        }

        let opened = try openArchiveWithDigest(
            data,
            expectedManifest: manifest,
            password: password
        )
        let envelope = opened.envelope
        guard envelope.spaceID == selectedSpaceID,
              remote.cloudManifest?.spaceID ?? envelope.spaceID == envelope.spaceID else {
            throw VaultError.spaceMismatch(expected: selectedSpaceID, actual: envelope.spaceID)
        }
        if let expectedHash = remote.cloudManifest?.contentHash ?? remote.manifest?.plaintextSHA256,
           expectedHash.lowercased() != opened.plaintextSHA256 {
            throw VaultError.checksumMismatch
        }
        let finalManifest: Manifest
        if let manifest {
            finalManifest = manifest
        } else {
            finalManifest = manifestFromEnvelope(
                envelope,
                archiveData: data,
                revision: remote.cloudManifest?.revision ?? remote.revision ?? envelope.revision,
                plaintextSHA256: opened.plaintextSHA256
            )
        }
        return try storeDownloaded(data: data, manifest: finalManifest)
    }

    func deleteRemote(_ remote: WebDAVRemoteSnapshot,
                      expectedSpaceID: String? = nil) async throws {
        let selectedSpaceID = expectedSpaceID ?? remoteSpaceIDOverride ?? spaceID
        guard selectedSpaceID == spaceID, remoteSpaceIDOverride == nil else {
            throw VaultError.readOnlyRemoteSpace
        }
        let layout = try PBCloudArchiveLayout(spaceID: selectedSpaceID)
        try validate(remote: remote, layout: layout)
        let client = try makeWebDAVClient()
        let manifestArchiveID = remote.cloudManifest?.archiveID ?? archiveID
        if let current = try await fetchRemoteManifest(
            client: client,
            layout: layout,
            archiveID: manifestArchiveID
        ) {
            let currentPath = try layout.archivePath(for: current.manifest)
            guard current.manifest.spaceID == selectedSpaceID,
                  currentPath == remote.path else {
                // 非当前指针指向的历史 revision 可以单独删除；不得触碰其他 manifest。
                if current.manifest.spaceID != selectedSpaceID {
                    throw VaultError.spaceMismatch(expected: selectedSpaceID,
                                                    actual: current.manifest.spaceID)
                }
                return try await deleteRemoteArchive(remote, client: client)
            }
            // 先删除 current manifest，再删 archive；失败时宁可留下孤儿 archive，
            // 也不能让远端清单指向已经不存在的密文。
            let manifestPath = try layout.manifestPath(archiveID: manifestArchiveID)
            guard let etag = current.etag else {
                // 没有与 GET 清单字节对应的强 ETag 时，无法防止误删其他设备的新指针。
                throw VaultError.remoteManifestChanged
            }
            do {
                _ = try await client.delete(manifestPath, ifMatch: etag)
            } catch let error as PBWebDAVError where error == .notFound {
                // 已被其他端删除，继续清理 archive。
            } catch let error as PBWebDAVError where error == .preconditionFailed {
                throw VaultError.remoteManifestChanged
            }
        }
        try await deleteRemoteArchive(remote, client: client)
    }

    private func deleteRemoteArchive(_ remote: WebDAVRemoteSnapshot,
                                     client: PBWebDAVClient) async throws {
        do {
            _ = try await client.delete(remote.path + ".json")
        } catch let error as PBWebDAVError where error == .notFound {
            // 本地 sidecar 可能尚未上传；主 archive 仍可删除。
        }
        try await client.delete(remote.path)
    }

    private func validate(remote: WebDAVRemoteSnapshot,
                          layout: PBCloudArchiveLayout) throws {
        let prefix = "archives/\(PBCloudArchiveFormat.pathVersion)/\(layout.spaceID)/"
        guard !remote.path.isEmpty,
              !remote.path.contains(".."),
              !remote.path.hasPrefix("/"),
              remote.path.hasPrefix(prefix) else {
            throw VaultError.spaceMismatch(expected: layout.spaceID,
                                            actual: remote.path)
        }
        if let spaceID = remote.cloudManifest?.spaceID, spaceID != layout.spaceID {
            throw VaultError.spaceMismatch(expected: layout.spaceID, actual: spaceID)
        }
        if let manifest = remote.manifest, manifest.spaceID != layout.spaceID {
            throw VaultError.spaceMismatch(expected: layout.spaceID,
                                           actual: manifest.spaceID)
        }
        if let cloud = remote.cloudManifest {
            let expectedPath = try layout.archivePath(for: cloud)
            guard remote.path == expectedPath else {
                throw VaultError.invalidManifest("远端路径与 archive 身份不一致")
            }
        }
    }

    private func fetchRemoteManifest(
        client: PBWebDAVClient,
        layout: PBCloudArchiveLayout,
        archiveID requestedArchiveID: String? = nil
    ) async throws -> (manifest: PBCloudArchiveManifest, etag: String?)? {
        let manifestArchiveID = requestedArchiveID ?? archiveID
        let path = try layout.manifestPath(archiveID: manifestArchiveID)
        let data: Data
        let responseETag: String?
        do {
            let response = try await client.downloadWithETag(path)
            data = response.data
            responseETag = response.etag
        } catch let error as PBWebDAVError where error == .notFound {
            return nil
        }
        let decoder = JSONDecoder()
        guard let manifest = try? decoder.decode(PBCloudArchiveManifest.self, from: data),
              manifest.spaceID == layout.spaceID,
              manifest.archiveID == manifestArchiveID else {
            throw VaultError.remoteManifestInvalid
        }
        // GET 响应的 ETag 与 manifest 字节严格对应。弱 ETag 不能用于 If-Match。
        let etag = responseETag?.hasPrefix("W/") == false ? responseETag : nil
        return (manifest, etag)
    }

    private func verifyRemoteArchiveForSkip(
        remoteManifest: PBCloudArchiveManifest,
        client: PBWebDAVClient,
        layout: PBCloudArchiveLayout,
        password: String
    ) async throws {
        let path = try layout.archivePath(for: remoteManifest)
        let data: Data
        do {
            data = try await client.download(path)
        } catch let error as PBWebDAVError where error == .notFound {
            throw VaultError.remoteArchiveMissing
        }
        if let expectedSize = remoteManifest.encryptedByteCount,
           expectedSize >= 0, Int64(data.count) != expectedSize {
            throw VaultError.checksumMismatch
        }
        if let expectedCiphertext = remoteManifest.ciphertextHash,
           !expectedCiphertext.isEmpty,
           PBCloudArchiveHashing.sha256Hex(data).lowercased() != expectedCiphertext.lowercased() {
            throw VaultError.checksumMismatch
        }
        let opened = try openArchiveData(data, expectedManifest: nil, password: password)
        let contentHash = remoteManifest.contentHash
        if !contentHash.isEmpty,
           opened.plaintextSHA256.lowercased() != contentHash.lowercased() {
            throw VaultError.checksumMismatch
        }
    }

    private func performUpload(
        snapshot: Snapshot,
        cloudManifest: PBCloudArchiveManifest,
        archiveData: Data,
        envelope: Envelope,
        client: PBWebDAVClient,
        layout: PBCloudArchiveLayout,
        expectedETag: String?,
        create: Bool
    ) async throws -> PBCloudArchiveManifest {
        if !create && (expectedETag?.isEmpty ?? true) {
            throw VaultError.remoteRevisionRequired
        }
        for directory in try layout.requiredDirectories(archiveID: cloudManifest.archiveID) {
            _ = try await client.createDirectory(directory, createIntermediates: true)
        }
        let archivePath = try layout.archivePath(for: cloudManifest)
        do {
            _ = try await client.upload(
                archiveData,
                path: archivePath,
                contentType: "application/octet-stream",
                ifNoneMatchStar: true
            )
        } catch let error as PBWebDAVError where error == .preconditionFailed {
            let existing = try await client.download(archivePath)
            guard existing == archiveData else { throw error }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let sidecar = try encoder.encode(snapshot.manifest)
        _ = try await client.upload(sidecar, path: archivePath + ".json", contentType: "application/json")

        let manifestData = try encoder.encode(cloudManifest)
        _ = try await client.upload(
            manifestData,
            path: layout.manifestPath(archiveID: cloudManifest.archiveID),
            contentType: "application/json",
            ifNoneMatchStar: create && expectedETag == nil,
            ifMatch: expectedETag
        )
        defaults.set(cloudManifest.revision, forKey: Self.cloudBaseRevisionKey)
        defaults.synchronize()
        _ = envelope
        return cloudManifest
    }

    private func downloadCurrent(
        remoteManifest: PBCloudArchiveManifest,
        client: PBWebDAVClient,
        layout: PBCloudArchiveLayout,
        password: String
    ) async throws -> Snapshot {
        let path = try layout.archivePath(for: remoteManifest)
        let data = try await client.download(path)
        guard PBCloudArchiveHashing.verify(data, expectedHash: remoteManifest.ciphertextHash ?? "") else {
            if let expected = remoteManifest.ciphertextHash, !expected.isEmpty {
                throw VaultError.checksumMismatch
            }
            return try await downloadCurrentWithoutCiphertextHash(
                remoteManifest: remoteManifest,
                path: path,
                data: data,
                password: password
            )
        }
        let envelope = try openArchiveData(data, expectedManifest: nil, password: password).envelope
        let manifest = Manifest(
            manifestVersion: Self.manifestVersion,
            id: envelope.id,
            spaceID: envelope.spaceID,
            createdAt: envelope.createdAt,
            appVersion: envelope.appVersion,
            revision: remoteManifest.revision,
            archiveFile: "\(envelope.id).pbc",
            byteCount: Int64(data.count),
            sha256: PBCloudArchiveHashing.sha256Hex(data),
            plaintextSHA256: remoteManifest.contentHash,
            categories: remoteManifest.categories ?? envelope.categories,
            kind: .manual
        )
        try validateManifestIdentity(manifest)
        return try storeDownloaded(data: data, manifest: manifest)
    }

    private func downloadCurrentWithoutCiphertextHash(
        remoteManifest: PBCloudArchiveManifest,
        path: String,
        data: Data,
        password: String
    ) async throws -> Snapshot {
        _ = path
        let opened = try openArchiveWithDigest(data, expectedManifest: nil, password: password)
        let envelope = opened.envelope
        guard opened.plaintextSHA256 == remoteManifest.contentHash else {
            throw VaultError.checksumMismatch
        }
        let manifest = manifestFromEnvelope(envelope, archiveData: data,
                                            revision: remoteManifest.revision,
                                            plaintextSHA256: opened.plaintextSHA256)
        return try storeDownloaded(data: data, manifest: manifest)
    }

    private static func remoteRevision(from fileName: String) -> UInt64? {
        guard fileName.hasPrefix("r") else { return nil }
        let digits = fileName.dropFirst().prefix(while: { $0.isNumber })
        guard !digits.isEmpty else { return nil }
        return UInt64(digits)
    }

    // MARK: - Status helpers

    private func scheduledConfigurationIfNeeded() -> Schedule? {
        // 本地周期由 UI 保存；与 WebDAV 配置分开，避免关闭云同步后丢失本地计划。
        return localSchedule == .off ? nil : localSchedule
    }

    private func localScheduleInterval() -> TimeInterval? {
        scheduledConfigurationIfNeeded()?.interval
    }

    private func saveStatus(_ status: OperationStatus, cloud: Bool) {
        let key = cloud ? Self.cloudStatusKey : Self.localStatusKey
        if let data = try? JSONEncoder().encode(status) {
            defaults.set(data, forKey: key)
            defaults.synchronize()
        }
    }

    // MARK: - Payload collection / archive validation

    private func collectPayload(id: String,
                                createdAt: Date,
                                revision: UInt64,
                                coreDataOverride: Data?) throws -> Data {
        var assets: [String: Data] = [:]
        var directories: [String] = []
        let core = try Self.sanitizedCoreOverride(coreDataOverride)
            ?? coreExporter?()
            ?? BackupManager.exportData(categories: Set(BackupManager.Category.allCases))
        assets[Self.coreAsset] = core

        let aiConfig = dataDirectory.appendingPathComponent("AI/config.json")
        if let data = try? Data(contentsOf: aiConfig) {
            assets["AI/config.json"] = try Self.sanitizedAIConfiguration(data)
        }
        let mcpConfig = dataDirectory.appendingPathComponent("Agent/mcp.json")
        if let data = try? Data(contentsOf: mcpConfig) {
            assets["Agent/mcp.json"] = try sanitizedMCPConfiguration(data)
        }
        let spaceURL = dataDirectory.appendingPathComponent("space.json")
        if let data = try? Data(contentsOf: spaceURL) {
            assets["space.json"] = data
        }

        for directory in Self.restorableDirectories.sorted() {
            let url = dataDirectory.appendingPathComponent(directory, isDirectory: true)
            guard fileManager.fileExists(atPath: url.path) else { continue }
            directories.append(directory)
            try collectDirectory(url, relativePath: directory, assets: &assets)
        }

        let envelope = Envelope(
            format: Self.format,
            version: Self.payloadVersion,
            id: id,
            spaceID: spaceID,
            createdAt: createdAt,
            revision: revision,
            appVersion: Self.appVersion,
            categories: Self.allCategories,
            directories: directories,
            assets: assets
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(envelope)
    }

    /// 测试/迁移注入的 core 也必须经过与生产导出相同的偏好白名单。
    private static func sanitizedCoreOverride(_ data: Data?) throws -> Data? {
        guard let data else { return nil }
        guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw VaultError.invalidPayload("注入的核心配置不是 JSON 对象")
        }
        // 即使调用方传入完整测试/迁移数据，也只保留 BackupManager.Payload 的已知字段。
        let allowedFields: Set<String> = [
            "format", "version", "exportedAt", "appVersion", "categories",
            "bookmarks", "scripts", "siteOverrides", "adWhitelist",
            "adblockEnhancements", "preferences", "tabSession"
        ]
        object = object.filter { allowedFields.contains($0.key) }
        if let encodedPreferences = object["preferences"] as? String {
            guard let preferencesData = Data(base64Encoded: encodedPreferences) else {
                throw VaultError.invalidPayload("注入的核心偏好不是 base64 数据")
            }
            var format = PropertyListSerialization.PropertyListFormat.binary
            let values = try PropertyListSerialization.propertyList(
                from: preferencesData, options: [], format: &format
            )
            guard let preferences = values as? [String: Any] else {
                throw VaultError.invalidPayload("注入的核心偏好不是字典")
            }
            let filtered = preferences.filter { BackupManager.preferenceKeyWhitelist.contains($0.key) }
            let sanitized = try PropertyListSerialization.data(
                fromPropertyList: filtered, format: .binary, options: 0
            )
            object["preferences"] = sanitized.base64EncodedString()
        } else if object["preferences"] != nil {
            throw VaultError.invalidPayload("注入的核心偏好格式无效")
        }
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func collectDirectory(_ root: URL,
                                  relativePath: String,
                                  assets: inout [String: Data]) throws {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return }
        var totalBytes: Int64 = 0
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            if values.isDirectory == true { continue }
            let relative = relativePath + "/" + url.path.replacingOccurrences(
                of: root.appendingPathComponent("/").path,
                with: ""
            )
            try validateRelativePath(relative)
            let size = Int64(values.fileSize ?? 0)
            totalBytes += size
            guard totalBytes <= maxDirectoryAssetBytes else { throw VaultError.assetTooLarge }
            assets[relative] = try Data(contentsOf: url)
        }
    }

    /// AI config 只移除显式/启发式 secret 字段，保留 provider、模型与 baseURL。
    private static func sanitizedAIConfiguration(_ data: Data) throws -> Data {
        guard var object = try? JSONSerialization.jsonObject(with: data) else {
            throw VaultError.invalidPayload("AI 配置无法解析，已停止备份以避免用空配置覆盖")
        }
        let exactSensitive: Set<String> = [
            "apikey", "apiKey".lowercased(), "xapikey", "accesstoken", "refreshtoken",
            "authtoken", "bearertoken", "idtoken", "clientsecret", "privatekey",
            "accesskey", "secretkey", "password", "authorization", "cookie", "setcookie"
        ]
        let nonSecretTokenKeys: Set<String> = [
            "maxtokens", "maxoutputtokens", "tokencount", "tokenizer", "contexttokens"
        ]
        func normalized(_ key: String) -> String {
            key.lowercased().replacingOccurrences(of: "_", with: "")
                .replacingOccurrences(of: "-", with: "")
        }
        func scrub(_ value: Any, key: String = "") -> Any {
            let normalizedKey = normalized(key)
            if var dictionary = value as? [String: Any] {
                for (childKey, child) in dictionary {
                    let childNormalized = normalized(childKey)
                    let sensitive = exactSensitive.contains(childNormalized)
                        || (childNormalized.contains("token")
                            || childNormalized.contains("secret")
                            || childNormalized.contains("password")
                            || childNormalized.contains("credential")
                            || childNormalized.contains("privatekey")
                            || childNormalized.contains("apikey"))
                        && !nonSecretTokenKeys.contains(childNormalized)
                    if sensitive {
                        dictionary.removeValue(forKey: childKey)
                    } else {
                        dictionary[childKey] = scrub(child, key: childKey)
                    }
                }
                return dictionary
            }
            if let array = value as? [Any] { return array.map { scrub($0, key: key) } }
            if let string = value as? String {
                if normalizedKey.contains("url") || normalizedKey.hasSuffix("endpoint")
                    || string.lowercased().hasPrefix("http://")
                    || string.lowercased().hasPrefix("https://") {
                    return MCPSecretRedactor.displayURL(string)
                }
            }
            return value
        }
        object = scrub(object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func sanitizedMCPConfiguration(_ data: Data) throws -> Data {
        _ = data
        let store = MCPConfigStore(
            directoryURL: dataDirectory.appendingPathComponent("Agent", isDirectory: true)
        )
        guard let servers = try? store.load() else {
            // 无法识别的 MCP 文件既不能原样带出，也不能静默变成空配置覆盖恢复。
            throw VaultError.invalidPayload("MCP 配置无法解析，已停止备份；请先修复或重新保存 MCP 配置")
        }
        return try store.exportData(servers)
    }

    private func encrypt(_ data: Data, password: String) throws -> Data {
        if iterations < PBBackupCrypto.productionIterations {
            return try PBBackupCrypto.encryptForTesting(data, password: password, iterations: iterations)
        }
        return try PBBackupCrypto.encrypt(data, password: password)
    }

    private func decrypt(_ data: Data, password: String) throws -> Data {
        let headerIterations = (try? PBBackupCrypto.iterationCount(in: data)) ?? PBBackupCrypto.productionIterations
        if headerIterations < PBBackupCrypto.productionIterations {
            guard allowsInsecureKDF else {
                throw VaultError.invalidPayload("备份使用了低于生产策略的 KDF 迭代次数，已拒绝")
            }
            return try PBBackupCrypto.decryptForTesting(data, password: password)
        }
        return try PBBackupCrypto.decrypt(data, password: password)
    }

    private var retentionCount: Int {
        get { max(1, loadWebDAVConfiguration().retentionCount) }
        set {
            var configuration = loadWebDAVConfiguration()
            configuration.retentionCount = max(1, newValue)
            try? saveWebDAVConfiguration(configuration)
        }
    }

    private func validateManifestIdentity(_ manifest: Manifest) throws {
        guard manifest.manifestVersion == Self.manifestVersion else {
            throw VaultError.invalidManifest("不支持的清单版本")
        }
        guard !manifest.id.isEmpty,
              manifest.id.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil,
              manifest.archiveFile == "\(manifest.id).pbc" else {
            throw VaultError.invalidManifest("快照 ID 或文件名不安全")
        }
        guard SpaceContext.isValidSpaceID(manifest.spaceID) else {
            throw VaultError.invalidManifest("空间 ID 无效")
        }
        guard manifest.byteCount >= 0,
              Self.isSHA256(manifest.sha256),
              Self.isSHA256(manifest.plaintextSHA256) else {
            throw VaultError.invalidManifest("字节数或 SHA-256 无效")
        }
    }

    private static func isSHA256(_ value: String) -> Bool {
        value.range(of: #"^[0-9a-fA-F]{64}$"#, options: .regularExpression) != nil
    }

    private func verifiedArchiveData(_ snapshot: Snapshot) throws -> Data {
        try validateManifestIdentity(snapshot.manifest)
        let url = snapshot.archiveURL
        guard fileManager.fileExists(atPath: url.path) else { throw VaultError.archiveMissing }
        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
        guard size == snapshot.manifest.byteCount else { throw VaultError.checksumMismatch }
        let data = try Data(contentsOf: url)
        guard data.count == Int(snapshot.manifest.byteCount),
              PBCloudArchiveHashing.verify(data, expectedHash: snapshot.manifest.sha256) else {
            throw VaultError.checksumMismatch
        }
        return data
    }

    private func open(_ snapshot: Snapshot, password: String) throws -> Envelope {
        let data = try verifiedArchiveData(snapshot)
        return try openArchiveData(data, expectedManifest: snapshot.manifest, password: password).envelope
    }

    private func openArchiveData(_ data: Data,
                                 expectedManifest: Manifest?,
                                 password: String) throws -> OpenedArchive {
        try openArchiveWithDigest(data, expectedManifest: expectedManifest, password: password)
    }

    private func openArchiveWithDigest(_ data: Data,
                                       expectedManifest: Manifest?,
                                       password: String) throws -> OpenedArchive {
        if let expectedManifest {
            try validateManifestIdentity(expectedManifest)
            guard data.count == Int(expectedManifest.byteCount),
                  PBCloudArchiveHashing.verify(data, expectedHash: expectedManifest.sha256) else {
                throw VaultError.checksumMismatch
            }
        }
        let plaintext = try decrypt(data, password: password)
        let digest = PBCloudArchiveHashing.sha256Hex(plaintext)
        if let expectedManifest,
           expectedManifest.plaintextSHA256.lowercased() != digest {
            throw VaultError.checksumMismatch
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let envelope = try? decoder.decode(Envelope.self, from: plaintext) else {
            throw VaultError.invalidPayload("无法解码备份 payload")
        }
        guard envelope.format == Self.format else {
            throw VaultError.invalidPayload("备份格式不匹配")
        }
        guard envelope.version == Self.payloadVersion else {
            throw VaultError.unsupportedPayload(envelope.version)
        }
        guard SpaceContext.isValidSpaceID(envelope.spaceID) else {
            throw VaultError.invalidPayload("空间 ID 无效")
        }
        if let expectedManifest {
            guard envelope.id == expectedManifest.id,
                  envelope.spaceID == expectedManifest.spaceID,
                  envelope.revision == expectedManifest.revision else {
                throw VaultError.invalidManifest("清单与加密包身份不一致")
            }
        }
        for path in envelope.assets.keys { try validateRelativePath(path) }
        for path in envelope.directories { try validateRelativePath(path) }
        return OpenedArchive(envelope: envelope, plaintextSHA256: digest)
    }

    private func manifestFromEnvelope(_ envelope: Envelope,
                                      archiveData: Data,
                                      revision: UInt64,
                                      plaintextSHA256: String) -> Manifest {
        Manifest(
            manifestVersion: Self.manifestVersion,
            id: envelope.id,
            spaceID: envelope.spaceID,
            createdAt: envelope.createdAt,
            appVersion: envelope.appVersion,
            revision: revision,
            archiveFile: "\(envelope.id).pbc",
            byteCount: Int64(archiveData.count),
            sha256: PBCloudArchiveHashing.sha256Hex(archiveData),
            plaintextSHA256: plaintextSHA256,
            categories: envelope.categories,
            kind: .manual
        )
    }

    private func makeCloudManifest(_ manifest: Manifest, revision: UInt64) throws -> PBCloudArchiveManifest {
        let deviceID = persistentDeviceID()
        return try PBCloudArchiveManifest(
            spaceID: manifest.spaceID,
            archiveID: archiveID,
            deviceID: deviceID,
            deviceName: Host.current().localizedName,
            revision: max(1, revision),
            updatedAt: manifest.createdAt,
            contentHash: manifest.plaintextSHA256,
            ciphertextHash: manifest.sha256,
            encryptedByteCount: manifest.byteCount,
            categories: manifest.categories,
            appVersion: manifest.appVersion
        )
    }

    private func persistentDeviceID() -> String {
        if let existing = defaults.string(forKey: Self.deviceIDKey),
           existing.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil {
            return existing
        }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: Self.deviceIDKey)
        defaults.synchronize()
        return id
    }

    private func storeDownloaded(data: Data, manifest: Manifest) throws -> Snapshot {
        try withOperationLock {
            try storeDownloadedLocked(data: data, manifest: manifest)
        }
    }

    private func storeDownloadedLocked(data: Data, manifest: Manifest) throws -> Snapshot {
        try validateManifestIdentity(manifest)
        try fileManager.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
        let finalManifest = manifest
        let destination = backupsDirectory.appendingPathComponent(finalManifest.archiveFile)
        if fileManager.fileExists(atPath: destination.path) {
            let existing = try Data(contentsOf: destination)
            guard existing == data else { throw VaultError.invalidManifest("本地已存在同名但内容不同的快照") }
        } else {
            try SpaceAtomicFileWriter.write(data, to: destination, fileManager: fileManager)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let manifestData = try encoder.encode(finalManifest)
        try SpaceAtomicFileWriter.write(
            manifestData,
            to: destination.appendingPathExtension("json"),
            fileManager: fileManager
        )
        return Snapshot(manifest: finalManifest, directoryURL: backupsDirectory)
    }

    private func validateRelativePath(_ path: String) throws {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains(".."),
              !path.contains("\0"),
              path.split(separator: "/").allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw VaultError.unsafePath(path)
        }
    }

    // MARK: - Test hooks

    func collectPayloadForTesting(coreDataOverride: Data?) throws -> Data {
        try collectPayload(id: UUID().uuidString.lowercased(),
                           createdAt: Date(), revision: 1,
                           coreDataOverride: coreDataOverride)
    }

    func decryptedAssetTextForTesting(_ snapshot: Snapshot, password: String) throws -> String {
        let envelope = try open(snapshot, password: password)
        return envelope.assets.values.compactMap { String(data: $0, encoding: .utf8) }.joined(separator: "\n")
    }

    // MARK: - Restore staging and rollback

    private struct FileChange {
        let relativePath: String
        let targetURL: URL
        let backupURL: URL?
        let hadOriginal: Bool
        let restoreOnly: Bool
    }

    private func snapshotDefaults(keys: Set<String>) -> [String: Any] {
        let all = defaults.dictionaryRepresentation()
        var snapshot: [String: Any] = [:]
        for key in keys {
            if let value = all[key] { snapshot[key] = value }
        }
        return snapshot
    }

    private func restoreDefaultsSnapshot(_ snapshot: [String: Any], keys: Set<String>) {
        for key in keys { defaults.removeObject(forKey: key) }
        for (key, value) in snapshot where keys.contains(key) {
            defaults.set(value, forKey: key)
        }
    }

    private func stage(_ envelope: Envelope) throws -> URL {
        try fileManager.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
        let staging = backupsDirectory.appendingPathComponent(
            ".staging-\(UUID().uuidString)", isDirectory: true
        )
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staging.path)
        do {
            for directory in envelope.directories {
                try validateRestorableAssetPath(directory + "/.keep")
                try fileManager.createDirectory(
                    at: staging.appendingPathComponent(directory, isDirectory: true),
                    withIntermediateDirectories: true
                )
            }
            var bytesByGroup: [String: Int64] = [:]
            for (relative, data) in envelope.assets {
                try validateRestorableAssetPath(relative)
                let group = relative.split(separator: "/").first.map(String.init) ?? relative
                bytesByGroup[group, default: 0] += Int64(data.count)
                guard bytesByGroup[group] ?? 0 <= maxDirectoryAssetBytes else {
                    throw VaultError.assetTooLarge
                }
                let destination = staging.appendingPathComponent(relative)
                try fileManager.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try data.write(to: destination, options: [.atomic])
            }
            return staging
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
    }

    private func validateRestorableAssetPath(_ path: String) throws {
        try validateRelativePath(path)
        if path == Self.coreAsset || path == "space.json"
            || path == "AI/config.json" || path == "ai/config.json" || path == "Agent/mcp.json" {
            return
        }
        guard Self.restorableDirectories.contains(where: { path.hasPrefix($0 + "/") }) else {
            throw VaultError.unsafePath(path)
        }
    }

    private func replaceDirectory(_ relative: String,
                                  staging: URL,
                                  backupRoot: URL,
                                  changes: inout [FileChange]) throws {
        try validateRelativePath(relative)
        let source = staging.appendingPathComponent(relative, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw VaultError.restoreFailed("备份缺少目录 \(relative)")
        }
        try replaceItem(relative, source: source, backupRoot: backupRoot,
                        restoreOnly: false, changes: &changes)
    }

    private func canonicalizeLegacyAIConfig(in staging: URL, envelope: Envelope) {
        guard envelope.assets["AI/config.json"] == nil,
              envelope.assets["ai/config.json"] != nil else { return }
        let legacy = staging.appendingPathComponent("ai/config.json")
        let canonical = staging.appendingPathComponent("AI/config.json")
        try? fileManager.createDirectory(at: canonical.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fileManager.copyItem(at: legacy, to: canonical)
    }

    private func replaceFile(_ relative: String,
                             staging: URL,
                             backupRoot: URL,
                             changes: inout [FileChange]) throws {
        try validateRelativePath(relative)
        let source = staging.appendingPathComponent(relative)
        guard fileManager.fileExists(atPath: source.path) else {
            throw VaultError.restoreFailed("备份缺少文件 \(relative)")
        }
        try replaceItem(relative, source: source, backupRoot: backupRoot,
                        restoreOnly: false, changes: &changes)
    }

    private func replaceItem(_ relative: String,
                             source: URL,
                             backupRoot: URL,
                             restoreOnly: Bool,
                             changes: inout [FileChange]) throws {
        let target = dataDirectory.appendingPathComponent(relative)
        let exists = fileManager.fileExists(atPath: target.path)
        let backup = backupRoot
            .appendingPathComponent(restoreOnly ? "saved" : "replaced", isDirectory: true)
            .appendingPathComponent(relative)
        try fileManager.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        if exists {
            try fileManager.createDirectory(
                at: backup.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            if restoreOnly {
                try fileManager.copyItem(at: target, to: backup)
            } else {
                try fileManager.moveItem(at: target, to: backup)
            }
        }
        changes.append(FileChange(relativePath: relative, targetURL: target,
                                  backupURL: exists ? backup : nil,
                                  hadOriginal: exists, restoreOnly: restoreOnly))
        if !restoreOnly {
            do {
                try fileManager.moveItem(at: source, to: target)
            } catch {
                // 让调用方 rollback 已记录的旧文件；此处不提前删除任何备份。
                throw error
            }
        }
    }

    private func backupOnlyFile(_ relative: String,
                                backupRoot: URL,
                                changes: inout [FileChange]) throws {
        let target = dataDirectory.appendingPathComponent(relative)
        guard fileManager.fileExists(atPath: target.path) else {
            changes.append(FileChange(relativePath: relative, targetURL: target,
                                      backupURL: nil, hadOriginal: false, restoreOnly: true))
            return
        }
        let backup = backupRoot.appendingPathComponent("saved", isDirectory: true)
            .appendingPathComponent(relative)
        try fileManager.createDirectory(
            at: backup.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try fileManager.copyItem(at: target, to: backup)
        changes.append(FileChange(relativePath: relative, targetURL: target,
                                  backupURL: backup, hadOriginal: true, restoreOnly: true))
    }

    @discardableResult
    private func rollback(_ changes: [FileChange]) -> Bool {
        var succeeded = true
        for change in changes.reversed() {
            do {
                if fileManager.fileExists(atPath: change.targetURL.path) {
                    try fileManager.removeItem(at: change.targetURL)
                }
                if change.hadOriginal, let backup = change.backupURL,
                   fileManager.fileExists(atPath: backup.path) {
                    try fileManager.createDirectory(
                        at: change.targetURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try fileManager.moveItem(at: backup, to: change.targetURL)
                }
            } catch {
                succeeded = false
            }
        }
        return succeeded
    }

    private func setRestartMarker(snapshot: Snapshot) {
        globalDefaults.set(true, forKey: Self.restartRequiredKey)
        globalDefaults.set(spaceID, forKey: Self.restartSpaceIDKey)
        globalDefaults.set(snapshot.id, forKey: Self.restartSnapshotIDKey)
        globalDefaults.synchronize()
    }

    private func applyCoreToNewSpace(_ core: Data?,
                                     defaults targetDefaults: UserDefaults,
                                     root: URL) throws {
        guard let core else { throw VaultError.restoreFailed("核心配置缺失") }
        let object = try JSONSerialization.jsonObject(with: core)
        guard let payload = object as? [String: Any] else {
            throw VaultError.restoreFailed("核心配置格式无效")
        }
        if let encoded = payload["preferences"] as? String,
           let plist = Data(base64Encoded: encoded) {
            var format = PropertyListSerialization.PropertyListFormat.binary
            let values = try PropertyListSerialization.propertyList(
                from: plist, options: [], format: &format
            )
            guard let preferences = values as? [String: Any] else {
                throw VaultError.restoreFailed("偏好配置无法解码")
            }
            let allowed = Self.preferenceWhitelist.union(BackupManager.preferenceKeyWhitelist)
            for (key, value) in preferences where allowed.contains(key) {
                targetDefaults.set(value, forKey: key)
            }
        }
        // 脚本与广告增强的独立文件由 core JSON 中的对应类别恢复；若没有这些字段，
        // 不创建空文件，避免覆盖新空间之后的正常初始化。
        if let bookmarks = payload["bookmarks"] {
            let data = try JSONSerialization.data(withJSONObject: bookmarks)
            targetDefaults.set(data, forKey: "pinbar.bookmarks.v1")
            targetDefaults.set(true, forKey: "pinbar.bookmarks.seeded.v1")
        }
        if let overrides = payload["siteOverrides"] {
            let data = try JSONSerialization.data(withJSONObject: overrides)
            targetDefaults.set(data, forKey: "pinbar.siteOverrides")
        }
        if let whitelist = payload["adWhitelist"] as? [String] {
            targetDefaults.set(whitelist, forKey: "pinbar.adBlockWhitelist")
        }
        if let session = payload["tabSession"] as? [String: Any],
           let tabs = session["tabs"] {
            let data = try JSONSerialization.data(withJSONObject: tabs)
            targetDefaults.set(data, forKey: "pinbar.tabs.v1")
            targetDefaults.set(session["activeIndex"] as? Int ?? 0, forKey: "pinbar.tabIndex")
            targetDefaults.set(true, forKey: "pinbar.tabSession.importPending")
        }
        if let scripts = payload["scripts"] {
            let data = try JSONSerialization.data(withJSONObject: scripts)
            try data.write(to: root.appendingPathComponent("scripts.json"), options: [.atomic])
        }
        if let encodedAdblock = payload["adblockEnhancements"] as? String,
           let data = Data(base64Encoded: encodedAdblock) {
            try data.write(to: root.appendingPathComponent("adblock-enhancements.json"), options: [.atomic])
        }
        targetDefaults.synchronize()
    }

    // MARK: - Schedule status

    var localSchedule: Schedule {
        get {
            guard let raw = defaults.string(forKey: Self.localScheduleKey),
                  let schedule = Schedule(rawValue: raw) else { return .off }
            return schedule
        }
        set {
            defaults.set(newValue.rawValue, forKey: Self.localScheduleKey)
            defaults.synchronize()
        }
    }

    func status(forCloud cloud: Bool) -> OperationStatus {
        let key = cloud ? Self.cloudStatusKey : Self.localStatusKey
        guard let data = defaults.data(forKey: key),
              let status = try? JSONDecoder().decode(OperationStatus.self, from: data) else {
            return OperationStatus()
        }
        return status
    }

    func recordAttempt(forCloud cloud: Bool) {
        var current = status(forCloud: cloud)
        current.lastAttemptAt = Date()
        saveStatus(current, cloud: cloud)
    }

    func recordSuccess(forCloud cloud: Bool) {
        var current = status(forCloud: cloud)
        current.lastSuccessAt = Date()
        current.lastFailureAt = nil
        current.lastFailureMessage = nil
        saveStatus(current, cloud: cloud)
    }

    func recordFailure(forCloud cloud: Bool, message: String) {
        var current = status(forCloud: cloud)
        current.lastFailureAt = Date()
        current.lastFailureMessage = message
        saveStatus(current, cloud: cloud)
    }

    func setNextScheduledDate(_ date: Date?, cloud: Bool) {
        var current = status(forCloud: cloud)
        current.nextScheduledAt = date
        saveStatus(current, cloud: cloud)
    }

    private func nextLocalRevision() -> UInt64 {
        let stored = (defaults.object(forKey: Self.localRevisionKey) as? NSNumber)?.uint64Value ?? 1
        // 同时扫描 sidecar，避免 UserDefaults 尚未同步或被测试 suite 隔离时重复分配。
        if let latest = try? listSnapshots().map(\.revision).max(), latest >= stored {
            return latest + 1
        }
        return max(1, stored)
    }

    /// 同一备份目录内跨 vault 实例、跨进程的 advisory lock。
    /// 仅保护本地创建/恢复/保留/revision；不声称保护其他 App 对同一目录的任意写操作。
    private func withOperationLock<T>(_ body: () throws -> T) throws -> T {
        do {
            return try operationLock.withLock(body)
        } catch let error as BackupVaultOperationLockError {
            throw VaultError.operationLockFailed(error.localizedDescription)
        }
    }

    private static var allCategories: [String] {
        BackupManager.Category.allCases.map(\.rawValue)
            + ["ai", "mcp", "skills", "workspaces"]
    }

    private static var appVersion: String? {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    }

    private static func displayDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}

/// `flock` 锁文件位于空间的 Backups 目录，因此不同空间互不阻塞。
/// 锁在 close 时释放；进程崩溃后由内核释放，不持久化 owner/pid。
private struct BackupVaultOperationLockError: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

private final class BackupVaultFileLock {
    private let lockURL: URL
    private let fileManager: FileManager

    init(lockURL: URL, fileManager: FileManager) {
        self.lockURL = lockURL
        self.fileManager = fileManager
    }

    func withLock<T>(_ body: () throws -> T) throws -> T {
        try fileManager.createDirectory(
            at: lockURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            throw BackupVaultOperationLockError(reason: String(cString: strerror(errno)))
        }
        defer { close(fd) }

        var result = flock(fd, LOCK_EX)
        while result != 0 && errno == EINTR {
            result = flock(fd, LOCK_EX)
        }
        guard result == 0 else {
            throw BackupVaultOperationLockError(reason: String(cString: strerror(errno)))
        }
        defer {
            var unlockResult = flock(fd, LOCK_UN)
            while unlockResult != 0 && errno == EINTR {
                unlockResult = flock(fd, LOCK_UN)
            }
        }
        return try body()
    }
}
