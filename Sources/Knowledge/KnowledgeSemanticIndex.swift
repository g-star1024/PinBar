import Foundation
import CryptoKit
import NaturalLanguage

/// A local sentence encoder. Tests can inject a deterministic implementation;
/// production uses NaturalLanguage only and never sends text off-device.
protocol KnowledgeSentenceEmbedding: AnyObject {
    var modelIdentifier: String { get }
    var dimension: Int { get }
    func vector(for text: String) -> [Double]?
}

enum KnowledgeSemanticEmbedding {
    static func simplifiedChinese() -> KnowledgeSentenceEmbedding? {
        NLEmbedding.sentenceEmbedding(for: .simplifiedChinese)
    }
}

extension NLEmbedding: KnowledgeSentenceEmbedding {
    var modelIdentifier: String {
        "natural-language.sentence.zh-Hans.revision-\(revision)"
    }
}

struct KnowledgeSemanticEntry: Codable {
    let id: UUID
    var updatedAt: Date
    let dimension: Int
    let model: String
    let contentHash: String
    let vector: [Double]
}

/// Persistent vectors live beside index.json. All mutation is confined to the
/// owning KnowledgeIndexStore serial queue; this type has no independent I/O.
final class KnowledgeSemanticIndex {
    static let fileName = "semantic-index.json"
    private static let formatVersion = 1

    private struct Disk: Codable {
        let version: Int
        let entries: [KnowledgeSemanticEntry]
    }

    let fileURL: URL
    private(set) var entries: [UUID: KnowledgeSemanticEntry] = [:]
    private var needsSave = false

    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    init(directory: URL) {
        fileURL = directory.appendingPathComponent(Self.fileName)
        guard let data = try? Data(contentsOf: fileURL),
              let disk = try? decoder.decode(Disk.self, from: data),
              disk.version == Self.formatVersion else { return }
        for entry in disk.entries { entries[entry.id] = entry }
    }

    func entry(for id: UUID) -> KnowledgeSemanticEntry? { entries[id] }

    func set(_ entry: KnowledgeSemanticEntry) {
        entries[entry.id] = entry
        needsSave = true
    }

    func touchUpdatedAt(id: UUID, updatedAt: Date) {
        guard var entry = entries[id], entry.updatedAt != updatedAt else { return }
        entry.updatedAt = updatedAt
        entries[id] = entry
        needsSave = true
    }

    @discardableResult
    func remove(id: UUID) -> Bool {
        guard entries.removeValue(forKey: id) != nil else { return false }
        needsSave = true
        return true
    }

    @discardableResult
    func removeAll() -> Bool {
        guard !entries.isEmpty else { return false }
        entries.removeAll()
        needsSave = true
        return true
    }

    /// Drops vectors whose source item is absent or deleted, even when the
    /// current search uses source/date filters that would otherwise hide them.
    func removeMissing(validIDs: Set<UUID>) {
        for id in entries.keys where !validIDs.contains(id) {
            entries.removeValue(forKey: id)
            needsSave = true
        }
    }

    func removeIncompatible(model: String, dimension: Int) {
        for (id, entry) in entries where entry.model != model || entry.dimension != dimension {
            entries.removeValue(forKey: id)
            needsSave = true
        }
    }

    func saveIfNeeded() {
        guard needsSave else { return }
        let disk = Disk(version: Self.formatVersion,
                        entries: entries.values.sorted { $0.id.uuidString < $1.id.uuidString })
        do {
            let data = try encoder.encode(disk)
            try data.write(to: fileURL, options: .atomic)
            needsSave = false
        } catch {
            // The in-memory index remains usable; a later mutation can retry.
        }
    }

    static func embeddingText(title: String, excerpt: String) -> String {
        let titlePrefix = String(title.prefix(500))
        let bodyPrefix = String(excerpt.prefix(4_000))
        return titlePrefix + "\n" + bodyPrefix
    }

    static func contentHash(embeddingText: String) -> String {
        let digest = SHA256.hash(data: Data(embeddingText.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
