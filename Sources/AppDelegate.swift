import Cocoa
import WebKit

final class AppDelegate: NSObject, NSApplicationDelegate {

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 菜单栏应用：不占 Dock，不占 Cmd+Tab
        NSApp.setActivationPolicy(.accessory)
        // LSUIElement 应用默认没有主菜单，补上编辑菜单以支持输入框 Cmd+C/V/X/A 与拼写。
        installMainMenu()
        ProxySettings.startMonitoring()
        SpaceBootstrap.prepareAtLaunch()
        AICloudEvaluationMain.runIfRequested()
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
            && !CommandLine.arguments.contains("--cloud-evaluation") {
            AgentTaskRecoveryStore.shared.markRunningAsInterrupted()
            AIRecipeScheduleCoordinator.shared.start()
            BackupScheduleCoordinator.shared.start()
        }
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
        if isPreparingTermination {
            // 缓存清理与 MCP 清理共用同一 termination gate，重复询问不得启动第二轮。
            return .terminateLater
        }
        isPreparingTermination = true
        let shouldClearCache = Preferences.bool(.clearCacheOnQuit)
        let group = DispatchGroup()
        if shouldClearCache {
            group.enter()
            PrivacyDataManager.shared.clearCache { group.leave() }
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            MCPManager.shared.disconnectAll()
            group.leave()
        }
        group.notify(queue: .main) { [weak self] in
            guard let self, self.isPreparingTermination,
                  !self.didReplyToTerminateRequest else { return }
            self.isPreparingTermination = false
            self.didReplyToTerminateRequest = true
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        PanelManager.shared.uninstallAll()
        // 正常 Cmd+Q 已在 termination gate 中清理。系统直接终止等未经过 gate
        // 的路径做最后一次有界、后台清理；此处不能同步阻塞主线程。
        guard !didStartMCPTerminationCleanup else { return }
        didStartMCPTerminationCleanup = true
        DispatchQueue.global(qos: .utility).async {
            MCPManager.shared.disconnectAll()
        }
    }

    private var isPreparingTermination = false
    private var didReplyToTerminateRequest = false
    private var didStartMCPTerminationCleanup = false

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

        // v0.17.17：显示（View）菜单 — Chrome/Edge 风格页面缩放。
        // 快捷键挂 ⌘=/⌘-/⌘0 仅作展示与兜底：面板为 key 窗口时本地监听先消费事件，
        // 不会与菜单双重触发。
        let viewMenuItem = NSMenuItem()
        mainMenu.addItem(viewMenuItem)
        let viewMenu = NSMenu(title: L("menu.view"))
        let zoomInItem = viewMenu.addItem(withTitle: L("menu.zoom_in"),
                                          action: #selector(viewZoomIn), keyEquivalent: "=")
        zoomInItem.target = self
        let zoomOutItem = viewMenu.addItem(withTitle: L("menu.zoom_out"),
                                           action: #selector(viewZoomOut), keyEquivalent: "-")
        zoomOutItem.target = self
        let zoomResetItem = viewMenu.addItem(withTitle: L("menu.zoom_reset"),
                                             action: #selector(viewZoomReset), keyEquivalent: "0")
        zoomResetItem.target = self
        viewMenuItem.submenu = viewMenu

        NSApp.mainMenu = mainMenu
    }

    @objc private func viewZoomIn() { PanelManager.shared.activeBrowser?.menuZoomIn() }
    @objc private func viewZoomOut() { PanelManager.shared.activeBrowser?.menuZoomOut() }
    @objc private func viewZoomReset() { PanelManager.shared.activeBrowser?.menuZoomReset() }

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
