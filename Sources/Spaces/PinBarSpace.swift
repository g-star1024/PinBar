import Foundation

/// 空间标识。普通空间为小写 UUID 字符串；默认空间固定为 `default`。
typealias SpaceID = String

extension SpaceID {
    static let defaultSpaceID = "default"
    static let defaultDefaultsSuiteName = "com.pinbar.app"

    var isValidSpaceID: Bool {
        if self == SpaceID.defaultSpaceID { return true }
        return UUID(uuidString: self) != nil && self.lowercased() == self
    }
}

/// Registry 中的空间元数据。目录与 UserDefaults 路径均由 ID 计算，不持久化绝对路径，
/// 因此整个 Application Support/PinBar 目录迁移后仍可使用。
struct PinBarSpace: Codable, Identifiable, Equatable {
    let id: SpaceID
    var name: String
    let createdAt: Date
    /// 稳定的 WKWebsiteDataStore 标识。default 的该值仅作为元数据保留；
    /// 为完整保留旧版默认网站数据，主流程对 default 应继续使用 `WKWebsiteDataStore.default()`，
    /// 其他空间使用 `WKWebsiteDataStore(forIdentifier:)`。
    var websiteDataStoreIdentifier: UUID

    init(id: SpaceID = UUID().uuidString.lowercased(),
         name: String,
         createdAt: Date = Date(),
         websiteDataStoreIdentifier: UUID = UUID()) throws {
        guard id.isValidSpaceID else {
            throw SpaceError.invalidSpaceID(id)
        }
        let normalizedName = Self.normalizedName(name)
        guard !normalizedName.isEmpty else {
            throw SpaceError.invalidName
        }
        self.id = id
        self.name = normalizedName
        self.createdAt = createdAt
        self.websiteDataStoreIdentifier = websiteDataStoreIdentifier
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(SpaceID.self, forKey: .id)
        guard id.isValidSpaceID else {
            throw SpaceError.invalidSpaceID(id)
        }
        let rawName = try container.decode(String.self, forKey: .name)
        name = Self.normalizedName(rawName)
        guard !name.isEmpty else { throw SpaceError.invalidName }
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        websiteDataStoreIdentifier = try container.decode(UUID.self,
                                                          forKey: .websiteDataStoreIdentifier)
    }

    /// default 直接继续使用升级前的 `UserDefaults.standard` 对应 suite；
    /// 其他空间使用 `com.pinbar.app.space.<space-id>`。
    var userDefaultsSuiteName: String {
        if id == SpaceID.defaultSpaceID {
            return SpaceID.defaultDefaultsSuiteName
        }
        return "com.pinbar.app.space.\(id)"
    }

    /// 默认空间升级前的全局 suite。其他空间为 nil。
    var legacyStandardDefaultsSuiteName: String? {
        id == SpaceID.defaultSpaceID ? SpaceID.defaultDefaultsSuiteName : nil
    }

    var usesLegacyStandardUserDefaults: Bool {
        id == SpaceID.defaultSpaceID
    }

    /// default 的根目录就是旧 `Application Support/PinBar`；
    /// 其他空间为 `Application Support/PinBar/Spaces/<space-id>`。
    func rootURL(pinBarRootURL: URL) -> URL {
        if id == SpaceID.defaultSpaceID {
            return pinBarRootURL
        }
        return pinBarRootURL
            .appendingPathComponent("Spaces", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
    }

    /// 空间约定目录。旧版 default 文件仍保留在原位置，主流程逐步切换到这些新目录；
    /// `Data/Preferences` 用于偏好快照等文件。macOS 的 suite plist 仍由 UserDefaults
    /// 写入 `~/Library/Preferences`，不能通过改变此目录重定向。
    static let relativeDirectoryPaths: [String] = [
        "Data/Preferences",
        "Assets/Scripts",
        "Assets/Skills",
        "Assets/AI",
        "Assets/MCP",
        "Assets/Conversations",
        "Assets/Workspaces"
    ]

    static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum SpaceError: Error, Equatable, LocalizedError {
    case invalidSpaceID(String)
    case invalidName
    case spaceNotFound(SpaceID)
    case defaultSpaceCannotBeDeleted
    case currentSpaceCannotBeDeleted
    case registryCorrupted
    case unsupportedRegistryVersion(Int)
    case invalidCurrentSpace
    case pathAlreadyExists(URL)
    case invalidRelativePath(String)
    case deletionPending(SpaceID)
    case deletionFailed(SpaceID, String)
    case backupAlreadyExists(URL)
    case invalidBackupManifest
    case checksumMismatch(String)
    case unsupportedLegacyMarkerVersion(Int)

    var errorDescription: String? {
        switch self {
        case .invalidSpaceID(let id):
            return "Invalid space ID: \(id)"
        case .invalidName:
            return "Space name cannot be empty."
        case .spaceNotFound(let id):
            return "Space not found: \(id)"
        case .defaultSpaceCannotBeDeleted:
            return "The default space cannot be deleted."
        case .currentSpaceCannotBeDeleted:
            return "Switch to another space and restart before deleting the current space."
        case .registryCorrupted:
            return "The space registry is corrupted."
        case .unsupportedRegistryVersion(let version):
            return "Unsupported space registry version: \(version)"
        case .invalidCurrentSpace:
            return "The current space is missing from the registry."
        case .pathAlreadyExists(let url):
            return "The space path already exists: \(url.path)"
        case .invalidRelativePath(let path):
            return "Unsupported legacy relative path: \(path)"
        case .deletionPending(let id):
            return "Space \(id) is pending cleanup. Retry deleting it before reusing this ID."
        case .deletionFailed(let id, let reason):
            return "Space \(id) is partially deleted and still needs cleanup: \(reason)"
        case .backupAlreadyExists(let url):
            return "A non-migration backup already exists at \(url.path)"
        case .invalidBackupManifest:
            return "The migration backup manifest is missing or invalid."
        case .checksumMismatch(let path):
            return "Migration backup checksum mismatch: \(path)"
        case .unsupportedLegacyMarkerVersion(let version):
            return "Unsupported legacy migration marker version: \(version)"
        }
    }
}

/// 日期使用 timeIntervalSince1970 数值，避免 ISO8601 毫秒截断亚秒。
/// 解码同时兼容本项目早期测试生成的 ISO8601 字符串。
enum SpaceDateCoding {
    static func configure(_ encoder: JSONEncoder) {
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.timeIntervalSince1970)
        }
    }

    static func configure(_ decoder: JSONDecoder) {
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let seconds = try? container.decode(Double.self) {
                return Date(timeIntervalSince1970: seconds)
            }
            let raw = try container.decode(String.self)
            if let date = formatter(withFractionalSeconds: true).date(from: raw)
                ?? formatter(withFractionalSeconds: false).date(from: raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Invalid date: \(raw)")
        }
    }

    private static func formatter(withFractionalSeconds: Bool) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = withFractionalSeconds
            ? [.withInternetDateTime, .withFractionalSeconds]
            : [.withInternetDateTime]
        return formatter
    }
}

enum SpacePaths {
    static let registrySchemaVersion = 1
    static let registryFileName = "registry.json"
    static let migrationMarkerFileName = "default-migrated.json"

    static func defaultPinBarRoot(fileManager: FileManager = .default) throws -> URL {
        let support = try fileManager.url(for: .applicationSupportDirectory,
                                          in: .userDomainMask,
                                          appropriateFor: nil,
                                          create: true)
        return support.appendingPathComponent("PinBar", isDirectory: true)
    }

    static func spacesDirectory(pinBarRootURL: URL) -> URL {
        pinBarRootURL.appendingPathComponent("Spaces", isDirectory: true)
    }

    static func registryURL(pinBarRootURL: URL) -> URL {
        spacesDirectory(pinBarRootURL: pinBarRootURL)
            .appendingPathComponent(registryFileName)
    }

    static func migrationMarkerURL(pinBarRootURL: URL) -> URL {
        spacesDirectory(pinBarRootURL: pinBarRootURL)
            .appendingPathComponent(migrationMarkerFileName)
    }

    /// 校验迁移器的旧目录相对路径，拒绝绝对路径、`..` 和符号链接组件由调用方另行检查。
    static func standardizedRelativePath(_ raw: String) throws -> String {
        let replaced = raw.replacingOccurrences(of: "\\", with: "/")
        guard !replaced.isEmpty,
              !replaced.hasPrefix("/"),
              !replaced.hasPrefix("~") else {
            throw SpaceError.invalidRelativePath(raw)
        }
        let components = replaced.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty,
              !components.contains(".."),
              !components.contains(".") else {
            throw SpaceError.invalidRelativePath(raw)
        }
        return components.joined(separator: "/")
    }
}

/// 同目录临时文件 + replace，保证 registry/marker 不会出现写了一半的 JSON。
enum SpaceAtomicFileWriter {
    static func write(_ data: Data, to destination: URL,
                      fileManager: FileManager = .default) throws {
        let directory = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory,
                                        withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        let temporary = directory.appendingPathComponent(
            ".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try data.write(to: temporary, options: .atomic)
            try? fileManager.setAttributes([.posixPermissions: 0o600],
                                           ofItemAtPath: temporary.path)
            if fileManager.fileExists(atPath: destination.path) {
                _ = try fileManager.replaceItemAt(
                    destination,
                    withItemAt: temporary,
                    backupItemName: nil,
                    options: [.usingNewMetadataOnly])
            } else {
                try fileManager.moveItem(at: temporary, to: destination)
                try? fileManager.setAttributes([.posixPermissions: 0o600],
                                               ofItemAtPath: destination.path)
            }
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
    }
}

extension FileManager {
    func spaceDirectoryExists(at url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    func ensureSpaceDirectoryLayout(at rootURL: URL) throws {
        for relativePath in PinBarSpace.relativeDirectoryPaths {
            let url = rootURL.appendingPathComponent(relativePath, isDirectory: true)
            try createDirectory(at: url,
                                withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        }
    }
}
