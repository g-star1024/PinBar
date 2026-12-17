import Foundation
import CryptoKit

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

enum KnowledgeUpsertResult: Equatable {
    case inserted
    case updated
    case resurrected
    case unchanged
    case rejectedStale
    case rejectedTombstone
    case ignoredReadOnly
}

struct KnowledgeSearchResult: Equatable {
    let item: KnowledgeItem
    let score: Int
    let snippet: String
}

enum KnowledgeSemanticSearchOutcome: Equatable {
    case available([KnowledgeSearchResult])
    case unavailable
}

struct KnowledgeHybridSearchOutcome: Equatable {
    let results: [KnowledgeSearchResult]
    let semanticAvailable: Bool
}

struct KnowledgeCrossSpaceSearchOutcome {
    let matches: [(spaceID: String, result: KnowledgeSearchResult)]
    let semanticAvailable: Bool
}

/// Local lexical index with an optional, explicitly requested local vector index.
/// User data stays on disk and search behavior is inspectable/deletable.
final class KnowledgeIndexStore {
    static let shared = KnowledgeIndexStore()

    let directory: URL
    private let fileURL: URL
    private let semanticIndex: KnowledgeSemanticIndex
    private let queue = DispatchQueue(label: "com.pinbar.knowledge-index")
    private let embeddingProvider: () -> KnowledgeSentenceEmbedding?
    private let isReadOnly: Bool
    private lazy var sentenceEmbedding: KnowledgeSentenceEmbedding? = embeddingProvider()
    private var items: [KnowledgeItem] = []
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601; return decoder
    }()
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; return encoder
    }()

    init(directory: URL? = nil,
         embeddingProvider: @escaping () -> KnowledgeSentenceEmbedding? = KnowledgeSemanticEmbedding.simplifiedChinese,
         readOnly: Bool = false) {
        self.directory = directory ?? SpaceContext.dataDirectory.appendingPathComponent("Knowledge", isDirectory: true)
        self.isReadOnly = readOnly
        if !readOnly {
            try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        }
        self.fileURL = self.directory.appendingPathComponent("index.json")
        self.semanticIndex = KnowledgeSemanticIndex(directory: self.directory)
        self.embeddingProvider = embeddingProvider
        if let data = try? Data(contentsOf: fileURL),
           let stored = try? decoder.decode([KnowledgeItem].self, from: data) {
            items = stored
        }
        semanticIndex.removeMissing(validIDs: Set(items.filter { !$0.deleted }.map(\.id)))
        if !readOnly { semanticIndex.saveIfNeeded() }
    }

    @discardableResult
    func upsert(_ item: KnowledgeItem,
                allowTombstoneResurrection: Bool = false) -> KnowledgeUpsertResult {
        queue.sync {
            guard !isReadOnly else { return .ignoredReadOnly }
            let previous = items.first { $0.id == item.id }
            if let previous {
                if previous.deleted {
                    // Rebuilt bookmark/visit/download/conversation records are old source
                    // snapshots and must never erase an explicit deletion. Only a new user
                    // savePage action may replace its same-ID tombstone.
                    guard allowTombstoneResurrection else { return .rejectedTombstone }
                } else if item.updatedAt < previous.updatedAt {
                    return .rejectedStale
                } else if item.updatedAt == previous.updatedAt {
                    return item == previous ? .unchanged : .rejectedStale
                }
            }

            if let index = items.firstIndex(where: { $0.id == item.id }) {
                items[index] = item
            } else {
                items.append(item)
            }
            if item.deleted || previous?.title != item.title || previous?.excerpt != item.excerpt {
                semanticIndex.remove(id: item.id)
            } else if previous?.updatedAt != item.updatedAt {
                semanticIndex.touchUpdatedAt(id: item.id, updatedAt: item.updatedAt)
            }
            persist()
            semanticIndex.saveIfNeeded()
            if previous?.deleted == true { return .resurrected }
            return previous == nil ? .inserted : .updated
        }
    }

    /// One atomic file write for a fully validated sync merge. Unlike general upserts,
    /// this may apply newer remote deletions and deterministic conflict copies.
    func applySync(_ changes: [KnowledgeItem]) throws {
        try queue.sync {
            guard !isReadOnly else { throw KnowledgeSyncError.readOnly }
            guard !changes.isEmpty else { return }
            guard changes.allSatisfy({ $0.source == .savedPage }) else {
                throw KnowledgeSyncError.invalidPackage
            }
            var updatedItems = items
            for change in changes {
                if let index = updatedItems.firstIndex(where: { $0.id == change.id }) {
                    updatedItems[index] = change
                } else {
                    updatedItems.append(change)
                }
            }
            let data = try encoder.encode(updatedItems)
            try data.write(to: fileURL, options: .atomic)
            items = updatedItems
            for change in changes { semanticIndex.remove(id: change.id) }
            semanticIndex.removeMissing(validIDs: Set(items.filter { !$0.deleted }.map(\.id)))
            semanticIndex.saveIfNeeded()
        }
    }

    func remove(id: UUID) {
        queue.sync {
            guard !isReadOnly,
                  let index = items.firstIndex(where: { $0.id == id }) else { return }
            if !items[index].deleted {
                items[index] = Self.tombstone(items[index], updatedAt: Date())
            }
            semanticIndex.remove(id: id)
            persist()
            semanticIndex.saveIfNeeded()
        }
    }

    func clear(source: KnowledgeSource? = nil) {
        queue.sync {
            guard !isReadOnly else { return }
            let now = Date()
            for index in items.indices where !items[index].deleted && (source == nil || items[index].source == source) {
                semanticIndex.remove(id: items[index].id)
                items[index] = Self.tombstone(items[index], updatedAt: now)
            }
            semanticIndex.removeMissing(validIDs: Set(items.filter { !$0.deleted }.map(\.id)))
            persist()
            semanticIndex.saveIfNeeded()
        }
    }

    func all() -> [KnowledgeItem] {
        queue.sync { items.filter { !$0.deleted }.sorted { $0.updatedAt > $1.updatedAt } }
    }

    /// Includes content-free deletion records for manual sync. Not for search or display.
    func allIncludingDeleted() -> [KnowledgeItem] {
        queue.sync { items.sorted { $0.updatedAt > $1.updatedAt } }
    }

    private static func tombstone(_ item: KnowledgeItem, updatedAt: Date) -> KnowledgeItem {
        var result = item
        result.title = ""
        result.excerpt = ""
        result.url = nil
        result.updatedAt = updatedAt
        result.deleted = true
        return result
    }

    static func searchAllSpaces(query: String, limit: Int = 8) -> [(spaceID: String, result: KnowledgeSearchResult)] {
        allSpaceDirectories().flatMap { spaceID, directory in
            let store = KnowledgeIndexStore(directory: directory.appendingPathComponent("Knowledge", isDirectory: true),
                                            readOnly: true)
            return store.search(query: query, limit: limit).map { (spaceID, $0) }
        }.sorted { $0.1.item.updatedAt > $1.1.item.updatedAt }.prefix(max(0, limit)).map { $0 }
    }

    static func hybridSearchAllSpaces(
        query: String, limit: Int = 8,
        embeddingProvider: @escaping () -> KnowledgeSentenceEmbedding? = KnowledgeSemanticEmbedding.simplifiedChinese
    ) -> KnowledgeCrossSpaceSearchOutcome {
        var matches: [(String, KnowledgeSearchResult)] = []
        var semanticAvailable = true
        for (spaceID, directory) in allSpaceDirectories() {
            let store = KnowledgeIndexStore(
                directory: directory.appendingPathComponent("Knowledge", isDirectory: true),
                embeddingProvider: embeddingProvider, readOnly: true)
            let outcome = store.hybridSearch(query: query, limit: limit)
            semanticAvailable = semanticAvailable && outcome.semanticAvailable
            matches.append(contentsOf: outcome.results.map { (spaceID, $0) })
        }
        let ranked = matches.sorted {
            $0.1.score == $1.1.score
                ? $0.1.item.updatedAt > $1.1.item.updatedAt
                : $0.1.score > $1.1.score
        }
        return KnowledgeCrossSpaceSearchOutcome(matches: Array(ranked.prefix(max(0, limit))),
                                                 semanticAvailable: semanticAvailable)
    }

    private static func allSpaceDirectories() -> [(String, URL)] {
        spaceDirectories(currentID: SpaceContext.spaceID,
                         currentRoot: SpaceContext.dataDirectory,
                         registryRoot: SpaceContext.registryDirectory)
    }

    /// Explicit cross-space search only. IDs are validated and paths are direct
    /// children of the fixed registry root; no caller-supplied path is accepted.
    static func spaceDirectories(currentID: String, currentRoot: URL,
                                 registryRoot: URL,
                                 fileManager: FileManager = .default) -> [(String, URL)] {
        let defaultRoot = registryRoot.deletingLastPathComponent()
        var result: [(String, URL)] = []
        var seen = Set<String>()
        func append(_ id: String, _ root: URL) {
            guard SpaceContext.isValidSpaceID(id), seen.insert(id).inserted else { return }
            result.append((id, root))
        }
        append(currentID, currentRoot)
        append(SpaceContext.defaultSpaceID, defaultRoot)
        let children = (try? fileManager.contentsOfDirectory(
            at: registryRoot, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let id = child.lastPathComponent
            guard id != SpaceContext.defaultSpaceID,
                  (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            append(id, child)
        }
        return result
    }

    func search(query: String, sources: Set<KnowledgeSource>? = nil,
                from: Date? = nil, to: Date? = nil, limit: Int = 8) -> [KnowledgeSearchResult] {
        let terms = Self.terms(query)
        guard !terms.isEmpty else { return [] }
        return queue.sync {
            lexicalResults(terms: terms, sources: sources,
                           from: from, to: to, limit: limit)
        }
    }

    func semanticSearch(query: String, sources: Set<KnowledgeSource>? = nil,
                        from: Date? = nil, to: Date? = nil,
                        limit: Int = 8) -> KnowledgeSemanticSearchOutcome {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .available([]) }
        return queue.sync {
            guard let semantic = semanticResults(query: trimmed, sources: sources,
                                                 from: from, to: to, limit: limit) else {
                return .unavailable
            }
            return .available(semantic)
        }
    }

    /// Reciprocal-rank fusion keeps lexical and vector scales separate. If the
    /// local model is unavailable, `semanticAvailable` is false and only the
    /// ordinary lexical results are returned.
    func hybridSearch(query: String, sources: Set<KnowledgeSource>? = nil,
                      from: Date? = nil, to: Date? = nil,
                      limit: Int = 8) -> KnowledgeHybridSearchOutcome {
        let safeLimit = max(0, limit)
        let terms = Self.terms(query)
        return queue.sync {
            let recallLimit = max(20, min(safeLimit, 10_000) * 2)
            let lexical = terms.isEmpty ? [] : lexicalResults(
                terms: terms, sources: sources, from: from, to: to,
                limit: recallLimit)
            guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let semantic = semanticResults(query: query, sources: sources,
                                                 from: from, to: to, limit: recallLimit) else {
                return KnowledgeHybridSearchOutcome(results: Array(lexical.prefix(safeLimit)),
                                                     semanticAvailable: false)
            }
            var ranks: [UUID: (lexical: Int?, semantic: Int?)] = [:]
            for (index, result) in lexical.enumerated() {
                ranks[result.item.id, default: (nil, nil)].lexical = index
            }
            for (index, result) in semantic.enumerated() {
                ranks[result.item.id, default: (nil, nil)].semantic = index
            }
            let fused = ranks.compactMap { id, rank -> KnowledgeSearchResult? in
                guard let item = items.first(where: { $0.id == id }) else { return nil }
                var score = 0.0
                if let lexicalRank = rank.lexical { score += 1.0 / Double(60 + lexicalRank + 1) }
                if let semanticRank = rank.semantic { score += 1.0 / Double(60 + semanticRank + 1) }
                return KnowledgeSearchResult(
                    item: item,
                    score: Int((score * 1_000_000).rounded()),
                    snippet: Self.snippet(for: item, terms: terms))
            }.sorted {
                $0.score == $1.score
                    ? $0.item.updatedAt > $1.item.updatedAt
                    : $0.score > $1.score
            }.prefix(safeLimit).map { $0 }
            return KnowledgeHybridSearchOutcome(results: fused, semanticAvailable: true)
        }
    }

    private func lexicalResults(terms: [String], sources: Set<KnowledgeSource>?,
                                from: Date?, to: Date?, limit: Int) -> [KnowledgeSearchResult] {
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
        }.prefix(max(0, limit)).map { $0 }
    }

    /// Returns nil only when local semantic encoding is unavailable. Individual
    /// items that cannot be encoded are skipped rather than replaced by matches.
    private func semanticResults(query: String, sources: Set<KnowledgeSource>?,
                                 from: Date?, to: Date?, limit: Int) -> [KnowledgeSearchResult]? {
        defer { if !isReadOnly { semanticIndex.saveIfNeeded() } }
        let activeIDs = Set(items.filter { !$0.deleted }.map(\.id))
        semanticIndex.removeMissing(validIDs: activeIDs)
        guard let embedding = sentenceEmbedding,
              embedding.dimension > 0,
              let queryVector = embedding.vector(for: query),
              queryVector.count == embedding.dimension else { return nil }
        let model = embedding.modelIdentifier
        let dimension = embedding.dimension
        semanticIndex.removeIncompatible(model: model, dimension: dimension)

        let candidates = items.filter { item in
            guard activeIDs.contains(item.id) else { return false }
            if let sources, !sources.contains(item.source) { return false }
            if let from, item.updatedAt < from { return false }
            if let to, item.updatedAt > to { return false }
            return true
        }
        let terms = Self.terms(query)
        var scored: [KnowledgeSearchResult] = []
        for item in candidates {
            let text = KnowledgeSemanticIndex.embeddingText(title: item.title, excerpt: item.excerpt)
            let hash = KnowledgeSemanticIndex.contentHash(embeddingText: text)
            var entry = semanticIndex.entry(for: item.id)
            if entry?.contentHash != hash || entry?.model != model ||
                entry?.dimension != dimension || entry?.vector.count != dimension {
                guard let vector = embedding.vector(for: text), vector.count == dimension else { continue }
                let newEntry = KnowledgeSemanticEntry(id: item.id, updatedAt: item.updatedAt,
                                                      dimension: dimension, model: model,
                                                      contentHash: hash, vector: vector)
                semanticIndex.set(newEntry)
                entry = newEntry
            } else if entry?.updatedAt != item.updatedAt {
                semanticIndex.touchUpdatedAt(id: item.id, updatedAt: item.updatedAt)
                entry?.updatedAt = item.updatedAt
            }
            guard let vector = entry?.vector,
                  let similarity = Self.cosineSimilarity(queryVector, vector),
                  similarity >= Self.minimumSemanticSimilarity else { continue }
            let score = Int((similarity * 10_000).rounded())
            scored.append(KnowledgeSearchResult(
                item: item, score: score,
                snippet: Self.snippet(for: item, terms: terms)))
        }
        return scored.sorted {
            $0.score == $1.score
                ? $0.item.updatedAt > $1.item.updatedAt
                : $0.score > $1.score
        }.prefix(max(0, limit)).map { $0 }
    }

    private static let minimumSemanticSimilarity = 0.20

    private static func cosineSimilarity(_ lhs: [Double], _ rhs: [Double]) -> Double? {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return nil }
        var dot = 0.0
        var lhsNorm = 0.0
        var rhsNorm = 0.0
        for (left, right) in zip(lhs, rhs) {
            dot += left * right
            lhsNorm += left * left
            rhsNorm += right * right
        }
        guard lhsNorm > 0, rhsNorm > 0 else { return nil }
        return dot / sqrt(lhsNorm * rhsNorm)
    }

    /// Explicit user action only. Do not call this for every page load.
    @discardableResult
    func savePage(title: String, url: URL?, text: String) -> KnowledgeItem {
        let cleanURL = url.flatMap { original -> URL? in
            var components = URLComponents(url: original, resolvingAgainstBaseURL: false)
            components?.query = nil
            components?.fragment = nil
            return components?.url
        }
        let (redacted, _) = AIBrowserContentSanitizer.redact(text)
        let normalized = String(redacted.utf8.prefix(48_000)) ?? redacted
        let now = Date()
        let stableID = Self.stablePageID(url: cleanURL, title: title)
        let existing = queue.sync { items.first { $0.source == .savedPage && $0.id == stableID } }
        let item = KnowledgeItem(id: stableID, source: .savedPage,
                                 title: title.isEmpty ? (cleanURL?.host ?? "Saved page") : title,
                                 url: cleanURL, excerpt: normalized,
                                 createdAt: existing?.createdAt ?? now, updatedAt: now)
        upsert(item, allowTombstoneResurrection: true)
        return item
    }

    private static func stablePageID(url: URL?, title: String) -> UUID {
        let seed = "saved-page:" + (url?.absoluteString ?? "untitled:\(title)")
        let digest = SHA256.hash(data: Data(seed.utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3],
                           bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11],
                           bytes[12], bytes[13], bytes[14], bytes[15]))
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
        guard !isReadOnly, let data = try? encoder.encode(items) else { return }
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
