import Foundation

/// 技能管理对外展示的错误。错误正文只包含本地化后的安全描述，
/// 不回显技能文件内容；技能内容一律视为不可信数据。
enum SkillError: Error, Equatable, LocalizedError {
    case invalidFrontmatter
    case missingFrontmatterField(String)
    case invalidName
    case duplicateName(String)
    case pathConflict(String)
    case symlinkRejected
    case escapeRejected
    case invalidSource
    case missingSKILLMD
    case skillNotFound(String)
    case skillDisabled(String)
    case bodyTooLarge
    case resourceTooLarge(String)
    case tooManyResources
    case invalidResourcePath
    case resourceNotFound(String)
    case storage
    case unsupportedMetadataVersion(Int)
    case encoding
    case invalidArguments
    case unknownTool(String)

    var errorDescription: String? {
        switch self {
        case .invalidFrontmatter:
            return LT("Skills", "error.invalid_frontmatter")
        case .missingFrontmatterField(let field):
            return LT("Skills", "error.missing_field", field)
        case .invalidName:
            return LT("Skills", "error.invalid_name")
        case .duplicateName(let name):
            return LT("Skills", "error.duplicate_name", name)
        case .pathConflict(let name):
            return LT("Skills", "error.path_conflict", name)
        case .symlinkRejected:
            return LT("Skills", "error.symlink_rejected")
        case .escapeRejected:
            return LT("Skills", "error.escape_rejected")
        case .invalidSource:
            return LT("Skills", "error.invalid_source")
        case .missingSKILLMD:
            return LT("Skills", "error.missing_skill_md")
        case .skillNotFound(let name):
            return LT("Skills", "error.skill_not_found", name)
        case .skillDisabled(let name):
            return LT("Skills", "error.skill_disabled", name)
        case .bodyTooLarge:
            return LT("Skills", "error.body_too_large")
        case .resourceTooLarge(let path):
            return LT("Skills", "error.resource_too_large", path)
        case .tooManyResources:
            return LT("Skills", "error.too_many_resources")
        case .invalidResourcePath:
            return LT("Skills", "error.invalid_resource_path")
        case .resourceNotFound(let path):
            return LT("Skills", "error.resource_not_found", path)
        case .storage:
            return LT("Skills", "error.storage")
        case .unsupportedMetadataVersion(let version):
            return LT("Skills", "error.metadata_version", version)
        case .encoding:
            return LT("Skills", "error.encoding")
        case .invalidArguments:
            return LT("Skills", "error.invalid_arguments")
        case .unknownTool(let name):
            return LT("Skills", "error.unknown_tool", name)
        }
    }
}
