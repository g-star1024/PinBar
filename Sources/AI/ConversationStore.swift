import Foundation

struct Conversation: Codable, Identifiable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var id: UUID
    var title: String
    var messages: [AIMessage]
    var providerID: UUID?
    var createdAt: Date
    var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case id
        case title
        case messages
        case providerID
        case createdAt
        case updatedAt
    }

    init(id: UUID = UUID(),
         title: String = "",
         messages: [AIMessage] = [],
         providerID: UUID? = nil,
         createdAt: Date = Date(),
         updatedAt: Date = Date()) {
        schemaVersion = Self.currentSchemaVersion
        self.id = id
        self.title = title
        self.messages = messages
        self.providerID = providerID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .schemaVersion)
        guard version >= 1, version <= Self.currentSchemaVersion else {
            throw AIError.unsupportedConversationVersion(version)
        }
        schemaVersion = version
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        messages = try container.decode([AIMessage].self, forKey: .messages)
        providerID = try container.decodeIfPresent(UUID.self, forKey: .providerID)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }
}

struct ConversationSummary: Equatable, Identifiable {
    var id: UUID
    var title: String
    var providerID: UUID?
    var messageCount: Int
    var createdAt: Date
    var updatedAt: Date

    init(conversation: Conversation) {
        id = conversation.id
        title = conversation.title
        providerID = conversation.providerID
        messageCount = conversation.messages.count
        createdAt = conversation.createdAt
        updatedAt = conversation.updatedAt
    }
}

final class ConversationStore {
    let directoryURL: URL
    private let fileManager: FileManager
    private static let writeLock = NSLock()
    private static var fileLocks: [String: NSLock] = [:]

    private func withFileLock<T>(_ body: () throws -> T) rethrows -> T {
        let key = fileURL(for: UUID()).deletingLastPathComponent().path
        Self.writeLock.lock()
        let lock = Self.fileLocks[key] ?? NSLock()
        Self.fileLocks[key] = lock
        Self.writeLock.unlock()
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    /// 注入 directoryURL 时，它直接作为 conversations 目录。
    init(directoryURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            self.directoryURL = SpaceContext.dataDirectory
                .appendingPathComponent("AI", isDirectory: true)
                .appendingPathComponent("conversations", isDirectory: true)
        }
    }

    @discardableResult
    func create(title: String? = nil, providerID: UUID? = nil) throws -> Conversation {
        let conversation = Conversation(
            title: title ?? LT("AI", "conversation.new_title"),
            providerID: providerID
        )
        return try save(conversation)
    }

    /// 保存时刷新 updatedAt，并返回实际落盘的快照。
    @discardableResult
    func save(_ conversation: Conversation) throws -> Conversation {
        try withFileLock {
            var candidate = conversation
            candidate.schemaVersion = Conversation.currentSchemaVersion
            candidate.updatedAt = Date()

            do {
                try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                encoder.dateEncodingStrategy = .iso8601
                let data = try encoder.encode(candidate)
                try data.write(to: fileURL(for: candidate.id), options: .atomic)
                return candidate
            } catch {
                throw AIError.storage
            }
        }
    }

    /// 以调用方加载时的消息集合为基线，仅更新本实例拥有的消息并追加新消息。
    /// 其他窗口追加的 user/assistant 消息不会被旧快照覆盖；replacedMessageIDs
    /// 防止重试替换掉的失败 assistant 又被当作“新增消息”合并回来。
    @discardableResult
    func mergeSave(_ conversation: Conversation,
                   baselineMessageIDs: Set<UUID>,
                   replacedMessageIDs: Set<UUID> = []) throws -> Conversation {
        try withFileLock {
            guard let current = try loadUnlocked(id: conversation.id) else {
                throw AIError.conversationNotFound
            }
            var candidate = conversation
            let localIDs = Set(conversation.messages.map(\.id))
            let remoteOnly = current.messages.filter { message in
                !baselineMessageIDs.contains(message.id)
                    && !localIDs.contains(message.id)
                    && !replacedMessageIDs.contains(message.id)
            }
            candidate.messages.append(contentsOf: remoteOnly)
            if candidate.title.isEmpty { candidate.title = current.title }
            if candidate.providerID == nil { candidate.providerID = current.providerID }
            return try saveUnlocked(candidate)
        }
    }

    private func saveUnlocked(_ conversation: Conversation) throws -> Conversation {
        var candidate = conversation
        candidate.schemaVersion = Conversation.currentSchemaVersion
        candidate.updatedAt = Date()
        do {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(candidate)
            try data.write(to: fileURL(for: candidate.id), options: .atomic)
            return candidate
        } catch {
            throw AIError.storage
        }
    }

    func load(id: UUID) throws -> Conversation? {
        try withFileLock { try loadUnlocked(id: id) }
    }

    private func loadUnlocked(id: UUID) throws -> Conversation? {
        let url = fileURL(for: id)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(Conversation.self, from: data)
        } catch let error as AIError {
            throw error
        } catch {
            throw AIError.storage
        }
    }

    func list() throws -> [ConversationSummary] {
        guard fileManager.fileExists(atPath: directoryURL.path) else { return [] }
        do {
            let urls = try fileManager.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ).filter { $0.pathExtension == "json" }

            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            var conversations: [Conversation] = []
            for url in urls {
                let data = try Data(contentsOf: url)
                let conversation = try decoder.decode(Conversation.self, from: data)
                guard conversation.id.uuidString.lowercased()
                    == url.deletingPathExtension().lastPathComponent.lowercased() else {
                    throw AIError.storage
                }
                conversations.append(conversation)
            }
            conversations.sort {
                if $0.updatedAt == $1.updatedAt { return $0.createdAt > $1.createdAt }
                return $0.updatedAt > $1.updatedAt
            }
            return conversations.map(ConversationSummary.init(conversation:))
        } catch let error as AIError {
            throw error
        } catch {
            throw AIError.storage
        }
    }

    func delete(id: UUID) throws {
        try withFileLock {
            let url = fileURL(for: id)
            guard fileManager.fileExists(atPath: url.path) else { return }
            do {
                try fileManager.removeItem(at: url)
            } catch {
                throw AIError.storage
            }
        }
    }

    private func fileURL(for id: UUID) -> URL {
        directoryURL.appendingPathComponent("\(id.uuidString).json")
    }
}
