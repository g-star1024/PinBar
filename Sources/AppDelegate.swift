import Cocoa
import WebKit

final class AppDelegate: NSObject, NSApplicationDelegate {

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 菜单栏应用：不占 Dock，不占 Cmd+Tab
        NSApp.setActivationPolicy(.accessory)
        // LSUIElement 应用默认没有主菜单，补上编辑菜单以支持输入框 Cmd+C/V/X/A 与拼写。
        installMainMenu()
        ProxySettings.startMonitoring()
        PanelManager.shared.installAll()
        _ = WebsitePermissionBridge.shared
        registerURLSchemeHandler()
        NotificationCenter.default.addObserver(
            forName: .pinbarOpenSettings, object: nil, queue: .main
        ) { _ in
            SettingsWindowController.shared.showSettings()
        }
        // 可录制的全局/站点快捷键
        ShortcutCenter.shared.registerAll()
        // 自动清缓存（对标 MenubarX v1.6.6）：启动时清理，保留 Cookie 登录态
        if Preferences.bool(.autoClearCache) {
            PrivacyDataManager.shared.clearCache()
        }
        PrivacyDataManager.shared.schedulePeriodicCleanup()
        // MCP：后台连接所有启用中的服务器，失败只记录、不打扰主流程。
        DispatchQueue.global(qos: .utility).async {
            _ = MCPManager.shared.connectEnabledServers()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if didReplyToTerminateRequest {
            return .terminateNow
        }
        if isClearingCacheOnQuit {
            // 清理期间再次询问也必须继续等待同一轮清理，不能直接终止。
            return .terminateLater
        }
        guard Preferences.bool(.clearCacheOnQuit) else {
            return .terminateNow
        }
        isClearingCacheOnQuit = true
        PrivacyDataManager.shared.clearCache { [weak self] in
            guard let self, self.isClearingCacheOnQuit,
                  !self.didReplyToTerminateRequest else { return }
            self.isClearingCacheOnQuit = false
            self.didReplyToTerminateRequest = true
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        PanelManager.shared.uninstallAll()
        // disconnectAll 含子进程/网络 IO，放后台队列避免阻塞退出主线程。
        DispatchQueue.global(qos: .utility).async {
            MCPManager.shared.disconnectAll()
        }
    }

    private var isClearingCacheOnQuit = false
    private var didReplyToTerminateRequest = false

    // MARK: - 主菜单（编辑菜单保证文本框复制/粘贴/全选可用）

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L("menu.quit"),
                        action: #selector(NSApplication.terminate(_:)),
                        keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: L("menu.edit"))
        editMenu.addItem(withTitle: L("menu.undo"),
                         action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = editMenu.addItem(withTitle: L("menu.redo"),
                                        action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L("menu.cut"),
                         action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L("menu.copy"),
                         action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L("menu.paste"),
                         action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L("menu.select_all"),
                         action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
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

}
