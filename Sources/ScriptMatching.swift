import Foundation
import JavaScriptCore

/// @match / @include / @exclude 规则编译。
/// 生成的正则在页面内执行，以便同时覆盖 frame 的 location。
enum ScriptMatching {

    struct Rule {
        let source: String
        let flags: String
        let matchesURLPath: Bool

        var array: [Any] { [source, flags, matchesURLPath] }
    }

    static func guardJavaScript(matchPatterns: [String] = [],
                                includes: [String] = [],
                                excludeMatches: [String],
                                excludes: [String],
                                noframes: Bool) -> String {
        let matchRules = matchPatterns.compactMap { compileMatch($0) }
        let includeRules = includes.compactMap { compileInclude($0) }
        let primaryRules = matchRules + includeRules
        let excludeMatchRules = excludeMatches.compactMap { compileMatch($0) }
        let excludeRules = excludes.compactMap { compileInclude($0) }
        let includeJSON = jsonString(primaryRules.map { $0.array })
        let excludeMatchJSON = jsonString(excludeMatchRules.map { $0.array })
        let excludeJSON = jsonString(excludeRules.map { $0.array })
        let includeCount = matchPatterns.count + includes.count

        return """
        const pinbarHref = String(location.href || '').split('#')[0];
        const pinbarHrefNoQuery = pinbarHref.split('?')[0];
        const pinbarAnyRule = (rules) => {
          for (const rule of rules) {
            try {
              const re = new RegExp(rule[0], rule[1] || '');
              re.lastIndex = 0;
              if (re.test(pinbarHref)) return true;
              if (rule[2] && pinbarHrefNoQuery !== pinbarHref) {
                re.lastIndex = 0;
                if (re.test(pinbarHrefNoQuery)) return true;
              }
            } catch (_) {}
          }
          return false;
        };
        const pinbarIncludes = \(includeJSON);
        const pinbarExcludeMatches = \(excludeMatchJSON);
        const pinbarExcludes = \(excludeJSON);
        if (\(includeCount) > 0 && !pinbarAnyRule(pinbarIncludes)) return;
        if (pinbarAnyRule(pinbarExcludeMatches) || pinbarAnyRule(pinbarExcludes)) return;
        if (\(noframes ? "true" : "false") && window.top !== window.self) return;
        """
    }

    /// 原生侧复核消息来源，避免仅依赖页面内 guard。
    /// 只接收基础规则，便于匹配测试 target 独立编译此文件。
    static func isAllowed(url: String,
                          isMainFrame: Bool,
                          enabled: Bool,
                          matchPatterns: [String],
                          includes: [String],
                          excludeMatches: [String],
                          excludes: [String],
                          noframes: Bool) -> Bool {
        guard enabled else { return false }
        let guardJS = guardJavaScript(
            matchPatterns: matchPatterns,
            includes: includes,
            excludeMatches: excludeMatches,
            excludes: excludes,
            noframes: noframes)
        let frameSetup = isMainFrame ? "window.top = window;" : "window.top = {};"
        let source = """
        (() => {
          const location = { href: \(jsonString(url)) };
          const window = {};
          window.self = window;
          \(frameSetup)
          \(guardJS)
          return true;
        })()
        """
        guard let context = JSContext() else { return false }
        return context.evaluateScript(source)?.toBool() ?? false
    }

    static func compileMatch(_ raw: String) -> Rule? {
        let pattern = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pattern.isEmpty else { return nil }
        if pattern == "<all_urls>" {
            return Rule(source: "^[a-z][a-z0-9+.-]*://.*$", flags: "", matchesURLPath: true)
        }

        guard let separator = pattern.range(of: "://") else { return nil }
        let schemeText = String(pattern[..<separator.lowerBound]).lowercased()
        let rest = String(pattern[separator.upperBound...])
        let schemeExpression: String
        if schemeText == "*" {
            schemeExpression = "https?"
        } else if isValidScheme(schemeText) {
            schemeExpression = escape(schemeText)
        } else {
            return nil
        }

        let authority: String
        let path: String
        if let slash = rest.firstIndex(of: "/") {
            authority = String(rest[..<slash])
            path = String(rest[slash...])
        } else {
            authority = rest
            path = ""
        }
        guard !authority.contains("?"), !authority.contains("#"), !authority.contains("@") else {
            return nil
        }

        var host = authority
        var port: String?
        if authority.hasPrefix("[") {
            guard let closing = authority.firstIndex(of: "]") else { return nil }
            host = String(authority[...closing])
            let remainder = String(authority[authority.index(after: closing)...])
            if !remainder.isEmpty {
                guard remainder.hasPrefix(":") else { return nil }
                port = String(remainder.dropFirst())
            }
        } else if let colon = authority.lastIndex(of: ":") {
            let possiblePort = String(authority[authority.index(after: colon)...])
            if possiblePort == "*" || Int(possiblePort) != nil {
                host = String(authority[..<colon])
                port = possiblePort
            }
        }

        let isFile = schemeText == "file"
        let hostExpression: String
        if host == "*" {
            hostExpression = isFile ? "[^:/?#]*" : "[^:/?#]+"
        } else if host.isEmpty {
            guard isFile else { return nil }
            hostExpression = ""
        } else if host.hasPrefix("*.") {
            let base = String(host.dropFirst(2)).lowercased()
            guard isValidHost(base, allowWildcard: false) else { return nil }
            hostExpression = "(?:.+\\.)?" + escape(base)
        } else {
            let normalizedHost = host.lowercased()
            guard isValidHost(normalizedHost, allowWildcard: false) else { return nil }
            if isFile, normalizedHost == "localhost" {
                hostExpression = "(?:localhost|)"
            } else {
                hostExpression = escape(normalizedHost)
            }
        }

        var portExpression = "(?::\\d+)?"
        if let port {
            if port == "*" {
                portExpression = "(?::\\d+)?"
            } else if let value = Int(port), (1...65535).contains(value) {
                if (schemeText == "http" && value == 80) || (schemeText == "https" && value == 443) {
                    portExpression = "(?::\(value))?"
                } else {
                    portExpression = ":\(value)"
                }
            } else {
                return nil
            }
        }

        let pathExpression: String
        if path.isEmpty {
            pathExpression = "(?:/.*)?"
        } else {
            guard path.hasPrefix("/") else { return nil }
            pathExpression = globBody(path)
        }

        let source = "^" + schemeExpression + "://" + hostExpression + portExpression + pathExpression + "$"
        guard (try? NSRegularExpression(pattern: source)) != nil else { return nil }
        return Rule(source: source, flags: "", matchesURLPath: true)
    }

    static func compileInclude(_ raw: String) -> Rule? {
        let pattern = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pattern.isEmpty else { return nil }
        if let regex = parseRegexInclude(pattern) {
            return Rule(source: regex.source, flags: regex.flags, matchesURLPath: false)
        }
        return Rule(source: globExpression(pattern), flags: "", matchesURLPath: false)
    }

    private static func parseRegexInclude(_ pattern: String) -> (source: String, flags: String)? {
        guard pattern.hasPrefix("/"), pattern.count >= 2 else { return nil }
        let slashIndices = pattern.indices.filter { pattern[$0] == "/" }
        guard let closing = slashIndices.last, closing != pattern.startIndex else { return nil }
        let source = String(pattern[pattern.index(after: pattern.startIndex)..<closing])
        guard !source.isEmpty else { return nil }
        let flags = String(pattern[pattern.index(after: closing)...])
        let allowedFlags = CharacterSet(charactersIn: "gimsuvy")
        guard flags.unicodeScalars.allSatisfy({ allowedFlags.contains($0) }) else { return nil }
        return (source, flags)
    }

    private static func isValidScheme(_ scheme: String) -> Bool {
        guard let first = scheme.first, first.isLetter else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789+.-")
        return scheme.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func isValidHost(_ host: String, allowWildcard: Bool) -> Bool {
        guard !host.isEmpty, !host.contains("/") else { return false }
        if host.hasPrefix("["), host.hasSuffix("]") {
            return host.count > 2
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-_")
        return host.unicodeScalars.allSatisfy { allowed.contains($0) || (allowWildcard && $0 == "*") }
    }

    private static func globExpression(_ glob: String) -> String {
        "^" + globBody(glob) + "$"
    }

    private static func globBody(_ glob: String) -> String {
        let parts = glob.components(separatedBy: "*")
        return parts.map { escape($0) }.joined(separator: ".*")
    }

    private static func escape(_ text: String) -> String {
        let special = CharacterSet(charactersIn: "\\.[]{}()*+-?^$|")
        var result = ""
        for scalar in text.unicodeScalars {
            if special.contains(scalar) { result += "\\" }
            result.unicodeScalars.append(scalar)
        }
        return result
    }

    private static func jsonString(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]),
              let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }
}
