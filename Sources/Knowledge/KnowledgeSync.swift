import Foundation
import CryptoKit

struct KnowledgeSyncEnvelope: Codable, Equatable {
    let format: String
    let version: Int
    let spaceID: String
    let exportedAt: Date
    var knowledge: [KnowledgeItem]
    var memories: [AIMemory]
}

struct KnowledgeSyncImportSummary: Equatable {
    var insertedKnowledge = 0
    var updatedKnowledge = 0
    var knowledgeConflicts = 0
    var insertedMemories = 0
    var updatedMemories = 0
    var memoryConflicts = 0

    var totalChanges: Int {
        insertedKnowledge + updatedKnowledge + knowledgeConflicts +
            insertedMemories + updatedMemories + memoryConflicts
    }
}

/// Manual, encrypted file migration/merge for saved pages and explicit memories only.
/// Bookmark, visit, download, conversation, password, configuration and session data
/// are deliberately excluded. This is not an automatic iCloud sync channel.
enum KnowledgeSync {
    static let format = "pinbar.knowledge-sync"
    static let version = 1
    static let maximumPlaintextBytes = 32 * 1024 * 1024
    static let minimumPasswordLength = 12

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    static func exportPackage(
        password: String,
        spaceID: String = SpaceContext.spaceID,
        knowledgeStore: KnowledgeIndexStore = .shared,
        memoryStore: AIMemoryStore = .shared
    ) throws -> Data {
        guard password.count >= minimumPasswordLength else {
            throw KnowledgeSyncError.passwordTooShort
        }
        let knowledge = knowledgeStore.allIncludingDeleted().filter { $0.source == .savedPage }
        let memories = try memoryStore.snapshotForSync()
        let envelope = KnowledgeSyncEnvelope(
            format: format,
            version: version,
            spaceID: spaceID,
            exportedAt: Date(),
            knowledge: knowledge,
            memories: memories
        )
        let plaintext = try encoder.encode(envelope)
        guard plaintext.count <= maximumPlaintextBytes else {
            throw KnowledgeSyncError.plaintextTooLarge
        }
        return try PBBackupCrypto.encrypt(plaintext, password: password)
    }

    static func importPackage(
        _ archive: Data,
        password: String,
        spaceID: String = SpaceContext.spaceID,
        knowledgeStore: KnowledgeIndexStore = .shared,
        memoryStore: AIMemoryStore = .shared
    ) throws -> KnowledgeSyncImportSummary {
        let plaintext = try PBBackupCrypto.decrypt(archive, password: password)
        guard plaintext.count <= maximumPlaintextBytes else {
            throw KnowledgeSyncError.plaintextTooLarge
        }

        let decodedEnvelope: KnowledgeSyncEnvelope
        do {
            decodedEnvelope = try decoder.decode(KnowledgeSyncEnvelope.self, from: plaintext)
        } catch {
            throw KnowledgeSyncError.invalidPackage
        }
        let envelope = try validated(decodedEnvelope, expectedSpaceID: spaceID)

        // Load both stores and finish every collision/validation decision before the
        // first write. Wrong passwords, corrupt envelopes and stale conflicts thus
        // cannot leave a partially merged package.
        let localKnowledge = knowledgeStore.allIncludingDeleted()
        let localMemories = try memoryStore.snapshotForSync()
        let plan = try makePlan(envelope: envelope,
                                localKnowledge: localKnowledge,
                                localMemories: localMemories)

        try knowledgeStore.applySync(plan.knowledgeChanges)
        try memoryStore.applySync(plan.memoryChanges)
        return plan.summary
    }

    private static func validated(_ envelope: KnowledgeSyncEnvelope,
                                  expectedSpaceID: String) throws -> KnowledgeSyncEnvelope {
        guard envelope.format == format else { throw KnowledgeSyncError.invalidPackage }
        guard envelope.version == version else { throw KnowledgeSyncError.unsupportedVersion }
        guard SpaceContext.isValidSpaceID(envelope.spaceID),
              envelope.spaceID == expectedSpaceID else {
            throw KnowledgeSyncError.spaceMismatch
        }
        guard Set(envelope.knowledge.map(\.id)).count == envelope.knowledge.count,
              Set(envelope.memories.map(\.id)).count == envelope.memories.count else {
            throw KnowledgeSyncError.invalidPackage
        }

        var result = envelope
        for index in result.knowledge.indices {
            guard result.knowledge[index].source == .savedPage else {
                throw KnowledgeSyncError.invalidPackage
            }
            if result.knowledge[index].deleted {
                result.knowledge[index].title = ""
                result.knowledge[index].excerpt = ""
                result.knowledge[index].url = nil
            }
        }
        for index in result.memories.indices {
            if result.memories[index].deletedAt != nil {
                result.memories[index].content = ""
            } else {
                let content = result.memories[index].content
                guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      content.utf8.count <= 4000,
                      !AIMemoryStore.looksSecret(content) else {
                    throw KnowledgeSyncError.invalidPackage
                }
            }
        }
        return result
    }

    private struct MergePlan {
        var knowledgeChanges: [KnowledgeItem] = []
        var memoryChanges: [AIMemory] = []
        var summary = KnowledgeSyncImportSummary()
    }

    private static func makePlan(envelope: KnowledgeSyncEnvelope,
                                 localKnowledge: [KnowledgeItem],
                                 localMemories: [AIMemory]) throws -> MergePlan {
        var plan = MergePlan()
        var knowledgeByID: [UUID: KnowledgeItem] = [:]
        for item in localKnowledge { knowledgeByID[item.id] = item }
        let remoteKnowledgeIDs = Set(envelope.knowledge.map(\.id))

        for remote in envelope.knowledge {
            if let local = knowledgeByID[remote.id] {
                guard local.source == .savedPage else {
                    throw KnowledgeSyncError.invalidPackage
                }
                if remote.updatedAt > local.updatedAt {
                    plan.knowledgeChanges.append(remote)
                    knowledgeByID[remote.id] = remote
                    plan.summary.updatedKnowledge += 1
                } else if remote.updatedAt < local.updatedAt {
                    continue
                } else if sameKnowledgeContent(local, remote) {
                    continue
                } else {
                    let conflict = conflictCopy(remote)
                    if let existing = knowledgeByID[conflict.id] {
                        guard existing == conflict else {
                            throw KnowledgeSyncError.invalidPackage
                        }
                        continue
                    }
                    guard !remoteKnowledgeIDs.contains(conflict.id) else {
                        throw KnowledgeSyncError.invalidPackage
                    }
                    plan.knowledgeChanges.append(conflict)
                    knowledgeByID[conflict.id] = conflict
                    plan.summary.knowledgeConflicts += 1
                }
            } else {
                plan.knowledgeChanges.append(remote)
                knowledgeByID[remote.id] = remote
                plan.summary.insertedKnowledge += 1
            }
        }

        var memoriesByID: [UUID: AIMemory] = [:]
        for memory in localMemories { memoriesByID[memory.id] = memory }
        let remoteMemoryIDs = Set(envelope.memories.map(\.id))

        for remote in envelope.memories {
            if let local = memoriesByID[remote.id] {
                if remote.updatedAt > local.updatedAt {
                    plan.memoryChanges.append(remote)
                    memoriesByID[remote.id] = remote
                    plan.summary.updatedMemories += 1
                } else if remote.updatedAt < local.updatedAt {
                    continue
                } else if sameMemoryContent(local, remote) {
                    continue
                } else {
                    let conflict = conflictCopy(remote)
                    if let existing = memoriesByID[conflict.id] {
                        guard existing == conflict else {
                            throw KnowledgeSyncError.invalidPackage
                        }
                        continue
                    }
                    guard !remoteMemoryIDs.contains(conflict.id) else {
                        throw KnowledgeSyncError.invalidPackage
                    }
                    plan.memoryChanges.append(conflict)
                    memoriesByID[conflict.id] = conflict
                    plan.summary.memoryConflicts += 1
                }
            } else {
                plan.memoryChanges.append(remote)
                memoriesByID[remote.id] = remote
                plan.summary.insertedMemories += 1
            }
        }
        return plan
    }

    private static func sameKnowledgeContent(_ lhs: KnowledgeItem, _ rhs: KnowledgeItem) -> Bool {
        lhs.title == rhs.title && lhs.excerpt == rhs.excerpt &&
            lhs.url == rhs.url && lhs.deleted == rhs.deleted
    }

    private static func sameMemoryContent(_ lhs: AIMemory, _ rhs: AIMemory) -> Bool {
        lhs.content == rhs.content && lhs.scope == rhs.scope && lhs.deletedAt == rhs.deletedAt
    }

    private static func conflictCopy(_ item: KnowledgeItem) -> KnowledgeItem {
        KnowledgeItem(
            id: conflictID(originalID: item.id,
                           updatedAt: item.updatedAt,
                           contentHash: knowledgeContentHash(item)),
            source: item.source,
            title: item.title,
            url: item.url,
            excerpt: item.excerpt,
            createdAt: item.createdAt,
            updatedAt: item.updatedAt,
            deleted: item.deleted
        )
    }

    private static func conflictCopy(_ memory: AIMemory) -> AIMemory {
        AIMemory(
            id: conflictID(originalID: memory.id,
                           updatedAt: memory.updatedAt,
                           contentHash: memoryContentHash(memory)),
            content: memory.content,
            scope: memory.scope,
            createdAt: memory.createdAt,
            updatedAt: memory.updatedAt,
            deletedAt: memory.deletedAt
        )
    }

    static func conflictID(originalID: UUID, updatedAt: Date, contentHash: String) -> UUID {
        let seed = "PinBar.KnowledgeSync.Conflict.v1\n\(originalID.uuidString)\n" +
            "\(updatedAt.timeIntervalSince1970.bitPattern)\n\(contentHash)"
        let digest = SHA256.hash(data: Data(seed.utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3],
                           bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11],
                           bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    private static func knowledgeContentHash(_ item: KnowledgeItem) -> String {
        hashComponents([
            item.title,
            item.excerpt,
            item.url?.absoluteString ?? "",
            item.deleted ? "deleted" : "active"
        ])
    }

    private static func memoryContentHash(_ memory: AIMemory) -> String {
        hashComponents([
            memory.content,
            memory.scope,
            memory.deletedAt.map { String($0.timeIntervalSince1970.bitPattern) } ?? "active"
        ])
    }

    private static func hashComponents(_ components: [String]) -> String {
        var hash = SHA256()
        for component in components {
            var length = UInt64(component.utf8.count).bigEndian
            withUnsafeBytes(of: &length) { hash.update(bufferPointer: $0) }
            hash.update(data: Data(component.utf8))
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

enum KnowledgeSyncError: LocalizedError, Equatable {
    case passwordTooShort
    case plaintextTooLarge
    case invalidPackage
    case unsupportedVersion
    case spaceMismatch
    case readOnly

    var errorDescription: String? {
        switch self {
        case .passwordTooShort:
            return L("ai.knowledge.sync.error.password_too_short")
        case .plaintextTooLarge:
            return L("ai.knowledge.sync.error.too_large")
        case .invalidPackage:
            return L("ai.knowledge.sync.error.invalid_package")
        case .unsupportedVersion:
            return L("ai.knowledge.sync.error.unsupported_version")
        case .spaceMismatch:
            return L("ai.knowledge.sync.error.space_mismatch")
        case .readOnly:
            return L("ai.knowledge.sync.error.read_only")
        }
    }
}
