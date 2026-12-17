import Foundation

struct AIRecipeStep: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    var toolName: String?
    var instruction: String
    var requiresApproval: Bool
    var verification: String?
}

struct AIRecipe: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    var goal: String
    var allowedDomains: Set<String>
    var allowedTools: Set<String>
    var steps: [AIRecipeStep]
    var createdAt: Date
    var updatedAt: Date
    var version: Int
}

struct AICheckpoint: Codable, Identifiable, Equatable {
    let id: UUID
    let recipeID: UUID?
    let date: Date
    var stepIndex: Int
    var title: String
    var toolName: String?
    var outcome: String
    /// Metadata only: no form values, page bodies, cookies or secrets.
    var evidence: [String: String]
}

final class AIRecipeStore {
    static let shared = AIRecipeStore()
    private let directory: URL
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601; return decoder
    }()
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; return encoder
    }()

    init(directory: URL? = nil) {
        self.directory = directory ?? SpaceContext.dataDirectory.appendingPathComponent("AI/recipes", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    func all() -> [AIRecipe] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(AIRecipe.self, from: Data(contentsOf: $0)) }
            .sorted { $0.updatedAt > $1.updatedAt } ?? []
    }

    func save(_ recipe: AIRecipe) throws {
        guard !recipe.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !recipe.goal.isEmpty, recipe.steps.count <= 50,
              recipe.allowedDomains.count <= 50, recipe.allowedTools.count <= 100,
              recipe.steps.allSatisfy({ $0.instruction.utf8.count <= 8_000 }) else {
            throw AIRecipeError.invalid
        }
        let reviewText = [recipe.title, recipe.goal] + recipe.steps.flatMap {
            [$0.title, $0.instruction, $0.verification ?? ""]
        }
        guard !reviewText.contains(where: { AIMemoryStore.looksSecret($0) }) else {
            throw AIRecipeError.secretLikeContent
        }
        let data = try encoder.encode(recipe)
        try data.write(to: directory.appendingPathComponent(recipe.id.uuidString + ".json"), options: .atomic)
    }

    func delete(id: UUID) throws {
        try FileManager.default.removeItem(at: directory.appendingPathComponent(id.uuidString + ".json"))
    }

    /// Creates a reusable template from reviewed event metadata. Caller must exclude
    /// arguments, page content and any values before constructing steps.
    func create(title: String, goal: String, domains: Set<String>,
                steps: [AIRecipeStep]) throws -> AIRecipe {
        let now = Date()
        let recipe = AIRecipe(id: UUID(), title: title, goal: goal,
                              allowedDomains: domains,
                              allowedTools: Set(steps.compactMap(\.toolName)),
                              steps: steps, createdAt: now, updatedAt: now, version: 1)
        try save(recipe)
        return recipe
    }

    func replayPrompt(_ recipe: AIRecipe) -> String {
        let steps = recipe.steps.enumerated().map { index, step in
            "\(index + 1). \(step.title): \(step.instruction)" +
                (step.requiresApproval ? " [requires fresh user approval]" : "") +
                (step.verification.map { " Verify: \($0)" } ?? "")
        }.joined(separator: "\n")
        return """
        Replay the saved workflow “\(recipe.title)” within these constraints:
        - Allowed domains: \(recipe.allowedDomains.sorted().joined(separator: ", "))
        - Allowed tools: \(recipe.allowedTools.sorted().joined(separator: ", "))
        - Re-obtain approval for every browser write; previous approvals never carry over.
        - If the page structure, domain or verification condition differs, stop and request user takeover.
        - Do not use saved form values or secrets; none are stored in this recipe.

        Goal: \(recipe.goal)
        Steps:
        \(steps)
        """
    }
}

struct AIRecipeScope: Equatable {
    /// Temporary process-wide navigation guard for tabs created during a run.
    /// This is not persisted and is cleared on every terminal agent event.
    static var activeNavigationScope: AIRecipeScope?

    var allowedDomains: Set<String>
    var allowedTools: Set<String>

    func allows(domain: String?) -> Bool {
        guard let domain = domain?.lowercased(), !allowedDomains.isEmpty else { return false }
        return allowedDomains.contains { allowed in
            let host = allowed.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            return domain == host || domain.hasSuffix("." + host)
        }
    }

    func allows(tool: String) -> Bool {
        // Empty allowedTools is a read-only recipe. Activation of another skill is
        // still treated as a model tool and therefore must be explicitly listed.
        allowedTools.contains(tool)
    }

    func validateNavigation(from currentURL: URL?, to targetURL: URL?) -> Result<Void, AIRecipeError> {
        guard let targetURL, let host = targetURL.host else { return .failure(.domainNotAllowed) }
        guard allows(domain: host) else { return .failure(.domainNotAllowed) }
        if let currentURL, let currentHost = currentURL.host,
           !allows(domain: currentHost) {
            return .failure(.domainNotAllowed)
        }
        return .success(())
    }
}

enum AIRecipeError: LocalizedError {
    case invalid
    case domainNotAllowed
    case toolNotAllowed
    case secretLikeContent

    var errorDescription: String? {
        switch self {
        case .invalid: return L("ai.recipe.invalid")
        case .domainNotAllowed: return L("ai.recipe.domain_blocked")
        case .toolNotAllowed: return L("ai.recipe.tool_blocked")
        case .secretLikeContent: return L("ai.recipe.secret_rejected")
        }
    }
}

final class AICheckpointStore {
    static let shared = AICheckpointStore()
    private let fileURL: URL
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601; return decoder
    }()
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]; return encoder
    }()

    init(fileURL: URL? = nil) {
        let directory = SpaceContext.dataDirectory.appendingPathComponent("AI/checkpoints", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.fileURL = fileURL ?? directory.appendingPathComponent("checkpoints.json")
    }

    func record(_ checkpoint: AICheckpoint) throws {
        var items = recent()
        items.append(checkpoint)
        if items.count > 300 { items = Array(items.suffix(300)) }
        try encoder.encode(items).write(to: fileURL, options: .atomic)
    }

    func recent() -> [AICheckpoint] {
        guard let data = try? Data(contentsOf: fileURL),
              let items = try? decoder.decode([AICheckpoint].self, from: data) else { return [] }
        return items.sorted { $0.date > $1.date }
    }

    func clear() throws { try Data("[]".utf8).write(to: fileURL) }
}
