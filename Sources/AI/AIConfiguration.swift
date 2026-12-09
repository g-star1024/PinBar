import Foundation
import Security

final class AIConfigStore {
    static let currentSchemaVersion = 1

    private struct Document: Codable {
        var version: Int
        var profiles: [AIProviderProfile]
    }

    let directoryURL: URL
    let configURL: URL
    private let fileManager: FileManager
    private(set) var profiles: [AIProviderProfile] = []

    /// 注入 directoryURL 时，它直接作为 AI 配置目录；测试无需访问真实用户目录。
    init(directoryURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.directoryURL = support
                .appendingPathComponent("PinBar", isDirectory: true)
                .appendingPathComponent("AI", isDirectory: true)
        }
        self.configURL = self.directoryURL.appendingPathComponent("config.json")
    }

    @discardableResult
    func load() throws -> [AIProviderProfile] {
        guard fileManager.fileExists(atPath: configURL.path) else {
            profiles = []
            return []
        }
        do {
            let data = try Data(contentsOf: configURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let document = try decoder.decode(Document.self, from: data)
            guard document.version == Self.currentSchemaVersion else {
                throw AIError.storage
            }
            profiles = document.profiles
            return profiles
        } catch let error as AIError {
            throw error
        } catch {
            throw AIError.storage
        }
    }

    func save(_ profiles: [AIProviderProfile]) throws {
        do {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(Document(version: Self.currentSchemaVersion, profiles: profiles))
            try data.write(to: configURL, options: .atomic)
            self.profiles = profiles
        } catch {
            throw AIError.storage
        }
    }

    @discardableResult
    func upsert(_ profile: AIProviderProfile) throws -> AIProviderProfile {
        var candidate = profile
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            candidate.createdAt = profiles[index].createdAt
            candidate.updatedAt = Date()
            if candidate.isDefault {
                for index in profiles.indices {
                    profiles[index].isDefault = false
                }
            }
            profiles[index] = candidate
        } else {
            candidate.updatedAt = Date()
            if profiles.isEmpty { candidate.isDefault = true }
            if candidate.isDefault {
                for index in profiles.indices {
                    profiles[index].isDefault = false
                }
            }
            profiles.append(candidate)
        }
        try save(profiles)
        return candidate
    }

    func remove(id: UUID) throws {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        let wasDefault = profiles[index].isDefault
        profiles.remove(at: index)
        if wasDefault, !profiles.isEmpty {
            profiles[0].isDefault = true
        }
        try save(profiles)
    }

    func setDefault(id: UUID) throws {
        guard profiles.contains(where: { $0.id == id }) else {
            throw AIError.providerNotFound
        }
        for index in profiles.indices {
            profiles[index].isDefault = profiles[index].id == id
        }
        try save(profiles)
    }

    var defaultProfile: AIProviderProfile? {
        profiles.first(where: \.isDefault) ?? profiles.first
    }

    func profile(id: UUID?) -> AIProviderProfile? {
        if let id {
            return profiles.first(where: { $0.id == id })
        }
        return defaultProfile
    }
}

protocol KeychainStoring {
    func apiKey(for providerID: UUID) throws -> String?
    /// nil 或空字符串会删除已有项。
    func setAPIKey(_ apiKey: String?, for providerID: UUID) throws
    func deleteAPIKey(for providerID: UUID) throws
}

final class KeychainStore: KeychainStoring {
    static let service = "com.pinbar.app"

    private let service: String

    init(service: String = KeychainStore.service) {
        self.service = service
    }

    private func baseQuery(for providerID: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: providerID.uuidString
        ]
    }

    func apiKey(for providerID: UUID) throws -> String? {
        var query = baseQuery(for: providerID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw AIError.keychain(status: status)
        }
        guard let key = String(data: data, encoding: .utf8) else {
            throw AIError.keychain(status: errSecDecode)
        }
        return key
    }

    func setAPIKey(_ apiKey: String?, for providerID: UUID) throws {
        guard let apiKey, !apiKey.isEmpty else {
            try deleteAPIKey(for: providerID)
            return
        }
        guard let data = apiKey.data(using: .utf8) else {
            throw AIError.invalidRequest
        }

        let query = baseQuery(for: providerID)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let addStatus = SecItemAdd(attributes as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            let updateStatus = SecItemUpdate(query as CFDictionary,
                                             [kSecValueData as String: data] as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw AIError.keychain(status: updateStatus)
            }
        } else {
            guard addStatus == errSecSuccess else {
                throw AIError.keychain(status: addStatus)
            }
        }
    }

    func deleteAPIKey(for providerID: UUID) throws {
        let status = SecItemDelete(baseQuery(for: providerID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AIError.keychain(status: status)
        }
    }
}
