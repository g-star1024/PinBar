import Cocoa
import WebKit
import UserNotifications

enum WebsitePermissionKind: String, Codable, CaseIterable {
    case location
    case notifications

    var displayName: String {
        switch self {
        case .location: return L("website_permission.location")
        case .notifications: return L("website_permission.notifications")
        }
    }
}

struct WebsitePermissionRule: Codable, Equatable {
    let site: String
    let kind: WebsitePermissionKind
    let createdAt: Date
}

/// 网站定位模拟与本地通知的站点授权。允许记录持久化，拒绝只对当前请求有效。
final class WebsitePermissionPolicy {
    static let shared = WebsitePermissionPolicy()
    static let permissionsChanged = Notification.Name("pinbarWebsitePermissionsChanged")
    private let storageKey = "pinbar.websitePermissionRules.v1"

    private(set) var rules: [WebsitePermissionRule] = []
    private var requestQueue: [(site: String, kind: WebsitePermissionKind,
                                completion: (Bool) -> Void)] = []
    private var prompting = false

    init() {
        reloadFromDefaults(notify: false)
        NotificationCenter.default.addObserver(
            forName: PrivacyDataManager.sitePermissionsCleared, object: nil, queue: .main
        ) { [weak self] note in
            guard let host = note.userInfo?["host"] as? String else { return }
            self?.revokeSite(host)
        }
        NotificationCenter.default.addObserver(
            forName: .pinbarPreferencesDidImport, object: nil, queue: .main
        ) { [weak self] _ in
            self?.reloadFromDefaults()
        }
    }

    /// 偏好导入后重新读取站点授权；数据损坏时保留当前规则。
    func reloadFromDefaults() {
        reloadFromDefaults(notify: true)
    }

    private func reloadFromDefaults(notify: Bool) {
        let loaded: [WebsitePermissionRule]
        if let data = UserDefaults.standard.data(forKey: storageKey) {
            guard let decoded = try? JSONDecoder().decode([WebsitePermissionRule].self, from: data) else {
                return
            }
            loaded = decoded
        } else {
            loaded = []
        }
        rules = loaded
        if notify {
            NotificationCenter.default.post(name: Self.permissionsChanged, object: nil)
        }
    }

    func isAllowed(site: String?, kind: WebsitePermissionKind) -> Bool {
        guard let site = ExternalAppPolicy.normalizedSite(site) else { return false }
        return rules.contains { $0.site == site && $0.kind == kind }
    }

    func allowedSites(kind: WebsitePermissionKind) -> [String] {
        Array(Set(rules.filter { $0.kind == kind }.map(\.site))).sorted()
    }

    func request(site: String?, kind: WebsitePermissionKind,
                  completion: @escaping (Bool) -> Void) {
        guard let site = ExternalAppPolicy.normalizedSite(site) else {
            completion(false)
            return
        }
        if isAllowed(site: site, kind: kind) {
            completion(true)
            return
        }
        requestQueue.append((site, kind, completion))
        presentNextPrompt()
    }

    func revoke(_ rule: WebsitePermissionRule) {
        rules.removeAll { $0 == rule }
        save()
    }

    func revokeAll() {
        rules.removeAll()
        save()
    }

    func revokeSite(_ host: String) {
        guard let normalized = ExternalAppPolicy.normalizedSite(host) else { return }
        rules.removeAll { rule in
            rule.site == normalized || rule.site.hasSuffix("." + normalized)
        }
        save()
    }

    private func allowAlways(site: String, kind: WebsitePermissionKind) {
        guard !isAllowed(site: site, kind: kind) else { return }
        rules.append(WebsitePermissionRule(site: site, kind: kind, createdAt: Date()))
        save()
    }

    private func save() {
        if rules.isEmpty {
            UserDefaults.standard.removeObject(forKey: storageKey)
        } else if let data = try? JSONEncoder().encode(rules) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
        NotificationCenter.default.post(name: Self.permissionsChanged, object: nil)
    }

    private func presentNextPrompt() {
        guard !prompting, !requestQueue.isEmpty else { return }
        prompting = true
        let request = requestQueue.removeFirst()
        if isAllowed(site: request.site, kind: request.kind) {
            prompting = false
            request.completion(true)
            presentNextPrompt()
            return
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L("website_permission.title", request.kind.displayName, request.site)
        let detailKey = request.kind == .location
            ? "website_permission.location_message"
            : "website_permission.notifications_message"
        alert.informativeText = L(detailKey)
        alert.addButton(withTitle: L("external.allow_once"))
        alert.addButton(withTitle: L("external.always_allow_site"))
        alert.addButton(withTitle: L("external.deny"))
        let response = alert.runModal()
        let allowed = response != .alertThirdButtonReturn
        if response == .alertSecondButtonReturn {
            allowAlways(site: request.site, kind: request.kind)
        }
        prompting = false
        request.completion(allowed)
        presentNextPrompt()
    }
}

/// 仅供主框架使用的权限消息桥。网页可以伪造回调，但原生通知展示仍会重新校验授权。
final class WebsitePermissionBridge: NSObject, WKScriptMessageHandler,
                                     UNUserNotificationCenterDelegate {
    static let shared = WebsitePermissionBridge()
    private let messageName = "pinbarWebsitePermission"

    override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    func install(into controller: WKUserContentController) {
        controller.add(self, name: messageName)
        let allowed = WebsitePermissionPolicy.shared.allowedSites(kind: .notifications)
        let hostsData = (try? JSONSerialization.data(withJSONObject: allowed)) ?? Data("[]".utf8)
        let hostsJSON = String(data: hostsData, encoding: .utf8) ?? "[]"
        let source = """
        (() => {
          if (window.__pinbarWebsitePermissionInstalled) return;
          window.__pinbarWebsitePermissionInstalled = true;
          const pending = new Map();
          let sequence = 0;
          window.__pinbarWebsitePermissionResult = (id, decision) => {
            const callback = pending.get(id);
            if (!callback) return;
            pending.delete(id);
            callback(decision);
          };
          window.__pinbarWebsitePermissionRequest = (kind, callback) => {
            const handler = window.webkit && window.webkit.messageHandlers
              && window.webkit.messageHandlers.pinbarWebsitePermission;
            if (!handler) { callback('denied'); return; }
            const id = ++sequence;
            pending.set(id, callback);
            handler.postMessage({ requestID: id, kind: kind });
          };

          if (typeof window.Notification === 'undefined') {
            const site = location.hostname.toLowerCase().replace(/^www\\./, '');
            const grantedHosts = new Set(\(hostsJSON));
            let permission = grantedHosts.has(site) ? 'granted' : 'default';
            const notification = function(title, options) {
              if (!(this instanceof notification)) {
                return new notification(title, options);
              }
              options = options || {};
              this.title = String(title == null ? '' : title);
              this.body = String(options.body || '');
              this.tag = String(options.tag || '');
              this.silent = !!options.silent;
              this.data = options.data;
              this.onclick = null;
              this.onerror = null;
              this.onclose = null;
              this.onshow = null;
              this.close = () => {};
              if (permission === 'granted') {
                const handler = window.webkit && window.webkit.messageHandlers
                  && window.webkit.messageHandlers.pinbarWebsitePermission;
                if (handler) {
                  handler.postMessage({
                    kind: 'show-notification', title: this.title,
                    body: this.body, tag: this.tag
                  });
                }
              }
            };
            Object.defineProperty(notification, 'permission', {
              get: () => permission
            });
            notification.requestPermission = function(callback) {
              const promise = new Promise(resolve => {
                window.__pinbarWebsitePermissionRequest('notifications', decision => {
                  permission = decision === 'granted' ? 'granted' : 'denied';
                  resolve(permission);
                });
              });
              if (typeof callback === 'function') promise.then(callback);
              return promise;
            };
            notification.maxActions = 0;
            window.Notification = notification;
          }
        })();
        """
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: true))
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.name == messageName, message.frameInfo.isMainFrame,
              let body = message.body as? [String: Any],
              let kindName = body["kind"] as? String else { return }
        let origin = message.frameInfo.securityOrigin
        let site = origin.host.isEmpty ? message.webView?.url?.host : origin.host

        if kindName == "show-notification" {
            guard WebsitePermissionPolicy.shared.isAllowed(site: site, kind: .notifications) else {
                return
            }
            let title = String((body["title"] as? String ?? "").prefix(256))
            let text = String((body["body"] as? String ?? "").prefix(1_000))
            let tag = String((body["tag"] as? String ?? "").prefix(128))
            let source = message.webView.flatMap {
                PanelManager.shared.notificationSource(for: $0)
            }
            let panelID = source?.panelID
            let tabID = source?.tabID
            ensureSystemNotificationsAllowed { [weak self] allowed in
                guard allowed else { return }
                self?.deliverNotification(site: site, title: title, body: text, tag: tag,
                                           panelID: panelID, tabID: tabID)
            }
            return
        }

        let permissionName = body["permission"] as? String ?? kindName
        guard let requestID = body["requestID"] as? NSNumber,
              let kind = WebsitePermissionKind(rawValue: permissionName) else { return }
        WebsitePermissionPolicy.shared.request(site: site, kind: kind) { [weak self] allowed in
            guard kind == .notifications, allowed else {
                self?.resolve(requestID: requestID.uint64Value, allowed: allowed,
                              webView: message.webView)
                return
            }
            self?.ensureSystemNotificationsAllowed { systemAllowed in
                self?.resolve(requestID: requestID.uint64Value,
                              allowed: allowed && systemAllowed,
                              webView: message.webView)
            }
        }
    }

    private func resolve(requestID: UInt64, allowed: Bool, webView: WKWebView?) {
        let decision = allowed ? "granted" : "denied"
        // 请求 ID 来自 NSNumber，decision 只有两个固定值，可安全拼接到 JS。
        let javaScript = "window.__pinbarWebsitePermissionResult && " +
            "window.__pinbarWebsitePermissionResult(\(requestID), \"\(decision)\");"
        webView?.evaluateJavaScript(javaScript) { _, _ in }
    }

    private func ensureSystemNotificationsAllowed(completion: @escaping (Bool) -> Void) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                DispatchQueue.main.async { completion(true) }
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    DispatchQueue.main.async { completion(granted) }
                }
            case .denied:
                DispatchQueue.main.async { completion(false) }
            @unknown default:
                DispatchQueue.main.async { completion(false) }
            }
        }
    }

    private func deliverNotification(site: String?, title: String, body: String, tag: String,
                                     panelID: String?, tabID: UUID?) {
        let content = UNMutableNotificationContent()
        content.title = title.isEmpty ? (site ?? "PinBar") : title
        content.body = body
        content.sound = .default
        var userInfo: [AnyHashable: Any] = ["site": site ?? ""]
        if let panelID { userInfo["panelID"] = panelID }
        if let tabID { userInfo["tabID"] = tabID.uuidString }
        content.userInfo = userInfo
        let identifier = tag.isEmpty ? UUID().uuidString : "pinbar.web.\(site ?? "").\(tag)"
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler:
                                @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        NSApp.activate(ignoringOtherApps: true)
        let userInfo = response.notification.request.content.userInfo
        if let panelID = userInfo["panelID"] as? String {
            let tabID = (userInfo["tabID"] as? String).flatMap(UUID.init(uuidString:))
            PanelManager.shared.presentNotificationPanel(identifier: panelID, tabID: tabID)
        }
        completionHandler()
    }
}
