import Foundation
import CryptoKit

/// 云端备份清单的磁盘格式版本。与加密档案格式版本相互独立。
public enum PBCloudArchiveFormat {
    public static let manifestVersion = 1
    public static let pathVersion = "v1"
}

public enum PBCloudArchiveModelError: Error, Equatable, LocalizedError {
    case invalidIdentifier(String)
    case invalidRevision
    case invalidContentHash
    case invalidByteCount
    case unsupportedManifestVersion(Int)
    case identityMismatch

    public var errorDescription: String? {
        switch self {
        case .invalidIdentifier(let name):
            return "The cloud archive identifier '\(name)' is empty or contains unsupported characters."
        case .invalidRevision:
            return "The cloud archive revision must be greater than zero."
        case .invalidContentHash:
            return "The cloud archive content hash must be a 64-character SHA-256 hex string."
        case .invalidByteCount:
            return "The cloud archive byte count cannot be negative."
        case .unsupportedManifestVersion(let version):
            return "Cloud manifest version \(version) is not supported."
        case .identityMismatch:
            return "Local and remote manifests do not refer to the same space and archive series."
        }
    }
}

/// 一个逻辑备份系列的远端清单。
///
/// `archiveID` 标识稳定的备份系列（例如某空间的某类备份选择），不是每次快照都变化的
/// 随机 ID；`revision` 在该系列内单调递增。`deviceID` 表示最近写入者，因此不同设备
/// 可以对同一 `spaceID + archiveID` 产生分支。每次 revision 的加密 archive 文件不可变，
/// manifest 只是当前指针。`contentHash` 是**明文 archive payload** 的 SHA-256，
/// `ciphertextHash` 是上传字节的 SHA-256；二者用途不同。
public struct PBCloudArchiveManifest: Codable, Equatable {
    public let formatVersion: Int
    public let spaceID: String
    public let archiveID: String
    public let deviceID: String
    public var deviceName: String?
    public var revision: UInt64
    public var previousRevision: UInt64?
    public var updatedAt: Date
    public var contentHash: String
    public var ciphertextHash: String?
    public var encryptedByteCount: Int64?
    public var categories: [String]?
    public var appVersion: String?
    /// 冲突副本所来源的原系列；普通上传为 nil。
    public var conflictSourceArchiveID: String?
    public var conflictSourceRevision: UInt64?

    public init(
        formatVersion: Int = PBCloudArchiveFormat.manifestVersion,
        spaceID: String,
        archiveID: String,
        deviceID: String,
        deviceName: String? = nil,
        revision: UInt64,
        previousRevision: UInt64? = nil,
        updatedAt: Date,
        contentHash: String,
        ciphertextHash: String? = nil,
        encryptedByteCount: Int64? = nil,
        categories: [String]? = nil,
        appVersion: String? = nil,
        conflictSourceArchiveID: String? = nil,
        conflictSourceRevision: UInt64? = nil
    ) throws {
        guard formatVersion == PBCloudArchiveFormat.manifestVersion else {
            throw PBCloudArchiveModelError.unsupportedManifestVersion(formatVersion)
        }
        try Self.validateIdentifier(spaceID, name: "spaceID")
        try Self.validateIdentifier(archiveID, name: "archiveID")
        try Self.validateIdentifier(deviceID, name: "deviceID")
        if let conflictSourceArchiveID {
            try Self.validateIdentifier(conflictSourceArchiveID, name: "conflictSourceArchiveID")
        }
        guard revision > 0 else { throw PBCloudArchiveModelError.invalidRevision }
        if let previousRevision {
            guard previousRevision > 0 else { throw PBCloudArchiveModelError.invalidRevision }
        }
        let normalizedHash = try Self.normalizeContentHash(contentHash)
        if let ciphertextHash {
            _ = try Self.normalizeContentHash(ciphertextHash)
        }
        if let encryptedByteCount, encryptedByteCount < 0 {
            throw PBCloudArchiveModelError.invalidByteCount
        }

        self.formatVersion = formatVersion
        self.spaceID = spaceID
        self.archiveID = archiveID
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.revision = revision
        self.previousRevision = previousRevision
        self.updatedAt = updatedAt
        self.contentHash = normalizedHash
        self.ciphertextHash = ciphertextHash?.lowercased()
        self.encryptedByteCount = encryptedByteCount
        self.categories = categories
        self.appVersion = appVersion
        self.conflictSourceArchiveID = conflictSourceArchiveID
        self.conflictSourceRevision = conflictSourceRevision
    }

    public var identity: PBCloudArchiveIdentity {
        PBCloudArchiveIdentity(validatedSpaceID: spaceID, archiveID: archiveID)
    }

    public func withRevision(
        _ newRevision: UInt64,
        previous: UInt64?,
        updatedAt: Date,
        contentHash: String,
        ciphertextHash: String? = nil,
        encryptedByteCount: Int64? = nil
    ) throws -> PBCloudArchiveManifest {
        try PBCloudArchiveManifest(
            spaceID: spaceID,
            archiveID: archiveID,
            deviceID: deviceID,
            deviceName: deviceName,
            revision: newRevision,
            previousRevision: previous,
            updatedAt: updatedAt,
            contentHash: contentHash,
            ciphertextHash: ciphertextHash,
            encryptedByteCount: encryptedByteCount,
            categories: categories,
            appVersion: appVersion,
            conflictSourceArchiveID: conflictSourceArchiveID,
            conflictSourceRevision: conflictSourceRevision
        )
    }

    // MARK: Codable with ISO-8601 UTC dates

    private enum CodingKeys: String, CodingKey {
        case formatVersion, spaceID, archiveID, deviceID, deviceName
        case revision, previousRevision, updatedAt, contentHash, ciphertextHash
        case encryptedByteCount, categories, appVersion
        case conflictSourceArchiveID, conflictSourceRevision
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .formatVersion)
        guard version == PBCloudArchiveFormat.manifestVersion else {
            throw PBCloudArchiveModelError.unsupportedManifestVersion(version)
        }
        let updatedAtText = try container.decode(String.self, forKey: .updatedAt)
        guard let updatedAt = PBCloudArchiveDateCoder.date(from: updatedAtText) else {
            throw DecodingError.dataCorruptedError(
                forKey: .updatedAt,
                in: container,
                debugDescription: "updatedAt must be an ISO-8601 date"
            )
        }
        try self.init(
            formatVersion: version,
            spaceID: try container.decode(String.self, forKey: .spaceID),
            archiveID: try container.decode(String.self, forKey: .archiveID),
            deviceID: try container.decode(String.self, forKey: .deviceID),
            deviceName: try container.decodeIfPresent(String.self, forKey: .deviceName),
            revision: try container.decode(UInt64.self, forKey: .revision),
            previousRevision: try container.decodeIfPresent(UInt64.self, forKey: .previousRevision),
            updatedAt: updatedAt,
            contentHash: try container.decode(String.self, forKey: .contentHash),
            ciphertextHash: try container.decodeIfPresent(String.self, forKey: .ciphertextHash),
            encryptedByteCount: try container.decodeIfPresent(Int64.self, forKey: .encryptedByteCount),
            categories: try container.decodeIfPresent([String].self, forKey: .categories),
            appVersion: try container.decodeIfPresent(String.self, forKey: .appVersion),
            conflictSourceArchiveID: try container.decodeIfPresent(String.self, forKey: .conflictSourceArchiveID),
            conflictSourceRevision: try container.decodeIfPresent(UInt64.self, forKey: .conflictSourceRevision)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(formatVersion, forKey: .formatVersion)
        try container.encode(spaceID, forKey: .spaceID)
        try container.encode(archiveID, forKey: .archiveID)
        try container.encode(deviceID, forKey: .deviceID)
        try container.encodeIfPresent(deviceName, forKey: .deviceName)
        try container.encode(revision, forKey: .revision)
        try container.encodeIfPresent(previousRevision, forKey: .previousRevision)
        try container.encode(PBCloudArchiveDateCoder.string(from: updatedAt), forKey: .updatedAt)
        try container.encode(contentHash, forKey: .contentHash)
        try container.encodeIfPresent(ciphertextHash, forKey: .ciphertextHash)
        try container.encodeIfPresent(encryptedByteCount, forKey: .encryptedByteCount)
        try container.encodeIfPresent(categories, forKey: .categories)
        try container.encodeIfPresent(appVersion, forKey: .appVersion)
        try container.encodeIfPresent(conflictSourceArchiveID, forKey: .conflictSourceArchiveID)
        try container.encodeIfPresent(conflictSourceRevision, forKey: .conflictSourceRevision)
    }

    fileprivate static func validateIdentifier(_ value: String, name: String) throws {
        guard !value.isEmpty, value.count <= 128,
              value != ".", value != "..",
              value.unicodeScalars.allSatisfy({ CharacterSet.cloudIdentifierAllowed.contains($0) }) else {
            throw PBCloudArchiveModelError.invalidIdentifier(name)
        }
    }

    fileprivate static func normalizeContentHash(_ value: String) throws -> String {
        let normalized = value.lowercased()
        guard normalized.count == 64,
              normalized.allSatisfy({ $0.isHexDigit }) else {
            throw PBCloudArchiveModelError.invalidContentHash
        }
        return normalized
    }
}

public struct PBCloudArchiveIdentity: Hashable, Codable {
    public let spaceID: String
    public let archiveID: String

    public init(spaceID: String, archiveID: String) throws {
        try PBCloudArchiveManifest.validateIdentifier(spaceID, name: "spaceID")
        try PBCloudArchiveManifest.validateIdentifier(archiveID, name: "archiveID")
        self.spaceID = spaceID
        self.archiveID = archiveID
    }

    internal init(validatedSpaceID spaceID: String, archiveID: String) {
        self.spaceID = spaceID
        self.archiveID = archiveID
    }
}

public enum PBCloudArchiveHashing {
    public static func sha256Hex(_ data: Data) -> String {
        Data(SHA256.hash(data: data)).map { String(format: "%02x", $0) }.joined()
    }

    public static func verify(_ data: Data, expectedHash: String) -> Bool {
        let actual = sha256Hex(data)
        return actual.lowercased() == expectedHash.lowercased()
    }
}

/// 相对 WebDAV 根目录的确定性命名：
/// `manifests/v1/<space>/<archive>.json`
/// `archives/v1/<space>/<archive>/r<20位revision>-<contentHash前16位>.pbc`
public struct PBCloudArchiveLayout: Equatable {
    public let spaceID: String

    public init(spaceID: String) throws {
        try PBCloudArchiveManifest.validateIdentifier(spaceID, name: "spaceID")
        self.spaceID = spaceID
    }

    public func manifestDirectory() -> String {
        "manifests/\(PBCloudArchiveFormat.pathVersion)/\(spaceID)"
    }

    public func manifestPath(archiveID: String) throws -> String {
        try PBCloudArchiveManifest.validateIdentifier(archiveID, name: "archiveID")
        return "manifests/\(PBCloudArchiveFormat.pathVersion)/\(spaceID)/\(archiveID).json"
    }

    public func archiveDirectory(archiveID: String) throws -> String {
        try PBCloudArchiveManifest.validateIdentifier(archiveID, name: "archiveID")
        return "archives/\(PBCloudArchiveFormat.pathVersion)/\(spaceID)/\(archiveID)"
    }

    public func archivePath(for manifest: PBCloudArchiveManifest) throws -> String {
        guard manifest.spaceID == spaceID else {
            throw PBCloudArchiveModelError.identityMismatch
        }
        let hashPrefix = String(manifest.contentHash.prefix(16))
        return try archiveDirectory(archiveID: manifest.archiveID)
            + "/r\(String(format: "%020llu", manifest.revision))-\(hashPrefix).pbc"
    }

    /// 上传前需要确保存在的目录（相对远程根目录，按创建顺序）。
    public func requiredDirectories(archiveID: String) throws -> [String] {
        try PBCloudArchiveManifest.validateIdentifier(archiveID, name: "archiveID")
        return [
            "manifests",
            "manifests/\(PBCloudArchiveFormat.pathVersion)",
            "manifests/\(PBCloudArchiveFormat.pathVersion)/\(spaceID)",
            "archives",
            "archives/\(PBCloudArchiveFormat.pathVersion)",
            "archives/\(PBCloudArchiveFormat.pathVersion)/\(spaceID)",
            "archives/\(PBCloudArchiveFormat.pathVersion)/\(spaceID)/\(archiveID)"
        ]
    }
}

public enum PBCloudUploadDecision: Equatable {
    /// 远端没有 manifest，可以创建；expectedRemoteRevision 为 nil。
    case createRemote
    /// 远端仍停留在 baseRevision，可将本地 revision 上传；否则需要冲突处理。
    case uploadAllowed(expectedRemoteRevision: UInt64)
    /// 明文内容哈希一致，无需再次上传。
    case skipIdentical
    /// 远端 revision 更新，应下载远端，而不是上传覆盖。
    case remoteNewer
    /// 已发生分叉、回滚或缺少基准，必须由用户选择保留两者/下载远端/仍上传本地。
    case conflict(PBCloudConflictReason)
}

public enum PBCloudConflictReason: String, Equatable {
    case sameRevisionDifferentContent
    case divergedSinceBase
    case staleLocalRevision
    case remoteRolledBackBeforeBase
    case missingBaseRevision
}

public enum PBCloudSyncEvaluator {
    /// 比较本地候选与远端当前清单。
    ///
    /// - `baseRevision` 是本地上次同步/读取时观察到的远端 revision。首次读取到远端前
    ///   应传 nil；此时若远端已存在，不会允许静默覆盖。
    /// - 相同 `contentHash` 始终视为内容相同，即使 deviceName 等元数据不同。
    /// - 只比较同一 `spaceID + archiveID`；deviceID 可不同。
    public static func decide(
        local: PBCloudArchiveManifest,
        remote: PBCloudArchiveManifest?,
        baseRevision: UInt64?
    ) throws -> PBCloudUploadDecision {
        guard let remote else { return .createRemote }
        guard local.spaceID == remote.spaceID, local.archiveID == remote.archiveID else {
            throw PBCloudArchiveModelError.identityMismatch
        }

        if local.contentHash == remote.contentHash {
            return .skipIdentical
        }

        if remote.revision > local.revision {
            return .remoteNewer
        }
        if remote.revision == local.revision {
            return .conflict(.sameRevisionDifferentContent)
        }

        // 此时 remote.revision < local.revision。
        guard let baseRevision else {
            return .conflict(.missingBaseRevision)
        }
        if remote.revision == baseRevision, local.revision > baseRevision {
            return .uploadAllowed(expectedRemoteRevision: remote.revision)
        }
        if remote.revision < baseRevision {
            return .conflict(.remoteRolledBackBeforeBase)
        }
        if local.revision <= baseRevision {
            return .conflict(.staleLocalRevision)
        }
        return .conflict(.divergedSinceBase)
    }
}

public enum PBCloudArchiveNamer {
    /// 生成可辨识的冲突副本系列 ID。nonce 可在测试中注入；生产使用随机 UUID。
    public static func conflictArchiveID(
        sourceArchiveID: String,
        deviceID: String,
        date: Date,
        nonce: String = UUID().uuidString.lowercased()
    ) throws -> String {
        try PBCloudArchiveManifest.validateIdentifier(sourceArchiveID, name: "sourceArchiveID")
        try PBCloudArchiveManifest.validateIdentifier(deviceID, name: "deviceID")
        try PBCloudArchiveManifest.validateIdentifier(nonce, name: "nonce")
        let timestamp = PBCloudArchiveDateCoder.compactTimestamp(from: date)
        let sourcePrefix = String(sourceArchiveID.prefix(48))
        let devicePrefix = String(deviceID.prefix(16))
        let noncePrefix = String(nonce.prefix(12))
        return "\(sourcePrefix)-conflict-\(devicePrefix)-\(timestamp)-\(noncePrefix)"
    }

    /// 把本地分支复制为一个独立的新系列；原远端清单保持不变。
    /// 返回的新 manifest revision=1、previousRevision=nil，并记录冲突来源。
    public static func conflictCopy(
        of local: PBCloudArchiveManifest,
        date: Date,
        nonce: String = UUID().uuidString.lowercased()
    ) throws -> PBCloudArchiveManifest {
        let newArchiveID = try conflictArchiveID(
            sourceArchiveID: local.archiveID,
            deviceID: local.deviceID,
            date: date,
            nonce: nonce
        )
        return try PBCloudArchiveManifest(
            spaceID: local.spaceID,
            archiveID: newArchiveID,
            deviceID: local.deviceID,
            deviceName: local.deviceName,
            revision: 1,
            previousRevision: nil,
            updatedAt: date,
            contentHash: local.contentHash,
            ciphertextHash: local.ciphertextHash,
            encryptedByteCount: local.encryptedByteCount,
            categories: local.categories,
            appVersion: local.appVersion,
            conflictSourceArchiveID: local.archiveID,
            conflictSourceRevision: local.revision
        )
    }
}

private enum PBCloudArchiveDateCoder {
    static let fractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static let compactFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter
    }()

    static func string(from date: Date) -> String {
        fractionalFormatter.string(from: date)
    }

    static func date(from value: String) -> Date? {
        fractionalFormatter.date(from: value) ?? formatter.date(from: value)
    }

    static func compactTimestamp(from date: Date) -> String {
        compactFormatter.string(from: date)
    }
}

private extension CharacterSet {
    static let cloudIdentifierAllowed = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"
    )
}

private extension Character {
    var isHexDigit: Bool {
        unicodeScalars.allSatisfy {
            CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0)
        }
    }
}
