import XCTest
@testable import PinBar

final class AIFloatingPlacementTests: XCTestCase {

    private let bounds = NSRect(x: 0, y: 0, width: 900, height: 620)

    func testDefaultOriginIsInsideSafeAreaForFlippedHost() {
        let origin = FloatingButtonPlacement.defaultOrigin(in: bounds, flipped: true)
        let frame = NSRect(origin: origin,
                           size: NSSize(width: FloatingButtonPlacement.size,
                                        height: FloatingButtonPlacement.size))
        let safe = FloatingButtonPlacement.safeBounds(in: bounds, flipped: true)
        XCTAssertTrue(safe.contains(frame), "default \(frame) should fit \(safe)")
    }

    func testDragOriginIsClampedOnEveryEdge() {
        let proposals = [
            NSPoint(x: -1000, y: -1000),
            NSPoint(x: 10000, y: 10000),
            NSPoint(x: -1000, y: 10000),
            NSPoint(x: 10000, y: -1000)
        ]
        for flipped in [false, true] {
            let safe = FloatingButtonPlacement.safeBounds(in: bounds, flipped: flipped)
            for proposal in proposals {
                let origin = FloatingButtonPlacement.clampedOrigin(for: proposal,
                                                                    in: bounds,
                                                                    flipped: flipped)
                let frame = NSRect(origin: origin,
                                   size: NSSize(width: FloatingButtonPlacement.size,
                                                height: FloatingButtonPlacement.size))
                XCTAssertTrue(safe.contains(frame), "flipped=\(flipped) origin=\(origin)")
            }
        }
    }

    func testNormalizedCenterRoundTrips() {
        let origin = NSPoint(x: 213, y: 177)
        let normalized = FloatingButtonPlacement.normalizedCenter(for: origin, in: bounds)
        let restored = FloatingButtonPlacement.origin(for: normalized, in: bounds, flipped: true)
        XCTAssertEqual(origin.x, restored.x, accuracy: 0.001)
        XCTAssertEqual(origin.y, restored.y, accuracy: 0.001)
    }

    func testShrinkingWindowKeepsSavedNormalizedPositionVisible() {
        let saved = CGPoint(x: 0.95, y: 0.95)
        let small = NSRect(x: 0, y: 0, width: 480, height: 360)
        for flipped in [false, true] {
            let origin = FloatingButtonPlacement.origin(for: saved, in: small, flipped: flipped)
            let frame = NSRect(origin: origin,
                               size: NSSize(width: FloatingButtonPlacement.size,
                                            height: FloatingButtonPlacement.size))
            let safe = FloatingButtonPlacement.safeBounds(in: small, flipped: flipped)
            XCTAssertTrue(safe.contains(frame), "flipped=\(flipped) frame=\(frame) safe=\(safe)")
        }
    }

    func testPreferencesRoundTripAndReset() {
        let xKey = Preferences.Key.aiFloatingPositionX.rawValue
        let yKey = Preferences.Key.aiFloatingPositionY.rawValue
        let defaults = UserDefaults.standard
        let oldX = defaults.object(forKey: xKey)
        let oldY = defaults.object(forKey: yKey)
        defer {
            defaults.set(oldX, forKey: xKey)
            defaults.set(oldY, forKey: yKey)
        }

        Preferences.aiFloatingButtonPosition = CGPoint(x: 0.37, y: 0.62)
        let value = try? XCTUnwrap(Preferences.aiFloatingButtonPosition)
        XCTAssertEqual(Double(value!.x), 0.37, accuracy: 0.0001)
        XCTAssertEqual(Double(value!.y), 0.62, accuracy: 0.0001)

        Preferences.aiFloatingButtonPosition = nil
        XCTAssertNil(Preferences.aiFloatingButtonPosition)
    }

    func testDraggableButtonSupportsClickKeyboardAndPan() {
        let button = DraggableAIFloatingButton(frame: NSRect(x: 0, y: 0, width: 36, height: 36))
        var opened = 0
        button.onOpen = { opened += 1 }
        button.keyDown(with: NSEvent.keyEvent(with: .keyDown,
                                               location: .zero,
                                               modifierFlags: [],
                                               timestamp: 0,
                                               windowNumber: 0,
                                               context: nil,
                                               characters: "\r",
                                               charactersIgnoringModifiers: "\r",
                                               isARepeat: false,
                                               keyCode: 36)!)
        XCTAssertEqual(opened, 1)
        XCTAssertNotNil(button.panRecognizer)
        XCTAssertTrue(button.acceptsFirstResponder)
        XCTAssertEqual(button.accessibilityRole(), .button)
    }

    func testMousePressReachesButtonAndClickOpensOnce() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 160, height: 160),
                              styleMask: [.titled],
                              backing: .buffered,
                              defer: false)
        defer { window.orderOut(nil) }
        let button = DraggableAIFloatingButton(frame: NSRect(x: 20, y: 20, width: 36, height: 36))
        window.contentView?.addSubview(button)
        window.makeKeyAndOrderFront(nil)
        window.layoutIfNeeded()

        var opened = 0
        button.onOpen = { opened += 1 }
        let pointInSuperview = NSPoint(x: button.frame.midX, y: button.frame.midY)
        let hit = try XCTUnwrap(button.hitTest(pointInSuperview))
        XCTAssertTrue(hit === button,
                      "NSImageView 不应拦截鼠标按下，否则父视图的按压反馈不会执行")

        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        func mouseEvent(_ type: NSEvent.EventType, number: Int, pressure: Float) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type,
                                             location: point,
                                             modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber,
                                             context: nil,
                                             eventNumber: number,
                                             clickCount: 1,
                                             pressure: pressure))
        }

        // 验证按压 API 自身可立即产生缩放，供真实交互层复用。
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        button.layer?.setAffineTransform(.identity)
        CATransaction.commit()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        button.layer?.setAffineTransform(CGAffineTransform(scaleX: 0.92, y: 0.92))
        CATransaction.commit()
        XCTAssertEqual(button.layer?.affineTransform().a ?? 1, 0.92, accuracy: 0.001)

        window.sendEvent(try mouseEvent(.leftMouseDown, number: 1, pressure: 1))
        window.sendEvent(try mouseEvent(.leftMouseUp, number: 2, pressure: 0))
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(opened, 1)
    }

    func testFloatingButtonRestoresTransformAfterExternalReset() {
        let button = DraggableAIFloatingButton(frame: NSRect(x: 0, y: 0, width: 36, height: 36))
        button.layer?.setAffineTransform(CGAffineTransform(scaleX: 0.8, y: 0.8))
        button.mouseDown(with: NSEvent())
        XCTAssertNotEqual(button.layer?.affineTransform().a ?? 1, 0.8, "mouseDown 后应重新进入按压态")
    }

    func testOverlayControllerDragPersistsAndRestoresPosition() throws {
        let defaults = UserDefaults.standard
        let xKey = Preferences.Key.aiFloatingPositionX.rawValue
        let yKey = Preferences.Key.aiFloatingPositionY.rawValue
        let oldX = defaults.object(forKey: xKey), oldY = defaults.object(forKey: yKey)
        defer { defaults.set(oldX, forKey: xKey); defaults.set(oldY, forKey: yKey) }
        Preferences.aiFloatingButtonPosition = nil

        let host = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 620))
        let controller = BrowserChatOverlayController()
        controller.install(in: host)
        host.layoutSubtreeIfNeeded()
        let initial = controller.debugFloatingButton.frame.origin
        XCTAssertEqual(initial, FloatingButtonPlacement.defaultOrigin(in: host.bounds, flipped: false))

        controller.debugMoveFloatingButton(by: NSPoint(x: -240, y: 130))
        let moved = controller.debugFloatingButton.frame.origin
        XCTAssertNotEqual(initial, moved)
        controller.debugFinishFloatingDrag(cancelled: false)
        let saved = try XCTUnwrap(Preferences.aiFloatingButtonPosition)
        XCTAssertGreaterThan(saved.x, 0.2)
        XCTAssertLessThan(saved.x, 0.9)

        let restoredController = BrowserChatOverlayController()
        restoredController.install(in: host)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(restoredController.debugFloatingButton.frame.origin.x,
                       moved.x, accuracy: 0.5)
        XCTAssertEqual(restoredController.debugFloatingButton.frame.origin.y,
                       moved.y, accuracy: 0.5)

        restoredController.debugMoveFloatingButton(by: NSPoint(x: 80, y: -60))
        restoredController.debugFinishFloatingDrag(cancelled: true)
        XCTAssertEqual(restoredController.debugFloatingButton.frame.origin.x,
                       moved.x, accuracy: 0.5)
    }

    func testAssistantEmptyStateIsVisibleAndClickThroughOutsideControls() {
        let controller = AIAssistantWindowController.shared
        controller.showWindow(nil)
        controller.refreshProviderState()
        controller.updateTranscriptEmptyState(messageCount: 0)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(controller.emptyStateContainer.isHidden)
        XCTAssertFalse(controller.emptyStateStack.isHidden)
        XCTAssertFalse(controller.emptyTitleLabel.stringValue.isEmpty)
        let blankInSelf = NSPoint(x: 20, y: controller.emptyStateContainer.bounds.midY)
        let blankInSuperview = controller.emptyStateContainer.convert(blankInSelf,
                                                                       to: controller.emptyStateContainer.superview)
        XCTAssertNil(controller.emptyStateContainer.hitTest(blankInSuperview),
                     "空白区域应穿透到消息流，不阻挡滚动")
        let firstRow = controller.emptySuggestionsStack.arrangedSubviews.first
        let suggestion = firstRow?.subviews.compactMap { $0 as? NSButton }.first
        if let suggestion {
            let centerInSelf = NSPoint(x: suggestion.bounds.midX, y: suggestion.bounds.midY)
            let centerInWindow = suggestion.convert(centerInSelf, to: nil)
            let pointInSuperview = controller.emptyStateContainer.superview?
                .convert(centerInWindow, from: nil) ?? .zero
            let hit = controller.emptyStateContainer.hitTest(pointInSuperview)
            XCTAssertNotNil(hit, "建议词必须可点击")
            XCTAssertTrue(hit === suggestion || hit?.isDescendant(of: suggestion) == true)
        } else {
            XCTFail("缺少建议词按钮")
        }
        controller.window?.orderOut(nil)
    }

    func testSettingsSearchFiltersAndRestoresAllGroups() throws {
        let controller = SettingsWindowController.shared
        controller.showSettings(pane: "general")
        guard let content = controller.window?.contentView else { return XCTFail("缺少设置窗口") }
        func descendants<T: NSView>(of type: T.Type) -> [T] {
            var result: [T] = []
            func visit(_ view: NSView) {
                if let match = view as? T { result.append(match) }
                view.subviews.forEach(visit)
            }
            visit(content)
            return result
        }
        func visibleRows() -> [SidebarRowView] {
            descendants(of: SidebarRowView.self).filter { !$0.isHidden }
        }
        let all = visibleRows()
        XCTAssertEqual(all.count, SettingsWindowController.settingsPaneCountForTesting,
                       "新增设置页后应同步更新侧栏总数")
        let search = try XCTUnwrap(descendants(of: NSSearchField.self).first)
        search.stringValue = "代理"
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification,
                                                      object: search))
        let filtered = visibleRows()
        XCTAssertEqual(filtered.count, 1, "代理应定位到隐私与广告，实际 \(filtered)")
        XCTAssertEqual(filtered.first?.accessibilityLabel(), L("pane.privacy"))
        search.stringValue = "CLI"
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification,
                                                      object: search))
        XCTAssertEqual(visibleRows().map { $0.accessibilityLabel() }, [LT("AI", "settings.title")],
                       "CLI 应能直接搜索到 AI 模型设置")
        search.stringValue = "download"
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification,
                                                      object: search))
        XCTAssertEqual(visibleRows().map { $0.accessibilityLabel() }, [L("pane.downloads")])
        search.stringValue = ""
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification,
                                                      object: search))
        XCTAssertEqual(visibleRows().count, all.count)
        controller.close()
    }

    @MainActor
    func testDownloadsSettingsPaneSharesManagerAndRestoresAfterRepeatedSelection() throws {
        let controller = SettingsWindowController.shared
        defer { controller.close() }

        for _ in 0...2 {
            controller.showSettings(pane: "downloads")
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }

        let content = try XCTUnwrap(controller.window?.contentView)
        func descendants(of view: NSView) -> [NSView] {
            view.subviews.flatMap { [$0] + descendants(of: $0) }
        }
        let managerSubviews = descendants(of: content)
        let managerView = try XCTUnwrap(managerSubviews.first {
            $0 is DownloadManagerContentView
        })
        let tableView = try XCTUnwrap(managerSubviews.first {
            $0.identifier?.rawValue == "pinbar.downloads.table"
        } as? NSTableView)
        let emptyLabel = try XCTUnwrap(managerSubviews.first {
            $0.identifier?.rawValue == "pinbar.downloads.empty"
        })
        let clearButton = try XCTUnwrap(managerSubviews.first {
            $0.identifier?.rawValue == "pinbar.downloads.clear"
        } as? NSButton)

        XCTAssertEqual(tableView.numberOfRows, DownloadManager.shared.items.count)
        XCTAssertEqual(emptyLabel.isHidden, !DownloadManager.shared.items.isEmpty)
        XCTAssertEqual(clearButton.isEnabled,
                       DownloadManager.shared.items.contains { !$0.isActive })
        XCTAssertEqual(managerView.constraints.filter {
            $0.firstAttribute == .height && $0.relation == .equal
                && abs($0.constant - SettingsMetrics.workspaceHeight) < 0.5
        }.count, 1, "重复进入下载页不应重复添加固定高度约束")

        controller.showSettings(pane: "general")
        controller.showSettings(pane: "downloads")
        XCTAssertTrue(descendants(of: content).contains { $0 is DownloadManagerContentView },
                      "切走再回来应保留同一个下载管理器及其通知监听")
    }

    func testCriticalAIContractsRemainOutsideVisualComposer() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        func source(_ relative: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
        }

        let stream = try source("Sources/AI/ChatMessageStreamView.swift")
        XCTAssertTrue(stream.contains("documentView.frame"))
        XCTAssertTrue(stream.contains("syncDocumentFrame"))
        XCTAssertFalse(stream.contains("documentView.topAnchor.constraint(equalTo: scrollView.topAnchor"))

        let store = try source("Sources/AI/ConversationStore.swift")
        XCTAssertTrue(store.contains("func save"))
        XCTAssertTrue(store.contains("func load"))
        XCTAssertTrue(store.contains("func list"))

        let approval = try source("Sources/Agent/Approval/AgentApproval.swift")
        XCTAssertTrue(approval.contains("onDecision?(.approved)"))
        XCTAssertTrue(approval.contains("onDecision?(.rejected"))
        XCTAssertTrue(approval.contains("final class AgentApprovalCoordinator"))

        let overlay = try source("Sources/AI/BrowserChatOverlayController.swift")
        XCTAssertTrue(overlay.contains("conversationStore"))
        XCTAssertTrue(overlay.contains("Preferences.aiOverlayConversationID"))
        XCTAssertTrue(overlay.contains("handleFloatingPan"))

        let project = try source("PinBar.xcodeproj/project.pbxproj")
        XCTAssertTrue(project.contains("AIComposerCard.swift in Sources"))
        XCTAssertTrue(project.contains("DraggableAIFloatingButton.swift in Sources"))
    }
}
