import XCTest
import AppKit
import CoreGraphics
@testable import PinBar

/// 离屏真实 AppKit 渲染验证：在测试宿主（PinBar.app 进程）中实例化关键视图，
/// 强制布局后截图并断言几何关系。PNG 输出到 /tmp/pinbar-snapshots/ 供人工复核。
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

    func testMonitorViewRenders() {
        let controller = MonitorViewController()
        layoutAndSnapshot(controller.view, name: "monitor-pane")
        XCTAssertFalse(controller.view.subviews.isEmpty, "监测 pane 不应为空")
        teardown(controller.view)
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

    private func firstSegmentedControl(in view: NSView) -> NSSegmentedControl? {
        if let segment = view as? NSSegmentedControl { return segment }
        for subview in view.subviews {
            if let found = firstSegmentedControl(in: subview) { return found }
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
        guard let tabBar = firstSegmentedControl(in: assistantContent) else {
            return XCTFail("助手窗口未找到 tab 分段控件")
        }
        XCTAssertEqual(tabBar.segmentCount, 3, "助手窗口应有对话/监测/Agent 三个 tab")
        let snapshotNames = ["assistant-chat", "assistant-monitor", "assistant-agent"]
        for index in 0..<tabBar.segmentCount {
            tabBar.selectedSegment = index
            if let action = tabBar.action {
                NSApp.sendAction(action, to: tabBar.target, from: tabBar)
            }
            assistantContent.layoutSubtreeIfNeeded()
            XCTAssertFalse(assistantContent.hasAmbiguousLayout,
                           "助手 tab \(index) 存在歧义布局")
            captureOnscreenWindow(assistantWindow, name: snapshotNames[index])
        }
        assistantWindow.orderOut(nil)
    }
}
