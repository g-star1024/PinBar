import Cocoa
import WebKit

final class AppDelegate: NSObject, NSApplicationDelegate {

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 菜单栏应用：不占 Dock，不占 Cmd+Tab
        NSApp.setActivationPolicy(.accessory)
        PanelManager.shared.installAll()
        registerURLSchemeHandler()
        NotificationCenter.default.addObserver(
            forName: .pinbarOpenSettings, object: nil, queue: .main
        ) { _ in
            SettingsWindowController.shared.showSettings()
        }
        // 全局快捷键 ⌃X：显示/隐藏面板（对标 MenubarX 显示/隐藏快捷键）
        GlobalHotKey.onToggle = { [weak self] in
            self?.toggleMainPanel()
        }
        GlobalHotKey.register()
        #if DEBUG
        PanelManager.shared.mainPanel.debugShowPopover()
        #endif
        // 自动清缓存（对标 MenubarX v1.6.6）：启动时清理，保留 Cookie 登录态
        if Preferences.bool(.autoClearCache) {
            WKWebsiteDataStore.default().removeData(
                ofTypes: [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache],
                modifiedSince: .distantPast) { }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        PanelManager.shared.uninstallAll()
    }

    // MARK: - URL Scheme（pinbar://open?url=...）

    private func registerURLSchemeHandler() {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    @objc private func handleGetURLEvent(_ event: NSAppleEventDescriptor,
                                         withReplyEvent reply: NSAppleEventDescriptor) {
        guard let raw = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URLComponents(string: raw) else { return }
        if url.host == "open",
           let target = url.queryItems?.first(where: { $0.name == "url" })?.value {
            PanelManager.shared.mainPanel.openURLFromScheme(target)
        }
    }

    private func toggleMainPanel() {
        PanelManager.shared.mainPanel.toggleMainPanelFromHotKey()
    }
}
