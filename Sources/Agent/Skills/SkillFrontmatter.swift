import Foundation

/// 从 SKILL.md frontmatter 解析出的最小元数据。正文原样返回，绝不执行。
struct SkillFrontmatter: Equatable {
    let name: String
    let description: String
    var category: String = "general"
    var maturity: String = "unreviewed"
    var requires: [String] = []
    var license: String?
    let body: String
}

/// 极简 SKILL.md frontmatter 解析器，只认 `name` / `description` 两个必填字段。
///
/// 支持带引号（单/双）与多行值：`|` / `>` 块标量、空值后的缩进续行，
/// 以及普通单行值后的缩进续行。未知字段忽略；缺 name/description 报错。
/// 任何 YAML 高级语法（锚点、流式集合等）都不支持，遇到无法解析的行直接报错。
enum SkillFrontmatterParser {
    static let nameKey = "name"
    static let descriptionKey = "description"

    static func parse(_ markdown: String) throws -> SkillFrontmatter {
        var lines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
        // 去掉可能的 BOM。
        if var first = lines.first, first.hasPrefix("\u{FEFF}") {
            first.removeFirst()
            lines[0] = first
        }

        guard let firstLine = lines.first?.trimmingCharacters(in: .whitespaces),
              firstLine == "---" else {
            throw SkillError.invalidFrontmatter
        }

        var fields: [String: String] = [:]
        var lastKey: String?
        var index = 1
        var sawClosingDelimiter = false
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed == "---" || trimmed == "..." {
                index += 1
                sawClosingDelimiter = true
                break
            }

            if trimmed.isEmpty {
                // 空行：在字段块中只是分隔，跳过。
                index += 1
                continue
            }

            if line.first == " " || line.first == "\t" {
                // 缩进续行，归属上一个 key；没有上一个 key 说明格式非法。
                guard let key = lastKey else {
                    throw SkillError.invalidFrontmatter
                }
                var block: [String] = []
                var blockEnd = index
                while blockEnd < lines.count {
                    let blockLine = lines[blockEnd]
                    let blockTrimmed = blockLine.trimmingCharacters(in: .whitespaces)
                    if blockTrimmed == "---" || blockTrimmed == "..." {
                        break
                    }
                    if blockTrimmed.isEmpty {
                        block.append("")
                        blockEnd += 1
                        continue
                    }
                    if blockLine.first == " " || blockLine.first == "\t" {
                        block.append(stripCommonIndent(blockLine))
                        blockEnd += 1
                    } else {
                        break
                    }
                }
                // 去掉块尾的空行。
                while let last = block.last, last.isEmpty {
                    block.removeLast()
                }
                let existing = fields[key] ?? ""
                let joined = block.joined(separator: "\n")
                fields[key] = existing.isEmpty ? joined : existing + "\n" + joined
                index = blockEnd
                continue
            }

            guard let colon = trimmed.firstIndex(of: ":") else {
                throw SkillError.invalidFrontmatter
            }
            let key = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            var value = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            index += 1

            if value == "|" || value == ">" {
                // 块标量：后续缩进行都是该字段内容。
                lastKey = key
                continue
            }
            if value.isEmpty {
                lastKey = key
                fields[key] = ""
                continue
            }

            lastKey = key
            fields[key] = unquote(value)
        }

        guard sawClosingDelimiter else {
            // 只有起始 --- 没有闭合分隔线：整份文件都是 frontmatter，格式非法。
            throw SkillError.invalidFrontmatter
        }
        guard let rawName = fields[Self.nameKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawName.isEmpty else {
            throw SkillError.missingFrontmatterField(Self.nameKey)
        }
        guard let rawDescription = fields[Self.descriptionKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !rawDescription.isEmpty else {
            throw SkillError.missingFrontmatterField(Self.descriptionKey)
        }

        var bodyLines = Array(lines[index...])
        while let first = bodyLines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            bodyLines.removeFirst()
        }
        while let last = bodyLines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            bodyLines.removeLast()
        }
        let body = bodyLines.joined(separator: "\n")

        let requirements = (fields["requires"] ?? "")
            .split { $0 == "," || $0 == " " }.map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "none" }
        return SkillFrontmatter(name: rawName, description: rawDescription,
                                category: fields["category"] ?? "general",
                                maturity: fields["maturity"] ?? "unreviewed",
                                requires: requirements,
                                license: fields["license"], body: body)
    }

    /// 去掉首尾匹配的单/双引号，双引号内处理最常见的 `\"` 与 `\\` 转义。
    private static func unquote(_ value: String) -> String {
        guard value.count >= 2 else { return value }
        let first = value.first!
        let last = value.last!
        if first == last && (first == "\"" || first == "'") {
            let inner = String(value.dropFirst().dropLast())
            if first == "\"" {
                return inner
                    .replacingOccurrences(of: "\\\"", with: "\"")
                    .replacingOccurrences(of: "\\\\", with: "\\")
            }
            return inner
        }
        return value
    }

    /// 去掉续行前的缩进（按该行自身前导空白，通常块内各行缩进一致）。
    private static func stripCommonIndent(_ line: String) -> String {
        var count = 0
        for character in line {
            if character == " " || character == "\t" {
                count += 1
            } else {
                break
            }
        }
        return String(line.dropFirst(count))
    }
}
