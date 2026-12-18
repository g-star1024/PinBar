import Foundation
import CryptoKit
import Security
import LocalAuthentication
import CommonCrypto
import AppKit

struct PasswordEntry: Codable, Identifiable, Equatable {
    var id: UUID
    var title: String
    var username: String
    var password: String
    var website: String
    var notes: String
    var createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), title: String, username: String, password: String,
         website: String, notes: String = "", createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.title = title
        self.username = username
        self.password = password
        self.website = website
        self.notes = notes
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// 锁定状态可展示的非秘密目录。密码、备注和时间戳仍只保存在加密 payload 中。
struct PasswordCatalogEntry: Codable, Equatable, Identifiable {
    var id: UUID
    var title: String
    var username: String
    var website: String

    init(_ entry: PasswordEntry) {
        id = entry.id
        title = entry.title
        username = entry.username
        website = entry.website
    }
}

struct BrowserPasswordImportSummary: Equatable {
    var added = 0
    var duplicates = 0
    var invalid = 0
}

enum PasswordVaultError: Error, Equatable, LocalizedError {
    case notSetup
    case locked
    case alreadySetup
    case invalidPassword
    case invalidRecoveryKey
    case corruptVault
    case duplicateEntry
    case entryNotFound
    case biometricsUnavailable
    case biometricsFailed
    case autofillKeyUnavailable
    case keychain(OSStatus)
    case io
    case weakPassword
    case unlockRateLimited(retryAfter: Int)
    case noPendingSubmission

    var errorDescription: String? {
        let key: String
        switch self {
        case .notSetup: key = "error.not_setup"
        case .locked: key = "error.locked"
        case .alreadySetup: key = "error.already_setup"
        case .invalidPassword: key = "error.invalid_password"
        case .invalidRecoveryKey: key = "error.invalid_recovery"
        case .corruptVault: key = "error.corrupt"
        case .duplicateEntry: key = "error.duplicate"
        case .entryNotFound: key = "error.not_found"
        case .biometricsUnavailable: key = "error.biometrics_unavailable"
        case .biometricsFailed: key = "error.biometrics_failed"
        case .autofillKeyUnavailable: key = "error.autofill_key_unavailable"
        case .keychain(let status):
            return LT("Passwords", "error.keychain", status)
        case .unlockRateLimited(let seconds):
            return LT("Passwords", "error.rate_limited", seconds)
        case .io: key = "error.io"
        case .noPendingSubmission: key = "error.no_pending_submission"
        case .weakPassword: key = "error.weak_password"
        }
        return LT("Passwords", key)
    }
}

struct PasswordVaultFile: Codable, Equatable {
    static let currentVersion = 1
    var version: Int = currentVersion
    var updatedAt: Date
    var kdfIterations: Int
    var salt: Data
    var wrappedKey: Data
    var recoveryKDFIterations: Int
    var recoverySalt: Data
    var recoveryWrappedKey: Data
    var payload: Data
    /// v1 旧文件没有该字段；首次成功解锁后根据加密条目补建。
    var catalog: [PasswordCatalogEntry]?
}

protocol PasswordVaultKeychainStoring: AnyObject {
    func biometryDomainState() -> Data?
    func loadBiometricKey() throws -> Data?
    func hasBiometricKey() throws -> Bool
    func saveBiometricKey(_ data: Data) throws
    func deleteBiometricKey() throws
    /// 锁定填充使用独立的本机密钥；读取它不等于解锁管理界面。
    func loadAutofillKey() throws -> Data?
    func saveAutofillKey(_ data: Data) throws
    /// 生物识别与设备密码均由 LAContext 显式控制；测试注入可模拟失败。
    func authenticateForBiometrics(reason: String) async throws -> Bool
    func authenticateForDeviceFallback(reason: String) async throws -> Bool
}

final class PasswordVaultKeychain: PasswordVaultKeychainStoring {
    private let service: String
    private let biometricAccount = "global-vault-biometric-v1"
    private let autofillAccount = "global-vault-autofill-v1"

    init(service: String = "com.pinbar.app.passwords.global") {
        self.service = service
    }

    private var query: [String: Any] { query(account: biometricAccount) }
    private var autofillQuery: [String: Any] { query(account: autofillAccount) }

    private func query(account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func biometryDomainState() -> Data? {
        var error: NSError?
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            return nil
        }
        return context.evaluatedPolicyDomainState
    }

    func loadBiometricKey() throws -> Data? { try loadKey(query: query) }

    func hasBiometricKey() throws -> Bool {
        var query = self.query
        query[kSecReturnData as String] = false
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw PasswordVaultError.keychain(status) }
        return true
    }

    func saveBiometricKey(_ data: Data) throws {
        // 不使用 SecAccessControl(.userPresence)：ad-hoc / 无 provisioning 的
        // Developer ID 构建在 macOS 上会在 SecItemAdd 阶段返回 -34018。
        // 认证由 unlockWithBiometrics 的 LAContext 显式完成，读取前必须通过。
        try saveKey(data, query: query)
    }

    func deleteBiometricKey() throws { try deleteKey(query: query) }

    func loadAutofillKey() throws -> Data? { try loadKey(query: autofillQuery) }

    func saveAutofillKey(_ data: Data) throws { try saveKey(data, query: autofillQuery) }

    private func loadKey(query: [String: Any]) throws -> Data? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw PasswordVaultError.keychain(status)
        }
        return data
    }

    private func saveKey(_ data: Data, query: [String: Any]) throws {
        // 该项限制为本设备、解锁后可访问，不进入 iCloud 钥匙串。
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem {
            // 旧版本可能留下带 access control 的项；普通 update 无法移除其
            // 访问控制属性，先删除对应项再重建。只删除随机 vault key 的包装，
            // 不触碰密码库 JSON 或其他 Keychain 项。
            try deleteKey(query: query)
            let addStatus = SecItemAdd(attributes as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw PasswordVaultError.keychain(addStatus)
            }
        } else if status != errSecSuccess {
            throw PasswordVaultError.keychain(status)
        }
    }

    private func deleteKey(query: [String: Any]) throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw PasswordVaultError.keychain(status)
        }
    }

    static var biometricsAvailable: Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    func authenticateForBiometrics(reason: String) async throws -> Bool {
        let context = LAContext()
        context.localizedFallbackTitle = LT("Passwords", "action.use_device_password")
        return try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                 localizedReason: reason)
    }

    func authenticateForDeviceFallback(reason: String) async throws -> Bool {
        let context = LAContext()
        context.localizedFallbackTitle = LT("Passwords", "action.use_device_password")
        return try await context.evaluatePolicy(.deviceOwnerAuthentication,
                                                 localizedReason: reason)
    }
}

/// 全局密码库。目录独立于 SpaceContext.dataDirectory，删除空间不会删除密码。
/// 所有写操作串行执行，避免多个设置窗口用旧 entries 快照互相覆盖。
@MainActor
final class PasswordVaultStore {
    enum State: Equatable {
        case notSetup
        case locked
        case unlocked
    }

    static let shared = PasswordVaultStore()
    static let defaultIdleTimeout: TimeInterval = 5 * 60
    static let didLockNotification = Notification.Name("pinbar.passwordVault.didLock")

    let directoryURL: URL
    private let fileURL: URL
    private let biometryStateURL: URL
    private let keychain: PasswordVaultKeychainStoring
    private let iterations: Int
    private var vaultFile: PasswordVaultFile?
    private var vaultKey: SymmetricKey?
    private(set) var entries: [PasswordEntry] = []
    /// 锁定时保留。只包含名称、站点和账号，不包含密码或备注。
    private(set) var catalog: [PasswordCatalogEntry] = []
    private var lastActivity = Date()
    #if DEBUG
    var testWriteFailureCount = 0
    #endif
    private var idleTimer: Timer?
    private var lockObservers: [NSObjectProtocol] = []
    private var failedUnlockAttempts = 0
    private var unlockBlockedUntil = Date.distantPast
    private(set) var lastError: PasswordVaultError?
    /// 每次锁定递增，供设置页丢弃旧编辑/复制状态。
    private(set) var lockGeneration = 0
    var onLock: (() -> Void)?

    init(directoryURL: URL? = nil,
         keychain: PasswordVaultKeychainStoring = PasswordVaultKeychain(),
         iterations: Int = 600_000) {
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                                   in: .userDomainMask)[0]
            self.directoryURL = support
                .appendingPathComponent("PinBar/Passwords", isDirectory: true)
        }
        self.fileURL = self.directoryURL.appendingPathComponent("global-vault-v1.json")
        self.biometryStateURL = self.directoryURL.appendingPathComponent("biometry-domain-state.bin")
        self.keychain = keychain
        self.iterations = iterations
        reloadState()
        setupIdleTimer()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.willSleepNotification] {
            lockObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.lock() }
            })
        }
    }

    deinit {
        idleTimer?.invalidate()
        lockObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
    }

    private(set) var state: State = .locked

    var isSetup: Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    var isUnlocked: Bool { state == .unlocked }

    var needsCatalogMigration: Bool {
        guard let file = vaultFile else { return false }
        return file.catalog == nil
    }

    func reloadState() {
        if let data = try? Data(contentsOf: fileURL),
           let file = try? JSONDecoder.passwordVault.decode(PasswordVaultFile.self, from: data) {
            vaultFile = file
            catalog = file.catalog ?? []
            state = vaultKey == nil ? .locked : .unlocked
        } else {
            vaultFile = nil
            catalog = []
            state = isSetup ? .locked : .notSetup
        }
    }

    /// 创建密码库并返回只展示一次的恢复密钥。
    func setup(masterPassword: String) throws -> String {
        guard !isSetup else { throw PasswordVaultError.alreadySetup }
        guard masterPassword.count >= 10 else { throw PasswordVaultError.weakPassword }
        let key = SymmetricKey(size: .bits256)
        let recovery = try Self.makeRecoveryKey()
        let file = try Self.makeFile(key: key,
                                     masterPassword: masterPassword,
                                     recoveryKey: recovery,
                                     iterations: iterations)
        try write(file)
        vaultFile = file
        vaultKey = key
        entries = []
        catalog = []
        state = .unlocked
        lastActivity = Date()
        ensureAutofillKeySaved(key)
        return recovery
    }

    private func checkUnlockRateLimit() throws {
        let now = Date()
        if now < unlockBlockedUntil {
            throw PasswordVaultError.unlockRateLimited(retryAfter: max(1, Int(ceil(unlockBlockedUntil.timeIntervalSince(now)))))
        }
    }

    private func recordUnlockFailure(_ error: Error) -> Error {
        failedUnlockAttempts += 1
        // 第 5 次失败后指数退避：30s、60s、120s……上限 15 分钟。
        if failedUnlockAttempts >= 5 {
            let exponent = min(failedUnlockAttempts - 5, 5)
            let delay = min(900, 30 * pow(2, Double(exponent)))
            unlockBlockedUntil = Date().addingTimeInterval(delay)
        }
        return error
    }

    private func recordUnlockSuccess() {
        failedUnlockAttempts = 0
        unlockBlockedUntil = .distantPast
        lastError = nil
    }

    func unlock(masterPassword: String) throws {
        try checkUnlockRateLimit()
        guard let file = vaultFile else { throw PasswordVaultError.notSetup }
        do {
            let key = try Self.unwrap(file.wrappedKey,
                                      password: masterPassword,
                                      salt: file.salt,
                                      iterations: file.kdfIterations)
            try open(with: key, file: file)
            recordUnlockSuccess()
        } catch {
            lastError = error as? PasswordVaultError ?? .invalidPassword
            throw recordUnlockFailure(error)
        }
    }

    func unlock(recoveryKey: String) throws {
        try checkUnlockRateLimit()
        guard let file = vaultFile else { throw PasswordVaultError.notSetup }
        let normalized = Self.normalizedRecoveryKey(recoveryKey)
        do {
            let key = try Self.unwrap(file.recoveryWrappedKey,
                                      password: normalized,
                                      salt: file.recoverySalt,
                                      iterations: file.recoveryKDFIterations)
            try open(with: key, file: file)
            recordUnlockSuccess()
        } catch {
            let wrappedError = PasswordVaultError.invalidRecoveryKey
            lastError = wrappedError
            throw recordUnlockFailure(wrappedError)
        }
    }

    /// 指纹录入集合变化后，使旧的包装项失效。domain state 只在能读取时比较；
    /// 没有 Touch ID 的 Mac 仍可使用 .userPresence 的设备密码回退。
    private func invalidateBiometryIfEnrollmentChanged() {
        guard let current = keychain.biometryDomainState(),
              let baseline = try? Data(contentsOf: biometryStateURL),
              current != baseline else { return }
        try? keychain.deleteBiometricKey()
        try? FileManager.default.removeItem(at: biometryStateURL)
    }

    func unlockWithBiometrics() async throws {
        try checkUnlockRateLimit()
        invalidateBiometryIfEnrollmentChanged()
        guard let file = vaultFile else { throw PasswordVaultError.notSetup }
        do {
            let authenticated = try await keychain.authenticateForBiometrics(
                reason: LT("Passwords", "biometric.prompt")
            )
            guard authenticated else { throw PasswordVaultError.biometricsFailed }
            try openBiometricWrapper(file: file)
        } catch {
            // 用户取消/系统认证失败不应推进密码猜测限速；只有实际解密/Keychain
            // 数据失败才计入。LAError 同样属于认证取消，不能记成密码库失败。
            if case PasswordVaultError.biometricsUnavailable = error { throw error }
            if Self.isSystemAuthenticationCancellation(error) { throw error }
            throw recordUnlockFailure(error)
        }
    }

    /// 设备密码仅用于系统身份认证。成功后仍须读取此前启用的 Keychain 包装项；
    /// 不会生成无主密码的后门，也不会把设备密码写入磁盘。
    func unlockWithDevicePasswordFallback() async throws {
        try checkUnlockRateLimit()
        invalidateBiometryIfEnrollmentChanged()
        guard let file = vaultFile else { throw PasswordVaultError.notSetup }
        let authenticated = try await keychain.authenticateForDeviceFallback(
            reason: LT("Passwords", "biometric.prompt")
        )
        guard authenticated else { throw PasswordVaultError.biometricsFailed }
        do {
            try openBiometricWrapper(file: file)
            recordUnlockSuccess()
        } catch {
            if case PasswordVaultError.biometricsUnavailable = error { throw error }
            throw recordUnlockFailure(error)
        }
    }

    private static func isSystemAuthenticationCancellation(_ error: Error) -> Bool {
        if case PasswordVaultError.biometricsFailed = error { return true }
        let nsError = error as NSError
        return nsError.domain == LAError.errorDomain
            && [LAError.userCancel.rawValue, LAError.appCancel.rawValue,
                LAError.authenticationFailed.rawValue, LAError.userFallback.rawValue]
                .contains(nsError.code)
    }

    private func openBiometricWrapper(file: PasswordVaultFile) throws {
        guard let data = try keychain.loadBiometricKey() else {
            throw PasswordVaultError.biometricsUnavailable
        }
        guard data.count == 32 else { throw PasswordVaultError.biometricsFailed }
        let key = SymmetricKey(data: data)
        try open(with: key, file: file)
        recordUnlockSuccess()
    }

    /// 仅查询包装项是否存在；不读取可解密的 vault key，也不触发系统认证。
    func hasBiometricUnlock() -> Bool {
        (try? keychain.hasBiometricKey()) ?? false
    }

    func setBiometricsEnabled(_ enabled: Bool) throws {
        guard state == .unlocked, let key = vaultKey else { throw PasswordVaultError.locked }
        if enabled {
            try keychain.saveBiometricKey(Self.rawData(key))
            if let domainState = keychain.biometryDomainState() {
                try domainState.write(to: biometryStateURL, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: biometryStateURL)
            }
        } else {
            try keychain.deleteBiometricKey()
            try? FileManager.default.removeItem(at: biometryStateURL)
        }
    }

    private func ensureAutofillKeySaved(_ key: SymmetricKey) {
        // 填充密钥只用于用户明确确认的网页填充。保存失败不影响解锁和查看，
        // 下次成功解锁时会再次尝试；不能因此把密码库置于不可用状态。
        let rawKey = Self.rawData(key)
        if let data = try? keychain.loadAutofillKey(), data == rawKey { return }
        try? keychain.saveAutofillKey(rawKey)
    }

    func lock() {
        let wasUnlocked = state == .unlocked
        vaultKey?.withUnsafeBytes { memset_s(UnsafeMutableRawPointer(mutating: $0.baseAddress), $0.count, 0, $0.count) }
        vaultKey = nil
        // Swift String 的底层存储不可变，不能安全地原地清零；立即释放强引用，
        // 并确保锁定后 entries 不再包含明文。不把“已擦除已释放内存”作为保证。
        entries.removeAll()
        entries = []
        // catalog 故意保留：锁定后仍可浏览站点和账号，但不能读取秘密字段。
        state = isSetup ? .locked : .notSetup
        if wasUnlocked {
            lockGeneration &+= 1
            onLock?()
            NotificationCenter.default.post(name: Self.didLockNotification, object: self)
        }
    }

    #if DEBUG
    func resetUnlockFailuresForTesting() {
        failedUnlockAttempts = 0
        unlockBlockedUntil = .distantPast
    }
    #endif

    func touchActivity() {
        lastActivity = Date()
    }

    func lockIfIdle(timeout: TimeInterval = PasswordVaultStore.defaultIdleTimeout) {
        guard state == .unlocked else { return }
        if Date().timeIntervalSince(lastActivity) >= timeout { lock() }
    }

    func add(_ entry: PasswordEntry) throws {
        guard state == .unlocked else { throw PasswordVaultError.locked }
        guard !entries.contains(where: { $0.id == entry.id }) else {
            throw PasswordVaultError.duplicateEntry
        }
        let snapshot = (entries, vaultFile)
        var entry = entry
        entry.createdAt = Date()
        entry.updatedAt = entry.createdAt
        entries.append(entry)
        do {
            try persistEntries()
        } catch {
            restoreSnapshot(snapshot)
            throw error
        }
    }

    /// 批量导入只新增，不更新同站同账号的已有密码；CSV 内重复也只保留首条。
    func importBrowserPasswords(_ file: BrowserPasswordCSVFile) throws -> BrowserPasswordImportSummary {
        guard state == .unlocked else { throw PasswordVaultError.locked }
        var identities = Set(entries.compactMap(Self.importIdentity))
        var pending: [PasswordEntry] = []
        var summary = BrowserPasswordImportSummary(invalid: file.invalidRows)

        for imported in file.entries {
            guard let identity = Self.importIdentity(for: imported) else {
                summary.invalid += 1
                continue
            }
            guard !identities.contains(identity) else {
                summary.duplicates += 1
                continue
            }
            identities.insert(identity)
            pending.append(imported)
        }

        let now = Date()
        for index in pending.indices {
            pending[index].id = UUID()
            pending[index].createdAt = now
            pending[index].updatedAt = now
        }
        summary.added = pending.count
        guard !pending.isEmpty else { return summary }

        let snapshot = (entries, vaultFile)
        entries.append(contentsOf: pending)
        do {
            try persistEntries()
        } catch {
            restoreSnapshot(snapshot)
            throw error
        }
        return summary
    }

    private static func importIdentity(for entry: PasswordEntry) -> String? {
        guard let url = normalizeWebsite(entry.website),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased() else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return [scheme, host, String(port), entry.username].joined(separator: "\u{1f}")
    }

    func update(_ entry: PasswordEntry) throws {
        guard state == .unlocked else { throw PasswordVaultError.locked }
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else {
            throw PasswordVaultError.entryNotFound
        }
        let snapshot = (entries, vaultFile)
        var entry = entry
        entry.createdAt = entries[index].createdAt
        entry.updatedAt = Date()
        entries[index] = entry
        do {
            try persistEntries()
        } catch {
            restoreSnapshot(snapshot)
            throw error
        }
    }

    func delete(id: UUID) throws {
        guard state == .unlocked else { throw PasswordVaultError.locked }
        guard let index = entries.firstIndex(where: { $0.id == id }) else {
            throw PasswordVaultError.entryNotFound
        }
        let snapshot = (entries, vaultFile)
        entries.remove(at: index)
        do {
            try persistEntries()
        } catch {
            restoreSnapshot(snapshot)
            throw error
        }
    }

    func matchingEntries(for url: URL) -> [PasswordEntry] {
        guard state == .unlocked else { return [] }
        return entries.filter { Self.siteMatches(savedWebsite: $0.website, target: url) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// 候选列表只使用锁定可读目录；真正填充前还会重新校验加密条目的站点。
    func matchingCatalogEntries(for url: URL) -> [PasswordCatalogEntry] {
        guard state != .unlocked else {
            return matchingEntries(for: url).map(PasswordCatalogEntry.init)
        }
        return catalog.filter { Self.siteMatches(savedWebsite: $0.website, target: url) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// 为一次显式确认的填充解密目标条目，不修改全局解锁状态或保留完整条目。
    func entryForFill(id: UUID, targetURL: URL) throws -> PasswordEntry? {
        if state == .unlocked {
            return entries.first {
                $0.id == id && Self.siteMatches(savedWebsite: $0.website, target: targetURL)
            }
        }
        guard state == .locked, let file = vaultFile else { throw PasswordVaultError.notSetup }
        guard let data = try keychain.loadAutofillKey(), data.count == 32 else {
            throw PasswordVaultError.autofillKeyUnavailable
        }
        let key = SymmetricKey(data: data)
        let payload = try Self.openPayload(file.payload, key: key)
        let decoded = try JSONDecoder.passwordVault.decode([PasswordEntry].self, from: payload)
        return decoded.first {
            $0.id == id && Self.siteMatches(savedWebsite: $0.website, target: targetURL)
        }
    }

    /// 独立密码的显式加密备份；普通空间备份不会调用此方法，也不包含全局目录。
    func makeEncryptedBackup(password: String) throws -> Data {
        guard state == .unlocked else { throw PasswordVaultError.locked }
        guard password.count >= 10 else { throw PasswordVaultError.weakPassword }
        let plaintext = try JSONEncoder.passwordVault.encode(entries)
        return try PBBackupCrypto.encrypt(plaintext, password: password)
    }

    func restoreEncryptedBackup(_ data: Data, password: String, replaceExisting: Bool = false) throws {
        guard state == .unlocked else { throw PasswordVaultError.locked }
        let plaintext = try PBBackupCrypto.decrypt(data, password: password)
        let restored = try JSONDecoder.passwordVault.decode([PasswordEntry].self, from: plaintext)
        let snapshot = (entries, vaultFile)
        if replaceExisting {
            entries = restored
        } else {
            var ids = Set(entries.map(\.id))
            for entry in restored where !ids.contains(entry.id) {
                entries.append(entry)
                ids.insert(entry.id)
            }
        }
        do {
            try persistEntries()
        } catch {
            restoreSnapshot(snapshot)
            throw error
        }
    }

    private func restoreSnapshot(_ snapshot: (entries: [PasswordEntry], file: PasswordVaultFile?)) {
        entries = snapshot.entries
        vaultFile = snapshot.file
        catalog = snapshot.file?.catalog ?? snapshot.entries.map(PasswordCatalogEntry.init)
    }

    // MARK: - Site matching

    static func siteMatches(savedWebsite: String, target: URL) -> Bool {
        guard let saved = normalizeWebsite(savedWebsite),
              let target = normalizeWebsite(target.absoluteString),
              let savedHost = saved.host?.lowercased(),
              let targetHost = target.host?.lowercased(),
              let savedScheme = saved.scheme?.lowercased(),
              let targetScheme = target.scheme?.lowercased() else { return false }
        let savedPort = saved.port ?? (savedScheme == "https" ? 443 : 80)
        let targetPort = target.port ?? (targetScheme == "https" ? 443 : 80)
        guard savedScheme == targetScheme, savedPort == targetPort else { return false }
        // 首版只做精确 host 匹配，不推断 registrable domain，也不支持 wildcard，
        // 避免公共后缀（github.io、pages.dev 等）或相似子域收到凭据。
        return savedHost == targetHost
    }

    static func normalizeWebsite(_ value: String) -> URL? {
        var trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !trimmed.contains("://") { trimmed = "https://" + trimmed }
        guard var components = URLComponents(string: trimmed),
              let host = components.host, !host.isEmpty,
              components.scheme == "https" || components.scheme == "http" else { return nil }
        components.path = ""
        components.query = nil
        components.fragment = nil
        return components.url
    }

    // MARK: - Crypto and persistence

    private func open(with key: SymmetricKey, file: PasswordVaultFile) throws {
        let plaintext = try Self.openPayload(file.payload, key: key)
        let decoded = try JSONDecoder.passwordVault.decode([PasswordEntry].self, from: plaintext)
        let decodedCatalog = decoded.map(PasswordCatalogEntry.init)
        vaultKey = key
        entries = decoded
        catalog = decodedCatalog
        state = .unlocked
        lastActivity = Date()
        ensureAutofillKeySaved(key)

        if file.catalog != decodedCatalog {
            var migrated = file
            migrated.catalog = decodedCatalog
            // 目录迁移失败不应阻止用户使用已通过认证的密码库；下次解锁或保存会重试。
            if (try? write(migrated)) != nil {
                vaultFile = migrated
            } else {
                vaultFile = file
            }
        } else {
            vaultFile = file
        }
    }

    private func persistEntries() throws {
        guard let key = vaultKey, var file = vaultFile else {
            throw PasswordVaultError.locked
        }
        let plaintext = try JSONEncoder.passwordVault.encode(entries)
        let newCatalog = entries.map(PasswordCatalogEntry.init)
        file.payload = try Self.sealPayload(plaintext, key: key)
        file.catalog = newCatalog
        file.updatedAt = Date()
        try write(file)
        vaultFile = file
        catalog = newCatalog
        touchActivity()
    }

    private func write(_ file: PasswordVaultFile) throws {
        #if DEBUG
        if testWriteFailureCount > 0 {
            testWriteFailureCount -= 1
            throw PasswordVaultError.io
        }
        #endif
        do {
            try FileManager.default.createDirectory(at: directoryURL,
                                                    withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try? FileManager.default.setAttributes([.posixPermissions: 0o700],
                                                   ofItemAtPath: directoryURL.path)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var directory = directoryURL
            try? directory.setResourceValues(values)
            let data = try JSONEncoder.passwordVault.encode(file)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUnlessOpen])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600],
                                                   ofItemAtPath: fileURL.path)
        } catch {
            throw PasswordVaultError.io
        }
    }

    private func setupIdleTimer() {
        idleTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.lockIfIdle() }
        }
    }

    private static func makeFile(key: SymmetricKey, masterPassword: String,
                                 recoveryKey: String, iterations: Int) throws -> PasswordVaultFile {
        let salt = try randomData(32)
        let recoverySalt = try randomData(32)
        let wrapped = try wrap(key, password: masterPassword, salt: salt, iterations: iterations)
        let recoveryWrapped = try wrap(key,
                                       password: normalizedRecoveryKey(recoveryKey),
                                       salt: recoverySalt,
                                       iterations: iterations)
        let payload = try sealPayload(Data("[]".utf8), key: key)
        return PasswordVaultFile(updatedAt: Date(),
                                 kdfIterations: iterations,
                                 salt: salt,
                                 wrappedKey: wrapped,
                                 recoveryKDFIterations: iterations,
                                 recoverySalt: recoverySalt,
                                 recoveryWrappedKey: recoveryWrapped,
                                 payload: payload,
                                 catalog: [])
    }

    private static func wrap(_ key: SymmetricKey, password: String,
                             salt: Data, iterations: Int) throws -> Data {
        let kek = try deriveKey(password: password, salt: salt, iterations: iterations)
        let nonce = AES.GCM.Nonce()
        let sealed = try AES.GCM.seal(rawData(key), using: kek, nonce: nonce,
                                      authenticating: Data("pinbar.passwords.wrap.v1".utf8))
        guard let combined = sealed.combined else { throw PasswordVaultError.corruptVault }
        return combined
    }

    private static func unwrap(_ wrapped: Data, password: String,
                               salt: Data, iterations: Int) throws -> SymmetricKey {
        let kek = try deriveKey(password: password, salt: salt, iterations: iterations)
        do {
            let box = try AES.GCM.SealedBox(combined: wrapped)
            let data = try AES.GCM.open(box, using: kek,
                                        authenticating: Data("pinbar.passwords.wrap.v1".utf8))
            guard data.count == 32 else { throw PasswordVaultError.corruptVault }
            return SymmetricKey(data: data)
        } catch is PasswordVaultError {
            throw PasswordVaultError.corruptVault
        } catch {
            throw PasswordVaultError.invalidPassword
        }
    }

    private static func sealPayload(_ payload: Data, key: SymmetricKey) throws -> Data {
        let nonce = AES.GCM.Nonce()
        let sealed = try AES.GCM.seal(payload, using: key, nonce: nonce,
                                      authenticating: Data("pinbar.passwords.entries.v1".utf8))
        guard let combined = sealed.combined else { throw PasswordVaultError.corruptVault }
        return combined
    }

    private static func openPayload(_ payload: Data, key: SymmetricKey) throws -> Data {
        do {
            let box = try AES.GCM.SealedBox(combined: payload)
            return try AES.GCM.open(box, using: key,
                                    authenticating: Data("pinbar.passwords.entries.v1".utf8))
        } catch {
            throw PasswordVaultError.corruptVault
        }
    }

    private static func deriveKey(password: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        guard let passwordData = password.data(using: .utf8), iterations > 0 else {
            throw PasswordVaultError.invalidPassword
        }
        var derived = [UInt8](repeating: 0, count: 32)
        let status = salt.withUnsafeBytes { saltBytes in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2),
                password, passwordData.count,
                saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                UInt32(iterations), &derived, derived.count
            )
        }
        guard status == kCCSuccess else { throw PasswordVaultError.invalidPassword }
        return SymmetricKey(data: Data(derived))
    }

    private static func randomData(_ count: Int) throws -> Data {
        var data = Data(count: count)
        let result = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        guard result == errSecSuccess else { throw PasswordVaultError.io }
        return data
    }

    private static func rawData(_ key: SymmetricKey) -> Data {
        key.withUnsafeBytes { Data($0) }
    }

    static func makeRecoveryKey() throws -> String {
        let bytes = try randomData(32)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func normalizedRecoveryKey(_ key: String) -> String {
        // 仅忽略空白和连字符；不能把其他标点或非十六进制字符静默删掉。
        key.lowercased().filter { !$0.isWhitespace && $0 != "-" }
    }
}

private extension JSONEncoder {
    static var passwordVault: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var passwordVault: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
