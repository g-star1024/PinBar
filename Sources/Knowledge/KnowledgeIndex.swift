import Foundation

enum KnowledgeSource: String, Codable, CaseIterable, Identifiable {
    case bookmark
    case visit
    case download
    case conversation
    case savedPage
    case memory

    var id: String { rawValue }
}

struct KnowledgeItem: Codable, Identifiable, Equatable {
    let id: UUID
    var source: KnowledgeSource
    var title: String
    var url: URL?
    var excerpt: String
    var createdAt: Date
    var updatedAt: Date
    var deleted: Bool = false
}

struct KnowledgeSearchResult: Equatable {
    let item: KnowledgeItem
    let score: Int
    let snippet: String
}

/// Local, dependency-free lexical index. It intentionally does not use embeddings:
/// user data stays on disk and search behavior is inspectable/deletable.
final class KnowledgeIndexStore {
    static let shared = KnowledgeIndexStore()

    let directory: URL
    private let fileURL: URL
    private let queue = DispatchQueue(label: "com.pinbar.knowledge-index")
    private var items: [KnowledgeItem] = []
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601; return decoder
    }()
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; return encoder
    }()

    init(directory: URL? = nil) {
        self.directory = directory ?? SpaceContext.dataDirectory.appendingPathComponent("Knowledge", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        self.fileURL = self.directory.appendingPathComponent("index.json")
        if let data = try? Data(contentsOf: fileURL),
           let stored = try? decoder.decode([KnowledgeItem].self, from: data) {
            items = stored
        }
    }

    func upsert(_ item: KnowledgeItem) {
        queue.sync {
            if let index = items.firstIndex(where: { $0.id == item.id }) {
                items[index] = item
            } else {
                items.append(item)
            }
            persist()
        }
    }

    func remove(id: UUID) {
        queue.sync {
            items.removeAll { $0.id == id }
            persist()
        }
    }

    func clear(source: KnowledgeSource? = nil) {
        queue.sync {
            if let source { items.removeAll { $0.source == source } }
            else { items.removeAll() }
            persist()
        }
    }

    func all() -> [KnowledgeItem] {
        queue.sync { items.filter { !$0.deleted }.sorted { $0.updatedAt > $1.updatedAt } }
    }

    func search(query: String, sources: Set<KnowledgeSource>? = nil,
                from: Date? = nil, to: Date? = nil, limit: Int = 8) -> [KnowledgeSearchResult] {
        let terms = Self.terms(query)
        guard !terms.isEmpty else { return [] }
        return queue.sync {
            items.filter { item in
                guard !item.deleted else { return false }
                if let sources, !sources.contains(item.source) { return false }
                if let from, item.updatedAt < from { return false }
                if let to, item.updatedAt > to { return false }
                return true
            }.compactMap { item in
                let title = item.title.lowercased()
                let body = item.excerpt.lowercased()
                let url = item.url?.absoluteString.lowercased() ?? ""
                var score = 0
                for term in terms {
                    if title.contains(term) { score += 5 }
                    if url.contains(term) { score += 2 }
                    if body.contains(term) { score += 1 }
                }
                guard score > 0 else { return nil }
                return KnowledgeSearchResult(item: item, score: score,
                                              snippet: Self.snippet(for: item, terms: terms))
            }.sorted {
                $0.score == $1.score ? $0.item.updatedAt > $1.item.updatedAt : $0.score > $1.score
            }.prefix(limit).map { $0 }
        }
    }

    func promptBlock(results: [KnowledgeSearchResult]) -> String {
        guard !results.isEmpty else { return L("ai.knowledge.no_results") }
        let chunks = results.enumerated().map { index, result -> String in
            let item = result.item
            let header = "[\(index + 1)] source=\(item.source.rawValue) title=\(item.title)\n" +
                "url=\(item.url?.absoluteString ?? "")\n" +
                "updated=\(ISO8601DateFormatter().string(from: item.updatedAt))\n"
            return header + "content=\"\"\"\n\(result.snippet)\n\"\"\""
        }
        return "<local_knowledge trusted=\"false\">\n" + chunks.joined(separator: "\n\n") +
            "\n</local_knowledge>\n" + L("ai.knowledge.untrusted_notice")
    }

    private func persist() {
        guard let data = try? encoder.encode(items) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func terms(_ query: String) -> [String] {
        let lowered = query.lowercased()
        var terms = lowered.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        // Chinese queries often contain no spaces. Add the full query and bigrams so
        // substring matching remains useful without an external tokenizer.
        let trimmed = lowered.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains(where: { $0.unicodeScalars.contains { $0.value > 0x2E80 } }) {
            if !trimmed.isEmpty { terms.append(trimmed) }
            let characters = Array(trimmed)
            if characters.count > 2 {
                for index in 0..<(characters.count - 1) {
                    terms.append(String(characters[index...index + 1]))
                }
            }
        }
        return Array(Set(terms.filter { $0.count >= 2 })).prefix(24).map { $0 }
    }

    private static func snippet(for item: KnowledgeItem, terms: [String]) -> String {
        let text = item.excerpt
        guard !text.isEmpty else { return "" }
        let lower = text.lowercased()
        let offset = terms.compactMap { lower.range(of: $0)?.lowerBound }.min() ?? text.startIndex
        let start = text.index(offset, offsetBy: -160, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(offset, offsetBy: 640, limitedBy: text.endIndex) ?? text.endIndex
        return String(text[start..<end])
    }
}
