import XCTest
@testable import PinBar

final class RecipeBudgetTests: XCTestCase {
    func testDomainAllowlistIncludesOnlyExactHostAndSubdomains() {
        let scope = AIRecipeScope(allowedDomains: ["example.com"], allowedTools: ["browser_read_page"])
        XCTAssertTrue(scope.allows(domain: "example.com"))
        XCTAssertTrue(scope.allows(domain: "docs.example.com"))
        XCTAssertFalse(scope.allows(domain: "evil-example.com"))
        XCTAssertFalse(scope.allows(domain: "example.com.evil.test"))
        XCTAssertFalse(scope.allows(domain: nil))
        XCTAssertFalse(AIRecipeScope(allowedDomains: [], allowedTools: []).allows(domain: "example.com"))
        XCTAssertTrue(scope.allows(tool: "browser_read_page"))
        XCTAssertFalse(scope.allows(tool: "run_command"))
    }

    func testNavigationValidationRejectsCrossDomainAndUnknownTarget() throws {
        let scope = AIRecipeScope(allowedDomains: ["example.com"], allowedTools: [])
        if case .failure(let error) = scope.validateNavigation(
            from: URL(string: "https://example.com/page"),
            to: URL(string: "https://docs.example.com/a")) {
            XCTFail("Expected allowed navigation, got \(error)")
        }
        switch scope.validateNavigation(from: nil, to: URL(string: "https://evil.test")) {
        case .failure(.domainNotAllowed): break
        default: XCTFail("Expected domain rejection")
        }
        switch scope.validateNavigation(from: nil, to: nil) {
        case .failure(.domainNotAllowed): break
        default: XCTFail("Expected missing URL rejection")
        }
    }

    func testRecipeStoreRoundTripDeletionAndSecretRejection() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pinbar-recipe-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AIRecipeStore(directory: directory)
        let step = AIRecipeStep(id: UUID(), title: "Read", toolName: "browser_read_page",
                                instruction: "Read the public table", requiresApproval: false,
                                verification: "Table is visible")
        let recipe = try store.create(title: "Public table", goal: "Extract table",
                                      domains: ["example.com"], steps: [step])
        XCTAssertEqual(store.all().count, 1)
        let prompt = store.replayPrompt(recipe)
        XCTAssertTrue(prompt.contains("example.com"))
        XCTAssertTrue(prompt.contains("previous approvals never carry over"))
        XCTAssertFalse(prompt.contains("do-not-save"))
        try store.delete(id: recipe.id)
        XCTAssertTrue(store.all().isEmpty)

        let secret = AIRecipeStep(id: UUID(), title: "Login", toolName: nil,
                                  instruction: "password=do-not-save-this", requiresApproval: true,
                                  verification: nil)
        XCTAssertThrowsError(try store.create(title: "Secret", goal: "password=do-not-save-this",
                                              domains: [], steps: [secret])) { error in
            guard case AIRecipeError.secretLikeContent = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testCheckpointStoresOnlyMetadataAndRoundTrips() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("pinbar-checkpoint-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = AICheckpointStore(fileURL: url)
        let checkpoint = AICheckpoint(id: UUID(), recipeID: nil, date: Date(), stepIndex: 2,
                                      title: "browser_act", toolName: "browser_act",
                                      outcome: "success", evidence: ["round": "2"])
        try store.record(checkpoint)
        let restored = try XCTUnwrap(store.recent().first)
        XCTAssertEqual(restored.id, checkpoint.id)
        XCTAssertEqual(restored.toolName, checkpoint.toolName)
        XCTAssertEqual(restored.outcome, checkpoint.outcome)
        XCTAssertEqual(restored.stepIndex, checkpoint.stepIndex)
        XCTAssertLessThan(abs(restored.date.timeIntervalSince(checkpoint.date)), 1)
        XCTAssertEqual(restored.evidence, ["round": "2"])
        try store.clear()
        XCTAssertTrue(store.recent().isEmpty)
    }

    func testBudgetGuardStopsBeforeNextRoundAndHonorsUsage() {
        let budget = AITaskBudget(maxRounds: 3, maxSeconds: 100,
                                  maxInputTokens: 1000, maxOutputTokens: 100,
                                  maxEstimatedCost: nil)
        let budgetGuard = AIBudgetGuard(budget: budget)
        var usage = AITaskUsage()
        usage.startedAt = Date()
        XCTAssertNil(budgetGuard.exceeded(round: 0, usage: usage))
        XCTAssertEqual(budgetGuard.exceeded(round: 3, usage: usage), .rounds)
        usage.inputTokens = 1000
        XCTAssertEqual(budgetGuard.exceeded(round: 0, usage: usage), .inputTokens)
        usage.inputTokens = 0
        usage.outputTokens = 100
        XCTAssertEqual(budgetGuard.exceeded(round: 0, usage: usage), .outputTokens)
        usage.outputTokens = 0
        usage.startedAt = Date().addingTimeInterval(-101)
        XCTAssertEqual(budgetGuard.exceeded(round: 0, usage: usage), .time)
    }

    func testUsageDoesNotDoubleCountFinalSnapshot() {
        var usage = AITaskUsage()
        let first = AIUsage(inputTokens: 100, outputTokens: 20, totalTokens: 120)
        let final = AIUsage(inputTokens: 100, outputTokens: 20, totalTokens: 120)
        let merged = first.merging(final)
        usage.addRound(merged, pricing: nil)
        XCTAssertEqual(usage.inputTokens, 100)
        XCTAssertEqual(usage.outputTokens, 20)
        usage.addRound(final, pricing: nil)
        XCTAssertEqual(usage.inputTokens, 200)
        XCTAssertEqual(usage.outputTokens, 40)
    }

    func testTransientImageIsNeverEncodedInConversationMessage() throws {
        let message = AIMessage(role: .user, content: "Describe",
                                imageData: Data("temporary-image".utf8), imageMediaType: "image/png")
        let data = try JSONEncoder().encode(message)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(json.contains("temporary-image"))
        XCTAssertFalse(json.contains("imageData"))
        let restored = try JSONDecoder().decode(AIMessage.self, from: data)
        XCTAssertNil(restored.imageData)
        XCTAssertEqual(restored.content, "Describe")
    }

    func testOpenAIRequestUsesImageDataURL() throws {
        let profile = AIProviderProfile(name: "Vision", kind: .openAICompatible,
                                        baseURL: "https://example.com/v1", model: "vision-test")
        let request = AIRequest(messages: [
            AIMessage(role: .user, content: "What changed?",
                      imageData: Data([0x89, 0x50, 0x4e, 0x47]), imageMediaType: "image/png")
        ])
        let urlRequest = try OpenAICompatibleProvider().makeRequest(profile: profile, apiKey: nil,
                                                                    request: request, stream: false)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(urlRequest.httpBody)) as? [String: Any])
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        let content = try XCTUnwrap(messages.first?["content"] as? [[String: Any]])
        XCTAssertEqual(content.first?["type"] as? String, "text")
        let image = try XCTUnwrap(content.last?["image_url"] as? [String: Any])
        XCTAssertEqual(image["url"] as? String, "data:image/png;base64,iVBORw==")
    }

    func testAnthropicEncodesBase64ImageBlock() throws {
        let profile = AIProviderProfile(name: "Anthropic", kind: .anthropic,
                                        baseURL: "https://api.anthropic.com", model: "claude-test")
        let request = AIRequest(messages: [AIMessage(role: .user, content: "Describe",
                                                     imageData: Data([0x89, 0x50]),
                                                     imageMediaType: "image/jpeg")])
        let urlRequest = try AnthropicMessagesProvider().makeRequest(profile: profile, apiKey: nil,
                                                                      request: request, stream: false)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(urlRequest.httpBody)) as? [String: Any])
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        let content = try XCTUnwrap(messages.first?["content"] as? [[String: Any]])
        let image = try XCTUnwrap(content.first { $0["type"] as? String == "image" })
        let source = try XCTUnwrap(image["source"] as? [String: Any])
        XCTAssertEqual(source["type"] as? String, "base64")
        XCTAssertEqual(source["media_type"] as? String, "image/jpeg")
        XCTAssertEqual(source["data"] as? String, "iVA=")
    }

    func testScreenshotResizeBoundsLargeImage() {
        let image = NSImage(size: NSSize(width: 3_200, height: 1_600))
        let resized = PageSnapshotCapture.resize(image, maxPixel: 1_600)
        XCTAssertEqual(max(resized.size.width, resized.size.height), 1_600)
        XCTAssertEqual(resized.size.width, 1_600)
        XCTAssertEqual(resized.size.height, 800)
    }

    func testUserPricingAndCostCapRoundTrip() throws {
        let suiteName = "pinbar-pricing-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let id = UUID()
        AIModelPricingStore.save([id.uuidString: AIModelPricing(inputPerMillion: 1.25,
                                                                 outputPerMillion: 4.5)], defaults: defaults)
        XCTAssertEqual(AIModelPricingStore.load(defaults: defaults)[id.uuidString]?.inputPerMillion, 1.25)
        AITaskBudgetStore.save(AITaskBudget(maxRounds: 8, maxSeconds: 120,
                                            maxInputTokens: 20_000, maxOutputTokens: 5_000,
                                            maxEstimatedCost: 1.5), defaults: defaults)
        XCTAssertEqual(AITaskBudgetStore.load(defaults: defaults).maxEstimatedCost, 1.5)
    }

    func testModelRoutingUsesOnlyConfiguredProfile() {
        let fallback = UUID()
        let economy = UUID()
        let vision = UUID()
        let policy = AIModelRoutingPolicy(economyProfileID: economy,
                                          strongProfileID: nil,
                                          visionProfileID: vision)
        XCTAssertEqual(policy.profileID(for: .extraction, fallback: fallback), economy)
        XCTAssertEqual(policy.profileID(for: .planning, fallback: fallback), fallback)
        XCTAssertEqual(policy.profileID(for: .screenshot, fallback: fallback), vision)
        XCTAssertEqual(AITaskKind.inferred(from: "帮我翻译这段"), .translation)
        XCTAssertEqual(AITaskKind.inferred(from: "调研一个方案"), .research)
    }
}
