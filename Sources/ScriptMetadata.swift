import Foundation

struct ScriptResource: Codable, Equatable {
    var name: String
    var url: String
}

struct ScriptAsset: Codable, Equatable {
    var url: String
    var file: String
    var mimeType: String?
}

struct UserScript: Codable, Equatable {
    var id: UUID
    var name: String
    var js: String
    var css: String
    var enabled: Bool
    var runAtStart: Bool
    var matchPatterns: [String]
    var includePatterns: [String]
    var excludeMatchPatterns: [String]
    var excludePatterns: [String]
    var sourceURL: String?
    var installedAt: Date
    var updatedAt: Date?

    var version: String?
    var description: String?
    var updateURL: String?
    var downloadURL: String?
    var connect: [String]
    var grant: [String]
    var require: [String]
    var resource: [ScriptResource]
    var noframes: Bool
    var metadata: [String: [String]]

    var requireAssets: [ScriptAsset]
    var resourceAssets: [String: ScriptAsset]

    init(id: UUID = UUID(),
         name: String,
         js: String = "",
         css: String = "",
         enabled: Bool = true,
         runAtStart: Bool = false,
         matchPatterns: [String] = [],
         includePatterns: [String] = [],
         excludeMatchPatterns: [String] = [],
         excludePatterns: [String] = [],
         sourceURL: String? = nil,
         installedAt: Date = Date(),
         updatedAt: Date? = nil,
         version: String? = nil,
         description: String? = nil,
         updateURL: String? = nil,
         downloadURL: String? = nil,
         connect: [String] = [],
         grant: [String] = [],
         require: [String] = [],
         resource: [ScriptResource] = [],
         noframes: Bool = false,
         metadata: [String: [String]] = [:],
         requireAssets: [ScriptAsset] = [],
         resourceAssets: [String: ScriptAsset] = [:]) {
        self.id = id
        self.name = name
        self.js = js
        self.css = css
        self.enabled = enabled
        self.runAtStart = runAtStart
        self.matchPatterns = matchPatterns
        self.includePatterns = includePatterns
        self.excludeMatchPatterns = excludeMatchPatterns
        self.excludePatterns = excludePatterns
        self.sourceURL = sourceURL
        self.installedAt = installedAt
        self.updatedAt = updatedAt
        self.version = version
        self.description = description
        self.updateURL = updateURL
        self.downloadURL = downloadURL
        self.connect = connect
        self.grant = grant
        self.require = require
        self.resource = resource
        self.noframes = noframes
        self.metadata = metadata
        self.requireAssets = requireAssets
        self.resourceAssets = resourceAssets
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, js, css, enabled, runAtStart, matchPatterns, includePatterns
        case excludeMatchPatterns, excludePatterns, sourceURL, installedAt, updatedAt
        case version, description, updateURL, downloadURL, connect, grant
        case require, resource, noframes, metadata, requireAssets, resourceAssets
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "未命名脚本"
        js = try c.decodeIfPresent(String.self, forKey: .js) ?? ""
        css = try c.decodeIfPresent(String.self, forKey: .css) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        runAtStart = try c.decodeIfPresent(Bool.self, forKey: .runAtStart) ?? false
        let decodedMatches = try c.decodeIfPresent([String].self, forKey: .matchPatterns) ?? []
        metadata = try c.decodeIfPresent([String: [String]].self, forKey: .metadata) ?? [:]
        if c.contains(.includePatterns) {
            matchPatterns = decodedMatches
            includePatterns = try c.decodeIfPresent([String].self, forKey: .includePatterns) ?? []
        } else {
            let legacyIncludes = Set(metadata["include"] ?? [])
            var migratedMatches: [String] = []
            var migratedIncludes: [String] = []
            for rule in decodedMatches {
                if legacyIncludes.contains(rule)
                    || rule.hasPrefix("/")
                    || (!rule.contains("://") && rule.contains("*")) {
                    migratedIncludes.append(rule)
                } else {
                    migratedMatches.append(rule)
                }
            }
            matchPatterns = migratedMatches
            includePatterns = migratedIncludes
        }
        excludeMatchPatterns = try c.decodeIfPresent([String].self, forKey: .excludeMatchPatterns) ?? []
        excludePatterns = try c.decodeIfPresent([String].self, forKey: .excludePatterns) ?? []
        sourceURL = try c.decodeIfPresent(String.self, forKey: .sourceURL)
        installedAt = try c.decodeIfPresent(Date.self, forKey: .installedAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        updateURL = try c.decodeIfPresent(String.self, forKey: .updateURL)
        downloadURL = try c.decodeIfPresent(String.self, forKey: .downloadURL)
        connect = try c.decodeIfPresent([String].self, forKey: .connect) ?? []
        grant = try c.decodeIfPresent([String].self, forKey: .grant) ?? []
        require = try c.decodeIfPresent([String].self, forKey: .require) ?? []
        resource = try c.decodeIfPresent([ScriptResource].self, forKey: .resource) ?? []
        noframes = try c.decodeIfPresent(Bool.self, forKey: .noframes) ?? false
        requireAssets = try c.decodeIfPresent([ScriptAsset].self, forKey: .requireAssets) ?? []
        resourceAssets = try c.decodeIfPresent([String: ScriptAsset].self, forKey: .resourceAssets) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(js, forKey: .js)
        try c.encode(css, forKey: .css)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(runAtStart, forKey: .runAtStart)
        try c.encode(matchPatterns, forKey: .matchPatterns)
        try c.encode(includePatterns, forKey: .includePatterns)
        try c.encode(excludeMatchPatterns, forKey: .excludeMatchPatterns)
        try c.encode(excludePatterns, forKey: .excludePatterns)
        try c.encodeIfPresent(sourceURL, forKey: .sourceURL)
        try c.encode(installedAt, forKey: .installedAt)
        try c.encodeIfPresent(updatedAt, forKey: .updatedAt)
        try c.encodeIfPresent(version, forKey: .version)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(updateURL, forKey: .updateURL)
        try c.encodeIfPresent(downloadURL, forKey: .downloadURL)
        try c.encode(connect, forKey: .connect)
        try c.encode(grant, forKey: .grant)
        try c.encode(require, forKey: .require)
        try c.encode(resource, forKey: .resource)
        try c.encode(noframes, forKey: .noframes)
        try c.encode(metadata, forKey: .metadata)
        try c.encode(requireAssets, forKey: .requireAssets)
        try c.encode(resourceAssets, forKey: .resourceAssets)
    }

    var updateCheckURL: String? { updateURL ?? downloadURL ?? sourceURL }
    var updateDownloadURL: String? { downloadURL ?? updateURL ?? sourceURL }
    var canUpdate: Bool { updateCheckURL != nil }

    mutating func apply(_ parsed: ScriptParsedMetadata, baseURL: URL?, fallbackName: String? = nil) {
        if let name = parsed.meta["name"], !name.isEmpty {
            self.name = name
        } else if let fallbackName, !fallbackName.isEmpty {
            self.name = fallbackName
        }
        runAtStart = parsed.runAtStart
        matchPatterns = parsed.patterns
        includePatterns = parsed.includePatterns
        excludeMatchPatterns = parsed.excludeMatchPatterns
        excludePatterns = parsed.excludePatterns
        version = parsed.meta["version"]?.nonEmpty
        description = parsed.meta["description"]?.nonEmpty
        updateURL = Self.resolved(parsed.meta["updateurl"], relativeTo: baseURL)
        downloadURL = Self.resolved(parsed.meta["downloadurl"], relativeTo: baseURL)
        connect = parsed.values("connect")
        grant = parsed.values("grant")
        require = parsed.values("require").map { Self.resolved($0, relativeTo: baseURL) ?? $0 }
        resource = parsed.resources.map { resource in
            ScriptResource(name: resource.name,
                           url: Self.resolved(resource.url, relativeTo: baseURL) ?? resource.url)
        }
        noframes = parsed.noframes
        metadata = parsed.metadata
    }

    static func resolved(_ value: String?, relativeTo base: URL?) -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let url = URL(string: raw, relativeTo: base)?.absoluteURL {
            return url.absoluteString
        }
        return raw
    }

    static func compareVersions(_ lhs: String?, _ rhs: String?) -> ComparisonResult? {
        guard let lhs, let rhs else { return nil }
        guard let left = VersionParts(version: lhs),
              let right = VersionParts(version: rhs) else {
            return lhs.compare(rhs, options: [.numeric, .caseInsensitive])
        }
        let count = max(left.numbers.count, right.numbers.count)
        for index in 0..<count {
            let a = index < left.numbers.count ? left.numbers[index] : "0"
            let b = index < right.numbers.count ? right.numbers[index] : "0"
            if a.count != b.count {
                return a.count < b.count ? .orderedAscending : .orderedDescending
            }
            if a != b {
                return a < b ? .orderedAscending : .orderedDescending
            }
        }

        switch (left.prerelease, right.prerelease) {
        case (nil, nil):
            return .orderedSame
        case (nil, _?):
            return .orderedDescending
        case (_?, nil):
            return .orderedAscending
        case let (lhs?, rhs?):
            return comparePrerelease(lhs, rhs)
        }
    }

    private static func comparePrerelease(_ lhs: [String], _ rhs: [String]) -> ComparisonResult {
        for index in 0..<min(lhs.count, rhs.count) {
            let a = lhs[index]
            let b = rhs[index]
            let aNumeric = a.allSatisfy { $0.isNumber }
            let bNumeric = b.allSatisfy { $0.isNumber }
            if aNumeric && bNumeric {
                if a.count != b.count {
                    return a.count < b.count ? .orderedAscending : .orderedDescending
                }
                if a != b {
                    return a < b ? .orderedAscending : .orderedDescending
                }
            } else if aNumeric != bNumeric {
                return aNumeric ? .orderedAscending : .orderedDescending
            } else {
                let result = a.compare(b, options: [.caseInsensitive, .numeric])
                if result != .orderedSame { return result }
            }
        }
        if lhs.count == rhs.count { return .orderedSame }
        return lhs.count < rhs.count ? .orderedAscending : .orderedDescending
    }

    private static func numericParts(_ version: String) -> [String] {
        version.components(separatedBy: CharacterSet.decimalDigits.inverted)
            .filter { !$0.isEmpty }
            .map { part in
                let digits = part.drop(while: { $0 == "0" })
                return digits.isEmpty ? "0" : String(digits)
            }
    }

    private struct VersionParts {
        let numbers: [String]
        let prerelease: [String]?

        init?(version: String) {
            var core = version.trimmingCharacters(in: .whitespacesAndNewlines)
            if let build = core.firstIndex(of: "+") {
                core = String(core[..<build])
            }

            var prereleaseRange: Range<String.Index>?
            if let hyphen = core.firstIndex(of: "-") {
                let prefix = String(core[..<hyphen])
                let suffix = String(core[core.index(after: hyphen)...])
                let dateLike = prefix.count == 4
                    && prefix.allSatisfy { $0.isNumber }
                    && suffix.allSatisfy { $0.isNumber || $0 == "-" }
                if !dateLike,
                   !prefix.isEmpty,
                   prefix.contains(where: { $0.isNumber }),
                   suffix.range(of: #"^[0-9A-Za-z.-]+$"#, options: .regularExpression) != nil {
                    prereleaseRange = hyphen..<core.endIndex
                }
            }
            if prereleaseRange == nil,
               let match = core.range(of: Self.prereleasePattern,
                                      options: [.caseInsensitive, .regularExpression]) {
                prereleaseRange = match
            }

            if let prereleaseRange {
                let suffix = String(core[prereleaseRange])
                    .trimmingCharacters(in: CharacterSet(charactersIn: "-._"))
                core = String(core[..<prereleaseRange.lowerBound])
                prerelease = Self.identifiers(from: suffix)
            } else {
                prerelease = nil
            }

            numbers = UserScript.numericParts(core)
            guard !numbers.isEmpty else { return nil }
        }

        private static let prereleasePattern =
            #"[-._]?(alpha|beta|preview|pre|rc|dev|snapshot|a|b)(?:[-. _]?[0-9]+)?(?:[-.][0-9A-Za-z]+)*$"#

        private static func identifiers(from suffix: String) -> [String] {
            var tokens: [String] = []
            var current = ""
            var previousIsNumber: Bool?
            for character in suffix {
                if character == "." || character == "-" || character == "_" {
                    if !current.isEmpty { tokens.append(current); current = "" }
                    previousIsNumber = nil
                    continue
                }
                let isNumber = character.isNumber
                if let previousIsNumber, previousIsNumber != isNumber, !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
                current.append(character)
                previousIsNumber = isNumber
            }
            if !current.isEmpty { tokens.append(current) }
            return tokens.map { token in
                guard token.allSatisfy({ $0.isNumber }) else { return token }
                let digits = token.drop(while: { $0 == "0" })
                return digits.isEmpty ? "0" : String(digits)
            }
        }
    }
}

struct ScriptParsedMetadata {
    var metadata: [String: [String]] = [:]
    var meta: [String: String] = [:]
    var patterns: [String] = []
    var includePatterns: [String] = []
    var excludeMatchPatterns: [String] = []
    var excludePatterns: [String] = []
    var resources: [ScriptResource] = []
    var runAtStart = false
    var noframes = false
    var body = ""

    func values(_ key: String) -> [String] {
        metadata[key.lowercased()] ?? []
    }
}

enum ScriptMetadataParser {
    static func parse(_ source: String) -> ScriptParsedMetadata {
        var result = ScriptParsedMetadata()
        var bodyLines: [String] = []
        var inBlock = false

        for line in source.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !inBlock, trimmed.contains("==UserScript==") {
                inBlock = true
                continue
            }
            if inBlock, trimmed.contains("==/UserScript==") {
                inBlock = false
                continue
            }
            guard inBlock else {
                bodyLines.append(line)
                continue
            }

            var content = trimmed
            if content.hasPrefix("//") {
                content = String(content.dropFirst(2))
            }
            content = content.trimmingCharacters(in: .whitespaces)
            guard content.hasPrefix("@") else { continue }
            content = String(content.dropFirst())

            let key: String
            let value: String
            if let whitespace = content.rangeOfCharacter(from: .whitespaces) {
                key = String(content[..<whitespace.lowerBound]).lowercased()
                value = String(content[whitespace.upperBound...]).trimmingCharacters(in: .whitespaces)
            } else {
                key = content.lowercased()
                value = ""
            }
            guard !key.isEmpty else { continue }

            result.metadata[key, default: []].append(value)
            if result.meta[key] == nil { result.meta[key] = value }

            switch key {
            case "match":
                result.patterns.append(value)
            case "include":
                result.includePatterns.append(value)
            case "exclude-match":
                result.excludeMatchPatterns.append(value)
            case "exclude":
                result.excludePatterns.append(value)
            case "run-at":
                result.runAtStart = value.lowercased() == "document-start"
            case "noframes":
                result.noframes = true
            case "resource":
                if let resource = parseResource(value) {
                    result.resources.append(resource)
                }
            default:
                break
            }
        }

        result.body = bodyLines.joined(separator: "\n")
        return result
    }

    private static func parseResource(_ value: String) -> ScriptResource? {
        guard let whitespace = value.rangeOfCharacter(from: .whitespaces) else { return nil }
        let name = String(value[..<whitespace.lowerBound])
        let url = String(value[whitespace.upperBound...]).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !url.isEmpty else { return nil }
        return ScriptResource(name: name, url: url)
    }
}

func scriptLocalized(_ key: String, fallback: String) -> String {
    NSLocalizedString(key, bundle: .main, value: fallback, comment: "")
}

func scriptLocalizedFormat(_ key: String, fallback: String, _ arguments: CVarArg...) -> String {
    String(format: scriptLocalized(key, fallback: fallback), arguments: arguments)
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
