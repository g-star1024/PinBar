import Foundation

struct AITaskBudget: Codable, Equatable {
    var maxRounds: Int = 12
    var maxSeconds: TimeInterval = 300
    var maxInputTokens: Int = 250_000
    var maxOutputTokens: Int = 40_000
    var maxEstimatedCost: Double? = nil

    static let `default` = AITaskBudget()
}

struct AITaskUsage: Equatable {
    var inputTokens = 0
    var outputTokens = 0
    var estimatedCost = 0.0
    var startedAt = Date()

    mutating func addRound(_ usage: AIUsage, pricing: AIModelPricing?) {
        let input = usage.inputTokens ?? 0
        let output = usage.outputTokens ?? 0
        inputTokens += input
        outputTokens += output
        if let pricing {
            estimatedCost += Double(input) / 1_000_000 * pricing.inputPerMillion +
                Double(output) / 1_000_000 * pricing.outputPerMillion
        }
    }
}

struct AIModelPricing: Codable, Equatable {
    var inputPerMillion: Double
    var outputPerMillion: Double
}

enum AIBudgetStopReason: Equatable {
    case rounds, time, inputTokens, outputTokens, cost

    var localized: String {
        switch self {
        case .rounds: return L("ai.budget.rounds")
        case .time: return L("ai.budget.time")
        case .inputTokens: return L("ai.budget.input")
        case .outputTokens: return L("ai.budget.output")
        case .cost: return L("ai.budget.cost")
        }
    }
}

struct AIBudgetGuard {
    let budget: AITaskBudget

    func exceeded(round: Int, usage: AITaskUsage, now: Date = Date()) -> AIBudgetStopReason? {
        if round >= budget.maxRounds { return .rounds }
        if now.timeIntervalSince(usage.startedAt) >= budget.maxSeconds { return .time }
        if usage.inputTokens >= budget.maxInputTokens { return .inputTokens }
        if usage.outputTokens >= budget.maxOutputTokens { return .outputTokens }
        if let cap = budget.maxEstimatedCost, usage.estimatedCost >= cap { return .cost }
        return nil
    }
}

enum AIModelRoute: String, Codable, CaseIterable {
    case automatic
    case economy
    case strong
    case vision
}

struct AIModelRoutingPolicy: Codable, Equatable {
    var economyProfileID: UUID?
    var strongProfileID: UUID?
    var visionProfileID: UUID?

    /// Routing only changes profile when the user explicitly configured a matching
    /// model. Otherwise it returns the active profile; it never invents a provider.
    func profileID(for task: AITaskKind, fallback: UUID?) -> UUID? {
        switch task {
        case .classification, .translation, .extraction:
            return economyProfileID ?? fallback
        case .planning, .code, .research:
            return strongProfileID ?? fallback
        case .screenshot:
            return visionProfileID ?? fallback
        }
    }
}

enum AITaskKind: String, Codable {
    case classification, translation, extraction, planning, code, research, screenshot

    static func inferred(from text: String) -> AITaskKind {
        let lower = text.lowercased()
        if lower.contains("screenshot") || text.contains("截图") { return .screenshot }
        if lower.contains("translate") || text.contains("翻译") { return .translation }
        if lower.contains("extract") || text.contains("提取") || text.contains("表格") { return .extraction }
        if lower.contains("classify") || text.contains("分类") { return .classification }
        if lower.contains("code") || lower.contains("debug") || text.contains("代码") { return .code }
        if lower.contains("research") || text.contains("研究") || text.contains("调研") { return .research }
        return .planning
    }
}

enum AIModelRoutingStore {
    static func load() -> AIModelRoutingPolicy {
        guard let text = Preferences.string(.aiModelRouting),
              let data = text.data(using: .utf8),
              let policy = try? JSONDecoder().decode(AIModelRoutingPolicy.self, from: data) else {
            return AIModelRoutingPolicy()
        }
        return policy
    }

    static func save(_ policy: AIModelRoutingPolicy) {
        if let data = try? JSONEncoder().encode(policy),
           let text = String(data: data, encoding: .utf8) {
            Preferences.set(text, for: .aiModelRouting)
        }
    }
}

enum AIModelPricingStore {
    static func load(defaults: UserDefaults? = nil) -> [String: AIModelPricing] {
        guard let text = Preferences.string(.aiModelPricing, in: defaults),
              let data = text.data(using: .utf8),
              let values = try? JSONDecoder().decode([String: AIModelPricing].self, from: data) else {
            return [:]
        }
        return values
    }

    static func save(_ pricing: [String: AIModelPricing], defaults: UserDefaults? = nil) {
        guard let data = try? JSONEncoder().encode(pricing),
              let text = String(data: data, encoding: .utf8) else { return }
        Preferences.set(text, for: .aiModelPricing, in: defaults)
    }

    static func pricing(for profile: AIProviderProfile) -> AIModelPricing? {
        load()[profile.id.uuidString]
    }
}

enum AITaskBudgetStore {
    static func load(defaults: UserDefaults? = nil) -> AITaskBudget {
        guard let text = Preferences.string(.aiTaskBudget, in: defaults),
              let data = text.data(using: .utf8),
              let budget = try? JSONDecoder().decode(AITaskBudget.self, from: data) else {
            return .default
        }
        return budget
    }

    static func save(_ budget: AITaskBudget, defaults: UserDefaults? = nil) {
        let normalized = AITaskBudget(maxRounds: min(100, max(1, budget.maxRounds)),
                                      maxSeconds: min(3600, max(30, budget.maxSeconds)),
                                      maxInputTokens: min(5_000_000, max(10_000, budget.maxInputTokens)),
                                      maxOutputTokens: min(500_000, max(1_000, budget.maxOutputTokens)),
                                      maxEstimatedCost: budget.maxEstimatedCost.flatMap {
                                        $0.isFinite && $0 > 0 ? min(10_000, $0) : nil
                                      })
        if let data = try? JSONEncoder().encode(normalized),
           let text = String(data: data, encoding: .utf8) {
            Preferences.set(text, for: .aiTaskBudget, in: defaults)
        }
    }
}
