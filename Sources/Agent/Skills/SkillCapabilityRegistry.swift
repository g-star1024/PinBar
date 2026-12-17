import Foundation

enum SkillCapabilityRegistry {
    static func availableRequirements() -> [String] {
        return ["browser.read", "browser.actions", "local.index", "local.memory", "file.write", "files"]
    }
}
