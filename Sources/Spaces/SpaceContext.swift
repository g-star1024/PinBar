import Foundation
import CryptoKit
import WebKit
import Security

/// 当前配置空间的进程内上下文。
///
/// 默认空间继续使用 `UserDefaults.standard` 与原来的
/// `~/Library/Application Support/PinBar`，因此历史数据无需搬迁。
/// 非默认空间使用独立 suite 和 `Spaces/<id>` 目录。
///
/// 切换空间由 `SpaceSwitcher` 提交全局选择后终止并重新启动 App；
/// 不在同一个进程内替换这些静态依赖，避免旧网页、会话和 MCP 单例回写。
enum SpaceContext {
    static let defaultSpaceID = "default"
    static let currentSpaceIDKey = "pinbar.spaces.currentID"

    private(set) static var spaceID = SpaceContext.bootstrapSpaceID()
    private static var persistedWebsiteDataStoreIdentifier: UUID?
    private(set) static var defaults: UserDefaults = {
        if spaceID == defaultSpaceID { return .standard }
        return UserDefaults(suiteName: suiteName(for: spaceID)) ?? .standard
    }()

    /// 不随空间变化的应用级状态，例如当前空间和设置侧栏宽度。
    static var globalDefaults: UserDefaults { .standard }

    static var isDefault: Bool { spaceID == defaultSpaceID }

    /// 默认值为 `~/Library/Application Support/PinBar`。
    /// 测试可通过 `configureForTesting` 指向临时目录。
    private static var dataDirectoryOverride: URL?
    private static var websiteDataStoreOverride: WKWebsiteDataStore?

    static var dataDirectory: URL {
        if let dataDirectoryOverride { return dataDirectoryOverride }
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        )[0]
        let pinbar = support.appendingPathComponent("PinBar", isDirectory: true)
        return isDefault
            ? pinbar
            : pinbar.appendingPathComponent("Spaces/\(spaceID)", isDirectory: true)
    }

    static var registryDirectory: URL {
        if let dataDirectoryOverride {
            return dataDirectoryOverride.deletingLastPathComponent()
        }
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        )[0]
        return support.appendingPathComponent("PinBar/Spaces", isDirectory: true)
    }

    static var websiteDataStoreIdentifier: UUID? {
        if let persistedWebsiteDataStoreIdentifier { return persistedWebsiteDataStoreIdentifier }
        return Self.storeIdentifier(for: spaceID)
    }

    @available(macOS 14.0, *)
    static var websiteDataStore: WKWebsiteDataStore {
        if let websiteDataStoreOverride { return websiteDataStoreOverride }
        if let identifier = websiteDataStoreIdentifier {
            return WKWebsiteDataStore(forIdentifier: identifier)
        }
        return .default()
    }

    /// macOS 14 之前没有按 identifier 创建持久化数据池的 API。
    /// 返回 nil 时调用方必须使用 default store，并在空间 UI 明确提示该系统版本的限制，
    /// 不能假装浏览数据已隔离。
    static var supportsIsolatedWebsiteDataStore: Bool {
        if #available(macOS 14.0, *) { return true }
        return false
    }

    static func suiteName(for id: String) -> String {
        "com.pinbar.app.space.\(id)"
    }

    static func isValidSpaceID(_ id: String) -> Bool {
        id == defaultSpaceID || (UUID(uuidString: id) != nil && id.lowercased() == id)
    }

    static func makeWebsiteDataStore() -> WKWebsiteDataStore {
        if #available(macOS 14.0, *) { return websiteDataStore }
        return .default()
    }

    /// 必须在创建 WKWebView 之前调用；使用 registry 中持久化的 identifier，
    /// 保证浏览器与空间删除清理的是同一个网站数据池。
    static func setPersistedWebsiteDataStoreIdentifier(_ identifier: UUID?, for spaceID: String) {
        guard spaceID == self.spaceID else { return }
        persistedWebsiteDataStoreIdentifier = identifier
    }

    static func storeIdentifier(for spaceID: String) -> UUID? {
        guard spaceID != defaultSpaceID, isValidSpaceID(spaceID) else { return nil }
        var hash = SHA256.hash(data: Data("PinBar.WebsiteDataStore.\(spaceID)".utf8))
        let bytes = Array(hash.prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3],
                           bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11],
                           bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    private static func bootstrapSpaceID() -> String {
        // XCTest test-host 与用户正在运行的 App 共享 global defaults；测试必须落在
        // 默认空间，具体空间测试通过 configureForTesting 使用独立 suite/root。
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return defaultSpaceID
        }
        let selected = UserDefaults.standard.string(forKey: currentSpaceIDKey) ?? defaultSpaceID
        guard isValidSpaceID(selected) else { return defaultSpaceID }
        guard selected != defaultSpaceID else { return selected }
        // 若 registry 完好但已不含选中空间（例如另一进程删除后尚未重启），
        // 必须在任何 Manager 初始化前回退 default，避免进入幽灵 suite/目录。
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        )[0]
        let registryURL = support
            .appendingPathComponent("PinBar/Spaces", isDirectory: true)
            .appendingPathComponent("registry.json")
        guard let data = try? Data(contentsOf: registryURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let spaces = object["spaces"] as? [[String: Any]] else {
            // 文件不存在或损坏时保留 selected；由 SpaceRegistry 明确报错，不能静默重置。
            return selected
        }
        let ids = spaces.compactMap { $0["id"] as? String }
        if !ids.contains(selected), ids.contains(defaultSpaceID) {
            UserDefaults.standard.set(defaultSpaceID, forKey: currentSpaceIDKey)
            return defaultSpaceID
        }
        return selected
    }

    #if DEBUG
    static func configureForTesting(
        spaceID: String,
        dataDirectory: URL,
        defaults: UserDefaults? = nil
    ) {
        precondition(isValidSpaceID(spaceID))
        self.spaceID = spaceID
        self.dataDirectoryOverride = dataDirectory
        self.persistedWebsiteDataStoreIdentifier = nil
        if let defaults {
            self.defaults = defaults
        } else if spaceID == defaultSpaceID {
            self.defaults = .standard
        } else {
            self.defaults = UserDefaults(suiteName: suiteName(for: spaceID)) ?? .standard
        }
    }

    static func restoreDefaultsForTesting(_ defaults: UserDefaults, spaceID: String = defaultSpaceID) {
        precondition(isValidSpaceID(spaceID))
        self.spaceID = spaceID
        self.defaults = defaults
        self.dataDirectoryOverride = nil
        self.websiteDataStoreOverride = nil
        self.persistedWebsiteDataStoreIdentifier = nil
    }

    static func resetForTesting() {
        spaceID = bootstrapSpaceID()
        dataDirectoryOverride = nil
        websiteDataStoreOverride = nil
        persistedWebsiteDataStoreIdentifier = nil
        defaults = spaceID == defaultSpaceID
            ? .standard
            : (UserDefaults(suiteName: suiteName(for: spaceID)) ?? .standard)
    }
    #endif
}

enum SpaceSecretCleanup {
    /// 删除非默认空间的 AI/MCP 独立 Keychain 服务及 WebDAV 密码。
    /// - Returns: 未能删除的服务；errSecItemNotFound 视为已清理。
    @discardableResult
    static func deleteSecrets(forSpaceID id: String) -> [String] {
        guard id != SpaceContext.defaultSpaceID, SpaceContext.isValidSpaceID(id) else { return [] }
        var failed: [String] = []
        for service in ["com.pinbar.app.space.\(id)",
                        "com.pinbar.app.mcp.space.\(id)"] {
            if !deleteAll(service: service) { failed.append(service) }
        }
        let webDAVService = "com.pinbar.app.backup"
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: webDAVService,
            kSecAttrAccount as String: "webdav.\(id).password"
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            NSLog("PinBar failed to delete WebDAV secret for space \(id): \(status)")
            failed.append("\(webDAVService)/webdav.\(id).password")
        }
        return failed
    }

    private static func deleteAll(service: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound { return true }
        NSLog("PinBar failed to delete secrets for \(service): \(status)")
        return false
    }
}
