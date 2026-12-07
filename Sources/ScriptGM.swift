import Foundation
@preconcurrency import WebKit
import AppKit

/// 独立的 pinbarGM 消息桥。主线程只需在 WKWebView 配置阶段调用：
/// ScriptGM.shared.register(on: configuration.userContentController)
final class ScriptGM: NSObject, WKScriptMessageHandlerWithReply {
    static let shared = ScriptGM()
    static let bridgeName = "pinbarGM"

    static func worldName(for scriptID: UUID) -> String {
        "pinbar.userscript.\(scriptID.uuidString.lowercased())"
    }

    static func contentWorld(for scriptID: UUID) -> WKContentWorld {
        WKContentWorld.world(name: worldName(for: scriptID))
    }

    static let openInTabNotification = Notification.Name("pinbar.script.openInTab")
    static let openURLKey = "url"
    static let openBackgroundKey = "background"
    static var openInTabHandler: ((URL, Bool) -> Void)?

    private let storage = ScriptGMStorage.shared
    private let allowedConnectKey = "pinbar.gm.allowedConnectHosts.v1"
    private let maxResponseBytes = 5 * 1024 * 1024
    private let maxRequestBodyBytes = 2 * 1024 * 1024
    private let lock = NSLock()

    func register(on userContentController: WKUserContentController) {
        // 每个脚本使用独立 world；页面和其他用户脚本都无法访问此消息处理器。
        for script in ScriptStore.shared.scriptsForInjection where script.enabled {
            userContentController.addScriptMessageHandler(
                self, contentWorld: Self.contentWorld(for: script.id), name: Self.bridgeName)
        }
    }

    // MARK: - Bootstrap

    func bootstrapSource(for script: UserScript) -> String {
        let values = storage.values(for: script.id)
        let resources = resourceBootstrap(for: script)
        let info: [String: Any] = [
            "scriptHandler": "PinBar",
            "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev",
            "platform": "mac",
            "script": scriptInfo(script)
        ]
        let scriptID = script.id.uuidString
        let valuesJSON = Self.jsonString(values)
        let resourcesJSON = Self.jsonString(resources)
        let infoJSON = Self.jsonString(info)
        let grants = Self.normalizedGrants(script.grant)
        let legacyGrants = grants.isEmpty
        let grantsJSON = Self.jsonString(Array(grants).sorted())
        let unsupportedMessage = scriptLocalized(
            "script.gm.unsupported",
            fallback: "PinBar 不支持该 GM API，也不承诺完整 Tampermonkey 兼容")
        let unsafeWindowMessage = scriptLocalized(
            "script.gm.unsafeWindowUnsupported",
            fallback: "unsafeWindow 不可用：用户脚本运行在隔离内容世界，不能访问页面 JS 全局对象")

        return """
        var GM_info = \(infoJSON);
        var unsafeWindow = undefined;
        console.warn(\(Self.jsonString("[PinBar] unsafeWindow: \(unsafeWindowMessage)")));
        var pinbarGMExports = (() => {
          const pinbarScriptID = \(Self.jsonString(scriptID));
          let pinbarValues = \(valuesJSON);
          const pinbarResources = \(resourcesJSON);
          const pinbarUnsupportedMessage = \(Self.jsonString(unsupportedMessage));
          const pinbarGrants = new Set(\(grantsJSON));
          const pinbarLegacyGrants = \(legacyGrants ? "true" : "false");
          const pinbarGrantAllowed = (name) => {
            if (pinbarLegacyGrants) return true;
            if (pinbarGrants.has('none')) return false;
            return pinbarGrants.has(String(name).toLowerCase());
          };
          const pinbarRequest = (method, params = {}) => {
            if (!window.webkit || !window.webkit.messageHandlers || !window.webkit.messageHandlers.pinbarGM) {
              return Promise.reject(new Error(pinbarUnsupportedMessage));
            }
            return window.webkit.messageHandlers.pinbarGM.postMessage(Object.assign({
              pinbarGM: 1, scriptId: pinbarScriptID, method: method
            }, params));
          };
          const pinbarReportFailure = (method, error) => {
            console.warn('[PinBar] GM.' + method + ' failed:', error);
          };

          var GM_getValue = function(key, defaultValue) {
            if (typeof key !== 'string') throw new TypeError('GM_getValue key must be a string');
            return Object.prototype.hasOwnProperty.call(pinbarValues, key) ? pinbarValues[key] : defaultValue;
          };
          var GM_setValue = function(key, value) {
            if (typeof key !== 'string') throw new TypeError('GM_setValue key must be a string');
            const hadPrevious = Object.prototype.hasOwnProperty.call(pinbarValues, key);
            const previous = pinbarValues[key];
            pinbarValues[key] = value;
            pinbarRequest('setValue', { key: key, value: value }).catch((error) => {
              if (hadPrevious) pinbarValues[key] = previous;
              else delete pinbarValues[key];
              pinbarReportFailure('setValue', error);
            });
          };
          var GM_deleteValue = function(key) {
            if (typeof key !== 'string') throw new TypeError('GM_deleteValue key must be a string');
            const hadPrevious = Object.prototype.hasOwnProperty.call(pinbarValues, key);
            const previous = pinbarValues[key];
            delete pinbarValues[key];
            pinbarRequest('deleteValue', { key: key }).catch((error) => {
              if (hadPrevious) pinbarValues[key] = previous;
              pinbarReportFailure('deleteValue', error);
            });
          };
          var GM_listValues = function() { return Object.keys(pinbarValues); };

          var GM_addStyle = function(css) {
            const style = document.createElement('style');
            style.textContent = String(css == null ? '' : css);
            const parent = document.head || document.documentElement;
            if (parent) parent.appendChild(style);
            else document.addEventListener('DOMContentLoaded', () => {
              (document.head || document.documentElement).appendChild(style);
            }, { once: true });
            return style;
          };

          var GM_setClipboard = function(text) {
            pinbarRequest('setClipboard', { text: String(text == null ? '' : text) })
              .catch((error) => pinbarReportFailure('setClipboard', error));
          };

          var GM_openInTab = function(url, options) {
            let background = false;
            if (typeof options === 'boolean') background = options;
            else if (options && typeof options === 'object') {
              background = options.background === true || options.active === false;
            }
            pinbarRequest('openInTab', { url: String(url), background: background })
              .catch((error) => pinbarReportFailure('openInTab', error));
            return { close: () => console.warn('[PinBar] GM_openInTab.close is unsupported') };
          };

          var GM_getResourceText = function(name) {
            const resource = pinbarResources[String(name)];
            return resource && typeof resource.text === 'string' ? resource.text : '';
          };
          var GM_getResourceURL = function(name) {
            const resource = pinbarResources[String(name)];
            return resource && resource.url ? resource.url : '';
          };
          var GM_log = function(...args) { console.log('[PinBar userscript]', ...args); };

          var GM_xmlhttpRequest = function(details) {
            if (!details || typeof details !== 'object') {
              throw new TypeError('GM_xmlhttpRequest requires a details object');
            }
            let finished = false;
            let aborted = false;
            const control = {
              abort: () => {
                if (finished) return;
                aborted = true;
                finished = true;
                if (typeof details.onabort === 'function') details.onabort({ readyState: 4 });
              }
            };
            const finishCallback = (name, response) => {
              if (aborted) return;
              try {
                if (name === 'onreadystatechange' && typeof details.onreadystatechange === 'function') {
                  details.onreadystatechange(response);
                } else if (typeof details[name] === 'function') {
                  details[name](response);
                }
              } catch (error) { console.error('[PinBar] GM XHR callback error:', error); }
            };
            const requestDetails = {
              method: details.method,
              url: details.url,
              headers: details.headers,
              data: details.data,
              timeout: details.timeout,
              responseType: details.responseType,
              user: details.user,
              password: details.password
            };
            pinbarRequest('xmlHttpRequest', requestDetails).then((result) => {
              if (aborted) return;
              result = result || {};
              const response = {
                readyState: 4,
                status: result.status || 0,
                statusText: result.statusText || '',
                responseText: result.responseText || '',
                response: result.response !== undefined ? result.response : null,
                responseHeaders: result.responseHeaders || '',
                finalUrl: result.finalUrl || details.url,
                responseURL: result.finalUrl || details.url,
                error: result.error
              };
              if (result && result.ok) {
                finishCallback('onreadystatechange', response);
                finishCallback('onload', response);
              } else {
                finishCallback('onreadystatechange', response);
                if (result && result.errorCode === 'timeout') finishCallback('ontimeout', response);
                else finishCallback('onerror', response);
              }
              finishCallback('onloadend', response);
              finished = true;
            }).catch((error) => {
              if (aborted) return;
              const response = { readyState: 4, status: 0, responseText: '', error: String(error) };
              finishCallback('onerror', response);
              finishCallback('onloadend', response);
              finished = true;
            });
            return control;
          };

          const unsupported = (name) => function() {
            console.warn('[PinBar] ' + name + ': ' + pinbarUnsupportedMessage);
            return null;
          };
          var GM_registerMenuCommand = unsupported('GM_registerMenuCommand');
          var GM_unregisterMenuCommand = unsupported('GM_unregisterMenuCommand');
          var GM_notification = unsupported('GM_notification');
          var GM_download = function(details) {
            console.warn('[PinBar] GM_download: ' + pinbarUnsupportedMessage);
            if (details && typeof details.onerror === 'function') {
              setTimeout(() => details.onerror({ error: 'unsupported', errorDescription: pinbarUnsupportedMessage }), 0);
            }
            return { abort: () => {} };
          };

          const pinbarAllExports = {
            GM_getValue, GM_setValue, GM_deleteValue, GM_listValues,
            GM_addStyle, GM_setClipboard, GM_openInTab, GM_getResourceText,
            GM_getResourceURL, GM_log, GM_xmlhttpRequest, GM_registerMenuCommand,
            GM_unregisterMenuCommand, GM_notification, GM_download
          };
          const pinbarExports = {};
          Object.keys(pinbarAllExports).forEach((name) => {
            if (pinbarGrantAllowed(name)) pinbarExports[name] = pinbarAllExports[name];
          });

          const pinbarGMMethods = {
            getValue: GM_getValue,
            setValue: GM_setValue,
            deleteValue: GM_deleteValue,
            listValues: GM_listValues,
            addStyle: GM_addStyle,
            setClipboard: GM_setClipboard,
            openInTab: GM_openInTab,
            xmlHttpRequest: GM_xmlhttpRequest,
            getResourceText: GM_getResourceText,
            getResourceURL: GM_getResourceURL,
            log: GM_log,
            registerMenuCommand: GM_registerMenuCommand,
            unregisterMenuCommand: GM_unregisterMenuCommand,
            notification: GM_notification,
            download: GM_download
          };
          const GM = { info: GM_info };
          let pinbarGrantedGMMethods = 0;
          Object.keys(pinbarGMMethods).forEach((name) => {
            if (pinbarGrantAllowed('GM.' + name)) {
              GM[name] = pinbarGMMethods[name];
              pinbarGrantedGMMethods += 1;
            }
          });
          if (pinbarLegacyGrants || pinbarGrantedGMMethods > 0) {
            pinbarExports.GM = GM;
          }
          Object.assign(window, pinbarExports);
          return pinbarExports;
        })();
        var GM_getValue = pinbarGMExports.GM_getValue;
        var GM_setValue = pinbarGMExports.GM_setValue;
        var GM_deleteValue = pinbarGMExports.GM_deleteValue;
        var GM_listValues = pinbarGMExports.GM_listValues;
        var GM_addStyle = pinbarGMExports.GM_addStyle;
        var GM_setClipboard = pinbarGMExports.GM_setClipboard;
        var GM_openInTab = pinbarGMExports.GM_openInTab;
        var GM_getResourceText = pinbarGMExports.GM_getResourceText;
        var GM_getResourceURL = pinbarGMExports.GM_getResourceURL;
        var GM_log = pinbarGMExports.GM_log;
        var GM_xmlhttpRequest = pinbarGMExports.GM_xmlhttpRequest;
        var GM_registerMenuCommand = pinbarGMExports.GM_registerMenuCommand;
        var GM_unregisterMenuCommand = pinbarGMExports.GM_unregisterMenuCommand;
        var GM_notification = pinbarGMExports.GM_notification;
        var GM_download = pinbarGMExports.GM_download;
        var GM = pinbarGMExports.GM;
        """
    }

    static func normalizedGrants(_ grants: [String]) -> Set<String> {
        Set(grants.flatMap { entry in
            entry.components(separatedBy: CharacterSet(charactersIn: ", \t\r\n"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        })
    }

    private static let nativeMethodGrants: [String: Set<String>] = [
        "setValue": ["gm_setvalue", "gm.setvalue"],
        "deleteValue": ["gm_deletevalue", "gm.deletevalue"],
        "listValues": ["gm_listvalues", "gm.listvalues"],
        "setClipboard": ["gm_setclipboard", "gm.setclipboard"],
        "openInTab": ["gm_openintab", "gm.openintab"],
        "xmlHttpRequest": ["gm_xmlhttprequest", "gm.xmlhttprequest"]
    ]

    static func isMethodGranted(_ method: String, script: UserScript) -> Bool {
        let grants = normalizedGrants(script.grant)
        if grants.isEmpty { return true }
        if grants.contains("none") { return false }
        guard let allowed = nativeMethodGrants[method] else { return false }
        return !grants.isDisjoint(with: allowed)
    }

    private func scriptInfo(_ script: UserScript) -> [String: Any] {
        var info: [String: Any] = [
            "name": script.name,
            "matches": script.matchPatterns,
            "includes": script.matchPatterns + script.includePatterns,
            "excludes": script.excludePatterns,
            "excludeMatches": script.excludeMatchPatterns,
            "connect": script.connect,
            "grant": script.grant,
            "require": script.require,
            "resources": script.resource.map { $0.name },
            "noframes": script.noframes
        ]
        if let version = script.version { info["version"] = version }
        if let description = script.description { info["description"] = description }
        if let updateURL = script.updateURL { info["updateURL"] = updateURL }
        if let downloadURL = script.downloadURL { info["downloadURL"] = downloadURL }
        return info
    }

    private func resourceBootstrap(for script: UserScript) -> [String: Any] {
        var result: [String: Any] = [:]
        for resource in script.resource {
            guard let asset = script.resourceAssets[resource.name],
                  let url = ScriptStore.assetURL(scriptID: script.id, asset: asset),
                  let data = try? Data(contentsOf: url) else { continue }
            var item: [String: Any] = [:]
            if let text = String(data: data, encoding: .utf8) { item["text"] = text }
            let mime = asset.mimeType ?? "application/octet-stream"
            item["url"] = "data:\(mime);base64,\(data.base64EncodedString())"
            result[resource.name] = item
        }
        return result
    }

    private static func jsonString(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [object], options: []),
              let text = String(data: data, encoding: .utf8), text.count >= 2 else {
            return "{}"
        }
        let start = text.index(after: text.startIndex)
        let end = text.index(before: text.endIndex)
        return String(text[start..<end])
    }

    // MARK: - Messages

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let body = message.body as? [String: Any],
              (body["pinbarGM"] as? NSNumber)?.intValue == 1,
              let method = body["method"] as? String,
              let scriptIDString = body["scriptId"] as? String,
              let scriptID = UUID(uuidString: scriptIDString),
              let script = ScriptStore.shared.injectionScript(id: scriptID),
              message.world.name == Self.worldName(for: scriptID) else {
            replyHandler(nil, scriptLocalized("script.gm.invalidRequest", fallback: "无效的 GM 请求"))
            return
        }

        let isMainFrame = message.frameInfo.isMainFrame
        let frameURL = message.frameInfo.request.url
            ?? (isMainFrame ? message.webView?.url : nil)
        guard let frameURL,
              ScriptMatching.isAllowed(url: frameURL.absoluteString,
                                       isMainFrame: isMainFrame,
                                       enabled: script.enabled,
                                       matchPatterns: script.matchPatterns,
                                       includes: script.includePatterns,
                                       excludeMatches: script.excludeMatchPatterns,
                                       excludes: script.excludePatterns,
                                       noframes: script.noframes) else {
            replyHandler(nil, scriptLocalized("script.gm.invalidFrame", fallback: "GM 请求的来源框架与脚本匹配规则不符"))
            return
        }

        guard Self.isMethodGranted(method, script: script) else {
            replyHandler(nil, scriptLocalizedFormat(
                "script.gm.methodNotGranted", fallback: "GM 方法未在 @grant 中授权：%@", method))
            return
        }

        switch method {
        case "setValue":
            guard let key = body["key"] as? String else {
                replyHandler(nil, "missing key")
                return
            }
            let value = body["value"] ?? NSNull()
            if storage.setValue(value, forKey: key, scriptID: scriptID) {
                replyHandler(["ok": true], nil)
            } else {
                replyHandler(nil, scriptLocalized("script.gm.invalidValue", fallback: "值不是可持久化的 JSON 类型"))
            }
        case "deleteValue":
            guard let key = body["key"] as? String else {
                replyHandler(nil, "missing key")
                return
            }
            if storage.removeValue(forKey: key, scriptID: scriptID) {
                replyHandler(["ok": true], nil)
            } else {
                replyHandler(nil, scriptLocalized("script.gm.storageFailed", fallback: "无法持久化删除操作"))
            }
        case "listValues":
            replyHandler(["values": Array(storage.values(for: scriptID).keys)], nil)
        case "setClipboard":
            let text = body["text"] as? String ?? ""
            DispatchQueue.main.async {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
                replyHandler(["ok": true], nil)
            }
        case "openInTab":
            guard let raw = body["url"] as? String, let url = URL(string: raw),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                replyHandler(nil, scriptLocalized("script.gm.invalidTabURL", fallback: "新标签页仅支持 http(s) 地址"))
                return
            }
            let background = body["background"] as? Bool ?? false
            DispatchQueue.main.async {
                if let handler = Self.openInTabHandler {
                    handler(url, background)
                } else {
                    NotificationCenter.default.post(
                        name: Self.openInTabNotification,
                        object: message.webView,
                        userInfo: [Self.openURLKey: url.absoluteString,
                                   Self.openBackgroundKey: background])
                }
                replyHandler(["ok": true], nil)
            }
        case "xmlHttpRequest":
            startXHR(body: body,
                     script: script,
                     pageURL: frameURL,
                     replyHandler: replyHandler)
        default:
            replyHandler(nil, scriptLocalizedFormat(
                "script.gm.unsupportedMethod", fallback: "不支持的 GM 方法：%@", method))
        }
    }

    // MARK: - XHR authorization

    private func startXHR(body: [String: Any],
                          script: UserScript,
                          pageURL: URL,
                          replyHandler: @escaping (Any?, String?) -> Void) {
        guard let rawURL = body["url"] as? String,
              let url = URL(string: rawURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            replyHandler(Self.xhrError("invalid URL", code: "invalidURL"), nil)
            return
        }
        let responseType = body["responseType"] as? String ?? ""
        guard responseType.isEmpty || responseType == "text" || responseType == "json" else {
            replyHandler(Self.xhrError(
                scriptLocalized("script.gm.responseTypeUnsupported",
                                fallback: "仅支持 text/json responseType，arraybuffer/blob/document 暂不支持"),
                code: "unsupportedResponseType"), nil)
            return
        }
        if let data = body["data"], !(data is String), !(data is [String: Any]), !(data is [Any]) {
            replyHandler(Self.xhrError("unsupported request body", code: "invalidRequestBody"), nil)
            return
        }

        authorize(url: url, script: script) { allowed, reason in
            guard allowed else {
                replyHandler(Self.xhrError(reason ?? scriptLocalized(
                    "script.gm.connectDenied", fallback: "目标地址未通过 @connect 授权"),
                    code: "connectDenied"), nil)
                return
            }
            let request = GMHTTPRequest(
                url: url,
                details: body,
                script: script,
                pageURL: pageURL,
                maxResponseBytes: self.maxResponseBytes,
                maxRequestBodyBytes: self.maxRequestBodyBytes,
                responseType: responseType,
                onCompletion: replyHandler)
            request.start()
        }
    }

    private func authorize(url: URL,
                           script: UserScript,
                           completion: @escaping (Bool, String?) -> Void) {
        // PinBar 严格策略：包括同源请求在内，所有 GM_xmlhttpRequest 都必须先声明 @connect。
        guard Self.connectMatches(script.connect, host: url.host, port: Self.effectivePort(url)) else {
            completion(false, scriptLocalizedFormat(
                "script.gm.connectMissing",
                fallback: "“%@”未在 @connect 中声明 %@，已拒绝请求",
                script.name, url.host ?? url.absoluteString))
            return
        }
        let permissionKey = Self.permissionHost(url)
        if allowedHosts(for: script.id).contains(permissionKey) {
            completion(true, nil)
            return
        }

        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = scriptLocalized("script.gm.connectTitle", fallback: "允许脚本发起跨域请求？")
            alert.informativeText = scriptLocalizedFormat(
                "script.gm.connectMessage",
                fallback: "脚本“%@”请求访问 %@。\n@connect 已声明该域名，是否允许本次或以后的请求？",
                script.name, url.absoluteString)
            alert.addButton(withTitle: scriptLocalized("script.gm.allowOnce", fallback: "允许一次"))
            alert.addButton(withTitle: scriptLocalized("script.gm.allowAlways", fallback: "始终允许"))
            alert.addButton(withTitle: scriptLocalized("script.gm.deny", fallback: "拒绝"))
            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                completion(true, nil)
            } else if response == .alertSecondButtonReturn {
                self.addAllowedHost(permissionKey, scriptID: script.id)
                completion(true, nil)
            } else {
                completion(false, scriptLocalized("script.gm.userDenied", fallback: "用户拒绝了跨域请求"))
            }
        }
    }

    private func allowedHosts(for scriptID: UUID) -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        let all = UserDefaults.standard.dictionary(forKey: allowedConnectKey) as? [String: [String]] ?? [:]
        return Set(all[scriptID.uuidString] ?? [])
    }

    private func addAllowedHost(_ host: String, scriptID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        var all = UserDefaults.standard.dictionary(forKey: allowedConnectKey) as? [String: [String]] ?? [:]
        var hosts = Set(all[scriptID.uuidString] ?? [])
        hosts.insert(host)
        all[scriptID.uuidString] = Array(hosts).sorted()
        UserDefaults.standard.set(all, forKey: allowedConnectKey)
    }

    private static func permissionHost(_ url: URL) -> String {
        "\(url.host?.lowercased() ?? ""):\(effectivePort(url))"
    }

    private static func effectivePort(_ url: URL) -> Int {
        if let port = url.port { return port }
        return url.scheme?.lowercased() == "https" ? 443 : 80
    }

    func revokeConnectGrants(for scriptID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        var all = UserDefaults.standard.dictionary(forKey: allowedConnectKey) as? [String: [String]] ?? [:]
        all.removeValue(forKey: scriptID.uuidString)
        UserDefaults.standard.set(all, forKey: allowedConnectKey)
    }

    private static func connectMatches(_ entries: [String], host: String?, port: Int) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        for raw in entries {
            let entry = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if entry == "*" { return true }
            if entry.isEmpty { continue }

            var hostPart = entry
            var portPart: Int?
            if entry.contains("://"), let components = URLComponents(string: entry) {
                hostPart = components.host?.lowercased() ?? ""
                portPart = components.port
            } else if let slash = entry.firstIndex(of: "/") {
                hostPart = String(entry[..<slash])
            }
            if hostPart.hasPrefix("*.") { hostPart = String(hostPart.dropFirst(2)) }
            if hostPart.hasPrefix("["), hostPart.hasSuffix("]") {
                hostPart = String(hostPart.dropFirst().dropLast())
            } else if let colon = hostPart.lastIndex(of: ":"), hostPart.firstIndex(of: ":") == colon {
                if let parsedPort = Int(String(hostPart[hostPart.index(after: colon)...])) {
                    portPart = parsedPort
                    hostPart = String(hostPart[..<colon])
                }
            }
            guard !hostPart.isEmpty else { continue }
            let domainMatches = host == hostPart || host.hasSuffix("." + hostPart)
            if domainMatches, portPart == nil || portPart == port { return true }
        }
        return false
    }

    fileprivate static func xhrError(_ message: String, code: String) -> [String: Any] {
        ["ok": false, "error": message, "errorCode": code, "readyState": 4, "status": 0]
    }
}

// MARK: - Per-script value storage

final class ScriptGMStorage {
    static let shared = ScriptGMStorage()

    private let lock = NSLock()
    private var cache: [UUID: [String: Any]] = [:]

    private var directory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("PinBar/gm-storage", isDirectory: true)
    }

    private func fileURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }

    func values(for id: UUID) -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[id] { return cached }
        let url = fileURL(for: id)
        if let data = try? Data(contentsOf: url),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            cache[id] = object
            return object
        }
        cache[id] = [:]
        return [:]
    }

    @discardableResult
    func setValue(_ value: Any, forKey key: String, scriptID: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var values = cache[scriptID] ?? valuesFromDisk(scriptID)
        values[key] = value
        guard JSONSerialization.isValidJSONObject(values) else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
            try data.write(to: fileURL(for: scriptID), options: .atomic)
            cache[scriptID] = values
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    func removeValue(forKey key: String, scriptID: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var values = cache[scriptID] ?? valuesFromDisk(scriptID)
        values.removeValue(forKey: key)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
            try data.write(to: fileURL(for: scriptID), options: .atomic)
            cache[scriptID] = values
            return true
        } catch {
            return false
        }
    }

    func removeValues(for scriptID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        cache.removeValue(forKey: scriptID)
        try? FileManager.default.removeItem(at: fileURL(for: scriptID))
    }

    private func valuesFromDisk(_ id: UUID) -> [String: Any] {
        guard let data = try? Data(contentsOf: fileURL(for: id)),
              let values = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return values
    }
}

// MARK: - Streaming-limited XHR

private final class GMHTTPRequest: NSObject, URLSessionDataDelegate {
    private let url: URL
    private let details: [String: Any]
    private let script: UserScript
    private let pageURL: URL?
    private let maxResponseBytes: Int
    private let maxRequestBodyBytes: Int
    private let responseType: String
    private let completion: ([String: Any]?) -> Void
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var data = Data()
    private var response: HTTPURLResponse?
    private var finished = false

    init(url: URL,
         details: [String: Any],
         script: UserScript,
         pageURL: URL?,
         maxResponseBytes: Int,
         maxRequestBodyBytes: Int,
         responseType: String,
         onCompletion: @escaping (Any?, String?) -> Void) {
        self.url = url
        self.details = details
        self.script = script
        self.pageURL = pageURL
        self.maxResponseBytes = maxResponseBytes
        self.maxRequestBodyBytes = maxRequestBodyBytes
        self.responseType = responseType
        self.completion = { object in onCompletion(object, nil) }
        super.init()
    }

    func start() {
        var request = URLRequest(url: url)
        let method = (details["method"] as? String)?.uppercased() ?? "GET"
        guard Self.isHTTPToken(method), method.count <= 16 else {
            finish(ScriptGM.xhrError("invalid HTTP method", code: "invalidRequest"))
            return
        }
        request.httpMethod = method
        let timeout = (details["timeout"] as? NSNumber)?.doubleValue ?? 20_000
        guard timeout.isFinite else {
            finish(ScriptGM.xhrError("invalid timeout", code: "invalidRequest"))
            return
        }
        request.timeoutInterval = min(max(timeout / 1000.0, 1), 60)

        if let headers = details["headers"] as? [String: Any] {
            guard headers.count <= 100 else {
                finish(ScriptGM.xhrError("too many HTTP headers", code: "invalidRequest"))
                return
            }
            for (key, value) in headers {
                guard Self.isHTTPToken(key) else {
                    finish(ScriptGM.xhrError("invalid HTTP header name", code: "invalidRequest"))
                    return
                }
                if let string = value as? String {
                    guard Self.isValidHTTPHeaderValue(string) else {
                        finish(ScriptGM.xhrError("invalid HTTP header value", code: "invalidRequest"))
                        return
                    }
                    request.setValue(string, forHTTPHeaderField: key)
                } else if let number = value as? NSNumber {
                    request.setValue(number.stringValue, forHTTPHeaderField: key)
                }
            }
        }
        if let user = details["user"] as? String, let password = details["password"] as? String {
            let token = Data("\(user):\(password)".utf8).base64EncodedString()
            request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body = details["data"] {
            let bodyData: Data?
            if let string = body as? String {
                bodyData = string.data(using: .utf8)
            } else if let dictionary = body as? [String: Any] {
                bodyData = try? JSONSerialization.data(withJSONObject: dictionary)
                if request.value(forHTTPHeaderField: "Content-Type") == nil {
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                }
            } else if let array = body as? [Any] {
                bodyData = try? JSONSerialization.data(withJSONObject: array)
            } else {
                bodyData = nil
            }
            guard let bodyData, bodyData.count <= maxRequestBodyBytes else {
                finish(ScriptGM.xhrError("request body too large or invalid", code: "requestBody"))
                return
            }
            request.httpBody = bodyData
        }

        let configuration = ProxySettings.makeURLSessionConfiguration(ephemeral: true)
        configuration.timeoutIntervalForRequest = request.timeoutInterval
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        self.session = session
        let task = session.dataTask(with: request)
        self.task = task
        task.resume()
    }

    private static func isHTTPToken(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        let allowed = CharacterSet(charactersIn: "!#$%&'*+-.^_`|~0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        return value.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func isValidHTTPHeaderValue(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy { scalar in
            if scalar == "\t" { return true }
            return scalar.value >= 0x20 && scalar.value != 0x7f
        }
    }

    func urlSession(_ session: URLSession,
                    dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse { self.response = http }
        if response.expectedContentLength > Int64(maxResponseBytes) {
            completionHandler(.cancel)
            fail("response exceeds size limit", code: "responseTooLarge")
        } else {
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !finished else { return }
        self.data.append(data)
        if self.data.count > maxResponseBytes {
            dataTask.cancel()
            fail("response exceeds size limit", code: "responseTooLarge")
        }
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        // 重定向也必须重新经过 @connect 校验，避免绕过跨域限制。
        guard let target = request.url else {
            completionHandler(nil)
            return
        }
        ScriptGM.shared.authorizeForRedirect(url: target, script: script) { allowed in
            if allowed {
                completionHandler(request)
            } else {
                task.cancel()
                self.fail("redirect target denied by @connect", code: "connectDenied")
                completionHandler(nil)
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !finished else { return }
        if let error {
            let nsError = error as NSError
            let code = nsError.code == NSURLErrorTimedOut ? "timeout" : "network"
            fail(error.localizedDescription, code: code)
            return
        }
        succeed()
    }

    private func succeed() {
        guard !finished else { return }
        let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1) ?? ""
        var responseValue: Any = text
        if responseType == "json" {
            responseValue = (try? JSONSerialization.jsonObject(with: data)) ?? NSNull()
        }
        let headers = response?.allHeaderFields.map { "\($0.key): \($0.value)" }.joined(separator: "\n") ?? ""
        let result: [String: Any] = [
            "ok": true,
            "status": response?.statusCode ?? 200,
            "statusText": response.map { HTTPURLResponse.localizedString(forStatusCode: $0.statusCode) } ?? "",
            "responseText": text,
            "response": responseValue,
            "responseHeaders": headers,
            "finalUrl": response?.url?.absoluteString ?? url.absoluteString,
            "readyState": 4
        ]
        finish(result)
    }

    private func fail(_ message: String, code: String) {
        task?.cancel()
        finish(ScriptGM.xhrError(message, code: code))
    }

    private func finish(_ result: [String: Any]) {
        guard !finished else { return }
        finished = true
        let completion = self.completion
        session?.finishTasksAndInvalidate()
        DispatchQueue.main.async { completion(result) }
    }
}

private extension ScriptGM {
    func authorizeForRedirect(url: URL,
                              script: UserScript,
                              completion: @escaping (Bool) -> Void) {
        authorize(url: url, script: script, completion: { allowed, _ in
            completion(allowed)
        })
    }
}
