import Foundation

struct AIMemory: Codable, Identifiable, Equatable {
    let id: UUID
    var content: String
    var scope: String
    var createdAt: Date
    var updatedAt: Date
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

    func all() -> [AIMemory] {
        guard let data = try? Data(contentsOf: fileURL),
              let items = try? decoder.decode([AIMemory].self, from: data) else { return [] }
        return items.sorted { $0.updatedAt > $1.updatedAt }
    }

    func add(content: String, scope: String = "space") throws -> AIMemory {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 4000,
              !Self.looksSecret(trimmed) else { throw AIMemoryError.rejected }
        var items = all()
        let memory = AIMemory(id: UUID(), content: trimmed, scope: scope,
                              createdAt: Date(), updatedAt: Date())
        items.append(memory)
        try save(items)
        return memory
    }

    func update(id: UUID, content: String) throws {
        guard var item = all().first(where: { $0.id == id }) else { throw AIMemoryError.notFound }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 4000,
              !Self.looksSecret(trimmed) else { throw AIMemoryError.rejected }
        item.content = trimmed
        item.updatedAt = Date()
        var items = all()
        if let index = items.firstIndex(where: { $0.id == id }) { items[index] = item }
        try save(items)
    }

    func delete(id: UUID) throws {
        var items = all()
        items.removeAll { $0.id == id }
        try save(items)
    }

    func clear() throws { try save([]) }

    func promptBlock(limit: Int = 8) -> String {
        let memories = all().prefix(limit)
        guard !memories.isEmpty else { return "" }
        return "<user_memories>\n" + memories.map { "- \($0.content)" }.joined(separator: "\n") +
            "\n</user_memories>\n" + L("ai.knowledge.memory_notice")
    }

    static func looksSecret(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        let patterns = [#"sk-[A-Za-z0-9_-]{16,}"#,
                        #"(?i)(password|api[_ -]?key|secret|verification code|otp)\s*[:=]\s*\S+"#,
                        #"(?i)bearer\s+[A-Za-z0-9._-]{12,}"#]
        return patterns.contains { pattern in
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
            return regex.firstMatch(in: text, range: range) != nil
        }
    }

    private func save(_ items: [AIMemory]) throws {
        let data = try encoder.encode(items)
        try data.write(to: fileURL, options: .atomic)
    }
}

enum AIMemoryError: LocalizedError {
    case rejected, notFound
    var errorDescription: String? {
        switch self {
        case .rejected: return L("ai.knowledge.memory.rejected")
        case .notFound: return L("ai.knowledge.memory.not_found")
        }
    }
}
