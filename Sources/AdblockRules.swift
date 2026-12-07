import Foundation
import CryptoKit
import WebKit

// MARK: - 数据模型

struct AdblockSubscription: Codable, Equatable, Identifiable {
    let id: String
    var name: String
    var urlString: String
    var isEnabled: Bool
    let isBuiltIn: Bool

    static let easyListID = "easylist_min"
    static let easyListChinaID = "easylist_china"

    static var builtIns: [AdblockSubscription] {
        [
            AdblockSubscription(
                id: easyListID,
                name: "EasyList",
                urlString: "https://gitlab.com/eyeo/filterlists/contentblockerlists/-/raw/master/easylist_min_content_blocker.json",
                isEnabled: true,
                isBuiltIn: true
            ),
            AdblockSubscription(
                id: easyListChinaID,
                name: "EasyList China",
                urlString: "https://gitlab.com/eyeo/filterlists/contentblockerlists/-/raw/master/easylist+easylistchina-minified.json",
                isEnabled: true,
                isBuiltIn: true
            )
        ]
    }
}

struct AdblockListState: Codable, Equatable, Identifiable {
    let listID: String
    var lastSuccessAt: Date?
    var lastAttemptAt: Date?
    var lastFailureReason: String?
    /// 最近一次“下载并编译成功”的 JSON 规则条数。
    var ruleCount: Int?
    /// 优先保存 HTTP ETag；服务器未提供时为 nil。规则数仍可用于展示版本。
    var version: String?
    var isUpdating: Bool = false

    var id: String { listID }
}

struct AdblockDomainRule: Codable, Equatable, Identifiable {
    var id: UUID
    var domain: String
    var isEnabled: Bool
    let createdAt: Date
}

struct AdblockCSSRule: Codable, Equatable, Identifiable {
    var id: UUID
    var domain: String
    var selector: String
    var isEnabled: Bool
    let createdAt: Date
}

struct AdblockScriptletRule: Codable, Equatable, Identifiable {
    var id: UUID
    var domain: String
    var name: String
    var arguments: [String]
    var isEnabled: Bool
    let createdAt: Date
}

struct AdblockUpdateResult {
    var updatedIDs: [String] = []
    var failedIDs: [String] = []
    /// 下载或编译失败后，仍成功挂载旧编译缓存的列表。
    var cachedFallbackIDs: [String] = []
    var failures: [String: String] = [:]

    var success: Bool { failedIDs.isEmpty }
}

enum AdblockError: LocalizedError {
    case invalidURL
    case duplicateSubscription
    case listNotFound
    case builtInCannotRemove
    case invalidDomain
    case invalidSelector
    case unsupportedScriptlet(String)
    case invalidScriptletArguments(String)
    case contentStoreUnavailable
    case invalidResponse(String)
    case network(String)
    case compilationFailed(String)
    case invalidBackup(String)
    case unsupportedBackupVersion(Int)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "请输入有效的 http(s) 订阅地址。"
        case .duplicateSubscription:
            return "该订阅地址已存在。"
        case .listNotFound:
            return "找不到该广告过滤列表。"
        case .builtInCannotRemove:
            return "内置列表不能删除，但可以停用。"
        case .invalidDomain:
            return "请输入有效的域名，例如 example.com 或 *.example.com。"
        case .invalidSelector:
            return "CSS 选择器无效：请检查是否为空、超长，或存在未闭合的括号、引号及多余分隔符。"
        case .unsupportedScriptlet(let name):
            return "仅支持 abort-on-property-read 和 set-constant，不支持：\(name)"
        case .invalidScriptletArguments(let detail):
            return "scriptlet 参数无效：\(detail)"
        case .contentStoreUnavailable:
            return "WKContentRuleListStore 不可用。"
        case .invalidResponse(let detail), .network(let detail), .compilationFailed(let detail):
            return detail
        case .invalidBackup(let detail):
            return "广告过滤备份无效：\(detail)"
        case .unsupportedBackupVersion(let version):
            return "不支持的广告过滤备份版本：\(version)"
        }
    }
}

extension Notification.Name {
    /// 订阅启用状态、用户规则或 scriptlet 规则发生变化；页面需重建/重载后生效。
    static let adblockStoreDidChange = Notification.Name("pinbar.adblock.storeDidChange")
    /// 列表下载/编译状态变化，通常只需刷新设置页状态。
    static let adblockListStatesDidChange = Notification.Name("pinbar.adblock.listStatesDidChange")
}

// MARK: - 域名与选择器校验

enum AdblockDomainMatcher {

    /// 规范化域名。默认接受 example.com、*.example.com，也接受 URL 形式并取其 host。
    static func normalize(_ rawValue: String, allowGlobal: Bool = false) throws -> String {
        var value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value == "*", allowGlobal { return "*" }

        var isWildcard = false
        if value.hasPrefix("*.") {
            isWildcard = true
            value = String(value.dropFirst(2))
        }
        if let schemeRange = value.range(of: "://") {
            value = String(value[schemeRange.upperBound...])
            if value.hasPrefix("*.") {
                isWildcard = true
                value = String(value.dropFirst(2))
            }
        }
        if let cut = value.firstIndex(where: { "/?#".contains($0) }) {
            value = String(value[..<cut])
        }
        if let at = value.lastIndex(of: "@") {
            value = String(value[value.index(after: at)...])
        }
        // 去掉端口；当前不专门支持 IPv6 字面量。
        if let colon = value.firstIndex(of: ":") {
            value = String(value[..<colon])
        }
        if value.hasSuffix(".") { value.removeLast() }

        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
        guard !value.isEmpty, value.count <= 253,
              value.rangeOfCharacter(from: allowed.inverted) == nil,
              !value.contains("..") else {
            throw AdblockError.invalidDomain
        }
        let labels = value.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy({ label in
            !label.isEmpty && label.count <= 63
                && !label.hasPrefix("-") && !label.hasSuffix("-")
        }) else {
            throw AdblockError.invalidDomain
        }
        return isWildcard ? "*.\(value)" : value
    }

    static func rootDomain(for pattern: String) -> String {
        pattern.hasPrefix("*.") ? String(pattern.dropFirst(2)) : pattern
    }

    /// 域名规则默认同时匹配根域和子域；*.example.com 也保留根域匹配，和现有白名单一致。
    static func matches(host: String?, pattern: String) -> Bool {
        guard let host else { return false }
        let normalizedHost = host.lowercased()
        if pattern == "*" { return true }
        let root = rootDomain(for: pattern)
        return normalizedHost == root || normalizedHost.hasSuffix(".\(root)")
    }

    static func ifDomainValues(for pattern: String) -> [String] {
        guard pattern != "*" else { return [] }
        let root = rootDomain(for: pattern)
        // WebKit 内容拦截器使用 *example.com 表示 example.com 及其子域。
        return [root, "*\(root)"]
    }
}

enum AdblockSelectorValidator {
    static func normalize(_ rawValue: String) throws -> String {
        let selector = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selector.isEmpty, selector.count <= 4096,
              !selector.unicodeScalars.contains(where: {
                  $0.value < 0x20 && ![9, 10, 13].contains($0.value)
              }) else {
            throw AdblockError.invalidSelector
        }

        var stack: [Character] = []
        var quote: Character?
        var isEscaped = false
        var segmentStart = selector.startIndex
        var index = selector.startIndex

        for character in selector {
            let nextIndex = selector.index(after: index)
            if isEscaped {
                isEscaped = false
                index = nextIndex
                continue
            }
            if character == "\\" {
                isEscaped = true
                index = nextIndex
                continue
            }
            if let currentQuote = quote {
                if character == currentQuote { quote = nil }
                index = nextIndex
                continue
            }
            if character == "\"" || character == "'" {
                quote = character
                index = nextIndex
                continue
            }

            switch character {
            case "[":
                stack.append("]")
            case "(":
                stack.append(")")
            case "]", ")":
                guard stack.popLast() == character else {
                    throw AdblockError.invalidSelector
                }
            case "{", "}", ";":
                throw AdblockError.invalidSelector
            case ",":
                if stack.isEmpty {
                    try validateSegment(selector[segmentStart..<index])
                    segmentStart = nextIndex
                }
            default:
                break
            }
            index = nextIndex
        }

        guard !isEscaped, quote == nil, stack.isEmpty else {
            throw AdblockError.invalidSelector
        }
        try validateSegment(selector[segmentStart..<selector.endIndex])
        return selector
    }

    private static func validateSegment(_ rawSegment: Substring) throws {
        let segment = rawSegment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !segment.isEmpty,
              let first = segment.first, !"+>~".contains(first),
              let last = segment.last, !"+>~".contains(last) else {
            throw AdblockError.invalidSelector
        }
    }
}

// MARK: - 用户规则 → Safari Content Blocker JSON

enum AdblockRuleCompiler {

    static func userRulesJSON(domainRules: [AdblockDomainRule],
                              cssRules: [AdblockCSSRule]) throws -> String {
        var objects: [[String: Any]] = []

        for rule in domainRules where rule.isEnabled {
            let root = AdblockDomainMatcher.rootDomain(for: rule.domain)
            let escapedDomain = NSRegularExpression.escapedPattern(for: root)
            // 同时覆盖 URL 末尾没有 "/" 的情况；主机后只能是端口、路径、查询、片段或行尾。
            let urlFilter = "^[a-z][a-z0-9+.-]*://([^/?#@]*@)?([^/?#]*\\.)?\(escapedDomain)([:/?#].*)?$"
            objects.append([
                "trigger": [
                    "url-filter": urlFilter,
                    "url-filter-is-case-sensitive": false
                ],
                "action": ["type": "block"]
            ])
        }

        for rule in cssRules where rule.isEnabled {
            var trigger: [String: Any] = ["url-filter": ".*"]
            let domains = AdblockDomainMatcher.ifDomainValues(for: rule.domain)
            if !domains.isEmpty { trigger["if-domain"] = domains }
            objects.append([
                "trigger": trigger,
                "action": [
                    "type": "css-display-none",
                    "selector": rule.selector
                ]
            ])
        }

        let data = try JSONSerialization.data(withJSONObject: objects, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    static func ruleCount(in data: Data) -> Int? {
        guard let rules = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            return nil
        }
        return rules.count
    }

    static func userRulesSignature(domainRules: [AdblockDomainRule],
                                   cssRules: [AdblockCSSRule]) -> String {
        let activeDomains = domainRules.filter(\.isEnabled).sorted { $0.id.uuidString < $1.id.uuidString }
        let activeCSS = cssRules.filter(\.isEnabled).sorted { $0.id.uuidString < $1.id.uuidString }
        guard !activeDomains.isEmpty || !activeCSS.isEmpty,
              let json = try? userRulesJSON(domainRules: activeDomains, cssRules: activeCSS) else {
            return ""
        }
        let digest = SHA256.hash(data: Data(json.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - 元素选择器

enum AdblockElementPicker {
    /// 页面通过现有 pinbar 消息桥收到该 type；同时也会派发 DOM CustomEvent。
    static let messageType = "adblock-element-selected"

    /// 执行后进入元素选择模式。点击元素会生成唯一 CSS 路径并上报 host/selector；Esc 取消。
    static let javaScript = #"""
    (() => {
      if (window.__pinbarAdblockPickerCancel) {
        try { window.__pinbarAdblockPickerCancel(); } catch (e) {}
      }
      let hovered = null;
      let previousOutline = '';
      let previousOutlinePriority = '';

      function restore() {
        if (hovered) {
          hovered.style.setProperty('outline', previousOutline, previousOutlinePriority);
        }
        hovered = null;
      }

      function hover(element) {
        if (!element || element === hovered) return;
        restore();
        hovered = element;
        previousOutline = element.style.outline;
        previousOutlinePriority = element.style.getPropertyPriority('outline');
        element.style.outline = '2px solid #0a84ff';
      }

      function escapeID(value) {
        if (window.CSS && typeof CSS.escape === 'function') return CSS.escape(value);
        return value.replace(/([^a-zA-Z0-9_-])/g, '\\$1');
      }

      function nthPath(element) {
        let index = 1;
        let sibling = element.previousElementSibling;
        while (sibling) {
          if (sibling.tagName === element.tagName) index += 1;
          sibling = sibling.previousElementSibling;
        }
        return element.tagName.toLowerCase() + ':nth-of-type(' + index + ')';
      }

      function uniqueSelector(selector, element) {
        if (!selector) return false;
        try {
          const matches = document.querySelectorAll(selector);
          return matches.length === 1 && matches[0] === element;
        } catch (e) {
          return false;
        }
      }

      function selectorFor(element) {
        const parts = [];
        let node = element;
        while (node && node.nodeType === 1 && parts.length < 32) {
          if (node.id) {
            const idSelector = '#' + escapeID(node.id);
            try {
              if (document.querySelectorAll(idSelector).length === 1) {
                const candidate = [idSelector].concat(parts).join(' > ');
                if (uniqueSelector(candidate, element)) return candidate;
              }
            } catch (e) {}
          }
          parts.unshift(nthPath(node));
          const candidate = parts.join(' > ');
          if (candidate.length <= 4096 && uniqueSelector(candidate, element)) return candidate;
          if (node === document.documentElement) break;
          node = node.parentElement;
        }
        const fallback = parts.join(' > ');
        return uniqueSelector(fallback, element) ? fallback : null;
      }

      function onMouseOver(event) {
        hover(event.target);
        event.preventDefault();
        event.stopPropagation();
      }

      function onClick(event) {
        event.preventDefault();
        event.stopPropagation();
        event.stopImmediatePropagation();
        const element = event.target;
        const selector = selectorFor(element);
        const payload = {
          type: 'adblock-element-selected',
          host: location.hostname,
          selector: selector || '',
          tagName: element.tagName.toLowerCase()
        };
        try {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.pinbar) {
            window.webkit.messageHandlers.pinbar.postMessage(payload);
          }
        } catch (e) {}
        try {
          window.dispatchEvent(new CustomEvent('pinbar-adblock-element-selected', { detail: payload }));
        } catch (e) {}
        window.__pinbarLastPickedElement = payload;
        cancel();
      }

      function onKeyDown(event) {
        if (event.key === 'Escape') {
          event.preventDefault();
          event.stopPropagation();
          cancel();
        }
      }

      function cancel() {
        document.removeEventListener('mouseover', onMouseOver, true);
        document.removeEventListener('click', onClick, true);
        document.removeEventListener('keydown', onKeyDown, true);
        restore();
        try { delete window.__pinbarAdblockPickerCancel; } catch (e) {
          window.__pinbarAdblockPickerCancel = undefined;
        }
      }

      window.__pinbarAdblockPickerCancel = cancel;
      document.addEventListener('mouseover', onMouseOver, true);
      document.addEventListener('click', onClick, true);
      document.addEventListener('keydown', onKeyDown, true);
    })();
    """#
}

// MARK: - 有限 scriptlet 子集

enum AdblockScriptletFactory {
    static let supportedNames = ["abort-on-property-read", "set-constant"]

    static func validate(name: String, arguments: [String]) throws {
        guard supportedNames.contains(name) else {
            throw AdblockError.unsupportedScriptlet(name)
        }
        let cleaned = arguments.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let first = cleaned.first, !first.isEmpty, first.count <= 512 else {
            throw AdblockError.invalidScriptletArguments("缺少属性路径或路径过长")
        }
        let path = first.hasPrefix("window.") ? String(first.dropFirst(7))
            : first.hasPrefix("globalThis.") ? String(first.dropFirst(11)) : first
        let pathParts = path.split(separator: ".", omittingEmptySubsequences: false)
        let identifierStart = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_$")
        let identifierCharacters = identifierStart.union(
            CharacterSet(charactersIn: "0123456789"))
        guard !pathParts.isEmpty, pathParts.allSatisfy({ part in
            guard let firstScalar = part.first?.unicodeScalars.first,
                  part.unicodeScalars.allSatisfy({ identifierCharacters.contains($0) }) else {
                return false
            }
            return identifierStart.contains(firstScalar)
        }) else {
            throw AdblockError.invalidScriptletArguments("属性路径必须是点分隔的 JavaScript 属性名")
        }
        if cleaned.count > 1 {
            guard cleaned[1].count <= 1024,
                  cleaned[1].rangeOfCharacter(from: .controlCharacters) == nil else {
                throw AdblockError.invalidScriptletArguments("常量值过长或包含控制字符")
            }
        }
        if name == "abort-on-property-read" {
            guard cleaned.count == 1 else {
                throw AdblockError.invalidScriptletArguments("abort-on-property-read 只接受属性路径")
            }
        } else {
            guard cleaned.count == 2, !cleaned[1].isEmpty else {
                throw AdblockError.invalidScriptletArguments("set-constant 需要属性路径和常量值")
            }
        }
    }

    static func userScript(rules: [AdblockScriptletRule]) -> WKUserScript? {
        var payload: [[String: Any]] = []
        for rule in rules where rule.isEnabled {
            let arguments = rule.arguments.map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard (try? validate(name: rule.name, arguments: arguments)) != nil,
                  let domain = try? AdblockDomainMatcher.normalize(rule.domain) else {
                continue
            }
            payload.append([
                "domain": domain,
                "name": rule.name,
                "arguments": arguments
            ])
        }
        guard !payload.isEmpty else { return nil }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return nil }
        let source = scriptSource.replacingOccurrences(of: "__PINBAR_SCRIPTLETS__", with: json)
        return WKUserScript(source: source,
                            injectionTime: .atDocumentStart,
                            forMainFrameOnly: false)
    }

    /// 仅实现 abort-on-property-read 与 set-constant；不是完整 uBlock scriptlet 运行时。
    private static let scriptSource = #"""
    (() => {
      if (window.__pinbarLimitedScriptlets) return;
      window.__pinbarLimitedScriptlets = true;
      const rules = __PINBAR_SCRIPTLETS__;
      const host = location.hostname.toLowerCase();

      function domainMatches(pattern) {
        if (pattern === '*') return true;
        let root = pattern.toLowerCase();
        if (root.startsWith('*.')) root = root.slice(2);
        return host === root || host.endsWith('.' + root);
      }

      function constantValue(raw) {
        const value = raw.trim();
        if (value === 'undefined') return undefined;
        if (value === 'false') return false;
        if (value === 'true') return true;
        if (value === 'null') return null;
        if (value === "''" || value === '""') return '';
        if (value === 'noopfn' || value === 'noopFunc') return function () {};
        if (value === 'trueFunc') return function () { return true; };
        if (value === 'falseFunc') return function () { return false; };
        if (/^-?(?:\d+(?:\.\d*)?|\.\d+)$/.test(value)) return Number(value);
        if (value.length >= 2) {
          const first = value[0];
          const last = value[value.length - 1];
          if ((first === '"' && last === '"') || (first === "'" && last === "'")) {
            if (first === '"') {
              try { return JSON.parse(value); } catch (e) {}
            }
            return value.slice(1, -1).replace(/\\'/g, "'").replace(/\\\\/g, '\\');
          }
        }
        return value;
      }

      function installProperty(path, define) {
        let normalized = path.trim();
        if (normalized.startsWith('window.')) normalized = normalized.slice(7);
        if (normalized.startsWith('globalThis.')) normalized = normalized.slice(11);
        const parts = normalized.split('.').filter(Boolean);
        if (!parts.length) return true;
        const key = parts.pop();
        try {
          let owner = window;
          for (const part of parts) {
            owner = owner ? owner[part] : undefined;
            if (!owner) return false;
          }
          if (!owner) return false;
          const descriptor = Object.getOwnPropertyDescriptor(owner, key);
          if (descriptor && descriptor.configurable === false) return true;
          define(owner, key, descriptor);
          return true;
        } catch (e) {
          return true;
        }
      }

      function retryInstall(path, define) {
        let attempts = 0;
        const attempt = () => {
          if (installProperty(path, define)) return;
          attempts += 1;
          if (attempts >= 500) return;
          setTimeout(attempt, 20);
        };
        attempt();
      }

      for (const rule of rules) {
        if (!domainMatches(rule.domain)) continue;
        const args = rule.arguments || [];
        const path = args[0];
        if (!path) continue;
        if (rule.name === 'abort-on-property-read') {
          retryInstall(path, (owner, key) => {
            Object.defineProperty(owner, key, {
              configurable: true,
              enumerable: true,
              get() { throw new Error('PinBar aborted property read: ' + path); },
              set() {}
            });
          });
        } else if (rule.name === 'set-constant' && args.length >= 2) {
          const value = constantValue(args[1]);
          retryInstall(path, (owner, key) => {
            Object.defineProperty(owner, key, {
              configurable: true,
              enumerable: true,
              get() { return value; },
              set() {}
            });
          });
        }
      }
    })();
    """#
}
