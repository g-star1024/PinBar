import XCTest
import AppKit
import CoreGraphics
@testable import PinBar

/// 离屏真实 AppKit 渲染验证：在测试宿主（PinBar.app 进程）中实例化关键视图，
/// 强制布局后截图并断言几何关系。PNG 输出到 /tmp/pinbar-snapshots/ 供人工复核。
private extension NSView {
    func descendants() -> [NSView] {
        subviews.flatMap { [$0] + $0.descendants() }
    }
}

final class UISnapshotTests: XCTestCase {

    private var container: NSView!
    private var window: NSWindow!

    override func setUp() {
        super.setUp()
        container = NSView(frame: NSRect(x: 0, y: 0, width: 780, height: 540))
        container.wantsLayer = true
        container.appearance = NSAppearance(named: .aqua)
        // 与 SettingsWindowController 的 DynamicColorView 同款生产背景
        container.layer?.backgroundColor = NSColor(
            calibratedRed: 0.949, green: 0.949, blue: 0.968, alpha: 1).cgColor
        window = NSWindow(
            contentRect: container.bounds,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = container
        // 常驻但置底，不抢焦点，不影响其他测试
        window.orderBack(nil)
        try? FileManager.default.createDirectory(
            at: URL(fileURLWithPath: "/tmp/pinbar-snapshots"),
            withIntermediateDirectories: true)
    }

    private func layoutAndSnapshot(_ view: NSView, name: String) {
        container.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        container.layoutSubtreeIfNeeded()
        container.layoutSubtreeIfNeeded()
        XCTAssertFalse(view.hasAmbiguousLayout, "\(name) 存在歧义布局")

        // 用窗口内容视图整体光栅化，动态外观颜色才会被正确解析
        if let contentRep = window.contentView?.bitmapImageRepForCachingDisplay(
            in: window.contentView!.bounds) {
            window.contentView?.cacheDisplay(in: window.contentView!.bounds, to: contentRep)
            if let png = contentRep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: "/tmp/pinbar-snapshots/\(name).png"))
            }
        }
    }

    private func teardown(_ view: NSView) {
        view.removeFromSuperview()
    }

    /// 用窗口服务器按 windowNumber 截取真实合成结果（layer-backed 独立窗口
    /// 在无显示测试环境下 cacheDisplay 会得到空白，必须走 CGWindowListCreateImage）。
    private func captureOnscreenWindow(_ targetWindow: NSWindow, name: String) {
        targetWindow.makeKeyAndOrderFront(nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))
        let windowNumber = targetWindow.windowNumber
        let image = CGWindowListCreateImage(
            .null,
            .optionIncludingWindow,
            CGWindowID(windowNumber),
            [.boundsIgnoreFraming, .bestResolution])
        guard let image, let rep = NSBitmapImageRep(cgImage: image)
                .representation(using: .png, properties: [:]) else {
            return XCTFail("窗口服务器截图失败 windowNumber=\(windowNumber)")
        }
        try? rep.write(to: URL(fileURLWithPath: "/tmp/pinbar-snapshots/\(name).png"))
    }

    func testToolbarButtonsIntactWhenURLHidden() {
        let toolbar = BottomToolbar(frame: container.bounds)
        toolbar.setURLBarHidden(true)
        layoutAndSnapshot(toolbar, name: "toolbar-url-hidden-780")

        let width = container.bounds.width
        XCTAssertTrue(toolbar.menuButton.frame.maxX <= width + 0.5,
                      "菜单按钮溢出: \(toolbar.menuButton.frame) vs width \(width)")
        XCTAssertFalse(toolbar.hasAmbiguousLayout)
        teardown(toolbar)
    }

    func testToolbarButtonsIntactWhenURLVisibleAtMinWidth() {
        window.setContentSize(NSSize(width: 320, height: 44))
        let toolbar = BottomToolbar(frame: container.bounds)
        layoutAndSnapshot(toolbar, name: "toolbar-url-visible-320")

        let width = container.bounds.width
        XCTAssertLessThanOrEqual(toolbar.menuButton.frame.maxX, width + 0.5,
                                 "最小宽度下菜单按钮溢出")
        let allIconFrames = toolbar.subviews
            .flatMap { $0.subviews.map(\.frame) }
            + toolbar.subviews.map(\.frame)
        for frame in allIconFrames where !frame.isEmpty {
            XCTAssertGreaterThanOrEqual(frame.minX, -0.5, "控件越出左边界: \(frame)")
        }
        teardown(toolbar)
    }

    func testCapsuleButtonsUsePinBarGeometry() {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 10
        let primary = NSButton(title: "保存", target: nil, action: nil)
        primary.keyEquivalent = "\r"
        primary.applyPrimaryStyle()
        let secondary = NSButton(title: "元数据与权限", target: nil, action: nil)
        secondary.applySubtleStyle()
        let danger = NSButton(title: "删除所选", target: nil, action: nil)
        danger.applyDangerStyle()
        danger.isEnabled = false
        stack.addArrangedSubview(primary)
        stack.addArrangedSubview(secondary)
        stack.addArrangedSubview(danger)
        layoutAndSnapshot(stack, name: "button-capsules")
        captureOnscreenWindow(window, name: "button-capsules-onscreen")

        for button in [primary, secondary, danger] {
            XCTAssertEqual(button.frame.height, 28, accuracy: 0.5)
            XCTAssertGreaterThanOrEqual(button.layer?.cornerRadius ?? 0,
                                        button.frame.height / 2 - 0.5)
            XCTAssertNotNil(button.layer?.backgroundColor)
            let textWidth = button.sizeThatFits(
                NSSize(width: CGFloat.greatestFiniteMagnitude,
                       height: CGFloat.greatestFiniteMagnitude)).width
            XCTAssertGreaterThanOrEqual(button.frame.width, textWidth + 28 - 0.5)
        }
    }

    func testScriptsSettingsWindowShowsCapsuleToolbar() {
        let controller = SettingsWindowController.shared
        controller.showSettings(pane: "scripts")
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))
        guard let settingsWindow = controller.window else {
            return XCTFail("设置窗口未创建")
        }
        settingsWindow.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(settingsWindow.contentView!.hasAmbiguousLayout,
                       "脚本设置页存在歧义布局")

        var buttons: [NSButton] = []
        func collectButtons(_ view: NSView) {
            if let button = view as? NSButton { buttons.append(button) }
            view.subviews.forEach(collectButtons)
        }
        collectButtons(settingsWindow.contentView!)
        for title in ["URL 安装", "新建", "导入 ZIP", "全部更新", "删除所选",
                      "元数据与权限", "保存"] {
            guard let button = buttons.first(where: { $0.title == title }) else {
                XCTFail("缺少按钮 \(title)")
                continue
            }
            let frame = button.convert(button.bounds, to: settingsWindow.contentView)
            XCTAssertGreaterThanOrEqual(frame.minX, -0.5, "\(title) 左侧越界: \(frame)")
            XCTAssertLessThanOrEqual(frame.maxX, settingsWindow.contentView!.bounds.width + 0.5,
                                     "\(title) 右侧越界: \(frame)")
            XCTAssertEqual(frame.height, 28, accuracy: 0.5, "\(title) 高度不统一")
        }

        captureOnscreenWindow(settingsWindow, name: "settings-scripts-capsules")
        settingsWindow.appearance = NSAppearance(named: .aqua)
        settingsWindow.contentView?.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        captureOnscreenWindow(settingsWindow, name: "settings-scripts-capsules-light")
        settingsWindow.appearance = nil
        controller.close()
    }

    func testAISettingsViewRenders() {
        let controller = AISettingsViewController()
        layoutAndSnapshot(controller.view, name: "ai-settings-pane")
        XCTAssertFalse(controller.view.subviews.isEmpty, "AI 设置 pane 不应为空")
        teardown(controller.view)
    }

    func testHelpCenterViewRenders() {
        let view = HelpCenterPane.makeView()
        layoutAndSnapshot(view, name: "help-center-pane")
        XCTAssertFalse(view.subviews.isEmpty, "帮助中心 pane 不应为空")
        teardown(view)
    }

    func testMCPSettingsViewRenders() {
        let controller = MCPSettingsViewController()
        layoutAndSnapshot(controller.view, name: "mcp-settings-pane")
        XCTAssertFalse(controller.view.subviews.isEmpty, "MCP 设置 pane 不应为空")
        teardown(controller.view)
    }

    func testSkillsSettingsViewRenders() {
        let controller = SkillsSettingsViewController()
        layoutAndSnapshot(controller.view, name: "skills-settings-pane")
        XCTAssertFalse(controller.view.subviews.isEmpty, "Skills 设置 pane 不应为空")
        teardown(controller.view)
    }

    func testSettingsWindowSwitchesNewPanes() {
        // 真实设置窗口（含侧边栏 tab），逐一切到 ai/mcp/skills/help 并窗口服务器截图，
        // 验证新 tab 已注册、标题本地化正确、切换无歧义无崩溃。
        let controller = SettingsWindowController.shared
        for pane in ["ai", "mcp", "skills", "help"] {
            controller.showSettings(pane: pane)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
            guard let settingsWindow = controller.window else {
                return XCTFail("设置窗口未创建: \(pane)")
            }
            settingsWindow.contentView?.layoutSubtreeIfNeeded()
            XCTAssertFalse(settingsWindow.contentView!.hasAmbiguousLayout,
                           "设置 pane \(pane) 存在歧义布局")
            captureOnscreenWindow(settingsWindow, name: "settings-\(pane)")
        }
        controller.close()
    }

    /// 首页网格（v0.7.0 重设计）：顶部胶囊搜索栏位于滚动区上方，
    /// 780 宽与 320 最小宽下均无歧义布局、无控件越界。
    func testHomeGridRendersWithSearchBar() {
        let grid = HomeGridView(frame: container.bounds)
        grid.configure()
        layoutAndSnapshot(grid, name: "home-grid-780")
        // HomeGridView 使用 .underWindowBackground 材质，离屏 cacheDisplay 会出现
        // 材质合成对角线伪影；另走窗口服务器截图供人工复核真实合成结果
        captureOnscreenWindow(window, name: "home-grid-onscreen-780")

        // scroll 为私有属性，按类型在子树中定位，避免为测试放开生产代码可见性
        guard let scroll = grid.subviews.first(where: { $0 is NSScrollView }) else {
            return XCTFail("首页缺少滚动容器")
        }
        XCTAssertFalse(grid.hasAmbiguousLayout, "首页网格存在歧义布局")
        XCTAssertFalse(grid.searchBar.isHidden, "搜索栏不应被隐藏")
        XCTAssertGreaterThan(
            grid.searchBar.frame.height, 0, "搜索栏应有非零高度")
        // 容器非翻转（原点左下）：搜索栏在滚动区视觉上方即其 minY ≥ scroll.maxY
        XCTAssertGreaterThanOrEqual(
            grid.searchBar.frame.minY, scroll.frame.maxY - 0.5,
            "搜索栏底边必须位于滚动区上方，实际 search=\(grid.searchBar.frame) scroll=\(scroll.frame)")
        XCTAssertGreaterThanOrEqual(grid.searchBar.frame.minX, Spacing.l - 0.5)
        XCTAssertLessThanOrEqual(
            grid.searchBar.frame.maxX, grid.bounds.width - Spacing.l + 0.5,
            "搜索栏横向溢出")

        // 切到面板最小宽 320；列数重配经 main async 派发，转 RunLoop 到达真实稳态
        window.setContentSize(NSSize(width: 320, height: 540))
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        grid.layoutSubtreeIfNeeded()
        grid.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        grid.layoutSubtreeIfNeeded()
        XCTAssertFalse(grid.hasAmbiguousLayout, "320 最小宽下首页存在歧义布局")
        for subview in grid.subviews where !subview.frame.isEmpty {
            // 背景层按 blur 外扩，允许越界；其余控件必须在边界内
            if subview is NSScrollView || subview === grid.searchBar {
                XCTAssertGreaterThanOrEqual(subview.frame.minX, -0.5, "控件越出左边界: \(subview.frame)")
                XCTAssertLessThanOrEqual(
                    subview.frame.maxX, grid.bounds.width + 0.5, "控件越出右边界: \(subview.frame)")
            }
        }
        // 递归校验所有文字标签（含 tile 站名）在窄列下截断而非溢出邻列/边界
        func assertLabelsInside(_ view: NSView) {
            if let textField = view as? NSTextField, !textField.isHidden, !textField.frame.isEmpty {
                let frameInGrid = grid.convert(textField.bounds, from: textField)
                XCTAssertGreaterThanOrEqual(
                    frameInGrid.minX, -0.5, "标签越出左边界: \(textField.stringValue) \(frameInGrid)")
                XCTAssertLessThanOrEqual(
                    frameInGrid.maxX, grid.bounds.width + 0.5,
                    "标签越出右边界: \(textField.stringValue) \(frameInGrid)")
            }
            view.subviews.forEach(assertLabelsInside)
        }
        assertLabelsInside(grid)
        captureOnscreenWindow(window, name: "home-grid-onscreen-320")
        teardown(grid)
    }

    /// 外观设置页（v0.7.0）：背景下拉含 4 项（系统/纯色/图片/壁纸），
    /// 壁纸缩略图条 6 张、默认隐藏，切到壁纸模式后显示且选中态与偏好同步。
    func testAppearancePaneWallpaperRow() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: Preferences.Key.homeBackgroundMode.rawValue)
        defaults.removeObject(forKey: Preferences.Key.homeWallpaperID.rawValue)

        let controller = SettingsWindowController.shared
        controller.showSettings(pane: "appearance")
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        guard let settingsWindow = controller.window,
              let content = settingsWindow.contentView else {
            return XCTFail("外观设置窗口未创建")
        }
        content.layoutSubtreeIfNeeded()

        // 下拉 4 项，壁纸为最后一项
        XCTAssertEqual(controller.homeBackgroundPopup.numberOfItems, 4, "背景下拉应有 4 个选项")
        XCTAssertEqual(
            controller.homeBackgroundPopup.itemTitles.last,
            L("settings.home_background.wallpaper"))
        // 6 张壁纸缩略图，非壁纸模式下整行隐藏
        XCTAssertEqual(controller.wallpaperButtons.count, HomeWallpaper.allCases.count)
        XCTAssertEqual(controller.wallpaperButtons.count, 6)
        XCTAssertTrue(controller.wallpaperRow?.isHidden ?? false, "非壁纸模式壁纸行应隐藏")

        // 切到壁纸模式：行显示，默认壁纸写入，对应按钮出现选中边框
        controller.homeBackgroundPopup.selectItem(at: controller.homeBackgroundIndex())
        controller.homeBackgroundPopup.selectItem(withTitle: L("settings.home_background.wallpaper"))
        controller.homeBackgroundChanged()
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(Preferences.homeBackgroundMode, "wallpaper")
        XCTAssertFalse(controller.wallpaperRow?.isHidden ?? true, "壁纸模式壁纸行应显示")
        XCTAssertNotNil(Preferences.homeWallpaperID)
        let selectedBorders = controller.wallpaperButtons.filter {
            ($0.layer?.borderWidth ?? 0) > 0
        }
        XCTAssertEqual(selectedBorders.count, 1, "应恰有一张壁纸处于选中态")

        // 点另一张缩略图：偏好与选中边框随之切换
        let other = controller.wallpaperButtons.first { ($0.layer?.borderWidth ?? 0) == 0 }!
        controller.wallpaperPicked(other)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(
            Preferences.homeWallpaperID,
            HomeWallpaper.allCases[other.tag].rawValue)
        XCTAssertEqual(other.layer?.borderWidth ?? 0, 2)
        captureOnscreenWindow(settingsWindow, name: "settings-appearance-wallpaper")

        // 复位偏好，避免污染其他用例
        defaults.removeObject(forKey: Preferences.Key.homeBackgroundMode.rawValue)
        defaults.removeObject(forKey: Preferences.Key.homeWallpaperID.rawValue)
        controller.close()
    }

    private func firstTabSelector(in view: NSView) -> SettingsSegmentedControl? {
        if let segment = view as? SettingsSegmentedControl { return segment }
        for subview in view.subviews {
            if let found = firstTabSelector(in: subview) { return found }
        }
        return nil
    }

    func testAssistantWindowRendersAllTabs() {
        let controller = AIAssistantWindowController.shared
        controller.showWindow(nil)
        let assistantWindow = controller.window!
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        assistantWindow.setFrame(
            NSRect(x: screenFrame.midX - 380, y: screenFrame.midY - 280,
                   width: 760, height: 560), display: true)
        guard let assistantContent = assistantWindow.contentView else {
            return XCTFail("助手窗口无内容视图")
        }
        guard let tabBar = firstTabSelector(in: assistantContent) else {
            return XCTFail("助手窗口未找到 tab 滑块控件")
        }
        let snapshotNames = ["assistant-chat", "assistant-agent"]
        for index in 0..<snapshotNames.count {
            tabBar.select(index: index, notify: true)
            assistantContent.layoutSubtreeIfNeeded()
            XCTAssertFalse(assistantContent.hasAmbiguousLayout,
                           "助手 tab \(index) 存在歧义布局")
            captureOnscreenWindow(assistantWindow, name: snapshotNames[index])
        }
        assistantWindow.orderOut(nil)
    }

    func testBrowserChatOverlayRenders() {
        let overlay = BrowserChatOverlayView()
        overlay.updateState(hasProvider: true, streaming: false)
        overlay.renderTranscript(conversation: Self.sampleConversation)
        layoutAndSnapshot(overlay, name: "browser-chat-overlay")
        XCTAssertFalse(overlay.hasAmbiguousLayout, "AI 覆盖层存在歧义布局")
        XCTAssertTrue(overlay.closeButton.isEnabled, "关闭按钮应可用")
        teardown(overlay)
    }

    func testBrowserChatOverlayEmptyState() {
        let overlay = BrowserChatOverlayView()
        overlay.updateState(hasProvider: false, streaming: false)
        layoutAndSnapshot(overlay, name: "browser-chat-overlay-empty")
        XCTAssertTrue(overlay.inputCard.isHidden, "无服务时输入卡应隐藏")
        teardown(overlay)
    }

    func testBrowserChatInputCardToggle() {
        let card = BrowserChatInputCard()
        card.updateControls(hasProvider: true, streaming: false)
        XCTAssertFalse(card.sendButton.isEnabled, "空输入时发送按钮应禁用")
        card.inputText = "你好"
        card.updateControls(hasProvider: true, streaming: false)
        XCTAssertTrue(card.sendButton.isEnabled, "有输入时发送按钮应可用")
        card.updateControls(hasProvider: true, streaming: true)
        XCTAssertFalse(card.sendButton.isEnabled, "流式中发送按钮应禁用")
        XCTAssertTrue(card.stopButton.isEnabled, "流式中停止按钮应可用")
    }

    func testChatMessageStreamRendersBubbles() {
        let stream = ChatMessageStreamView()
        stream.render(conversation: Self.sampleConversation)
        layoutAndSnapshot(stream, name: "chat-message-stream")
        XCTAssertFalse(stream.hasAmbiguousLayout, "消息流存在歧义布局")
        teardown(stream)
    }

    func testChatMessageStreamStreamingLifecycle() {
        let stream = ChatMessageStreamView()
        stream.render(conversation: nil)
        layoutAndSnapshot(stream, name: "chat-message-stream-empty")
        teardown(stream)

        let streaming = ChatMessageStreamView()
        streaming.beginStreaming(conversation: Self.sampleConversation)
        streaming.appendStreamText("追加内容")
        streaming.endStreaming()
        streaming.render(conversation: Self.sampleConversation)
        teardown(streaming)
    }

    func testHomeCategoryLazyCreationExpansionAndBookmarkDiff() {
        let savedCategories = Preferences.expandedNavCategories
        defer { Preferences.expandedNavCategories = savedCategories }
        Preferences.expandedNavCategories = []

        let grid = HomeGridView(frame: container.bounds)
        grid.configure()
        layoutAndSnapshot(grid, name: "home-lazy-categories")
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))

        func header(_ id: String) -> ClosureControl? {
            grid.descendants().first {
                $0.accessibilityIdentifier() == "pinbar.home.category.\(id)"
            } as? ClosureControl
        }
        func clip(_ id: String) -> NSView? {
            grid.descendants().first {
                $0.accessibilityIdentifier() == "pinbar.home.categoryClip.\(id)"
            }
        }
        func categoryTiles(_ id: String) -> [NSView] {
            grid.descendants().filter {
                $0.accessibilityIdentifier() == "pinbar.home.tile.\(id)"
                    || (id == "custom" && ($0.accessibilityIdentifier().hasPrefix(
                        "pinbar.home.bookmark.")
                        || $0.accessibilityIdentifier() == "pinbar.home.add-custom"))
            }
        }

        guard let featured = SiteNav.categories.first(where: { $0.id == "featured" }) else {
            return XCTFail("缺少精选分类")
        }
        XCTAssertFalse(categoryTiles("featured").isEmpty, "临近首屏的分类应创建前两行")
        XCTAssertLessThan(categoryTiles("featured").count, featured.sites.count)
        XCTAssertTrue(categoryTiles("custom").contains {
            $0.accessibilityIdentifier() == "pinbar.home.add-custom"
        }, "自定义添加入口必须始终存在")

        header("featured")?.onTap?()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.45))
        XCTAssertEqual(categoryTiles("featured").count, featured.sites.count,
                       "展开后必须能访问全部站点")
        XCTAssertTrue(categoryTiles("featured").allSatisfy {
            $0.superview != nil && $0.bounds.width > 0 && $0.bounds.height > 0
        })
        let expandedHeight = clip("featured")?.bounds.height ?? 0
        XCTAssertGreaterThan(expandedHeight, 160)
        header("featured")?.onTap?()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.45))
        let collapsedClip = clip("featured")
        XCTAssertLessThan(collapsedClip?.bounds.height ?? 0, expandedHeight)
        let firstTile = categoryTiles("featured").first
        XCTAssertEqual(firstTile?.frame.minY ?? -1, 0, accuracy: 0.5,
                       "收起后应从第一行开始显示")

        let manager = BookmarkManager.shared
        let original = manager.bookmarks
        let defaults = UserDefaults.standard
        let originalData = defaults.data(forKey: "pinbar.bookmarks.v1")
        defer {
            manager.replaceForBackup(original)
            if let originalData { defaults.set(originalData, forKey: "pinbar.bookmarks.v1") }
        }
        let existingTiles = categoryTiles("custom")
        let existingIDs = Set(existingTiles.map { $0.accessibilityIdentifier() })
        let temporaryURL = "https://diff-temporary-\(UUID().uuidString).invalid"
        let added = manager.add(title: "Diff Temporary", url: temporaryURL)
        XCTAssertEqual(manager.bookmarks.count, original.count + 1)
        grid.refreshCustomBookmarks()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        let afterAdd = categoryTiles("custom")
        XCTAssertEqual(afterAdd.count, original.count + 2,
                       "书签数 \(manager.bookmarks.count)，tile 数 \(afterAdd.count)")
        for tile in existingTiles where tile.accessibilityIdentifier() != "pinbar.home.add-custom" {
            XCTAssertTrue(afterAdd.contains(tile), "未变化的书签 tile 应复用")
        }
        manager.remove(id: added.id)
        grid.refreshCustomBookmarks()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        let afterRemove = categoryTiles("custom")
        XCTAssertEqual(afterRemove.count, original.count + 1)
        XCTAssertFalse(afterRemove.contains {
            $0.accessibilityIdentifier() == "pinbar.home.bookmark.\(added.id.uuidString)"
        })
        let remainingIDs = Set(afterRemove.map { $0.accessibilityIdentifier() })
        XCTAssertEqual(remainingIDs.intersection(existingIDs).count, existingIDs.count)
        teardown(grid)
    }

    func testHomeTileHoverHasNoGrayBackgroundOrBadgeShadowAndScrollResetsIt() throws {
        let savedCategories = Preferences.expandedNavCategories
        defer { Preferences.expandedNavCategories = savedCategories }
        Preferences.expandedNavCategories = []

        let grid = HomeGridView(frame: container.bounds)
        grid.configure()
        layoutAndSnapshot(grid, name: "home-tile-hover-cleanup")
        defer { teardown(grid) }

        let tiles = grid.descendants().compactMap { $0 as? ClosureControl }.filter {
            $0.accessibilityIdentifier().hasPrefix("pinbar.home.tile.")
                || $0.accessibilityIdentifier().hasPrefix("pinbar.home.bookmark.")
        }
        XCTAssertFalse(tiles.isEmpty)
        XCTAssertTrue(tiles.allSatisfy { !$0.hoverBackground })
        XCTAssertTrue(tiles.allSatisfy { ($0.layer?.backgroundColor?.alpha ?? 0) == 0 })

        guard let tile = tiles.first,
              let badge = tile.descendants().first(where: {
                  $0.bounds.width == 44 && $0.bounds.height == 44
              }) else {
            return XCTFail("未找到首页 tile 或 44pt 徽章")
        }
        XCTAssertEqual(badge.layer?.shadowOpacity ?? 0, 0, accuracy: 0.001)

        let enter = try XCTUnwrap(NSEvent.enterExitEvent(
            with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0,
            trackingNumber: 0, userData: nil))
        tile.mouseEntered(with: enter)
        XCTAssertTrue(tile.isHovered)
        XCTAssertEqual(badge.layer?.shadowOpacity ?? 0, 0, accuracy: 0.001)
        XCTAssertFalse(CATransform3DIsIdentity(badge.layer?.transform ?? CATransform3DIdentity))

        let exit = try XCTUnwrap(NSEvent.enterExitEvent(
            with: .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0,
            trackingNumber: 0, userData: nil))
        tile.mouseExited(with: exit)
        XCTAssertFalse(tile.isHovered)
        XCTAssertTrue(CATransform3DIsIdentity(badge.layer?.transform ?? CATransform3DIdentity))
        XCTAssertEqual(badge.layer?.shadowOpacity ?? 0, 0, accuracy: 0.001)

        tile.mouseEntered(with: enter)
        XCTAssertTrue(tile.isHovered)
        let scrollView = try XCTUnwrap(grid.descendants().compactMap { $0 as? NSScrollView }.first)
        let clipView = scrollView.contentView
        clipView.scroll(to: NSPoint(x: 0, y: 24))
        scrollView.reflectScrolledClipView(clipView)
        XCTAssertFalse(tile.isHovered, "滚动后即使缺失 mouseExited 也必须清除 hover")
        XCTAssertTrue(CATransform3DIsIdentity(badge.layer?.transform ?? CATransform3DIdentity))
        XCTAssertEqual(badge.layer?.shadowOpacity ?? 0, 0, accuracy: 0.001)
    }

    private static let sampleConversation: Conversation = {
        var conversation = Conversation(title: "测试会话")
        conversation.messages = [
            AIMessage(role: .user, content: "帮我总结一下这个页面"),
            AIMessage(role: .assistant, content: "好的，这是页面要点摘要……")
        ]
        return conversation
    }()
}
