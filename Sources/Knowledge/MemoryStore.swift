import Foundation

struct AIMemory: Codable, Identifiable, Equatable {
    let id: UUID
    var content: String
    var scope: String
    var createdAt: Date
    var updatedAt: Date
    /// Missing in pre-tombstone JSON and decoded as nil by the synthesized decoder.
    var deletedAt: Date? = nil
}

/// Explicit memory only: no automatic inference or secret scraping.
final class AIMemoryStore {
    static let shared = AIMemoryStore()
    private let fileURL: URL
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601; return decoder
    }()
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; return encoder
    }()

    init(fileURL: URL? = nil) {
        let directory = SpaceContext.dataDirectory.appendingPathComponent("AI", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.fileURL = fileURL ?? directory.appendingPathComponent("memory.json")
    }

    /// A corrupt or unreadable file must never be replaced by an empty in-memory snapshot.
    private(set) var loadFailed = false

    func all() -> [AIMemory] {
        ((try? loadIncludingDeleted()) ?? [])
            .filter { $0.deletedAt == nil }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func allIncludingDeleted() -> [AIMemory] {
        (try? loadIncludingDeleted()) ?? []
    }

    func snapshotForSync() throws -> [AIMemory] {
        try loadIncludingDeleted()
    }

    func add(content: String, scope: String = "space") throws -> AIMemory {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 4000,
              !Self.looksSecret(trimmed) else { throw AIMemoryError.rejected }
        var items = try loadIncludingDeleted()
        let memory = AIMemory(id: UUID(), content: trimmed, scope: scope,
                              createdAt: Date(), updatedAt: Date())
        items.append(memory)
        try save(items)
        return memory
    }

    func update(id: UUID, content: String) throws {
        var items = try loadIncludingDeleted()
        guard let index = items.firstIndex(where: { $0.id == id }),
              items[index].deletedAt == nil else { throw AIMemoryError.notFound }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 4000,
              !Self.looksSecret(trimmed) else { throw AIMemoryError.rejected }
        items[index].content = trimmed
        items[index].updatedAt = Date()
        try save(items)
    }

    func delete(id: UUID) throws {
        var items = try loadIncludingDeleted()
        guard let index = items.firstIndex(where: { $0.id == id }),
              items[index].deletedAt == nil else { return }
        let now = Date()
        items[index].content = ""
        items[index].updatedAt = now
        items[index].deletedAt = now
        try save(items)
    }

    func clear() throws {
        var items = try loadIncludingDeleted()
        let now = Date()
        for index in items.indices where items[index].deletedAt == nil {
            items[index].content = ""
            items[index].updatedAt = now
            items[index].deletedAt = now
        }
        try save(items)
    }

    /// Batch entry point for validated sync plans, including remote tombstones.
    func applySync(_ changes: [AIMemory]) throws {
        guard !changes.isEmpty else { return }
        var items = try loadIncludingDeleted()
        for change in changes {
            if let index = items.firstIndex(where: { $0.id == change.id }) {
                items[index] = change
            } else {
                items.append(change)
            }
        }
        try save(items)
    }

    func promptBlock(limit: Int = 8) -> String {
        let memories = all().prefix(limit)
        guard !memories.isEmpty else { return "" }
        return "<user_memories>\n" + memories.map { "- \($0.content)" }.joined(separator: "\n") +
            "\n</user_memories>\n" + L("ai.knowledge.memory_notice")
    }

    static func looksSecret(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        let patterns = [#"sk-[A-Za-z0-9_-]{16,}"#,
                        #"\b(?:gh[pousr]|github_pat)_[A-Za-z0-9_]{20,}"#,
                        #"\bAKIA[0-9A-Z]{16}\b"#,
                        #"(?i)(password|passwd|pwd|api[_ -]?key|access[_ -]?token|secret|verification code|otp)\s*[:=]\s*\S+"#,
                        #"(?i)bearer\s+[A-Za-z0-9._-]{12,}"#]
        return patterns.contains { pattern in
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
            return regex.firstMatch(in: text, range: range) != nil
        }
    }

    private func loadIncludingDeleted() throws -> [AIMemory] {
        if loadFailed { throw AIMemoryError.loadFailed }
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        do {
            let data = try Data(contentsOf: fileURL)
            let items = try decoder.decode([AIMemory].self, from: data)
            return items
        } catch {
            loadFailed = true
            throw AIMemoryError.loadFailed
        }
    }

    private func save(_ items: [AIMemory]) throws {
        guard !loadFailed else { throw AIMemoryError.loadFailed }
        let data = try encoder.encode(items)
        try data.write(to: fileURL, options: .atomic)
    }
}

enum AIMemoryError: LocalizedError {
    case rejected, notFound, loadFailed
    var errorDescription: String? {
        switch self {
        case .rejected: return L("ai.knowledge.memory.rejected")
        case .notFound: return L("ai.knowledge.memory.not_found")
        case .loadFailed: return L("ai.knowledge.memory.load_failed")
        }
    }
}
