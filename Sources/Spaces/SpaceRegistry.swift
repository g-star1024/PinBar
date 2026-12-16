import Foundation
import WebKit

/// 空间清单与当前空间。
///
/// 磁盘位置：`<PinBarRoot>/Spaces/registry.json`，schema version = 1。
/// 默认空间的数据根目录就是 `<PinBarRoot>`，因此 `Spaces/` 自身位于 default 根目录内；
/// 计算 default 大小时必须排除 `Spaces/`，不能递归把其他空间算进去。
///
/// 切换空间的应用生命周期由主流程负责：先停止旧 WebView/MCP/会话引用，再提交
/// `currentSpaceID`，随后重启 App。本类型不做进程内热切换，也不发送切换通知。
final class SpaceRegistry {
    struct Document: Codable, Equatable {
        var schemaVersion: Int
        var currentSpaceID: SpaceID
        var spaces: [PinBarSpace]
        /// 已进入删除补偿的 ID。通常目录清理成功后即为空；保留在 registry 中可重试。
        var pendingDeletions: [PendingDeletion]?
    }

    struct PendingDeletion: Codable, Equatable {
        let space: PinBarSpace
        var preserveDirectory: Bool
        var archivePath: String?
        var keychainCleanupPending: Bool
        var lastError: String?
    }

    struct DeletionResult: Equatable {
        let spaceID: SpaceID
        let pending: Bool
        let remainingKeychainServices: [String]
        let archivedDirectoryURL: URL?
        let errorDescription: String?
    }

    let pinBarRootURL: URL
    let registryURL: URL
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    private(set) var document: Document
    var spaces: [PinBarSpace] { document.spaces }
    var currentSpaceID: SpaceID { document.currentSpaceID }
    var currentSpace: PinBarSpace {
        // 加载与所有变更均维护该不变量。
        document.spaces.first { $0.id == document.currentSpaceID }!
    }
    var defaultSpace: PinBarSpace {
        document.spaces.first { $0.id == SpaceID.defaultSpaceID }!
    }
    var pendingDeletions: [PendingDeletion] { document.pendingDeletions ?? [] }

    /// Keychain 实际删除通过可注入闭包执行，测试可精确模拟部分失败。
    private let secretCleanup: (SpaceID) -> [String]

    /// - Parameters:
    ///   - pinBarRootURL: 通常为 `~/Library/Application Support/PinBar`；
    ///     测试可传入任意临时目录。它不是 `Spaces` 目录。
    ///   - currentSpaceID: 仅在首次创建 registry 时使用；nil 表示 default。
    init(pinBarRootURL: URL? = nil,
         currentSpaceID: SpaceID? = nil,
         fileManager: FileManager = .default,
         secretCleanup: @escaping (SpaceID) -> [String] = { SpaceSecretCleanup.deleteSecrets(forSpaceID: $0) }) throws {
        self.fileManager = fileManager
        self.secretCleanup = secretCleanup
        let root = try pinBarRootURL ?? SpacePaths.defaultPinBarRoot(fileManager: fileManager)
        self.pinBarRootURL = root.standardizedFileURL
        self.registryURL = SpacePaths.registryURL(pinBarRootURL: root)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        SpaceDateCoding.configure(encoder)
        self.encoder = encoder
        let decoder = JSONDecoder()
        SpaceDateCoding.configure(decoder)
        self.decoder = decoder

        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: SpacePaths.spacesDirectory(pinBarRootURL: root),
                                        withIntermediateDirectories: true)

        if fileManager.fileExists(atPath: registryURL.path) {
            document = try SpaceRegistry.loadDocument(from: registryURL, decoder: decoder)
            try validate(document)
        } else {
            guard currentSpaceID == nil || currentSpaceID == SpaceID.defaultSpaceID else {
                throw SpaceError.spaceNotFound(currentSpaceID!)
            }
            let initial = try PinBarSpace(id: .defaultSpaceID, name: "Default")
            document = Document(schemaVersion: SpacePaths.registrySchemaVersion,
                                currentSpaceID: SpaceID.defaultSpaceID,
                                spaces: [initial], pendingDeletions: [])
            try validate(document)
            try persist(document)
        }
        try ensureDirectoryLayout(for: defaultSpace)
    }

    func space(id: SpaceID) -> PinBarSpace? {
        document.spaces.first { $0.id == id }
    }

    func rootURL(for id: SpaceID) throws -> URL {
        guard let space = space(id: id) else { throw SpaceError.spaceNotFound(id) }
        return space.rootURL(pinBarRootURL: pinBarRootURL)
    }

    func ensureDirectoryLayout(for space: PinBarSpace) throws {
        try fileManager.ensureSpaceDirectoryLayout(
            at: space.rootURL(pinBarRootURL: pinBarRootURL))
    }

    /// 创建并登记一个非默认空间。ID 由服务端生成，调用方不能指定保留 ID。
    @discardableResult
    func createSpace(name: String,
                     id: SpaceID? = nil,
                     websiteDataStoreIdentifier: UUID? = nil,
                     createdAt: Date = Date()) throws -> PinBarSpace {
        let candidate = try PinBarSpace(
            id: id ?? UUID().uuidString.lowercased(),
            name: name,
            createdAt: createdAt,
            websiteDataStoreIdentifier: websiteDataStoreIdentifier ?? UUID())
        guard candidate.id != SpaceID.defaultSpaceID else {
            throw SpaceError.invalidSpaceID(candidate.id)
        }
        guard !document.spaces.contains(where: { $0.id == candidate.id }) else {
            throw SpaceError.invalidSpaceID(candidate.id)
        }
        if document.pendingDeletions?.contains(where: { $0.space.id == candidate.id }) == true {
            throw SpaceError.deletionPending(candidate.id)
        }
        let root = candidate.rootURL(pinBarRootURL: pinBarRootURL)
        guard !fileManager.fileExists(atPath: root.path) else {
            throw SpaceError.pathAlreadyExists(root)
        }

        // 先在同级临时目录建立完整布局，再 rename 到 <id>；若中途失败，registry 不变。
        let spacesDirectory = SpacePaths.spacesDirectory(pinBarRootURL: pinBarRootURL)
        let staging = spacesDirectory.appendingPathComponent(
            ".create-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.ensureSpaceDirectoryLayout(at: staging)
            try fileManager.moveItem(at: staging, to: root)
            var next = document
            next.spaces.append(candidate)
            try validate(next)
            do {
                try persist(next)
            } catch {
                try? fileManager.removeItem(at: root)
                throw error
            }
            document = next
            return candidate
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
    }

    func renameSpace(id: SpaceID, to name: String) throws {
        guard let index = document.spaces.firstIndex(where: { $0.id == id }) else {
            throw SpaceError.spaceNotFound(id)
        }
        var next = document
        let renamed = try PinBarSpace(
            id: next.spaces[index].id,
            name: name,
            createdAt: next.spaces[index].createdAt,
            websiteDataStoreIdentifier: next.spaces[index].websiteDataStoreIdentifier)
        next.spaces[index] = renamed
        try validate(next)
        try persist(next)
        document = next
    }

    /// 只提交“下次启动使用哪个空间”。调用方必须在停止旧栈后触发 App 重启。
    func requestSwitch(to id: SpaceID) throws {
        guard document.spaces.contains(where: { $0.id == id }) else {
            throw SpaceError.spaceNotFound(id)
        }
        guard id != document.currentSpaceID else { return }
        var next = document
        next.currentSpaceID = id
        try validate(next)
        try persist(next)
        document = next
    }

    /// 删除非当前、非默认空间，并返回明确的完成/待重试状态。
    ///
    /// 安全顺序：先将空间移入 pendingDeletions 并落盘，再清理 Keychain 与目录；
    /// 只有不再需要重试时才从 registry 移除。目录失败时原始登记和 root 均保留，
    /// 可再次调用本方法。Keychain 失败但目录已成功时，pending 记录保存最小身份信息，
    /// 仍可按 ID 重试。不会删除当前空间。
    @discardableResult
    func deleteSpace(id: SpaceID, deleteBrowsingData: Bool = true) throws -> DeletionResult {
        guard id != SpaceID.defaultSpaceID else {
            throw SpaceError.defaultSpaceCannotBeDeleted
        }
        guard id != document.currentSpaceID else {
            throw SpaceError.currentSpaceCannotBeDeleted
        }
        if document.spaces.contains(where: { $0.id == id }) {
            var pending = document.pendingDeletions ?? []
            if !pending.contains(where: { $0.space.id == id }),
               let space = space(id: id) {
                pending.append(PendingDeletion(
                    space: space,
                    preserveDirectory: !deleteBrowsingData,
                    archivePath: nil,
                    keychainCleanupPending: true,
                    lastError: nil
                ))
                var next = document
                next.pendingDeletions = pending
                try persist(next)
                document = next
            }
        } else if document.pendingDeletions?.contains(where: { $0.space.id == id }) != true {
            throw SpaceError.spaceNotFound(id)
        }

        let remainingSecrets = secretCleanup(id)
        var pending = try pendingDeletion(id)
        pending.keychainCleanupPending = !remainingSecrets.isEmpty
        pending.preserveDirectory = pending.preserveDirectory || !deleteBrowsingData
        var errorMessage: String?

        do {
            if pending.preserveDirectory {
                if pending.archivePath == nil {
                    let root = pending.space.rootURL(pinBarRootURL: pinBarRootURL)
                    if fileManager.fileExists(atPath: root.path) {
                        let archive = SpacePaths.spacesDirectory(pinBarRootURL: pinBarRootURL)
                            .appendingPathComponent("\(id)-deleted-\(Int(Date().timeIntervalSince1970))",
                                                    isDirectory: true)
                        try fileManager.moveItem(at: root, to: archive)
                        pending.archivePath = archive.path
                    }
                }
            } else if pending.archivePath == nil {
                let root = pending.space.rootURL(pinBarRootURL: pinBarRootURL)
                if fileManager.fileExists(atPath: root.path) {
                    try fileManager.removeItem(at: root)
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }

        let directoryDone = errorMessage == nil
        if directoryDone && !pending.keychainCleanupPending {
            var next = document
            next.spaces.removeAll { $0.id == id }
            next.pendingDeletions?.removeAll { $0.space.id == id }
            try validate(next)
            try persist(next)
            document = next
            return DeletionResult(
                spaceID: id, pending: false, remainingKeychainServices: [],
                archivedDirectoryURL: pending.archivePath.map { URL(fileURLWithPath: $0) },
                errorDescription: nil
            )
        }

        pending.lastError = errorMessage ?? (pending.keychainCleanupPending
            ? "Keychain cleanup is incomplete; retry to remove remaining secrets."
            : nil)
        var next = document
        if let index = next.pendingDeletions?.firstIndex(where: { $0.space.id == id }) {
            next.pendingDeletions?[index] = pending
        }
        // 目录尚未清理时保留 spaces 登记，UI 可直接重试；目录已清理但 Keychain
        // 待重试时从活动列表移除，避免用户误以为空间仍可使用。
        if directoryDone {
            next.spaces.removeAll { $0.id == id }
        }
        try validate(next)
        try persist(next)
        document = next
        return DeletionResult(
            spaceID: id, pending: true,
            remainingKeychainServices: remainingSecrets,
            archivedDirectoryURL: pending.archivePath.map { URL(fileURLWithPath: $0) },
            errorDescription: pending.lastError
        )
    }

    private func pendingDeletion(_ id: SpaceID) throws -> PendingDeletion {
        guard let pending = document.pendingDeletions?.first(where: { $0.space.id == id }) else {
            throw SpaceError.spaceNotFound(id)
        }
        return pending
    }

    /// 删除非默认空间的 WKWebsiteDataStore 数据。必须在切换前/重启后对非当前空间调用。
    @MainActor
    @available(macOS 14.0, *)
    func deleteWebsiteData(for id: SpaceID) async throws {
        guard id != SpaceID.defaultSpaceID else { return }
        guard let identifier = space(id: id)?.websiteDataStoreIdentifier else { return }
        let store = WKWebsiteDataStore(forIdentifier: identifier)
        let records = await withCheckedContinuation { continuation in
            store.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
                continuation.resume(returning: records)
            }
        }
        await withCheckedContinuation { continuation in
            store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: records) {
                continuation.resume()
            }
        }
    }

    /// 仅用于“保留浏览数据”的删除选项：把目录移出活跃 ID 命名空间。
    /// 默认 `deleteBrowsingData=true` 时直接删除。此方法与 deleteSpace 的 registry
    /// 提交分开，调用方应在删除前决定；当前实现保留参数以明确行为，false 时重命名。
    func deleteSpacePreservingDirectory(id: SpaceID) throws -> URL {
        guard id != SpaceID.defaultSpaceID else {
            throw SpaceError.defaultSpaceCannotBeDeleted
        }
        guard id != document.currentSpaceID else {
            throw SpaceError.currentSpaceCannotBeDeleted
        }
        let result = try deleteSpace(id: id, deleteBrowsingData: false)
        if result.pending, let error = result.errorDescription {
            throw SpaceError.deletionFailed(id, error)
        }
        if let archive = result.archivedDirectoryURL { return archive }
        throw SpaceError.deletionFailed(id, "The preserved directory path is unavailable")
    }

    // MARK: - Private

    private func spaceRootForDeletedID(_ id: SpaceID) throws -> URL {
        // 清单已移除目标，不能再走 rootURL(for:)；ID 已验证，可安全拼接。
        pinBarRootURL
            .appendingPathComponent("Spaces", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
    }

    private static func loadDocument(from url: URL, decoder: JSONDecoder) throws -> Document {
        let data = try Data(contentsOf: url)
        do {
            let value = try decoder.decode(Document.self, from: data)
            guard value.schemaVersion == SpacePaths.registrySchemaVersion else {
                throw SpaceError.unsupportedRegistryVersion(value.schemaVersion)
            }
            return value
        } catch let error as SpaceError {
            throw error
        } catch {
            throw SpaceError.registryCorrupted
        }
    }

    private func validate(_ value: Document) throws {
        guard value.schemaVersion == SpacePaths.registrySchemaVersion else {
            throw SpaceError.unsupportedRegistryVersion(value.schemaVersion)
        }
        guard !value.spaces.isEmpty else { throw SpaceError.registryCorrupted }
        let ids = value.spaces.map(\.id)
        guard Set(ids).count == ids.count,
              value.spaces.contains(where: { $0.id == SpaceID.defaultSpaceID }) else {
            throw SpaceError.registryCorrupted
        }
        guard value.spaces.contains(where: { $0.id == value.currentSpaceID }) else {
            throw SpaceError.invalidCurrentSpace
        }
        for space in value.spaces {
            guard space.id.isValidSpaceID,
                  !PinBarSpace.normalizedName(space.name).isEmpty else {
                throw SpaceError.registryCorrupted
            }
        }
    }

    private func persist(_ value: Document) throws {
        let data = try encoder.encode(value)
        try SpaceAtomicFileWriter.write(data, to: registryURL, fileManager: fileManager)
    }
}
