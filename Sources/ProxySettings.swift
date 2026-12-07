import Cocoa
import CFNetwork
import Network
import SystemConfiguration
@preconcurrency import WebKit

/// PinBar 网络代理：
/// - 默认跟随 macOS 系统代理，不修改系统网络设置。
/// - 手动代理仅覆盖 PinBar 的 WebView 与 URLSession 请求。
/// - macOS 14+ 使用系统 Network 代理配置；旧系统由 WebKit 默认网络栈跟随系统代理。
enum ProxySettings {

    struct Config {
        var enabled: Bool
        var type: String      // "http" | "socks5"
        var host: String
        var port: Int
    }

    static let didChangeNotification = Notification.Name("pinbarProxySettingsChanged")

    /// WKWebView 的按应用代理配置仅在 macOS 14+ 开放；旧系统只能跟随系统代理。
    static var supportsCustomWebProxy: Bool {
        if #available(macOS 14.0, *) { return true }
        return false
    }

    private static var dynamicStore: SCDynamicStore?

    static var current: Config {
        Config(enabled: Preferences.bool(.proxyEnabled),
               type: Preferences.proxyType,
               host: Preferences.string(.proxyHost) ?? "",
               port: Preferences.proxyPort)
    }

    /// 保存并应用 App 内代理。返回 nil 表示成功，否则返回校验错误。
    @discardableResult
    static func apply(_ config: Config) -> String? {
        let host = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
        if config.enabled {
            guard !host.isEmpty,
                  !host.contains("://"),
                  host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
                return L("proxy.err_host")
            }
            guard (1...65535).contains(config.port) else { return L("proxy.err_port") }
            guard supportsCustomWebProxy else { return L("proxy.err_requires_macos14") }
        }
        Preferences.set(config.enabled, for: .proxyEnabled)
        Preferences.set(config.type, for: .proxyType)
        Preferences.set(host, for: .proxyHost)
        Preferences.proxyPort = config.port
        notifyChanged()
        return nil
    }

    /// 系统代理变化时刷新网络配置。回调由 SystemConfiguration 投递到主队列。
    static func startMonitoring() {
        guard dynamicStore == nil else { return }
        dynamicStore = SCDynamicStoreCreate(
            kCFAllocatorDefault,
            "com.pinbar.app.proxy-monitor" as CFString,
            { _, _, _ in
                ProxySettings.notifyChanged()
            },
            nil
        )
        guard let dynamicStore else { return }
        let globalKey = SCDynamicStoreKeyCreateNetworkGlobalEntity(
            kCFAllocatorDefault, kSCDynamicStoreDomainState, kSCEntNetProxies
        )
        let servicePattern = "State:/Network/Service/[^/]+/Proxies" as CFString
        SCDynamicStoreSetNotificationKeys(
            dynamicStore,
            [globalKey].compactMap { $0 } as CFArray,
            [servicePattern] as CFArray
        )
        SCDynamicStoreSetDispatchQueue(dynamicStore, DispatchQueue.main)
    }

    /// 在创建 WebView 前应用当前有效代理。nil 会恢复 WebKit 的默认系统网络行为。
    static func configure(_ configuration: WKWebViewConfiguration) {
        guard #available(macOS 14.0, *) else { return }
        configuration.websiteDataStore.proxyConfigurations = effectiveProxyConfigurations() ?? []
    }

    /// 为脚本下载、图标、规则列表和更新检查提供同一套代理配置。
    static func makeURLSessionConfiguration(ephemeral: Bool = false) -> URLSessionConfiguration {
        let configuration: URLSessionConfiguration = ephemeral ? .ephemeral : .default
        if #available(macOS 14.0, *) {
            if let proxies = effectiveProxyConfigurations() {
                configuration.proxyConfigurations = proxies
            }
        } else if current.enabled {
            configuration.connectionProxyDictionary = customDictionary(current)
        }
        return configuration
    }

    private static func notifyChanged() {
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
        NotificationCenter.default.post(name: .pinbarWebConfigChanged, object: nil)
    }

    private static var systemDictionary: [String: Any] {
        CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] ?? [:]
    }

    private static func customDictionary(_ config: Config) -> [String: Any] {
        if config.type == "socks5" {
            return [
                kCFNetworkProxiesSOCKSEnable as String: 1,
                kCFNetworkProxiesSOCKSProxy as String: config.host,
                kCFNetworkProxiesSOCKSPort as String: config.port
            ]
        }
        return [
            kCFNetworkProxiesHTTPEnable as String: 1,
            kCFNetworkProxiesHTTPProxy as String: config.host,
            kCFNetworkProxiesHTTPPort as String: config.port,
            kCFNetworkProxiesHTTPSEnable as String: 1,
            kCFNetworkProxiesHTTPSProxy as String: config.host,
            kCFNetworkProxiesHTTPSPort as String: config.port
        ]
    }

    @available(macOS 14.0, *)
    private static func effectiveProxyConfigurations() -> [ProxyConfiguration]? {
        let settings = current
        let dictionary = settings.enabled ? customDictionary(settings) : systemDictionary
        let systemExceptions = systemDictionary[kCFNetworkProxiesExceptionsList as String] as? [String] ?? []
        let exclusions = Array(Set(systemExceptions + ["localhost", "*.local", "127.0.0.1", "::1"])).sorted()

        let proxy: ProxyConfiguration?
        if let endpoint = endpoint(in: dictionary,
                                   enableKey: kCFNetworkProxiesHTTPSEnable,
                                   hostKey: kCFNetworkProxiesHTTPSProxy,
                                   portKey: kCFNetworkProxiesHTTPSPort) {
            proxy = ProxyConfiguration(httpCONNECTProxy: endpoint)
        } else if let endpoint = endpoint(in: dictionary,
                                          enableKey: kCFNetworkProxiesHTTPEnable,
                                          hostKey: kCFNetworkProxiesHTTPProxy,
                                          portKey: kCFNetworkProxiesHTTPPort) {
            proxy = ProxyConfiguration(httpCONNECTProxy: endpoint)
        } else if let endpoint = endpoint(in: dictionary,
                                          enableKey: kCFNetworkProxiesSOCKSEnable,
                                          hostKey: kCFNetworkProxiesSOCKSProxy,
                                          portKey: kCFNetworkProxiesSOCKSPort) {
            proxy = ProxyConfiguration(socksv5Proxy: endpoint)
        } else {
            proxy = nil
        }

        guard var proxy else { return nil }
        proxy.excludedDomains = exclusions
        proxy.allowFailover = false
        let username = Preferences.string(.proxyUser) ?? ""
        if settings.enabled, !username.isEmpty {
            proxy.applyCredential(username: username, password: Preferences.string(.proxyPassword) ?? "")
        }
        return [proxy]
    }

    @available(macOS 14.0, *)
    private static func endpoint(in dictionary: [String: Any],
                                 enableKey: CFString,
                                 hostKey: CFString,
                                 portKey: CFString) -> NWEndpoint? {
        guard number(in: dictionary, key: enableKey)?.boolValue == true,
              let host = dictionary[hostKey as String] as? String,
              !host.isEmpty,
              let port = number(in: dictionary, key: portKey)?.intValue,
              (1...65535).contains(port) else { return nil }
        return .hostPort(host: NWEndpoint.Host(host),
                         port: NWEndpoint.Port(integerLiteral: UInt16(port)))
    }

    private static func number(in dictionary: [String: Any], key: CFString) -> NSNumber? {
        if let number = dictionary[key as String] as? NSNumber { return number }
        if let string = dictionary[key as String] as? String { return NSNumber(value: Int(string) ?? 0) }
        return nil
    }
}
