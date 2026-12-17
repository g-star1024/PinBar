import XCTest
@testable import PinBar

final class KnowledgeSyncTests: XCTestCase {
    private let password = "knowledge-sync-test-password"
    private let spaceID = "default"
    private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
    private var rootDirectory: URL!

    override func setUpWithError() throws {
        rootDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KnowledgeSyncTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: rootDirectory)
    }

    func testEncryptedRoundTripAndScope() throws {
        let source = makeEnvironment()
        let activeID = UUID()
        let deletedID = UUID()
        let excludedID = UUID()
        source.knowledge.upsert(makeItem(id: activeID, source: .savedPage,
                                         title: "Active saved page", updatedAt: fixedDate))
        source.knowledge.upsert(makeItem(id: deletedID, source: .savedPage,
                                         title: "Deleted saved page", updatedAt: fixedDate))
        source.knowledge.remove(id: deletedID)
        source.knowledge.upsert(makeItem(id: excludedID, source: .bookmark,
                                         title: "Excluded bookmark", updatedAt: fixedDate))

        let activeMemory = try source.memory.add(content: "active memory")
        let deletedMemory = try source.memory.add(content: "deleted memory")
        try source.memory.delete(id: deletedMemory.id)

        let archive = try KnowledgeSync.exportPackage(
            password: password,
            spaceID: spaceID,
            knowledgeStore: source.knowledge,
            memoryStore: source.memory
        )
        let plaintext = try PBBackupCrypto.decryptForTesting(archive, password: password)
        let envelope = try JSONDecoder.knowledgeSyncTestDecoder.decode(
            KnowledgeSyncEnvelope.self, from: plaintext
        )
        XCTAssertEqual(envelope.format, KnowledgeSync.format)
        XCTAssertEqual(envelope.version, 1)
        XCTAssertEqual(envelope.spaceID, spaceID)
        XCTAssertEqual(Set(envelope.knowledge.map(\.id)), [activeID, deletedID])
        XCTAssertTrue(envelope.knowledge.allSatisfy { $0.source == .savedPage })
        XCTAssertEqual(Set(envelope.memories.map(\.id)), [activeMemory.id, deletedMemory.id])
        XCTAssertNotNil(envelope.memories.first(where: { $0.id == deletedMemory.id })?.deletedAt)

        let target = makeEnvironment()
        let summary = try KnowledgeSync.importPackage(
            archive,
            password: password,
            spaceID: spaceID,
            knowledgeStore: target.knowledge,
            memoryStore: target.memory
        )
        XCTAssertEqual(summary.insertedKnowledge, 2)
        XCTAssertEqual(summary.insertedMemories, 2)
        XCTAssertEqual(Set(target.knowledge.allIncludingDeleted().map(\.id)), [activeID, deletedID])
        XCTAssertEqual(Set(target.memory.allIncludingDeleted().map(\.id)),
                       [activeMemory.id, deletedMemory.id])
        XCTAssertEqual(target.knowledge.all().count, 1)
        XCTAssertEqual(target.memory.all().count, 1)
    }

    func testCrossSpacePackageIsRejectedBeforeMerge() throws {
        let target = makeEnvironment()
        let item = makeItem(source: .savedPage, title: "other space", updatedAt: fixedDate)
        let envelope = makeEnvelope(spaceID: UUID().uuidString.lowercased(), knowledge: [item])
        let archive = try makeArchive(envelope, password: password)

        XCTAssertThrowsError(try KnowledgeSync.importPackage(
            archive,
            password: password,
            spaceID: spaceID,
            knowledgeStore: target.knowledge,
            memoryStore: target.memory
        )) { error in
            XCTAssertEqual(error as? KnowledgeSyncError, .spaceMismatch)
        }
        XCTAssertTrue(target.knowledge.allIncludingDeleted().isEmpty)
        XCTAssertTrue(target.memory.allIncludingDeleted().isEmpty)
    }

    func testStaleRemoteCopiesCannotResurrectNewDeletions() throws {
        let target = makeEnvironment()
        let knowledgeID = UUID()
        let memoryID = UUID()
        target.knowledge.upsert(makeItem(id: knowledgeID, source: .savedPage,
                                         title: "local", updatedAt: fixedDate))
        target.knowledge.remove(id: knowledgeID)
        try target.memory.applySync([
            makeMemory(id: memoryID, content: "local", updatedAt: fixedDate)
        ])
        try target.memory.delete(id: memoryID)

        let staleDate = Date(timeIntervalSince1970: 1_600_000_000)
        let remoteItem = makeItem(id: knowledgeID, source: .savedPage,
                                  title: "stale resurrection", updatedAt: staleDate)
        let remoteMemory = makeMemory(id: memoryID, content: "stale resurrection",
                                      updatedAt: staleDate)
        let archive = try makeArchive(makeEnvelope(knowledge: [remoteItem],
                                                   memories: [remoteMemory]),
                                      password: password)
        let summary = try KnowledgeSync.importPackage(
            archive,
            password: password,
            spaceID: spaceID,
            knowledgeStore: target.knowledge,
            memoryStore: target.memory
        )

        XCTAssertEqual(summary.totalChanges, 0)
        let item = try XCTUnwrap(target.knowledge.allIncludingDeleted().first)
        XCTAssertTrue(item.deleted)
        XCTAssertEqual(item.title, "")
        XCTAssertEqual(item.excerpt, "")
        XCTAssertNil(item.url)
        let memory = try XCTUnwrap(target.memory.allIncludingDeleted().first)
        XCTAssertNotNil(memory.deletedAt)
        XCTAssertEqual(memory.content, "")
        XCTAssertTrue(target.knowledge.all().isEmpty)
        XCTAssertTrue(target.memory.all().isEmpty)
    }

    func testEqualTimestampConflictIsDeterministicAndRepeatedImportIsStable() throws {
        let target = makeEnvironment()
        let knowledgeID = UUID()
        let memoryID = UUID()
        let localItem = makeItem(id: knowledgeID, source: .savedPage,
                                 title: "local title", excerpt: "local excerpt",
                                 updatedAt: fixedDate)
        let localMemory = makeMemory(id: memoryID, content: "local memory",
                                     updatedAt: fixedDate)
        target.knowledge.upsert(localItem)
        try target.memory.applySync([localMemory])

        let remoteItem = makeItem(id: knowledgeID, source: .savedPage,
                                  title: "remote title", excerpt: "remote excerpt",
                                  updatedAt: fixedDate)
        let remoteMemory = makeMemory(id: memoryID, content: "remote memory",
                                      updatedAt: fixedDate)
        let archive = try makeArchive(makeEnvelope(knowledge: [remoteItem],
                                                   memories: [remoteMemory]),
                                      password: password)
        let first = try KnowledgeSync.importPackage(
            archive,
            password: password,
            spaceID: spaceID,
            knowledgeStore: target.knowledge,
            memoryStore: target.memory
        )
        XCTAssertEqual(first.knowledgeConflicts, 1)
        XCTAssertEqual(first.memoryConflicts, 1)

        let knowledgeAfterFirst = target.knowledge.allIncludingDeleted()
        let memoriesAfterFirst = target.memory.allIncludingDeleted()
        XCTAssertEqual(knowledgeAfterFirst.count, 2)
        XCTAssertEqual(memoriesAfterFirst.count, 2)
        XCTAssertEqual(knowledgeAfterFirst.first(where: { $0.id == knowledgeID })?.title,
                       "local title")
        XCTAssertEqual(memoriesAfterFirst.first(where: { $0.id == memoryID })?.content,
                       "local memory")
        let knowledgeConflictID = try XCTUnwrap(knowledgeAfterFirst.first { $0.id != knowledgeID }?.id)
        let memoryConflictID = try XCTUnwrap(memoriesAfterFirst.first { $0.id != memoryID }?.id)
        XCTAssertEqual(knowledgeAfterFirst.first(where: { $0.id == knowledgeConflictID })?.title,
                       "remote title")
        XCTAssertEqual(memoriesAfterFirst.first(where: { $0.id == memoryConflictID })?.content,
                       "remote memory")

        let second = try KnowledgeSync.importPackage(
            archive,
            password: password,
            spaceID: spaceID,
            knowledgeStore: target.knowledge,
            memoryStore: target.memory
        )
        XCTAssertEqual(second.totalChanges, 0)
        XCTAssertEqual(target.knowledge.allIncludingDeleted().count, 2)
        XCTAssertEqual(target.memory.allIncludingDeleted().count, 2)
        XCTAssertEqual(Set(target.knowledge.allIncludingDeleted().map(\.id)),
                       [knowledgeID, knowledgeConflictID])
        XCTAssertEqual(Set(target.memory.allIncludingDeleted().map(\.id)),
                       [memoryID, memoryConflictID])
    }

    func testWrongPasswordCorruptArchiveAndInvalidScopeDoNotPartiallyMerge() throws {
        let target = makeEnvironment()
        let item = makeItem(source: .savedPage, title: "valid new item", updatedAt: fixedDate)
        let memory = makeMemory(content: "valid new memory", updatedAt: fixedDate)
        let archive = try makeArchive(makeEnvelope(knowledge: [item], memories: [memory]),
                                      password: password)

        XCTAssertThrowsError(try KnowledgeSync.importPackage(
            archive,
            password: "different-password-123",
            spaceID: spaceID,
            knowledgeStore: target.knowledge,
            memoryStore: target.memory
        ))
        XCTAssertTrue(target.knowledge.allIncludingDeleted().isEmpty)
        XCTAssertTrue(target.memory.allIncludingDeleted().isEmpty)

        var corrupted = archive
        corrupted[corrupted.count - 1] ^= 0xFF
        XCTAssertThrowsError(try KnowledgeSync.importPackage(
            corrupted,
            password: password,
            spaceID: spaceID,
            knowledgeStore: target.knowledge,
            memoryStore: target.memory
        ))
        XCTAssertTrue(target.knowledge.allIncludingDeleted().isEmpty)
        XCTAssertTrue(target.memory.allIncludingDeleted().isEmpty)

        let excluded = makeItem(source: .bookmark, title: "forbidden bookmark",
                                updatedAt: fixedDate)
        let invalidArchive = try makeArchive(
            makeEnvelope(knowledge: [item, excluded], memories: [memory]),
            password: password
        )
        XCTAssertThrowsError(try KnowledgeSync.importPackage(
            invalidArchive,
            password: password,
            spaceID: spaceID,
            knowledgeStore: target.knowledge,
            memoryStore: target.memory
        )) { error in
            XCTAssertEqual(error as? KnowledgeSyncError, .invalidPackage)
        }
        XCTAssertTrue(target.knowledge.allIncludingDeleted().isEmpty)
        XCTAssertTrue(target.memory.allIncludingDeleted().isEmpty)
    }

    func testMemoryTombstonesAndCorruptJSONAreNotOverwritten() throws {
        let environment = makeEnvironment()
        let memory = try environment.memory.add(content: "remember me")
        try environment.memory.delete(id: memory.id)
        XCTAssertTrue(environment.memory.all().isEmpty)
        let tombstone = try XCTUnwrap(environment.memory.allIncludingDeleted().first)
        XCTAssertEqual(tombstone.content, "")
        XCTAssertNotNil(tombstone.deletedAt)
        XCTAssertThrowsError(try environment.memory.update(id: memory.id, content: "resurrect"))
        XCTAssertEqual(try environment.memory.snapshotForSync().first?.content, "")

        let corruptDirectory = rootDirectory.appendingPathComponent("corrupt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: corruptDirectory, withIntermediateDirectories: true)
        let corruptURL = corruptDirectory.appendingPathComponent("memory.json")
        let originalData = Data("{ this is not json }".utf8)
        try originalData.write(to: corruptURL)
        let corruptStore = AIMemoryStore(fileURL: corruptURL)

        XCTAssertTrue(corruptStore.all().isEmpty)
        XCTAssertTrue(corruptStore.loadFailed)
        XCTAssertThrowsError(try corruptStore.clear())
        XCTAssertThrowsError(try corruptStore.add(content: "must not overwrite"))
        XCTAssertEqual(try Data(contentsOf: corruptURL), originalData)
    }

    func testLegacyMemoryJSONWithoutDeletedAtRemainsCompatible() throws {
        let directory = rootDirectory.appendingPathComponent("legacy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("memory.json")
        let id = UUID()
        let object: [String: Any] = [
            "id": id.uuidString,
            "content": "legacy memory",
            "scope": "space",
            "createdAt": "2023-11-14T22:13:20Z",
            "updatedAt": "2023-11-14T22:13:20Z"
        ]
        let data = try JSONSerialization.data(withJSONObject: [object])
        try data.write(to: url)

        let store = AIMemoryStore(fileURL: url)
        XCTAssertEqual(store.all().count, 1)
        XCTAssertNil(store.all().first?.deletedAt)
        try store.delete(id: id)
        XCTAssertTrue(store.all().isEmpty)
        XCTAssertEqual(store.allIncludingDeleted().first?.content, "")
        XCTAssertNotNil(store.allIncludingDeleted().first?.deletedAt)
    }

    func testRebuildUpsertsCannotResurrectTombstonesAndSavePageStillWorks() throws {
        let store = makeEnvironment().knowledge
        let sources: [KnowledgeSource] = [.bookmark, .visit, .download, .conversation]
        for source in sources {
            let id = UUID()
            store.upsert(makeItem(id: id, source: source, title: "original",
                                  updatedAt: fixedDate))
            store.remove(id: id)
            let rebuilt = makeItem(id: id, source: source, title: "stale rebuild",
                                   updatedAt: Date().addingTimeInterval(3_600))
            XCTAssertEqual(store.upsert(rebuilt), .rejectedTombstone)
            XCTAssertTrue(store.all().isEmpty)
            XCTAssertEqual(store.allIncludingDeleted().first(where: { $0.id == id })?.title, "")
        }

        let activeID = UUID()
        store.upsert(makeItem(id: activeID, source: .bookmark, title: "active",
                              updatedAt: fixedDate.addingTimeInterval(100)))
        let stale = makeItem(id: activeID, source: .bookmark, title: "older",
                             updatedAt: fixedDate)
        XCTAssertEqual(store.upsert(stale), .rejectedStale)
        XCTAssertEqual(store.all().first?.title, "active")

        let url = URL(string: "https://example.com/resave")!
        let saved = store.savePage(title: "Resave", url: url, text: "new page")
        store.remove(id: saved.id)
        XCTAssertFalse(store.all().contains { $0.id == saved.id })
        let reopened = KnowledgeIndexStore(directory: store.directory, embeddingProvider: { nil })
        let newSave = reopened.savePage(title: "Resave", url: url, text: "new page again")
        XCTAssertFalse(newSave.deleted)
        XCTAssertEqual(reopened.all().first(where: { $0.id == saved.id })?.excerpt,
                       "new page again")
    }

    func testReadOnlyKnowledgeStoreDoesNotMergeOrWriteMemory() throws {
        let environment = makeEnvironment()
        let existing = makeItem(source: .savedPage, title: "existing", updatedAt: fixedDate)
        environment.knowledge.upsert(existing)
        let readOnly = KnowledgeIndexStore(directory: environment.knowledge.directory,
                                           embeddingProvider: { nil }, readOnly: true)
        let remoteItem = makeItem(source: .savedPage, title: "remote", updatedAt: fixedDate)
        let remoteMemory = makeMemory(content: "remote memory", updatedAt: fixedDate)
        let archive = try makeArchive(makeEnvelope(knowledge: [remoteItem],
                                                   memories: [remoteMemory]),
                                      password: password)

        XCTAssertThrowsError(try KnowledgeSync.importPackage(
            archive,
            password: password,
            spaceID: spaceID,
            knowledgeStore: readOnly,
            memoryStore: environment.memory
        )) { error in
            XCTAssertEqual(error as? KnowledgeSyncError, .readOnly)
        }
        XCTAssertEqual(readOnly.allIncludingDeleted().map(\.id), [existing.id])
        XCTAssertTrue(environment.memory.allIncludingDeleted().isEmpty)
    }

    private struct Environment {
        let knowledge: KnowledgeIndexStore
        let memory: AIMemoryStore
    }

    private func makeEnvironment() -> Environment {
        let directory = rootDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let knowledge = KnowledgeIndexStore(directory: directory, embeddingProvider: { nil })
        let memory = AIMemoryStore(fileURL: directory.appendingPathComponent("memory.json"))
        return Environment(knowledge: knowledge, memory: memory)
    }

    private func makeItem(id: UUID = UUID(),
                          source: KnowledgeSource,
                          title: String,
                          excerpt: String = "excerpt",
                          updatedAt: Date,
                          deleted: Bool = false) -> KnowledgeItem {
        KnowledgeItem(
            id: id,
            source: source,
            title: deleted ? "" : title,
            url: deleted ? nil : URL(string: "https://example.com/\(id.uuidString)"),
            excerpt: deleted ? "" : excerpt,
            createdAt: updatedAt,
            updatedAt: updatedAt,
            deleted: deleted
        )
    }

    private func makeMemory(id: UUID = UUID(),
                            content: String,
                            scope: String = "space",
                            updatedAt: Date,
                            deletedAt: Date? = nil) -> AIMemory {
        AIMemory(id: id, content: content, scope: scope,
                 createdAt: updatedAt, updatedAt: updatedAt, deletedAt: deletedAt)
    }

    private func makeEnvelope(spaceID: String = "default",
                              knowledge: [KnowledgeItem] = [],
                              memories: [AIMemory] = []) -> KnowledgeSyncEnvelope {
        KnowledgeSyncEnvelope(format: KnowledgeSync.format,
                              version: KnowledgeSync.version,
                              spaceID: spaceID,
                              exportedAt: fixedDate,
                              knowledge: knowledge,
                              memories: memories)
    }

    private func makeArchive(_ envelope: KnowledgeSyncEnvelope, password: String) throws -> Data {
        try PBBackupCrypto.encrypt(JSONEncoder.knowledgeSyncTestEncoder.encode(envelope),
                                   password: password)
    }
}

private extension JSONEncoder {
    static var knowledgeSyncTestEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var knowledgeSyncTestDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
