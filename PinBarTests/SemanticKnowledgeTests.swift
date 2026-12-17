import XCTest
@testable import PinBar

final class SemanticKnowledgeTests: XCTestCase {
    private var directories: [URL] = []

    override func tearDownWithError() throws {
        for url in directories { try? FileManager.default.removeItem(at: url) }
        directories.removeAll()
    }

    func testReadOnlyStoreDoesNotWriteVectorsOrMutateItems() throws {
        let directory = uniqueDirectory()
        let item = makeItem(title: "只读资料", excerpt: "跨空间不写缓存")
        let writable = KnowledgeIndexStore(directory: directory) {
            StubEmbedding(dimension: 2) { _ in [1, 0] }
        }
        writable.upsert(item)
        XCTAssertTrue(writable.hybridSearch(query: "只读资料", limit: 5).semanticAvailable)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent(KnowledgeSemanticIndex.fileName).path))
        try FileManager.default.removeItem(at: directory.appendingPathComponent(KnowledgeSemanticIndex.fileName))

        let readOnly = KnowledgeIndexStore(directory: directory,
                                           embeddingProvider: { StubEmbedding(dimension: 2) { _ in [1, 0] } },
                                           readOnly: true)
        _ = readOnly.hybridSearch(query: "只读资料", limit: 5)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent(KnowledgeSemanticIndex.fileName).path))
        var changed = item
        changed.title = "不应写入"
        readOnly.upsert(changed)
        readOnly.remove(id: item.id)
        readOnly.clear()
        XCTAssertEqual(readOnly.all().first?.title, item.title)
        let reloaded = KnowledgeIndexStore(directory: directory)
        XCTAssertEqual(reloaded.all().count, 1)
        XCTAssertEqual(reloaded.all().first?.title, item.title)
    }

    func testExplicitCrossSpaceDirectoryEnumerationValidatesIDsAndDeduplicates() throws {
        let root = temporaryDirectory.appendingPathComponent("PinBar", isDirectory: true)
        let registry = root.appendingPathComponent("Spaces", isDirectory: true)
        let spaceID = UUID().uuidString.lowercased()
        let otherID = UUID().uuidString.lowercased()
        for id in [spaceID, otherID, "../escape", "not-a-uuid"] {
            try FileManager.default.createDirectory(at: registry.appendingPathComponent(id),
                                                    withIntermediateDirectories: true)
        }
        let currentRoot = registry.appendingPathComponent(spaceID)
        let directories = KnowledgeIndexStore.spaceDirectories(
            currentID: spaceID, currentRoot: currentRoot, registryRoot: registry)
        let ids = directories.map(\.0)
        XCTAssertEqual(Set(ids), Set(["default", spaceID, otherID]))
        XCTAssertEqual(ids.count, 3)
        XCTAssertEqual(directories.first(where: { $0.0 == "default" })?.1, root)
        XCTAssertFalse(ids.contains("not-a-uuid"))
        XCTAssertFalse(ids.contains("../escape"))
    }

    func testRealChineseEmbeddingSmokeWhenAvailable() throws {
        let embedding = KnowledgeSemanticEmbedding.simplifiedChinese()
        try XCTSkipIf(embedding == nil, "Local Chinese sentence embedding is unavailable")
        guard let embedding else { return }
        XCTAssertGreaterThan(embedding.dimension, 0)

        let store = makeStore { embedding }
        let now = Date()
        let item = makeItem(title: "书签备份", excerpt: "导出浏览器资料", updatedAt: now)
        store.upsert(item)

        let outcome = store.semanticSearch(query: "书签备份", limit: 5)
        guard case .available(let results) = outcome else {
            return XCTFail("Expected an available local semantic model")
        }
        XCTAssertEqual(results.first?.item.id, item.id)
        XCTAssertGreaterThan(results.first?.score ?? 0, 0)
        XCTAssertEqual(try diskSnapshot(store).entries.count, 1)
    }

    func testSemanticRankingFiltersLimitAndHybridDeduplication() throws {
        let encoder = StubEmbedding { text in
            if text == "备份资料" { return [1, 0, 0] }
            if text.contains("归档保存") { return [1, 0, 0] }
            if text.contains("次要语义") { return [0.6, 0.8, 0] }
            if text.contains("词法专用") { return [0, 1, 0] }
            return [0, 0, 1]
        }
        let store = makeStore { encoder }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let old = now.addingTimeInterval(-200)
        let high = makeItem(source: .bookmark, title: "归档保存", excerpt: "复制到磁盘", updatedAt: now)
        let low = makeItem(source: .visit, title: "次要语义", excerpt: "另一种说法", updatedAt: now)
        let lexical = makeItem(source: .download, title: "备份资料", excerpt: "词法专用", updatedAt: now)
        let deleted = makeItem(source: .bookmark, title: "归档保存", excerpt: "已删除",
                               updatedAt: now, deleted: true)
        let expired = makeItem(source: .bookmark, title: "归档保存", excerpt: "旧条目", updatedAt: old)
        [high, low, lexical, deleted, expired].forEach { store.upsert($0) }

        let ranked = store.semanticSearch(query: "备份资料", from: now.addingTimeInterval(-10),
                                          to: now.addingTimeInterval(10), limit: 10)
        guard case .available(let results) = ranked else {
            return XCTFail("Injected encoder should be available")
        }
        XCTAssertEqual(results.map(\.item.id), [high.id, low.id])
        XCTAssertGreaterThan(results[0].score, results[1].score)

        let limited = store.semanticSearch(query: "备份资料", sources: [.bookmark],
                                           from: now.addingTimeInterval(-10), limit: 1)
        guard case .available(let first) = limited else { return XCTFail("Unavailable") }
        XCTAssertEqual(first.map(\.item.id), [high.id])
        let wrongSource = store.semanticSearch(query: "备份资料", sources: [.memory], limit: 10)
        guard case .available(let empty) = wrongSource else { return XCTFail("Unavailable") }
        XCTAssertTrue(empty.isEmpty)
        let before = store.semanticSearch(query: "备份资料", to: old.addingTimeInterval(-1), limit: 10)
        guard case .available(let noOldResults) = before else { return XCTFail("Unavailable") }
        XCTAssertTrue(noOldResults.isEmpty)

        let hybrid = store.hybridSearch(query: "备份资料", from: now.addingTimeInterval(-10), limit: 10)
        XCTAssertTrue(hybrid.semanticAvailable)
        XCTAssertEqual(Set(hybrid.results.map(\.item.id)),
                       Set([high.id, low.id, lexical.id]))
        XCTAssertEqual(Set(hybrid.results.map(\.item.id)).count, hybrid.results.count)
        XCTAssertEqual(hybrid.results.count, 3)
        XCTAssertEqual(store.search(query: "备份资料").map(\.item.id), [lexical.id])
        XCTAssertEqual(store.hybridSearch(query: "备份资料", limit: 1).results.count, 1)
    }

    func testTitleBodyDeletionAndTimestampChangesInvalidateCorrectly() throws {
        let encoder = StubEmbedding(dimension: 2) { text in
            if text == "备份资料" { return [1, 0] }
            if text.contains("更新后的天气") { return [0, 1] }
            if text.contains("归档保存") { return [1, 0] }
            return [0, 1]
        }
        let store = makeStore { encoder }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let original = makeItem(title: "归档保存", excerpt: "原始正文", updatedAt: now)
        store.upsert(original)
        XCTAssertEqual(semanticIDs(store, query: "备份资料"), [original.id])

        var bodyUpdated = original
        bodyUpdated.excerpt = "更新后的天气"
        bodyUpdated.updatedAt = now.addingTimeInterval(1)
        store.upsert(bodyUpdated)
        XCTAssertTrue(semanticIDs(store, query: "备份资料").isEmpty)
        XCTAssertTrue(encoder.recordedTexts.contains { $0.contains("更新后的天气") })

        var titleUpdated = bodyUpdated
        titleUpdated.title = "更新后的天气"
        titleUpdated.excerpt = "新的正文"
        titleUpdated.updatedAt = now.addingTimeInterval(2)
        store.upsert(titleUpdated)
        XCTAssertTrue(semanticIDs(store, query: "备份资料").isEmpty)
        XCTAssertTrue(encoder.recordedTexts.contains {
            $0.hasPrefix("更新后的天气\n新的正文")
        })

        var timestampOnly = titleUpdated
        timestampOnly.updatedAt = now.addingTimeInterval(3)
        store.upsert(timestampOnly)
        XCTAssertTrue(semanticIDs(store, query: "备份资料").isEmpty)
        XCTAssertEqual(try diskSnapshot(store).entries.first?.updatedAt, timestampOnly.updatedAt)

        var deleted = timestampOnly
        deleted.deleted = true
        deleted.updatedAt = now.addingTimeInterval(4)
        store.upsert(deleted)
        XCTAssertTrue(try diskSnapshot(store).entries.isEmpty)
        XCTAssertTrue(semanticIDs(store, query: "备份资料").isEmpty)
    }

    func testRemoveClearSourceAndClearAllDeleteVectorsImmediately() throws {
        let encoder = StubEmbedding(dimension: 2) { text in
            text == "备份资料" || text.contains("归档保存") ? [1, 0] : [0, 1]
        }
        let store = makeStore { encoder }
        let bookmark = makeItem(source: .bookmark, title: "归档保存", excerpt: "书签")
        let download = makeItem(source: .download, title: "归档保存", excerpt: "下载")
        store.upsert(bookmark)
        store.upsert(download)
        XCTAssertEqual(semanticIDs(store, query: "备份资料").count, 2)
        XCTAssertEqual(try diskSnapshot(store).entries.count, 2)

        store.remove(id: bookmark.id)
        XCTAssertEqual(try diskSnapshot(store).entries.map(\.id), [download.id])
        XCTAssertEqual(semanticIDs(store, query: "备份资料"), [download.id])

        store.clear(source: .bookmark)
        XCTAssertEqual(try diskSnapshot(store).entries.count, 1)
        store.clear(source: .download)
        XCTAssertTrue(try diskSnapshot(store).entries.isEmpty)

        let third = makeItem(source: .memory, title: "归档保存", excerpt: "记忆")
        store.upsert(third)
        _ = semanticIDs(store, query: "备份资料")
        XCTAssertEqual(try diskSnapshot(store).entries.count, 1)
        store.clear()
        XCTAssertTrue(try diskSnapshot(store).entries.isEmpty)
        XCTAssertTrue(semanticIDs(store, query: "备份资料").isEmpty)
    }

    func testPersistenceReusesVectorsAndCleansOrphansAfterRestart() throws {
        let directory = uniqueDirectory()
        let firstEncoder = StubEmbedding { text in
            text == "备份资料" || text.contains("归档保存") ? [1, 0, 0] : [0, 1, 0]
        }
        let first = KnowledgeIndexStore(directory: directory, embeddingProvider: { firstEncoder })
        let item = makeItem(title: "归档保存", excerpt: "持久化正文")
        first.upsert(item)
        XCTAssertEqual(first.semanticSearch(query: "备份资料").ids, [item.id])
        let embeddingText = KnowledgeSemanticIndex.embeddingText(title: item.title, excerpt: item.excerpt)
        XCTAssertEqual(firstEncoder.recordedTexts.filter { $0 == embeddingText }.count, 1)

        let secondEncoder = StubEmbedding { text in
            text == "备份资料" || text.contains("归档保存") ? [1, 0, 0] : [0, 1, 0]
        }
        let reopened = KnowledgeIndexStore(directory: directory, embeddingProvider: { secondEncoder })
        XCTAssertEqual(reopened.semanticSearch(query: "备份资料").ids, [item.id])
        XCTAssertFalse(secondEncoder.recordedTexts.contains(embeddingText),
                       "An unchanged item must reuse its persisted vector")
        let snapshot = try diskSnapshot(reopened)
        XCTAssertEqual(snapshot.entries.count, 1)
        XCTAssertEqual(snapshot.entries.first?.dimension, 3)
        XCTAssertEqual(snapshot.entries.first?.model, secondEncoder.modelIdentifier)

        try Data("[]".utf8).write(to: directory.appendingPathComponent("index.json"))
        let third = KnowledgeIndexStore(directory: directory, embeddingProvider: { secondEncoder })
        XCTAssertTrue(third.all().isEmpty)
        XCTAssertTrue(try diskSnapshot(third).entries.isEmpty,
                      "Vectors whose items disappeared from index.json must be cleaned at startup")
    }

    func testUnavailableModelNeverInventsSemanticMatches() throws {
        let store = makeStore { nil }
        let item = makeItem(title: "归档保存", excerpt: "本地正文")
        store.upsert(item)

        let unavailable = store.semanticSearch(query: "完全没有词法交集")
        XCTAssertEqual(unavailable, .unavailable)
        let hybrid = store.hybridSearch(query: "备份资料", limit: 5)
        XCTAssertFalse(hybrid.semanticAvailable)
        XCTAssertTrue(hybrid.results.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: store.directory.appendingPathComponent(KnowledgeSemanticIndex.fileName).path))

        let lexicalItem = makeItem(title: "备份资料", excerpt: "关键词")
        store.upsert(lexicalItem)
        let fallback = store.hybridSearch(query: "备份资料", limit: 5)
        XCTAssertFalse(fallback.semanticAvailable)
        XCTAssertEqual(fallback.results.map(\.item.id), [lexicalItem.id])
        XCTAssertEqual(store.search(query: "备份资料").map(\.item.id), [lexicalItem.id])
    }

    func testSearchToolDefaultsSemanticOffAndExplicitTrueUsesHybrid() throws {
        let encoder = StubEmbedding(dimension: 2) { text in
            text == "备份资料" || text.contains("归档保存") ? [1, 0] : [0, 1]
        }
        let store = makeStore { encoder }
        let item = makeItem(title: "归档保存", excerpt: "语义召回")
        store.upsert(item)
        let tool = try KnowledgeSearchTool(policy: AgentPathPolicy(rootDirectory: store.directory), store: store)
        let properties = try XCTUnwrap(tool.definition.schemaObject()["properties"] as? [String: Any])
        let semanticSchema = try XCTUnwrap(properties["semantic"] as? [String: Any])
        XCTAssertEqual(semanticSchema["default"] as? Bool, false)

        let context = AgentToolContext(policy: tool.policy, approval: ImmediateApproval())
        let defaultOutput = execute(tool, arguments: #"{"query":"备份资料"}"#, context: context)
        XCTAssertFalse(defaultOutput.contains("语义召回"))
        XCTAssertFalse(encoder.recordedTexts.contains("备份资料"))

        let semanticOutput = execute(tool, arguments: #"{"query":"备份资料","semantic":true}"#, context: context)
        XCTAssertTrue(semanticOutput.contains("语义召回"))
        XCTAssertFalse(semanticOutput.contains("semantic search unavailable"))

        let unavailableStore = makeStore { nil }
        let unavailableTool = try KnowledgeSearchTool(
            policy: AgentPathPolicy(rootDirectory: unavailableStore.directory), store: unavailableStore)
        let fallbackOutput = execute(unavailableTool,
                                     arguments: #"{"query":"备份资料","semantic":true}"#,
                                     context: context)
        XCTAssertTrue(fallbackOutput.contains("local semantic search unavailable"))
    }

    // MARK: - Helpers

    private func makeStore(encoder: @escaping () -> KnowledgeSentenceEmbedding?) -> KnowledgeIndexStore {
        KnowledgeIndexStore(directory: uniqueDirectory(), embeddingProvider: encoder)
    }

    private func makeItem(source: KnowledgeSource = .bookmark, title: String, excerpt: String,
                          updatedAt: Date = Date(), deleted: Bool = false) -> KnowledgeItem {
        KnowledgeItem(id: UUID(), source: source, title: title, url: nil, excerpt: excerpt,
                      createdAt: updatedAt.addingTimeInterval(-60), updatedAt: updatedAt,
                      deleted: deleted)
    }

    private func semanticIDs(_ store: KnowledgeIndexStore, query: String) -> [UUID] {
        guard case .available(let results) = store.semanticSearch(query: query, limit: 20) else {
            XCTFail("Expected available semantic search")
            return []
        }
        return results.map(\.item.id)
    }

    private func diskSnapshot(_ store: KnowledgeIndexStore) throws -> DiskSnapshot {
        let data = try Data(contentsOf: store.directory.appendingPathComponent(KnowledgeSemanticIndex.fileName))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(DiskSnapshot.self, from: data)
    }

    private func execute(_ tool: KnowledgeSearchTool, arguments: String,
                         context: AgentToolContext) -> String {
        var output = ""
        let returned = tool.execute(argumentsJSON: arguments, context: context) { result in
            switch result {
            case .success(let text): output = text
            case .failure(let error): output = "ERROR: \(error)"
            }
        }
        XCTAssertNil(returned)
        return output
    }

    private var temporaryDirectory: URL {
        if let existing = directories.first { return existing }
        return uniqueDirectory()
    }

    private func uniqueDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("semantic-knowledge-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directories.append(url)
        return url
    }
}

private extension KnowledgeSemanticSearchOutcome {
    var ids: [UUID] {
        guard case .available(let results) = self else { return [] }
        return results.map(\.item.id)
    }
}

private final class StubEmbedding: KnowledgeSentenceEmbedding {
    let modelIdentifier: String
    let dimension: Int
    private let provider: (String) -> [Double]?
    private let lock = NSLock()
    private var texts: [String] = []

    init(modelIdentifier: String = "stub.zh.v1", dimension: Int = 3,
         provider: @escaping (String) -> [Double]?) {
        self.modelIdentifier = modelIdentifier
        self.dimension = dimension
        self.provider = provider
    }

    var recordedTexts: [String] {
        lock.lock()
        defer { lock.unlock() }
        return texts
    }

    func vector(for text: String) -> [Double]? {
        lock.lock()
        texts.append(text)
        lock.unlock()
        return provider(text)
    }
}

private final class ImmediateApproval: AgentApprovalHandling {
    func requestApproval(_ request: AgentApprovalRequest,
                         completion: @escaping (AgentApprovalDecision) -> Void) {
        completion(.approved)
    }
}

private struct DiskSnapshot: Decodable {
    let version: Int
    let entries: [EntrySnapshot]
}

private struct EntrySnapshot: Decodable {
    let id: UUID
    let updatedAt: Date
    let dimension: Int
    let model: String
    let contentHash: String
}
