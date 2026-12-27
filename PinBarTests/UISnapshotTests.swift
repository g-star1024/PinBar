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
    private var guideWindow: NSWindow?
    private var savedStandardDomain: [String: Any]?

    override func setUp() {
        super.setUp()
        // 这些快照测试会修改外观/背景偏好。先保存完整 bundle 域，tearDown
        // 无条件恢复，避免测试宿主清除用户正在使用的真实壁纸配置。
        savedStandardDomain = UserDefaults.standard.persistentDomain(
            forName: Bundle.main.bundleIdentifier ?? "com.pinbar.app"
        )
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

    override func tearDown() {
        if let guideWindow {
            guideWindow.contentView = nil
            guideWindow.orderOut(nil)
            guideWindow.close()
            self.guideWindow = nil
        }
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        container = nil
        if let bundleID = Bundle.main.bundleIdentifier {
            if let savedStandardDomain {
                UserDefaults.standard.setPersistentDomain(savedStandardDomain, forName: bundleID)
            } else {
                UserDefaults.standard.removePersistentDomain(forName: bundleID)
            }
            UserDefaults.standard.synchronize()
        }
        savedStandardDomain = nil
        super.tearDown()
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
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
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

    func testFavoriteButtonIsBeforeScriptAndEmitsAddToCustom() throws {
        let toolbar = BottomToolbar(frame: container.bounds)
        var receivedAction: ToolbarAction?
        toolbar.onAction = { receivedAction = $0 }
        layoutAndSnapshot(toolbar, name: "toolbar-favorite-before-script")

        let favorite = try XCTUnwrap(toolbar.descendants().first {
            $0.accessibilityIdentifier() == "pinbar.toolbar.nav.add_to_custom"
        })
        let script = toolbar.scriptButton
        let stack = try XCTUnwrap(favorite.superview as? NSStackView)
        let scriptIndex = try XCTUnwrap(stack.arrangedSubviews.firstIndex(of: script))
        let favoriteIndex = try XCTUnwrap(stack.arrangedSubviews.firstIndex(of: favorite))
        XCTAssertEqual(favoriteIndex, scriptIndex - 1, "收藏按钮必须位于 JS 脚本按钮前")

        XCTAssertFalse(toolbar.isFavoriteSaved)
        toolbar.setFavoriteSaved(true)
        XCTAssertTrue(toolbar.isFavoriteSaved)
        XCTAssertEqual(favorite.toolTip, L("nav.favorite.saved"))
        toolbar.setFavoriteSaved(false)
        XCTAssertFalse(toolbar.isFavoriteSaved)
        XCTAssertEqual(favorite.toolTip, L("nav.add_to_custom"))

        (favorite as? IconButton)?.onTap?()
        guard let received = receivedAction, case .addToCustom = received else {
            return XCTFail("收藏按钮应发送 .addToCustom，实际为 \(String(describing: receivedAction))")
        }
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

    func testPreviewButtonsUsePinBarGeometry() {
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
            XCTAssertEqual(button.frame.height, 29, accuracy: 1,
                           "预览规范按钮高度为 29pt")
            XCTAssertEqual(button.layer?.cornerRadius ?? 0, 7, accuracy: 0.5,
                           "预览规范按钮圆角为 7pt，而非全圆角胶囊")
            XCTAssertNotNil(button.layer?.backgroundColor)
            let contentWidth = button.cell?.cellSize.width ?? 0
            XCTAssertGreaterThanOrEqual(button.frame.width, contentWidth - 0.5,
                                         "按钮宽度必须包含标题、图标和左右内边距")
        }
    }

    func testControlCellsKeepSecureEditingAndCenteredGeometry() throws {
        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 30))
        textField.stringValue = "https://example.com"
        PBTextFieldCellGeometry.install(on: textField)
        let textCell = try XCTUnwrap(textField.cell as? PBVerticallyCenteredTextFieldCell)
        XCTAssertFalse(textCell.wraps, "单行输入不能保留 AppKit 默认 wraps=true")
        XCTAssertTrue(textCell.usesSingleLineMode)
        XCTAssertTrue(textCell.isScrollable)
        let textRect = textCell.titleRect(forBounds: textField.bounds)
        XCTAssertEqual(textRect.midY, textField.bounds.midY, accuracy: 1)
        XCTAssertGreaterThanOrEqual(textRect.minY, 0)
        XCTAssertLessThanOrEqual(textRect.maxY, textField.bounds.maxY)

        let secure = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 30))
        secure.stringValue = "secret"
        PBTextFieldCellGeometry.install(on: secure)
        let secureCell = try XCTUnwrap(secure.cell as? PBVerticallyCenteredSecureTextFieldCell)
        XCTAssertTrue(secureCell.isKind(of: NSSecureTextFieldCell.self))
        let secureRect = secureCell.titleRect(forBounds: secure.bounds)
        XCTAssertEqual(secureRect.midY, secure.bounds.midY, accuracy: 1)

        let search = PBPreviewSearchField(frame: NSRect(x: 0, y: 0, width: 240, height: 30))
        search.placeholderString = "搜索会话"
        // 生产路径会先设本地化 placeholder，再统一改字体/controlSize。
        search.font = .systemFont(ofSize: 11.5)
        search.controlSize = .small
        XCTAssertEqual(search.placeholderString, "搜索会话")
        XCTAssertEqual(search.placeholderAttributedString?.string, "搜索会话")
        let searchCell = try XCTUnwrap(search.cell as? PBPreviewSearchCell)
        let searchRect = searchCell.searchTextRect(forBounds: search.bounds)
        XCTAssertGreaterThanOrEqual(searchRect.minX, 29)
        let searchTitleRect = searchCell.titleRect(forBounds: search.bounds)
        XCTAssertGreaterThanOrEqual(searchTitleRect.minX, 29,
                                    "搜索 placeholder/title 不能画到放大镜下面：\(searchTitleRect)")
        XCTAssertEqual(searchTitleRect.midY, search.bounds.midY, accuracy: 2)

        window.contentView?.addSubview(textField)
        window.makeFirstResponder(textField)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        if let editor = window.firstResponder as? NSTextView {
            let editorFrame = editor.convert(editor.bounds, to: textField)
            XCTAssertEqual(editorFrame.midY, textField.bounds.midY, accuracy: 2,
                            "开始编辑后 field editor 发生垂直跳动：\(editorFrame)")
        } else {
            XCTFail("普通输入框未获得 field editor")
        }
        window.makeFirstResponder(nil)
        window.contentView?.addSubview(secure)
        window.makeFirstResponder(secure)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertTrue(window.firstResponder is NSTextView,
                      "安全输入框必须继续使用 AppKit 安全 field editor")
        window.makeFirstResponder(nil)

        window.contentView?.addSubview(search)
        window.makeFirstResponder(search)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        if let editor = window.firstResponder as? NSTextView {
            let editorFrame = editor.convert(editor.bounds, to: search)
            XCTAssertGreaterThanOrEqual(editorFrame.minX, 28.5,
                                         "搜索 field editor 不能从放大镜下方开始：\(editorFrame)")
            XCTAssertEqual(editorFrame.midY, search.bounds.midY, accuracy: 2,
                            "搜索开始编辑后发生垂直跳动：\(editorFrame)")
        } else {
            XCTFail("搜索框未获得 field editor")
        }
        window.makeFirstResponder(nil)
        textField.removeFromSuperview()
        secure.removeFromSuperview()
        search.removeFromSuperview()
    }

    func testPreviewSearchPlaceholderGlyphsAreVerticallyBalanced() throws {
        let search = PBPreviewSearchField(frame: NSRect(x: 0, y: 0, width: 260, height: 30))
        search.placeholderString = "搜索模型"
        search.font = .systemFont(ofSize: 11)
        search.textColor = .black
        window.contentView?.addSubview(search)
        search.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let placeholderInsets = try renderedGlyphInsets(
            in: search, xRange: 34..<Int(search.bounds.width - 8), minimumContrast: 0.20)
        print("SEARCH_PLACEHOLDER_GLYPHS \(placeholderInsets)")
        XCTAssertLessThanOrEqual(abs(placeholderInsets.top - placeholderInsets.bottom), 2.5,
                                 "搜索 placeholder 上下留白失衡：\(placeholderInsets)")
        XCTAssertGreaterThanOrEqual(placeholderInsets.top, 4,
                                     "搜索 placeholder 贴上边框：\(placeholderInsets)")
        XCTAssertGreaterThanOrEqual(placeholderInsets.bottom, 4,
                                     "搜索 placeholder 贴下边框：\(placeholderInsets)")

        search.stringValue = "ark-code-latest"
        search.placeholderString = ""
        window.displayIfNeeded()
        let textInsets = try renderedGlyphInsets(
            in: search, xRange: 34..<Int(search.bounds.width - 8), minimumContrast: 0.25)
        print("SEARCH_TEXT_GLYPHS \(textInsets)")
        XCTAssertLessThanOrEqual(abs(textInsets.top - textInsets.bottom), 2.5,
                                 "搜索输入文字上下留白失衡：\(textInsets)")
        search.removeFromSuperview()
    }

    func testRenderedInputGlyphsAreVerticallyBalanced() throws {
        let cases: [(String, String, CGFloat, Bool)] = [
            ("7", "7", 28, false),
            ("英文", "WebDAV/Backups", 28, false),
            ("中文", "备份密码", 28, false),
            ("URL", "https://dav.example.com/remote.php/dav/files/me", 28, false),
            ("AI", "ark-code-latest", 30, false),
            ("安全输入", "secret", 30, true),
            ("位置", "31.2304", 24, false),
        ]
        let inputWindow = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 320, height: 300),
                                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        inputWindow.isReleasedWhenClosed = false
        inputWindow.level = .floating
        inputWindow.appearance = NSAppearance(named: .aqua)
        inputWindow.makeKeyAndOrderFront(nil)
        inputWindow.contentView?.wantsLayer = true
        defer { inputWindow.close() }
        for (name, text, height, secure) in cases {
            let field: NSTextField = secure
                ? NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: height))
                : NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: height))
            field.stringValue = text
            field.font = .systemFont(ofSize: 11)
            field.textColor = .black
            field.appearance = NSAppearance(named: .aqua)
            field.isBordered = false
            field.isBezeled = false
            field.drawsBackground = true
            field.backgroundColor = .white
            PBTextFieldCellGeometry.install(on: field)
            field.frame = NSRect(x: 24, y: 220 - CGFloat(cases.firstIndex { $0.0 == name } ?? 0) * 32,
                                 width: 260, height: height)
            inputWindow.contentView?.addSubview(field)
            field.layoutSubtreeIfNeeded()
            inputWindow.displayIfNeeded()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
            let insets = try renderedGlyphInsets(in: field, preferOffscreen: true,
                                                 debugName: "input-glyph-\(name)")
            print("GLYPH_INSETS \(name) h=\(height) top=\(insets.top) bottom=\(insets.bottom)")
            XCTAssertLessThanOrEqual(abs(insets.top - insets.bottom), 2.5,
                                     "\(name) 字形上下留白失衡：\(insets)")
            XCTAssertGreaterThanOrEqual(insets.top, 1.5,
                                        "\(name) 字形贴上边框：\(insets)")
            XCTAssertGreaterThanOrEqual(insets.bottom, 1.5,
                                        "\(name) 字形贴下边框：\(insets)")
            field.removeFromSuperview()
        }
    }

    private func renderedGlyphInsets(in field: NSView,
                                     xRange: Range<Int>? = nil,
                                     minimumContrast: CGFloat = 0.20,
                                     neutralTextOnly: Bool = false,
                                     preferOffscreen: Bool = false,
                                     debugName: String? = nil) throws -> (top: CGFloat, bottom: CGFloat) {
        if preferOffscreen {
            guard let rep = field.bitmapImageRepForCachingDisplay(in: field.bounds) else {
                throw NSError(domain: "PinBarUISnapshot", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "无法创建字段位图"])
            }
            field.cacheDisplay(in: field.bounds, to: rep)
            if let insets = try? glyphInsets(from: rep, bounds: field.bounds,
                                             xRange: xRange, minimumContrast: minimumContrast,
                                             neutralTextOnly: neutralTextOnly, debugName: debugName) {
                return insets
            }
        }
        // 对真实 onscreen 搜索框优先使用窗口服务器图像。cacheDisplay 在 layer-backed
        // NSSearchField 上可能只返回标题/背景的局部离屏层，和实际窗口不一致。
        if let window = field.window, window.isVisible {
            let rectInWindow = field.convert(field.bounds, to: nil)
            let screenRect = window.convertToScreen(rectInWindow)
            let windowID = CGWindowID(window.windowNumber)
            // 先取同一帧的完整窗口，再按屏幕坐标换算成图像顶部原点进行裁剪。
            // 直接对 field 区域再次截图可能漏掉尚未合成的 NSTextView field editor。
            if let image = CGWindowListCreateImage(.null,
                                                    .optionIncludingWindow,
                                                    windowID,
                                                    [.boundsIgnoreFraming, .bestResolution]) {
                let scaleX = CGFloat(image.width) / window.frame.width
                let scaleY = CGFloat(image.height) / window.frame.height
                let crop = CGRect(
                    x: (screenRect.minX - window.frame.minX) * scaleX,
                    y: (window.frame.maxY - screenRect.maxY) * scaleY,
                    width: screenRect.width * scaleX,
                    height: screenRect.height * scaleY
                ).integral
                if let cropped = image.cropping(to: crop) {
                    let rep = NSBitmapImageRep(cgImage: cropped)
                    do {
                        return try glyphInsets(from: rep, bounds: field.bounds,
                                               xRange: xRange, minimumContrast: minimumContrast,
                                               neutralTextOnly: neutralTextOnly, debugName: debugName)
                    } catch {
                        // 某些无焦点测试会话中，窗口服务器会返回整帧白色占位图。
                        // 继续尝试 AppKit 离屏渲染；只有两条路径都无文字才是失败。
                    }
                }
            }
        }
        guard let rep = field.bitmapImageRepForCachingDisplay(in: field.bounds) else {
            throw NSError(domain: "PinBarUISnapshot", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "无法创建字段位图"])
        }
        field.cacheDisplay(in: field.bounds, to: rep)
        return try glyphInsets(from: rep, bounds: field.bounds,
                               xRange: xRange, minimumContrast: minimumContrast,
                               neutralTextOnly: neutralTextOnly, debugName: debugName)
    }

    private func glyphInsets(from rep: NSBitmapImageRep,
                             bounds: NSRect,
                             xRange: Range<Int>?,
                             minimumContrast: CGFloat,
                             neutralTextOnly: Bool,
                             debugName: String? = nil) throws -> (top: CGFloat, bottom: CGFloat) {
        let scale = CGFloat(rep.pixelsHigh) / bounds.height
        let columns = xRange.map { range in
            Int((CGFloat(range.lowerBound) * scale).rounded())..<Int((CGFloat(range.upperBound) * scale).rounded())
        } ?? (0..<rep.pixelsWide)
        // 以内部区域的中位亮度作为背景，检测“与背景有足够差别的文字”。
        // 旧算法把深色背景上的所有低亮度像素都当文字，导致 0–1pt 的假留白。
        var luminanceSamples: [CGFloat] = []
        let backgroundRows = max(1, Int(2 * scale))..<max(2, rep.pixelsHigh - Int(2 * scale))
        for y in backgroundRows {
            for x in columns where x >= 0 && x < rep.pixelsWide {
                guard x % 3 == 0, y % 3 == 0,
                      let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                luminanceSamples.append(0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent)
            }
        }
        luminanceSamples.sort()
        let background = luminanceSamples.isEmpty ? 1 : luminanceSamples[luminanceSamples.count / 2]
        if let debugName,
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: "/tmp/pinbar-snapshots/\(debugName).png"))
        }
        var minRow = rep.pixelsHigh
        var maxRow = -1
        var minColumn = rep.pixelsWide
        var maxColumn = -1
        let borderRows = max(1, Int(3 * scale))
        let rowRange = borderRows..<max(borderRows + 1, rep.pixelsHigh - borderRows)
        for y in rowRange {
            for x in columns where x >= Int(3 * scale) && x < rep.pixelsWide - Int(3 * scale) {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let luminance = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
                let saturation = max(color.redComponent, color.greenComponent, color.blueComponent)
                    - min(color.redComponent, color.greenComponent, color.blueComponent)
                let isNeutral = !neutralTextOnly || saturation < 0.16
                if color.alphaComponent > 0.25 && abs(luminance - background) >= minimumContrast && isNeutral {
                    minRow = min(minRow, y)
                    maxRow = max(maxRow, y)
                    minColumn = min(minColumn, x)
                    maxColumn = max(maxColumn, x)
                }
            }
        }
        guard maxRow >= minRow else {
            throw NSError(domain: "PinBarUISnapshot", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "字段位图中没有文字像素"])
        }
        // NSBitmapImageRep 的 row 0 在上边；换算成 AppKit 的底部坐标留白。
        let top = CGFloat(minRow) / scale
        let bottom = CGFloat(rep.pixelsHigh - maxRow - 1) / scale
        XCTAssertGreaterThanOrEqual(minColumn, 0)
        XCTAssertLessThan(maxColumn, rep.pixelsWide)
        return (top, bottom)
    }

    @MainActor
    func testSettingsPaneSwitchPerformanceDoesNotWorsenAfterRepeatedUse() throws {
        let controller = SettingsWindowController.shared
        let panes = ["general", "passwords", "ai", "mcp", "skills", "scripts"]
        for pane in panes { controller.showSettings(pane: pane) }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        let start = Date()
        for iteration in 0..<10 {
            for pane in panes {
                controller.showSettings(pane: pane)
                if iteration % 2 == 0 { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
            }
        }
        let seconds = Date().timeIntervalSince(start)
        print("SETTINGS_SWITCH_SAMPLE 60 switches=\(seconds)s")
        XCTAssertLessThan(seconds, 20, "60 次分栏切换异常缓慢：\(seconds)s")
        controller.close()
    }

    @MainActor
    func testSettingsIconControlsHaveAccessibleNames() throws {
        let controller = SettingsWindowController.shared
        var unnamed: [String] = []
        for pane in ["general", "appearance", "privacy", "features", "downloads", "spaces", "passwords",
                     "scripts", "ai", "mcp", "skills", "pro", "about", "help"] {
            controller.showSettings(pane: pane)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
            let root = controller.window?.contentView
            for view in root?.descendants() ?? [] where !view.isHidden && !view.frame.isEmpty {
                let accessibleLabel = view.accessibilityLabel()?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if let button = view as? NSButton {
                    if button.title.isEmpty && button.image != nil && accessibleLabel.isEmpty
                        && button.toolTip?.isEmpty != false {
                        unnamed.append("\(pane)/NSButton \(button.identifier?.rawValue ?? "") \(button.frame)")
                    }
                } else if let control = view as? NSControl,
                          control is IconButton || control is ClosureControl {
                    if accessibleLabel.isEmpty && control.toolTip?.isEmpty != false {
                        unnamed.append("\(pane)/\(type(of: control)) \(control.frame)")
                    }
                }
            }
        }
        controller.close()
        XCTAssertTrue(unnamed.isEmpty, "缺少无障碍名称的图标控件：\(unnamed.joined(separator: "\n"))")
    }

    @MainActor
    func testIconButtonSupportsKeyboardFocusSpaceAndReturn() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 120),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        let button = IconButton(icon: .reload, tip: "toolbar.reload")
        var count = 0
        button.onTap = { count += 1 }
        button.translatesAutoresizingMaskIntoConstraints = false
        window.contentView?.addSubview(button)
        button.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 20).isActive = true
        button.bottomAnchor.constraint(equalTo: window.contentView!.bottomAnchor, constant: -40).isActive = true
        window.layoutIfNeeded()
        window.makeFirstResponder(button)
        XCTAssertEqual(window.firstResponder, button)
        XCTAssertTrue(button.acceptsFirstResponder)
        XCTAssertFalse(button.accessibilityLabel()?.isEmpty ?? true)
        for keyCode in [49, 36, 76] {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil,
                characters: keyCode == 49 ? " " : "\r",
                charactersIgnoringModifiers: keyCode == 49 ? " " : "\r",
                isARepeat: false, keyCode: UInt16(keyCode)))
            button.keyDown(with: event)
        }
        XCTAssertEqual(count, 3)
        button.onTap = nil
        button.layer?.removeAllAnimations()
        button.isEnabled = false
        XCTAssertFalse(button.acceptsFirstResponder)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: Motion.fast + 0.05))
        button.layer?.removeAllAnimations()
    }

    func testIconTitleButtonCellCentersGroupAndKeepsAction() throws {
        final class Target: NSObject {
            @objc func clicked() {}
        }
        let target = Target()
        let button = NSButton(frame: NSRect(x: 0, y: 0, width: 180, height: 30))
        button.title = "添加模型"
        button.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.target = target
        button.action = #selector(Target.clicked)
        button.applyPrimaryStyle()
        button.layoutSubtreeIfNeeded()
        let cell = try XCTUnwrap(button.cell as? PBSettingsButtonCell)
        XCTAssertTrue(cell.target === target)
        XCTAssertEqual(cell.action, #selector(Target.clicked))
        let imageRect = cell.imageRect(forBounds: button.bounds)
        let titleRect = cell.titleRect(forBounds: button.bounds)
        XCTAssertGreaterThanOrEqual(titleRect.minX, imageRect.maxX + 4.5)
        XCTAssertLessThanOrEqual(titleRect.minX, imageRect.maxX + 7.5)
        XCTAssertEqual(imageRect.midY, button.bounds.midY, accuracy: 1)
        XCTAssertEqual(titleRect.midY, button.bounds.midY, accuracy: 1)
        let groupMin = imageRect.minX
        let groupMax = titleRect.maxX
        XCTAssertEqual((groupMin + groupMax) / 2, button.bounds.midX, accuracy: 1)
        XCTAssertGreaterThanOrEqual(groupMin, 14)
        XCTAssertLessThanOrEqual(groupMax, button.bounds.maxX - 14)

        button.title = "保存"
        button.applyPrimaryStyle()
        let fitted = cell.cellSize.width
        XCTAssertLessThan(fitted, 100, "长标题的旧测量宽度不能永久残留")
    }

    func testHomeSearchBarCentersTextFieldAndKeepsIconButtons() throws {
        let bar = HomeSearchBar(frame: NSRect(x: 0, y: 0, width: 780, height: 44))
        layoutAndSnapshot(bar, name: "home-search-bar-controls")
        let fields = bar.descendants().compactMap { $0 as? NSTextField }
        let input = try XCTUnwrap(fields.first { $0.isEditable && !$0.isHidden && !($0 is NSSearchField) })
        XCTAssertTrue(input.cell is PBVerticallyCenteredTextFieldCell)
        let titleRect = input.cell?.titleRect(forBounds: input.bounds) ?? .zero
        XCTAssertEqual(titleRect.midY, input.bounds.midY, accuracy: 1)
        let iconButtons = bar.descendants().compactMap { $0 as? NSButton }.filter { $0.image != nil }
        XCTAssertGreaterThanOrEqual(iconButtons.count, 2)
        for button in iconButtons {
            XCTAssertGreaterThanOrEqual(button.bounds.width, 20)
            XCTAssertGreaterThanOrEqual(button.bounds.height, 20)
        }
        teardown(bar)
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
        let expectedVisibleTitles = ["导入 ZIP", "新建脚本", "元数据与权限", "保存"]
        for title in expectedVisibleTitles {
            guard let button = buttons.first(where: {
                let candidate = $0.title == title || (title == "保存" && $0.title.hasPrefix("保存"))
                return candidate && !$0.isHidden && $0.superview != nil && $0.window != nil
            }) else {
                XCTFail("缺少可见按钮 \(title)")
                continue
            }
            let frame = button.convert(button.bounds, to: settingsWindow.contentView)
            XCTAssertGreaterThanOrEqual(frame.minX, -0.5, "\(title) 左侧越界: \(frame)")
            XCTAssertLessThanOrEqual(frame.maxX, settingsWindow.contentView!.bounds.width + 0.5,
                                     "\(title) 右侧越界: \(frame)")
            XCTAssertEqual(frame.height, 29, accuracy: 1, "\(title) 高度不符合预览规范")
        }
        XCTAssertTrue(settingsWindow.contentView?.descendants().contains {
            $0 is NSSearchField && !$0.isHidden
        } ?? false, "脚本工作区缺少搜索框")

        captureOnscreenWindow(settingsWindow, name: "settings-scripts-capsules")
        settingsWindow.appearance = NSAppearance(named: .aqua)
        settingsWindow.contentView?.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        captureOnscreenWindow(settingsWindow, name: "settings-scripts-capsules-light")
        settingsWindow.appearance = nil
        controller.close()
    }

    func testBackupSettingsWithRemoteSpaceSelectorSnapshot() throws {
        container.setFrameSize(NSSize(width: 900, height: 760))
        window.setContentSize(NSSize(width: 900, height: 760))
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PinBarBackupUI-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = try SpaceRegistry(pinBarRootURL: root)
        _ = try registry.createSpace(name: "Work")
        let suite = "pinbar.backup.ui.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let vault = BackupVault(
            dataDirectory: root.appendingPathComponent("Data", isDirectory: true),
            defaults: defaults,
            globalDefaults: defaults,
            spaceID: "default",
            registryRootURL: root,
            iterations: 1000,
            keychain: InMemoryMCPSecretStore()
        )
        let controller = NSViewController()
        controller.view = BackupSettingsSection(vault: vault, registry: registry).makeView()
        layoutAndSnapshot(controller.view, name: "backup-settings-space-selector")
        teardown(controller.view)
    }

    func testWebLocationSettingsInputsUsePreviewGeometry() throws {
        let controller = WebLocationSettingsWindowController.shared
        controller.show()
        defer { controller.close() }
        guard let locationWindow = controller.window,
              let content = locationWindow.contentView else {
            return XCTFail("位置模拟窗口未创建")
        }
        content.layoutSubtreeIfNeeded()
        let fields = content.descendants().compactMap { $0 as? NSTextField }
            .filter { $0.isEditable && isEffectivelyVisible($0) }
        XCTAssertEqual(fields.count, 4, "搜索、站点、纬度、经度四个输入框")
        for field in fields {
            XCTAssertTrue(field.cell is PBVerticallyCenteredTextFieldCell,
                          "位置输入框必须使用单行居中 cell：\(field)")
            XCTAssertFalse(field.isBezeled, "位置输入框不应再叠系统立体 bezel")
            XCTAssertEqual(field.superview?.bounds.height ?? 0, 28, accuracy: 0.5,
                           "位置输入框应由 28pt 预览容器承载：\(field)")
            let titleRect = field.cell?.titleRect(forBounds: field.bounds) ?? .zero
            XCTAssertEqual(titleRect.midY, field.bounds.midY, accuracy: 2)
        }
        captureOnscreenWindow(locationWindow, name: "web-location-settings-inputs")
    }

    func testAISettingsViewRenders() throws {
        let controller = AISettingsViewController()
        layoutAndSnapshot(controller.view, name: "ai-settings-pane")
        XCTAssertFalse(controller.view.subviews.isEmpty, "AI 设置 pane 不应为空")

        let fields = controller.view.descendants().compactMap { $0 as? NSTextField }
            .filter { $0.isEditable && !($0 is NSSearchField) && isEffectivelyVisible($0) }
        XCTAssertEqual(fields.count, 4, "名称、Base URL、模型和 API Key 四个表单字段")
        for field in fields {
            XCTAssertEqual(field.bounds.height, 30, accuracy: 0.5,
                           "AI 普通输入框应与预览一致为 30pt：\(field)")
            XCTAssertTrue(field.cell is PBVerticallyCenteredTextFieldCell
                          || field.cell is PBVerticallyCenteredSecureTextFieldCell,
                          "AI 输入框必须使用统一垂直居中 cell：\(field)")
            let titleRect = field.cell?.titleRect(forBounds: field.bounds) ?? .zero
            XCTAssertEqual(titleRect.midY, field.bounds.midY, accuracy: 2,
                           "AI 输入文字未垂直居中：\(titleRect) / \(field.bounds)")
        }
        let popups = controller.view.descendants().compactMap { $0 as? NSPopUpButton }
            .filter { isEffectivelyVisible($0) }
        let kindPopup = try XCTUnwrap(popups.first, "AI 类型下拉未创建")
        XCTAssertEqual(kindPopup.bounds.height, 28, accuracy: 0.5,
                       "AI 类型下拉应与预览一致为 28pt")
        let explicitHeights = kindPopup.constraints.filter {
            $0.firstItem === kindPopup && $0.secondItem == nil
                && $0.firstAttribute == .height && $0.isActive
                && NSStringFromClass(type(of: $0)) == "NSLayoutConstraint"
        }
        XCTAssertEqual(explicitHeights.count, 1,
                       "类型下拉只能有一条显式高度约束：\(kindPopup.constraints)")
        XCTAssertEqual(explicitHeights.first?.constant ?? -1, 28, accuracy: 0.5)
        teardown(controller.view)
    }

    func testHelpCenterViewRenders() {
        let view = HelpCenterPane.makeView()
        layoutAndSnapshot(view, name: "help-center-pane")
        XCTAssertFalse(view.subviews.isEmpty, "帮助中心 pane 不应为空")
        teardown(view)
    }

    func testAISettingsDarkSnapshot() {
        window.appearance = NSAppearance(named: .darkAqua)
        container.appearance = NSAppearance(named: .darkAqua)
        container.layer?.backgroundColor = PBPreviewAppearance.windowBackground
            .resolvedCGColor(for: NSAppearance(named: .darkAqua)!)
        let controller = AISettingsViewController()
        layoutAndSnapshot(controller.view, name: "ai-settings-pane-dark")
        teardown(controller.view)
    }

    func testMCPSettingsViewRenders() {
        let controller = MCPSettingsViewController()
        layoutAndSnapshot(controller.view, name: "mcp-settings-pane")
        XCTAssertFalse(controller.view.subviews.isEmpty, "MCP 设置 pane 不应为空")
        teardown(controller.view)
    }

    func testMCPSettingsSelectedOAuthFormSnapshot() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PinBarMCPUI-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MCPConfigStore(directoryURL: directory)
        var auth = MCPAuthConfiguration(mode: .oauth)
        auth.oauth.authorizationEndpoint = "https://mcp.example.com/authorize"
        auth.oauth.tokenEndpoint = "https://mcp.example.com/token"
        auth.oauth.registrationEndpoint = "https://mcp.example.com/register"
        auth.oauth.scopes = "mcp.read mcp.write"
        var server = MCPServerConfig(
            name: "Example Remote",
            transport: .streamableHTTP,
            url: "https://mcp.example.com/rpc"
        )
        server.auth = auth
        try store.save([server])
        let authenticator = MCPAuthenticator(keychain: InMemoryMCPSecretStore())
        let manager = MCPManager(store: store, authenticator: authenticator)
        let controller = MCPSettingsViewController(manager: manager)
        _ = controller.view
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.45))
        let tableView = try XCTUnwrap(controller.view.descendants().compactMap { $0 as? NSTableView }.first)
        XCTAssertGreaterThan(tableView.numberOfRows, 0)
        tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
        layoutAndSnapshot(controller.view, name: "mcp-settings-oauth-selected")

        let authorize = try XCTUnwrap(controller.view.descendants().first {
            $0.identifier?.rawValue == "pinbar.mcp.oauth.authorize"
        })
        let scrollView = try XCTUnwrap(controller.view.descendants().compactMap { $0 as? NSScrollView }.first {
            guard let document = $0.documentView else { return false }
            return authorize.isDescendant(of: document)
        })
        authorize.scrollToVisible(authorize.bounds)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
        scrollView.layoutSubtreeIfNeeded()
        let visibleRect = authorize.convert(authorize.bounds, to: scrollView.contentView)
        XCTAssertTrue(scrollView.contentView.bounds.intersects(visibleRect),
                      "OAuth 授权按钮滚动到底后仍不可见：\(visibleRect) / \(scrollView.contentView.bounds)")
        layoutAndSnapshot(controller.view, name: "mcp-settings-oauth-bottom")
        teardown(controller.view)
    }

    func testSkillsSettingsViewRenders() {
        let controller = SkillsSettingsViewController()
        layoutAndSnapshot(controller.view, name: "skills-settings-pane")
        XCTAssertFalse(controller.view.subviews.isEmpty, "Skills 设置 pane 不应为空")
        teardown(controller.view)
    }

    func testSettingsWindowSizingFitsVisibleFrameWithoutForcingMinimum() {
        let design = NSSize(width: 960, height: 640)
        let hd = SettingsWindowSizing.initialContentSize(
            design: design, visibleFrame: NSRect(x: 0, y: 25, width: 1280, height: 695))
        XCTAssertLessThanOrEqual(hd.width, 1256)
        XCTAssertLessThanOrEqual(hd.height, 671)
        XCTAssertEqual(hd, design, "足够大的可见区域应保留完整设计尺寸")

        let small = SettingsWindowSizing.initialContentSize(
            design: design, visibleFrame: NSRect(x: 0, y: 25, width: 1280, height: 620))
        XCTAssertEqual(small.width, 960)
        XCTAssertEqual(small.height, 596)

        let previouslyResized = NSSize(width: 760, height: 500)
        let preserved = SettingsWindowSizing.initialContentSize(
            design: design, current: previouslyResized,
            visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 900))
        XCTAssertEqual(preserved, previouslyResized, "再次打开不能无故放大用户窗口")
        XCTAssertEqual(SettingsWindowSizing.resizedFrameSize(NSSize(width: 320, height: 200)),
                        SettingsWindowSizing.minimumContentSize)
    }

    @MainActor
    func testSmallSettingsWindowScrollsToPrimaryActions() throws {
        let controller = SettingsWindowController.shared
        UserDefaults.standard.set(false, forKey: "pinbar.settings.sidebarCollapsed")
        controller.showSettings(pane: "passwords")
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(SettingsWindowSizing.minimumContentSize)
        window.layoutIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertEqual(window.contentView?.bounds.width ?? 0, 720, accuracy: 1)
        XCTAssertEqual(window.contentView?.bounds.height ?? 0, 480, accuracy: 1)

        let outer = try XCTUnwrap(window.contentView as? NSScrollView)
        XCTAssertEqual(outer.identifier?.rawValue, "pinbar.settings.outer_scroll")
        XCTAssertTrue(outer.hasHorizontalScroller && outer.hasVerticalScroller)
        XCTAssertGreaterThanOrEqual(outer.documentView?.bounds.width ?? 0, 960)
        XCTAssertGreaterThanOrEqual(outer.documentView?.bounds.height ?? 0, 640)
        outer.contentView.scroll(to: NSPoint(x: 240, y: 160))
        outer.reflectScrolledClipView(outer.contentView)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertGreaterThan(outer.contentView.bounds.origin.x, 100)
        XCTAssertGreaterThan(outer.contentView.bounds.origin.y, 50)
        outer.contentView.scroll(to: .zero)
        outer.reflectScrolledClipView(outer.contentView)

        func reveal(_ identifier: String, pane: String) throws -> NSView {
            controller.showSettings(pane: pane)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
            let content = try XCTUnwrap(window.contentView?.descendants().first {
                $0.identifier?.rawValue == "pinbar.settings.content"
            })
            let scroll = try XCTUnwrap({
                var ancestor: NSView? = content
                while let current = ancestor {
                    if let scroll = current as? NSScrollView { return scroll }
                    ancestor = current.superview
                }
                return nil
            }())
            let target = try XCTUnwrap(content.descendants().first {
                ($0.accessibilityIdentifier() == identifier
                    || $0.identifier?.rawValue == identifier) && isEffectivelyVisible($0)
            }, "缺少可见主操作 \(pane)/\(identifier)")
            // contentHost 是 flipped；不要手写 maxY/minY 滚动公式。
            target.scrollToVisible(target.bounds)
            scroll.reflectScrolledClipView(scroll.contentView)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
            let targetRect = target.convert(target.bounds, to: scroll.contentView)
            XCTAssertTrue(scroll.contentView.bounds.intersects(targetRect),
                           "\(pane)/\(identifier) 滚动后仍不可见：\(targetRect) vs \(scroll.contentView.bounds)")
            return target
        }

        // 共享密码库可能已由用户创建。测试不能假定 always notSetup，
        // 更不能为了截图删除真实密码库；按当前状态选择可见主操作。
        let passwordsAction = PasswordVaultStore.shared.state == .notSetup
            ? "pinbar.passwords.setup"
            : "pinbar.passwords.unlock"
        _ = try reveal(passwordsAction, pane: "passwords")
        let save = try reveal("pinbar.ai.save", pane: "ai")
        XCTAssertTrue(save is NSButton)
        captureOnscreenWindow(window, name: "settings-ai-small-scrolled")
        controller.close()
    }

    @MainActor
    func testPasswordSetupControlsAreVisibleAndCentered() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PasswordSettingsUITests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = PasswordVaultStore(directoryURL: directory,
                                       keychain: MockPasswordVaultKeychain(),
                                       iterations: 10_000)
        let controller = PasswordSettingsViewController(vault: vault)
        let view = try XCTUnwrap(controller.view)
        view.frame = NSRect(x: 0, y: 0, width: 660, height: 520)
        layoutAndSnapshot(view, name: "settings-passwords-setup-isolated")
        view.layoutSubtreeIfNeeded()

        let fields = view.descendants().compactMap { $0 as? NSTextField }
        XCTAssertFalse(fields.contains {
            $0.stringValue == LT("Passwords", "settings.title")
        }, "密码设置页只保留设置窗口的统一页头，不应再创建内部大标题")
        let master = try XCTUnwrap(fields.first {
            $0.accessibilityIdentifier() == "pinbar.passwords.master"
        })
        let confirm = try XCTUnwrap(fields.first {
            $0.accessibilityIdentifier() == "pinbar.passwords.confirm"
        })
        let recovery = try XCTUnwrap(fields.first {
            $0.accessibilityIdentifier() == "pinbar.passwords.recovery"
        })
        let buttons = view.descendants().compactMap { $0 as? NSButton }
        let setupSelector = NSSelectorFromString("setupVault")
        let setup = try XCTUnwrap(buttons.first { $0.action == setupSelector })
        XCTAssertFalse(isEffectivelyVisible(recovery), "首次设置不应显示恢复密钥解锁行")
        for (field, placeholder) in [(master, "主密码"), (confirm, "再次输入")] {
            let frame = field.convert(field.bounds, to: view)
            XCTAssertTrue(isEffectivelyVisible(field), "密码输入框及其祖先不能隐藏：\(frame)")
            XCTAssertTrue(field is NSSecureTextField)
            XCTAssertTrue(field.cell is PBVerticallyCenteredSecureTextFieldCell)
            XCTAssertTrue(field.isEditable)
            XCTAssertTrue(field.isBezeled)
            XCTAssertEqual(field.placeholderString?.contains(placeholder), true,
                           "替换 cell 后必须保留 placeholder")
            XCTAssertGreaterThanOrEqual(field.bounds.width, 200)
            XCTAssertEqual(field.bounds.height, 24, accuracy: 1)
            let titleRect = field.cell?.titleRect(forBounds: field.bounds) ?? .zero
            XCTAssertEqual(titleRect.midY, field.bounds.midY, accuracy: 2)
        }
        XCTAssertTrue(isEffectivelyVisible(setup), "创建密码库按钮必须可见")
        XCTAssertFalse(setup.isEnabled == false, "未输入时也应允许点击并显示校验，而不是禁用创建入口")
    }

    @MainActor
    func testLockedPasswordListRemainsSearchableAndUnlockRevealsActions() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PasswordLockedUITests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = PasswordVaultStore(directoryURL: directory,
                                       keychain: MockPasswordVaultKeychain(),
                                       iterations: 10_000)
        let password = "correct horse battery"
        _ = try vault.setup(masterPassword: password)
        try vault.add(PasswordEntry(title: "Alpha", username: "alpha@example.com",
                                    password: "alpha-secret", website: "https://alpha.example"))
        try vault.add(PasswordEntry(title: "Beta", username: "beta@example.com",
                                    password: "beta-secret", website: "https://beta.example"))
        vault.lock()

        let controller = PasswordSettingsViewController(vault: vault)
        let view = try XCTUnwrap(controller.view)
        window.setContentSize(NSSize(width: 720, height: 480))
        layoutAndSnapshot(view, name: "settings-passwords-locked-list")
        view.layoutSubtreeIfNeeded()

        let allButtons = view.descendants().compactMap { $0 as? NSButton }
        func button(_ identifier: String) throws -> NSButton {
            try XCTUnwrap(allButtons.first { $0.accessibilityIdentifier() == identifier },
                          "缺少按钮 \(identifier)")
        }
        let table = try XCTUnwrap(view.descendants().compactMap { $0 as? NSTableView }.first {
            $0.accessibilityIdentifier() == "pinbar.passwords.table"
        })
        let search = try XCTUnwrap(view.descendants().compactMap { $0 as? NSSearchField }.first {
            $0.accessibilityIdentifier() == "pinbar.passwords.search"
        })
        let add = try button("pinbar.passwords.add")
        let advanced = try button("pinbar.passwords.advanced")
        let lock = try button("pinbar.passwords.lock")
        XCTAssertEqual(table.numberOfRows, 2)
        XCTAssertTrue(search.isEnabled)
        XCTAssertFalse(add.isEnabled)
        XCTAssertTrue(lock.isHidden)
        XCTAssertFalse(advanced.accessibilityLabel()?.isEmpty ?? true)
        XCTAssertFalse(lock.accessibilityLabel()?.isEmpty ?? true)

        let firstCell = try XCTUnwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        let firstRowTexts = firstCell.descendants().compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertTrue(firstRowTexts.contains("Alpha"))
        XCTAssertTrue(firstRowTexts.contains { $0.contains("alpha@example.com") })
        XCTAssertTrue(firstRowTexts.contains(LT("Passwords", "row.locked")))
        let lockedViewButtons = view.descendants().filter {
            $0.accessibilityIdentifier() == "pinbar.passwords.view"
                || $0.accessibilityIdentifier() == "pinbar.passwords.copy"
        }
        XCTAssertEqual(lockedViewButtons.count, 4)
        XCTAssertTrue(lockedViewButtons.allSatisfy { !isEffectivelyVisible($0) })

        search.stringValue = "beta@example.com"
        _ = NSApp.sendAction(try XCTUnwrap(search.action), to: search.target, from: search)
        XCTAssertEqual(table.numberOfRows, 1)
        search.stringValue = ""
        _ = NSApp.sendAction(try XCTUnwrap(search.action), to: search.target, from: search)
        XCTAssertEqual(table.numberOfRows, 2)

        let recoveryToggle = try button("pinbar.passwords.recovery_toggle")
        XCTAssertTrue(recoveryToggle.isEnabled)
        recoveryToggle.performClick(nil)
        let recoveryField = try XCTUnwrap(view.descendants().compactMap { $0 as? NSSecureTextField }.first {
            $0.accessibilityIdentifier() == "pinbar.passwords.recovery"
        })
        XCTAssertTrue(isEffectivelyVisible(recoveryField))
        recoveryToggle.performClick(nil)

        let master = try XCTUnwrap(view.descendants().compactMap { $0 as? NSSecureTextField }.first {
            $0.accessibilityIdentifier() == "pinbar.passwords.master"
        })
        XCTAssertTrue(isEffectivelyVisible(master))
        master.stringValue = password
        let unlock = try button("pinbar.passwords.unlock")
        XCTAssertTrue(isEffectivelyVisible(unlock))
        unlock.performClick(nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertEqual(vault.state, .unlocked)
        XCTAssertTrue(add.isEnabled)
        XCTAssertFalse(lock.isHidden)
        view.layoutSubtreeIfNeeded()
        layoutAndSnapshot(view, name: "settings-passwords-unlocked-list")

        let unlockedViewButtons = view.descendants().filter {
            $0.accessibilityIdentifier() == "pinbar.passwords.view"
        }
        let copyButtons = view.descendants().filter {
            $0.accessibilityIdentifier() == "pinbar.passwords.copy"
        }
        XCTAssertEqual(unlockedViewButtons.count, 2)
        XCTAssertEqual(copyButtons.count, 2)
        XCTAssertTrue(unlockedViewButtons.allSatisfy { isEffectivelyVisible($0) })
        XCTAssertTrue(copyButtons.allSatisfy { isEffectivelyVisible($0) })

        advanced.performClick(nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
        let popoverWindow = try XCTUnwrap(NSApp.windows.first { candidate in
            candidate.contentView?.descendants().contains {
                $0.accessibilityIdentifier() == "pinbar.passwords.autosave"
            } ?? false
        }, "高级设置弹层未显示")
        captureOnscreenWindow(popoverWindow, name: "settings-passwords-advanced")
        let popoverButtons = try XCTUnwrap(popoverWindow.contentView?.descendants())
            .compactMap { $0 as? NSButton }
        XCTAssertTrue(popoverButtons.contains {
            $0.accessibilityIdentifier() == "pinbar.passwords.import_browser" && $0.isEnabled
        })
        XCTAssertTrue(popoverButtons.contains {
            $0.accessibilityIdentifier() == "pinbar.passwords.export" && $0.isEnabled
        })
        popoverWindow.close()
    }

    @MainActor
    func testLegacyLockedCatalogExplainsOneTimeMigration() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PasswordLegacyUITests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = PasswordVaultStore(directoryURL: directory,
                                       keychain: MockPasswordVaultKeychain(),
                                       iterations: 10_000)
        _ = try vault.setup(masterPassword: "master password")

        let fileURL = directory.appendingPathComponent("global-vault-v1.json")
        let data = try Data(contentsOf: fileURL)
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "catalog")
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        try legacyData.write(to: fileURL, options: .atomic)

        let legacy = PasswordVaultStore(directoryURL: directory,
                                        keychain: MockPasswordVaultKeychain(),
                                        iterations: 10_000)
        let controller = PasswordSettingsViewController(vault: legacy)
        let view = try XCTUnwrap(controller.view)
        layoutAndSnapshot(view, name: "settings-passwords-legacy-locked")
        let labels = view.descendants().compactMap { $0 as? NSTextField }
        XCTAssertTrue(labels.contains {
            $0.stringValue == LT("Passwords", "empty.locked_legacy")
                && isEffectivelyVisible($0)
        })
    }

    func testSettingsWindowSwitchesNewPanes() throws {
        // 真实设置窗口（含侧边栏 tab），逐一切到 ai/mcp/skills/help 并窗口服务器截图，
        // 验证新 tab 已注册、标题本地化正确、切换无歧义无崩溃。
        let controller = SettingsWindowController.shared
        UserDefaults.standard.set(false, forKey: "pinbar.settings.sidebarCollapsed")
        controller.showSettings(pane: "general")
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        if let settingsWindow = controller.window {
            settingsWindow.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(settingsWindow.frame.width, 960, accuracy: 2,
                           "frame=\(settingsWindow.frame) content=\(settingsWindow.contentView?.frame ?? .zero) fitting=\(settingsWindow.contentView?.fittingSize ?? .zero) min=\(settingsWindow.minSize) contentMin=\(settingsWindow.contentMinSize)")
            XCTAssertNotNil(settingsWindow.contentView?.descendants().first {
                $0.accessibilityIdentifier() == "pinbar.settings.page_header"
            })
            XCTAssertNotNil(settingsWindow.contentView?.descendants().first {
                $0.accessibilityIdentifier() == "pinbar.settings.sidebar.version"
            })
            settingsWindow.contentView?.layoutSubtreeIfNeeded()
            let rows = settingsWindow.contentView?.descendants().filter {
                $0.identifier?.rawValue == "PreviewRow"
            } ?? []
            XCTAssertGreaterThanOrEqual(rows.first?.frame.height ?? 0, 53,
                                         "普通设置行高不能小于预览规范")
            let expectedRowWidth = settingsWindow.contentView!.bounds.width
                - SettingsMetrics.sidebarWidth - SettingsMetrics.contentInset * 2
            XCTAssertEqual(rows.first?.frame.width ?? 0, expectedRowWidth, accuracy: 2,
                           "通用页卡片必须铺满实际内容栏")
            assertPreviewControlWidth(controller.homeField, 190, name: "自定义主页")
            assertPreviewControlWidth(controller.searchPopup, 118, name: "默认搜索引擎")
            // 真实窗口尺寸文案比 HTML 示例长，210pt 用于避免截断。
            assertPreviewControlWidth(controller.sizePopup, 210, name: "窗口尺寸")
            captureOnscreenWindow(settingsWindow, name: "settings-general")
        }
        for pane in ["appearance", "privacy", "features", "downloads", "spaces", "passwords", "scripts", "ai", "mcp", "skills", "pro", "about", "help"] {
            controller.showSettings(pane: pane)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
            guard let settingsWindow = controller.window else {
                return XCTFail("设置窗口未创建: \(pane)")
            }
            settingsWindow.contentView?.layoutSubtreeIfNeeded()
            XCTAssertFalse(settingsWindow.contentView!.hasAmbiguousLayout,
                           "设置 pane \(pane) 存在歧义布局")
            if ["appearance", "privacy", "features"].contains(pane) {
                let ordinaryRows = settingsWindow.contentView?.descendants().filter {
                    $0.identifier?.rawValue == "PreviewRow"
                } ?? []
                let sidebarWidth = settingsWindow.contentView?.descendants().first {
                    $0.identifier?.rawValue == "pinbar.settings.sidebar"
                }?.frame.width ?? SettingsMetrics.sidebarWidth
                let expectedWidth = settingsWindow.contentView!.bounds.width
                    - sidebarWidth - SettingsMetrics.contentInset * 2
                XCTAssertEqual(ordinaryRows.first?.frame.width ?? 0, expectedWidth, accuracy: 2,
                               "普通设置卡片必须铺满实际内容栏 (pane=\(pane))")
            }
            if ["ai", "mcp", "skills", "scripts", "downloads"].contains(pane) {
                let workspaces = settingsWindow.contentView?.descendants().filter {
                    $0.identifier?.rawValue == "PreviewWorkspace"
                } ?? []
                XCTAssertEqual(workspaces.first?.frame.height ?? 0, 466, accuracy: 2,
                               "工作区 \(pane) 高度必须固定为 466")
            }
            auditSettingsControlGeometry(in: settingsWindow, pane: pane)
            if ["ai", "mcp", "skills", "scripts"].contains(pane) {
                let search = settingsWindow.contentView?.descendants()
                    .compactMap { $0 as? PBPreviewSearchField }
                    .filter { isEffectivelyVisible($0) }
                    .max { lhs, rhs in
                        lhs.bounds.width * lhs.bounds.height < rhs.bounds.width * rhs.bounds.height
                    }
                if let search {
                    let windowRect = search.convert(search.bounds, to: nil)
                    let onscreen = search.window.map { $0.contentView?.bounds.intersects(
                        search.convert(search.bounds, to: $0.contentView ?? nil) ?? .zero) ?? false } ?? false
                    XCTAssertTrue(onscreen && windowRect.width >= 80 && windowRect.height >= 20,
                                  "\(pane) 搜索框不可见或尺寸为零：frame=\(search.frame) bounds=\(search.bounds) hidden=\(search.isHidden) windowRect=\(windowRect)")
                    guard onscreen && windowRect.width >= 80 && windowRect.height >= 20 else { continue }
                    var insets: (top: CGFloat, bottom: CGFloat)?
                    var lastError: Error?
                    for attempt in 0..<6 {
                        do {
                            insets = try renderedGlyphInsets(
                                in: search,
                                xRange: 34..<Int(search.bounds.width - 8),
                                minimumContrast: 0.20,
                                debugName: "settings-search-\(pane)-\(attempt)")
                            break
                        } catch {
                            lastError = error
                            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
                            settingsWindow.displayIfNeeded()
                        }
                    }
                    guard let insets else {
                        return XCTFail("\(pane) 搜索框没有可分析文字，windowVisible=\(settingsWindow.isVisible) key=\(settingsWindow.isKeyWindow) frame=\(search.convert(search.bounds, to: nil)) error=\(String(describing: lastError))")
                    }
                    XCTAssertLessThanOrEqual(abs(insets.top - insets.bottom), 3,
                                             "\(pane) 搜索 placeholder 上下失衡：\(insets)")
                    XCTAssertGreaterThanOrEqual(insets.top, 4,
                                                "\(pane) 搜索文字贴上边：\(insets)")
                    XCTAssertGreaterThanOrEqual(insets.bottom, 4,
                                                "\(pane) 搜索文字贴下边：\(insets)")
                } else {
                    XCTFail("\(pane) 缺少可见的预览搜索框")
                }
            }
            if pane == "appearance" {
                assertPreviewPopupWidth(in: settingsWindow, rowTitle: "外观模式", expected: 118)
                assertPreviewPopupWidth(in: settingsWindow, rowTitle: "背景来源", expected: 118)
            }
            captureOnscreenWindow(settingsWindow, name: "settings-\(pane)")
        }
        controller.showSettings(pane: "about")
        if let aboutWindow = controller.window {
            let previousAppearance = aboutWindow.appearance
            aboutWindow.appearance = NSAppearance(named: .darkAqua)
            aboutWindow.contentView?.layoutSubtreeIfNeeded()
            captureOnscreenWindow(aboutWindow, name: "settings-about-dark")
            aboutWindow.appearance = previousAppearance
        }
        controller.close()
    }

    func testSettingsPreviewSearchAndFAQInteractions() {
        let controller = SettingsWindowController.shared
        controller.showSettings(pane: "help")
        guard let settingsWindow = controller.window,
              let content = settingsWindow.contentView else {
            return XCTFail("设置窗口缺少 contentView")
        }
        content.layoutSubtreeIfNeeded()

        let helpSearch = content.descendants().compactMap { $0 as? NSSearchField }.first {
            $0.accessibilityIdentifier() == "pinbar.help.search"
        }
        XCTAssertNotNil(helpSearch, "帮助页缺少搜索框")
        helpSearch?.stringValue = "zz-no-such-help-topic-zz"
        helpSearch?.sendAction(helpSearch?.action, to: helpSearch?.target)
        content.layoutSubtreeIfNeeded()
        let helpEmpty = content.descendants().first {
            $0.accessibilityIdentifier() == "pinbar.help.empty"
        }
        XCTAssertEqual(helpEmpty?.isHidden, false, "无匹配帮助主题时必须显示空结果")

        helpSearch?.stringValue = ""
        helpSearch?.sendAction(helpSearch?.action, to: helpSearch?.target)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(helpEmpty?.isHidden, true, "清空搜索后必须恢复常见问题")

        let faq = content.descendants().first {
            $0.accessibilityIdentifier() == "pinbar.help.faq"
        } as? NSView
        XCTAssertNotNil(faq, "帮助页缺少 FAQ 控件")
        let before = faq?.accessibilityValue() as? String
        if let faq {
            let point = faq.convert(NSPoint(x: faq.bounds.midX, y: faq.bounds.midY), to: nil)
            if let event = NSEvent.mouseEvent(with: .leftMouseUp, location: point,
                                              modifierFlags: [], timestamp: 0,
                                              windowNumber: settingsWindow.windowNumber,
                                              context: nil, eventNumber: 0,
                                              clickCount: 1, pressure: 1) {
                faq.mouseUp(with: event)
            } else {
                XCTFail("无法构造 FAQ 鼠标事件")
            }
        }
        content.layoutSubtreeIfNeeded()
        let after = faq?.accessibilityValue() as? String
        XCTAssertNotEqual(before, after, "FAQ 点击后必须切换展开状态")

        controller.showSettings(pane: "mcp")
        content.layoutSubtreeIfNeeded()
        let detailSwitch = content.descendants().compactMap { $0 as? NSSwitch }.first {
            $0.accessibilityIdentifier() == "pinbar.mcp.detail.enabled"
        }
        XCTAssertNotNil(detailSwitch, "MCP 详情缺少启用开关")
        let configuredServers = (try? MCPConfigStore().load()) ?? []
        if configuredServers.isEmpty {
            XCTAssertEqual(detailSwitch?.isHidden, true, "MCP 空态不应显示可编辑启用开关")
        }

        controller.close()
    }

    func testSettingsSidebarCollapsesAndExpandsThroughRealButton() {
        let defaults = UserDefaults.standard
        let hadValue = defaults.object(forKey: "pinbar.settings.sidebarCollapsed") != nil
        let oldValue = defaults.bool(forKey: "pinbar.settings.sidebarCollapsed")
        defer {
            if hadValue { defaults.set(oldValue, forKey: "pinbar.settings.sidebarCollapsed") }
            else { defaults.removeObject(forKey: "pinbar.settings.sidebarCollapsed") }
        }
        defaults.set(false, forKey: "pinbar.settings.sidebarCollapsed")

        let controller = SettingsWindowController.shared
        controller.showSettings(pane: "general")
        guard let settingsWindow = controller.window,
              let content = settingsWindow.contentView else {
            return XCTFail("设置窗口未创建")
        }
        content.layoutSubtreeIfNeeded()
        let sidebar = content.descendants().first {
            $0.identifier?.rawValue == "pinbar.settings.sidebar"
        }
        let toggle = content.descendants().compactMap { $0 as? NSButton }.first {
            $0.accessibilityIdentifier() == "pinbar.settings.sidebar.toggle"
        }
        let search = content.descendants().compactMap { $0 as? NSSearchField }.first {
            $0.identifier?.rawValue == "pinbar.settings.sidebar.search"
        }
        XCTAssertNotNil(sidebar)
        XCTAssertNotNil(toggle)
        XCTAssertNotNil(search)
        XCTAssertEqual(sidebar?.frame.width ?? 0, 204, accuracy: 1)
        XCTAssertFalse(search?.isHidden ?? true)
        XCTAssertEqual(toggle?.superview?.superview, sidebar,
                       "折叠按钮应位于侧栏底部，而不是标题栏")
        XCTAssertEqual(toggle?.frame.maxX ?? 0,
                       (toggle?.superview?.bounds.width ?? 0) - 12, accuracy: 1,
                       "展开时按钮应位于底部版本行右侧")
        if let toggle {
            let point = toggle.convert(NSPoint(x: toggle.bounds.midX, y: toggle.bounds.midY),
                                       to: content.superview)
            let hitView = content.hitTest(point)
            XCTAssertTrue(hitView?.isDescendant(of: toggle) ?? false,
                          "按钮中心不能被其他视图遮挡；hit=\(String(describing: hitView)), point=\(point), toggleFrame=\(toggle.frame), contentBounds=\(content.bounds)")
        }
        for (groupID, navID) in [("common", "general"), ("automation", "scripts"),
                                 ("intelligence", "ai"), ("support", "about")] {
            guard let groupLabel = content.descendants().first(where: {
                $0.identifier?.rawValue == "pinbar.settings.nav.group.\(groupID)"
            }), let navRow = content.descendants().first(where: {
                $0.identifier?.rawValue == "pinbar.settings.nav.\(navID)"
            }) else {
                XCTFail("缺少导航分类或行：\(groupID) / \(navID)")
                continue
            }
            let icon = navRow.descendants().first { $0.identifier?.rawValue == "pinbar.settings.nav.icon" }
            let labelX = groupLabel.convert(groupLabel.bounds, to: sidebar).minX
            let iconX = icon?.convert(icon?.bounds ?? .zero, to: sidebar).minX ?? -1
            XCTAssertEqual(labelX, iconX, accuracy: 1,
                           "分类 \(groupID) 应与导航图标左对齐：label=\(labelX) icon=\(iconX)")
        }
        captureOnscreenWindow(settingsWindow, name: "settings-sidebar-group-insets")
        let originalWindowWidth = settingsWindow.frame.width

        toggle?.performClick(nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(sidebar?.frame.width ?? 0, 64, accuracy: 1,
                       "折叠后必须采用预览的 64pt 图标栏")
        XCTAssertEqual(toggle?.frame.midX ?? 0, 32, accuracy: 1,
                       "收起后展开按钮应在底部居中")
        if let toggle {
            let point = toggle.convert(NSPoint(x: toggle.bounds.midX, y: toggle.bounds.midY),
                                       to: content.superview)
            let hitView = content.hitTest(point)
            XCTAssertTrue(hitView?.isDescendant(of: toggle) ?? false,
                          "收起后的展开按钮不能被遮挡；hit=\(String(describing: hitView)), point=\(point)")
        }
        XCTAssertTrue(search?.isHidden ?? false)
        XCTAssertEqual(settingsWindow.frame.width, originalWindowWidth, accuracy: 1,
                       "折叠侧栏不应缩小整个设置窗口")
        let general = content.descendants().first {
            $0.identifier?.rawValue == "pinbar.settings.nav.general"
        }
        XCTAssertNotNil(general)
        XCTAssertFalse(general?.hasAmbiguousLayout ?? true)
        let icon = general?.subviews.compactMap { $0 as? NSImageView }.first
        XCTAssertEqual(icon?.frame.width ?? 0, 15, accuracy: 0.5,
                       "折叠后导航图标不能被压缩为零宽度")
        XCTAssertEqual(icon?.frame.height ?? 0, 15, accuracy: 0.5)
        XCTAssertFalse(icon?.isHidden ?? true)
        let collapsedRows = content.descendants().filter {
            $0.identifier?.rawValue == "PreviewRow"
        }
        let expectedCollapsedWidth = settingsWindow.contentView!.bounds.width
            - SettingsMetrics.sidebarCollapsedWidth - SettingsMetrics.contentInset * 2
        XCTAssertEqual(collapsedRows.first?.frame.width ?? 0, expectedCollapsedWidth, accuracy: 2,
                       "侧栏收起后普通表单应跟随内容区扩展")
        captureOnscreenWindow(settingsWindow, name: "settings-sidebar-collapsed")

        toggle?.performClick(nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(sidebar?.frame.width ?? 0, 204, accuracy: 1)
        XCTAssertFalse(search?.isHidden ?? true)
        XCTAssertEqual(toggle?.frame.maxX ?? 0,
                       (toggle?.superview?.bounds.width ?? 0) - 12, accuracy: 1)
        XCTAssertFalse(content.hasAmbiguousLayout)
        let expandedRows = content.descendants().filter {
            $0.identifier?.rawValue == "PreviewRow"
        }
        let expectedExpandedWidth = settingsWindow.contentView!.bounds.width
            - SettingsMetrics.sidebarWidth - SettingsMetrics.contentInset * 2
        XCTAssertEqual(expandedRows.first?.frame.width ?? 0, expectedExpandedWidth, accuracy: 2)
        controller.close()
    }

    func testFullHelpGuideHasPreviewContentInsets() {
        let controller = SettingsWindowController.shared
        controller.showSettings(pane: "help")
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        let existingWindowIDs = Set(NSApp.windows.map(ObjectIdentifier.init))
        guard let settingsContent = controller.window?.contentView,
              let guideButton = settingsContent.descendants().compactMap({ $0 as? NSButton }).first(where: {
                  $0.title == L("help.preview.full_guide")
              }) else {
            return XCTFail("找不到真实的完整手册按钮")
        }
        guideButton.sendAction(guideButton.action, to: guideButton.target)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.35))
        guard let guideWindow = NSApp.windows.first(where: {
            !existingWindowIDs.contains(ObjectIdentifier($0)) && $0.contentView != nil
        }), let content = guideWindow.contentView else {
            return XCTFail("完整手册按钮未创建窗口")
        }
        self.guideWindow = guideWindow
        content.layoutSubtreeIfNeeded()
        let header = content.descendants().first {
            $0.identifier?.rawValue == "pinbar.help.guide.header"
        }
        let scroll = content.descendants().first {
            $0.identifier?.rawValue == "pinbar.help.guide.scroll"
        }
        XCTAssertEqual(header?.frame.minX ?? 0, 28, accuracy: 1)
        XCTAssertEqual(scroll?.frame.minX ?? 0, 28, accuracy: 1)
        XCTAssertEqual(content.bounds.width - (scroll?.frame.maxX ?? 0), 28, accuracy: 1)
        XCTAssertEqual(scroll?.frame.minY ?? 0, 26, accuracy: 1,
                       "普通 NSView 坐标从底部开始，底部边距应检查 minY")
        captureOnscreenWindow(guideWindow, name: "help-full-guide-insets")
    }

    func testPreviewControlsRetainRealPreferenceActions() {
        let defaults = UserDefaults.standard
        let keys = [
            Preferences.Key.restoreLastSession.rawValue,
            Preferences.Key.openBookmarksInNewTab.rawValue,
            Preferences.Key.quickSearchEngine.rawValue,
            Preferences.Key.homeURL.rawValue,
            Preferences.Key.periodicCacheCleanupDays.rawValue
        ]
        let snapshot = keys.map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in snapshot {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
        }

        let controller = SettingsWindowController.shared
        controller.showSettings(pane: "general")
        controller.restoreSessionSwitch.state = controller.restoreSessionSwitch.state == .on ? .off : .on
        controller.restoreSessionSwitch.sendAction(controller.restoreSessionSwitch.action,
                                                   to: controller.restoreSessionSwitch.target)
        XCTAssertEqual(Preferences.bool(.restoreLastSession),
                       controller.restoreSessionSwitch.state == .on)

        controller.bookmarksNewTabSwitch.state = controller.bookmarksNewTabSwitch.state == .on ? .off : .on
        controller.bookmarksNewTabSwitch.sendAction(controller.bookmarksNewTabSwitch.action,
                                                     to: controller.bookmarksNewTabSwitch.target)
        XCTAssertEqual(Preferences.bool(.openBookmarksInNewTab),
                       controller.bookmarksNewTabSwitch.state == .on)

        let originalSearch = controller.searchPopup.indexOfSelectedItem
        let nextSearch = (originalSearch + 1) % max(controller.searchPopup.numberOfItems, 1)
        controller.searchPopup.selectItem(at: nextSearch)
        controller.searchPopup.sendAction(controller.searchPopup.action, to: controller.searchPopup.target)
        if SearchEngine.allCases.indices.contains(nextSearch) {
            XCTAssertEqual(defaults.string(forKey: Preferences.Key.quickSearchEngine.rawValue),
                           SearchEngine.allCases[nextSearch].rawValue)
        }

        controller.homeField.stringValue = "example.com/settings-smoke"
        controller.homeField.sendAction(controller.homeField.action, to: controller.homeField.target)
        XCTAssertEqual(Preferences.homeURL, "https://example.com/settings-smoke")

        controller.showSettings(pane: "privacy")
        let originalCleanup = controller.cacheCleanupPopup.indexOfSelectedItem
        let nextCleanup = originalCleanup == 1 ? 2 : 1
        controller.cacheCleanupPopup.selectItem(at: nextCleanup)
        controller.cacheCleanupPopup.sendAction(controller.cacheCleanupPopup.action,
                                                to: controller.cacheCleanupPopup.target)
        let expectedDays = [0, 1, 7, 30][nextCleanup]
        XCTAssertEqual(defaults.integer(forKey: Preferences.Key.periodicCacheCleanupDays.rawValue),
                       expectedDays)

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

    private func isEffectivelyVisible(_ view: NSView) -> Bool {
        var current: NSView? = view
        while let item = current {
            if item.isHidden || item.alphaValue < 0.05 { return false }
            current = item.superview
        }
        return !view.bounds.isEmpty
    }

    private func assertPreviewControlWidth(_ control: NSView?, _ expected: CGFloat,
                                           name: String, file: StaticString = #filePath,
                                           line: UInt = #line) {
        guard let control else {
            XCTFail("\(name) 未创建", file: file, line: line)
            return
        }
        // 通用表单的实际宽度由 PreviewControlBox 约束，而不是内部 NSTextField/PopUpButton。
        let host = control.superview ?? control
        XCTAssertEqual(host.bounds.width, expected, accuracy: 0.5,
                       "\(name) 宽度应与预览一致：\(host.bounds)", file: file, line: line)
        XCTAssertEqual(host.bounds.height, 28, accuracy: 0.5,
                       "\(name) 高度应与预览一致为 28pt", file: file, line: line)
    }

    private func assertPreviewPopupWidth(in window: NSWindow, rowTitle: String,
                                         expected: CGFloat, file: StaticString = #filePath,
                                         line: UInt = #line) {
        let labels = window.contentView?.descendants().compactMap { $0 as? NSTextField } ?? []
        guard let title = labels.first(where: {
            !$0.isEditable && $0.stringValue == rowTitle
        }) else {
            return XCTFail("未找到设置行：\(rowTitle)", file: file, line: line)
        }
        var row: NSView? = title
        while let current = row, current.identifier?.rawValue != "PreviewRow" {
            row = current.superview
        }
        let popup = row?.descendants().compactMap { $0 as? NSPopUpButton }.first
        assertPreviewControlWidth(popup, expected, name: rowTitle, file: file, line: line)
    }

    private func auditSettingsControlGeometry(in window: NSWindow, pane: String) {
        guard let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        for case let button as NSButton in content.descendants() {
            if button.isHidden || button.alphaValue < 0.05 || button.bounds.isEmpty { continue }
            let hasImage = button.image != nil
            XCTAssertFalse(button.title.isEmpty && !hasImage,
                           "[\(pane)] 可见按钮既无标题也无图片：\(button.frame) \(button)")
            if button.cell is PBSettingsButtonCell, !button.title.isEmpty || hasImage {
                let fitted = button.cell?.cellSize ?? .zero
                XCTAssertGreaterThanOrEqual(button.bounds.width + 0.5, fitted.width,
                                             "[\(pane)] 按钮宽度小于图文内容：\(button.title) frame=\(button.bounds.width) fit=\(fitted.width)")
                if button.identifier?.rawValue == "pinbar.theme.accent" {
                    XCTAssertEqual(button.bounds.height, 20, accuracy: 0.5,
                                   "[\(pane)] 色签应与预览一致为 20pt 高")
                } else {
                    XCTAssertGreaterThanOrEqual(button.bounds.height, 22,
                                                "[\(pane)] 按钮高度被压扁：\(button.title)")
                    XCTAssertLessThanOrEqual(button.bounds.width, fitted.width + 1,
                                             "[\(pane)] 按钮被横向拉长：\(button.title) width=\(button.bounds.width) fit=\(fitted.width)")
                }
                if hasImage, let cell = button.cell as? PBSettingsButtonCell {
                    let imageRect = cell.imageRect(forBounds: button.bounds)
                    XCTAssertTrue(button.bounds.insetBy(dx: -0.5, dy: -0.5).contains(imageRect),
                                  "[\(pane)] 图标越出按钮：\(button.title) image=\(imageRect) bounds=\(button.bounds)")
                }
            }
        }
        for case let field as NSTextField in content.descendants()
        where !(field is NSSearchField) {
            guard isEffectivelyVisible(field),
                  field.bounds.width > 20, field.bounds.height > 0 else { continue }
            let usesCenteredCell = field.cell is PBVerticallyCenteredTextFieldCell
                || field.cell is PBVerticallyCenteredSecureTextFieldCell
            if field.isEditable {
                XCTAssertTrue(usesCenteredCell,
                              "[\(pane)] 可编辑输入框漏装单行居中 cell：\(field.placeholderString ?? field.stringValue) \(field)")
            }
            guard usesCenteredCell else { continue }
            let titleRect = field.cell?.titleRect(forBounds: field.bounds) ?? .zero
            if field.isBezeled || field.superview?.identifier?.rawValue == "PreviewControlBox"
                || field.superview?.superview?.identifier?.rawValue == "PreviewControlBox" {
                XCTAssertGreaterThanOrEqual(field.bounds.height, 22,
                                            "[\(pane)] 输入框高度被压扁：\(field.stringValue) frame=\(field.frame)")
            }
            XCTAssertTrue(titleRect.minY >= -0.5 && titleRect.maxY <= field.bounds.maxY + 0.5,
                          "[\(pane)] 输入文字矩形越界：\(field.stringValue) title=\(titleRect) bounds=\(field.bounds)")
            XCTAssertEqual(titleRect.midY, field.bounds.midY, accuracy: 2.0,
                           "[\(pane)] 输入文字未垂直居中：\(field.stringValue) title=\(titleRect) bounds=\(field.bounds)")
        }
    }

    private func firstTabSelector(in view: NSView) -> SettingsSegmentedControl? {
        if let segment = view as? SettingsSegmentedControl { return segment }
        for subview in view.subviews {
            if let found = firstTabSelector(in: subview) { return found }
        }
        return nil
    }

    func testAssistantWindowRendersAllTabs() throws {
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
            for button in assistantContent.descendants().compactMap({ $0 as? NSButton }) {
                var ancestor: NSView? = button
                var hiddenByAncestor = false
                while let current = ancestor {
                    if current.isHidden || current.alphaValue < 0.05 {
                        hiddenByAncestor = true
                        break
                    }
                    ancestor = current.superview
                }
                let visibleFrame = button.convert(button.bounds, to: assistantContent)
                guard !hiddenByAncestor, button.bounds.width > 0,
                      assistantContent.bounds.intersects(visibleFrame) else { continue }
                let alignmentRect = button.alignmentRect(forFrame: button.frame)
                if button.identifier?.rawValue == "pinbar.assistant.send" {
                    let layerFrame = button.layer?.frame ?? .zero
                    XCTAssertEqual(alignmentRect.width, 30, accuracy: 1,
                                   "发送按钮应为 30×30，不得拉成长条")
                    XCTAssertEqual(alignmentRect.height, 30, accuracy: 1)
                    XCTAssertEqual(layerFrame.width, 30, accuracy: 1,
                                   "发送按钮可见背景宽度必须为 30pt")
                    XCTAssertEqual(layerFrame.height, 30, accuracy: 1,
                                   "发送按钮可见背景高度必须为 30pt，不能因 bezel 外扩成竖长块")
                }
                if button.image != nil && !button.image!.size.width.isZero {
                    XCTAssertLessThanOrEqual(alignmentRect.height, 34,
                                              "图标按钮高度异常：\(button.frame) alignment=\(alignmentRect)")
                }
            }
            let search = controller.searchField
            XCTAssertEqual(search.placeholderString, "搜索会话")
            XCTAssertEqual(search.placeholderAttributedString?.string, "搜索会话")
            let searchTitleRect = search.cell?.titleRect(forBounds: search.bounds) ?? .zero
            XCTAssertGreaterThanOrEqual(searchTitleRect.minX, 28.5,
                                         "助手会话 placeholder 不能与放大镜重叠：\(searchTitleRect)")
            XCTAssertEqual(searchTitleRect.midY, search.bounds.midY, accuracy: 2)
            search.layoutSubtreeIfNeeded()
            let placeholderInsets = try renderedGlyphInsets(in: search,
                                                             xRange: 55..<Int(search.bounds.width * 2),
                                                             minimumContrast: 0.16,
                                                             neutralTextOnly: true,
                                                             debugName: "assistant-search-analysis-\(index)")
            print("ASSISTANT_SEARCH_PLACEHOLDER \(index) \(search.frame) \(placeholderInsets)")
            XCTAssertGreaterThanOrEqual(placeholderInsets.top, 5,
                                         "会话搜索 placeholder 贴上沿：\(placeholderInsets)")
            XCTAssertGreaterThanOrEqual(placeholderInsets.bottom, 5,
                                         "会话搜索 placeholder 贴下沿：\(placeholderInsets)")
            XCTAssertLessThanOrEqual(abs(placeholderInsets.top - placeholderInsets.bottom), 3,
                                      "会话搜索 placeholder 上下失衡：\(placeholderInsets)")
            if index == 0 {
                assistantWindow.makeFirstResponder(search)
                search.stringValue = "设计"
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
                if let editor = assistantWindow.firstResponder as? NSTextView {
                    assistantContent.layoutSubtreeIfNeeded()
                    let editorFrame = editor.convert(editor.bounds, to: search)
                    print("ASSISTANT_EDITOR_STATE string=\(editor.string) frame=\(editor.frame) inSearch=\(editorFrame) visible=\(isEffectivelyVisible(editor))")
                    XCTAssertTrue(search.bounds.intersects(editorFrame))
                    captureOnscreenWindow(assistantWindow, name: "assistant-search-editing")
                    let textInsets = try renderedGlyphInsets(in: search,
                                                              xRange: 55..<Int(search.bounds.width * 2),
                                                              minimumContrast: 0.25,
                                                              neutralTextOnly: true,
                                                              debugName: "assistant-search-editing-analysis")
                    print("ASSISTANT_SEARCH_EDITOR \(editorFrame) insets=\(textInsets)")
                    XCTAssertGreaterThanOrEqual(textInsets.top, 4,
                                                 "会话搜索编辑态文字贴上沿：top=\(textInsets.top)")
                    XCTAssertGreaterThanOrEqual(textInsets.bottom, 4,
                                                 "会话搜索编辑态文字贴下沿：bottom=\(textInsets.bottom)")
                    XCTAssertLessThanOrEqual(abs(textInsets.top - textInsets.bottom), 3,
                                              "会话搜索编辑态文字上下失衡：\(textInsets)")
                } else {
                    XCTFail("会话搜索未获得 field editor")
                }
                assistantWindow.makeFirstResponder(nil)
                search.stringValue = ""
            }
            captureOnscreenWindow(assistantWindow, name: snapshotNames[index])
        }
        assistantWindow.orderOut(nil)
    }

    func testAssistantEmptyStateIsCenteredWithinChatColumn() throws {
        let controller = AIAssistantWindowController.shared
        controller.showWindow(nil)
        guard let content = controller.window?.contentView else {
            return XCTFail("助手窗口无内容视图")
        }
        content.layoutSubtreeIfNeeded()
        let chatColumn = try XCTUnwrap(controller.chatColumn as NSView?)
        let emptyContainer = try XCTUnwrap(controller.emptyStateContainer as NSView?)
        let emptyStack = try XCTUnwrap(controller.emptyStateStack as NSView?)
        // 全量测试中前一用例可能留下历史会话；自动选中会话时应显示消息，
        // 而不是欢迎页。这里显式构造“未选中会话”的前置状态。
        controller.currentConversationID = nil
        controller.tableView.deselectAll(nil)
        controller.renderTranscript(conversation: nil)
        controller.updateControls()
        XCTAssertTrue(emptyContainer.isDescendant(of: chatColumn))

        let columnFrame = chatColumn.convert(chatColumn.bounds, to: content)
        let emptyFrame = emptyContainer.convert(emptyContainer.bounds, to: content)
        XCTAssertEqual(emptyFrame.minX, columnFrame.minX, accuracy: 1)
        XCTAssertEqual(emptyFrame.maxX, columnFrame.maxX, accuracy: 1)
        XCTAssertFalse(emptyContainer.isHidden, "空会话时欢迎容器必须可见")
        XCTAssertFalse(emptyStack.isHidden, "欢迎内容堆栈必须可见")
        XCTAssertGreaterThan(emptyStack.bounds.width, 200)
        XCTAssertGreaterThan(emptyStack.bounds.height, 150)
        let stackFrame = emptyStack.convert(emptyStack.bounds, to: content)
        XCTAssertEqual(stackFrame.midX, emptyFrame.midX, accuracy: 1,
                       "欢迎内容必须相对聊天列居中，而不是相对包含侧栏的整页")
        controller.window?.orderOut(nil)
    }

    func testSpacesAndBackupCardsFillWideSettingsDocument() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PinBarSpacesWide-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = try SpaceRegistry(pinBarRootURL: root, fileManager: .default)
        let pane = SpacesSettingsPane(registry: registry)
        let scroll = try XCTUnwrap(pane.makeView() as? NSScrollView)
        let size = NSSize(width: 1440, height: 900)
        scroll.frame = NSRect(origin: .zero, size: size)
        scroll.layoutSubtreeIfNeeded()
        scroll.layout()
        guard let document = scroll.documentView else {
            return XCTFail("空间页缺少 documentView")
        }
        scroll.layoutSubtreeIfNeeded()
        XCTAssertEqual(document.frame.width, scroll.contentView.bounds.width - 36, accuracy: 1)
        let cards = document.descendants().filter {
            $0.identifier?.rawValue == "PreviewRow"
        }
        XCTAssertFalse(cards.isEmpty)
        for row in cards.prefix(8) {
            let rowWidth = row.convert(row.bounds, to: document).width
            XCTAssertEqual(rowWidth, document.bounds.width, accuracy: 1,
                           "宽屏设置行不应停留在 660pt：\(row.frame)")
        }
        layoutAndSnapshot(scroll, name: "spaces-backup-wide")
    }

    func testDeveloperInspectorSwitchPersistsAndNotifiesWebConfig() throws {
        let bundleID = Bundle.main.bundleIdentifier ?? "PinBar"
        let previous = UserDefaults.standard.persistentDomain(forName: bundleID)
        defer {
            if let previous {
                UserDefaults.standard.setPersistentDomain(previous, forName: bundleID)
            } else {
                UserDefaults.standard.removePersistentDomain(forName: bundleID)
            }
        }
        Preferences.set(false, for: .allowInspector)
        let controller = SettingsWindowController.shared
        controller.showSettings(pane: "features")
        XCTAssertTrue(controller.inspectorSwitch.isEnabled)
        XCTAssertEqual(controller.inspectorSwitch.state, .off)
        let expectation = XCTestExpectation(description: "web config changed")
        let observer = NotificationCenter.default.addObserver(forName: .pinbarWebConfigChanged,
                                                              object: nil, queue: .main) { _ in
            expectation.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        controller.inspectorSwitch.state = .on
        controller.switchChanged(controller.inspectorSwitch)
        XCTAssertTrue(Preferences.bool(.allowInspector))
        wait(for: [expectation], timeout: 1)
        controller.inspectorSwitch.state = .off
        controller.switchChanged(controller.inspectorSwitch)
        XCTAssertFalse(Preferences.bool(.allowInspector))
        controller.close()
    }

    func testInspectorPreferenceReachesRebuiltWebView() throws {
        let bundleID = Bundle.main.bundleIdentifier ?? "PinBar"
        let previous = UserDefaults.standard.persistentDomain(forName: bundleID)
        defer {
            if let previous {
                UserDefaults.standard.setPersistentDomain(previous, forName: bundleID)
            } else {
                UserDefaults.standard.removePersistentDomain(forName: bundleID)
            }
        }
        Preferences.set(true, for: .allowInspector)
        let browser = BrowserViewController()
        _ = browser.view
        XCTAssertTrue(browser.debugDeveloperExtrasEnabled())
        if #available(macOS 13.3, *) { XCTAssertEqual(browser.debugWebViewIsInspectable(), true) }
        Preferences.set(false, for: .allowInspector)
        NotificationCenter.default.post(name: .pinbarWebConfigChanged, object: nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
        XCTAssertFalse(browser.debugDeveloperExtrasEnabled())
        if #available(macOS 13.3, *) { XCTAssertEqual(browser.debugWebViewIsInspectable(), false) }
    }

    func testDeviceSwitchRebuildsWebViewDropsMobileTouchKeepsEnvironment() throws {
        let mobile = try XCTUnwrap(DevicePresets.all.first { $0.id == "mobile.iphone" })
        let desktop = try XCTUnwrap(DevicePresets.all.first { $0.id == "desktop.chrome" })
        let previousUA = Preferences.string(.customUserAgent)
        let previousPreset = Preferences.string(.devicePreset)
        defer {
            Preferences.set(previousUA, for: .customUserAgent)
            Preferences.set(previousPreset, for: .devicePreset)
        }

        Preferences.set(mobile.userAgent, for: .customUserAgent)
        Preferences.set(mobile.id, for: .devicePreset)
        let browser = BrowserViewController()
        _ = browser.view
        let initialWebView = try XCTUnwrap(browser.webView)
        XCTAssertTrue(initialWebView.configuration.userContentController.userScripts.contains {
            $0.source.contains("__pinbarDeviceEmulation")
        })
        XCTAssertTrue(initialWebView.configuration.userContentController.userScripts.contains {
            $0.source.contains("__pinbarMobileTouch")
        }, "移动档必须注入触摸桥")

        browser.applyDevice(desktop, resizesPanel: false)
        let deadline = Date().addingTimeInterval(2)
        while browser.webView === initialWebView && Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }

        let switchedWebView = try XCTUnwrap(browser.webView)
        XCTAssertNotEqual(ObjectIdentifier(initialWebView), ObjectIdentifier(switchedWebView),
                          "设备切换必须重建 WebView，才能移除旧 UA 下注入的脚本")
        // v0.17.16 对齐 MenubarX userAgentJs：环境层对所有 UA 注入，切桌面后保留
        // 唯一一条 __pinbarDeviceEmulation，但参数改为桌面实时视口（fixedWidth/Height=0）。
        let environmentScripts = switchedWebView.configuration.userContentController.userScripts.filter {
            $0.source.contains("__pinbarDeviceEmulation")
        }
        XCTAssertEqual(environmentScripts.count, 1, "桌面档应保留唯一一条环境层脚本")
        let environmentSource = try XCTUnwrap(environmentScripts.first?.source)
        XCTAssertTrue(environmentSource.contains("const fixedWidth = 0"))
        XCTAssertTrue(environmentSource.contains("const fixedHeight = 0"))
        XCTAssertTrue(environmentSource.contains("window.mxua ="))
        XCTAssertTrue(environmentSource.contains("pipState"))
        // 触摸桥是移动专属，切到桌面后必须随 WebView 重建移除
        XCTAssertFalse(switchedWebView.configuration.userContentController.userScripts.contains {
            $0.source.contains("__pinbarMobileTouch")
        }, "桌面档不应残留移动触摸桥")
        XCTAssertEqual(switchedWebView.customUserAgent, desktop.userAgent)
    }

    func testDesktopWindowsPresetInjectsPlatformOverrideAndSwitchDropsIt() throws {
        let windows = try XCTUnwrap(DevicePresets.all.first { $0.id == "desktop.windows" })
        let macChrome = try XCTUnwrap(DevicePresets.all.first { $0.id == "desktop.chrome" })
        let previousUA = Preferences.string(.customUserAgent)
        let previousPreset = Preferences.string(.devicePreset)
        defer {
            Preferences.set(previousUA, for: .customUserAgent)
            Preferences.set(previousPreset, for: .devicePreset)
        }

        // Chrome·Windows 档：UA 是 Windows，必须注入 platform 对齐脚本
        Preferences.set(windows.userAgent, for: .customUserAgent)
        Preferences.set(windows.id, for: .devicePreset)
        let browser = BrowserViewController()
        _ = browser.view
        let windowsWebView = try XCTUnwrap(browser.webView)
        let platformScripts = windowsWebView.configuration.userContentController.userScripts.filter {
            $0.source.contains("__pinbarDesktopPlatform")
        }
        XCTAssertEqual(platformScripts.count, 1, "Windows 档应恰好注入一条平台对齐脚本")
        XCTAssertTrue(platformScripts.first?.source.contains("Win32") ?? false,
                      "platform 覆盖值应为 Win32")
        // 必须主帧与子帧都注入：CF Turnstile 跑在跨源 iframe 中
        XCTAssertFalse(platformScripts.first?.isForMainFrameOnly ?? true)

        // 切到 Chrome·macOS 档：UA 与真实平台一致，脚本必须被清掉
        browser.applyDevice(macChrome, resizesPanel: false)
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            let current = try XCTUnwrap(browser.webView)
            if current !== windowsWebView { break }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        let macWebView = try XCTUnwrap(browser.webView)
        XCTAssertFalse(macWebView.configuration.userContentController.userScripts.contains {
            $0.source.contains("__pinbarDesktopPlatform")
        }, "Mac 档 UA 与真实平台一致，不应残留平台改写脚本")
    }

    func testPlatformOverrideMatchesUAFamily() {
        let windows = try? XCTUnwrap(DevicePresets.all.first { $0.id == "desktop.windows" })
        let linux = DevicePresets.all.first { $0.id == "desktop.linux" }
        let macChrome = DevicePresets.all.first { $0.id == "desktop.chrome" }
        let iphone = DevicePresets.all.first { $0.id == "mobile.iphone" }

        XCTAssertEqual(DevicePresets.platformOverride(forUserAgent: windows?.userAgent), "Win32")
        XCTAssertEqual(DevicePresets.platformOverride(forUserAgent: linux?.userAgent), "Linux x86_64")
        XCTAssertNil(DevicePresets.platformOverride(forUserAgent: macChrome?.userAgent),
                     "Mac UA 与真实 MacIntel 一致，不需要改写")
        XCTAssertNil(DevicePresets.platformOverride(forUserAgent: iphone?.userAgent),
                     "移动档由 deviceEmulation 负责，这里不改写")
        XCTAssertNil(DevicePresets.platformOverride(forUserAgent: nil))
        XCTAssertNil(DevicePresets.platformOverride(forUserAgent: ""))
    }

    func testBrowserChatOverlayCoversEntireHost() throws {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 1100, height: 720))
        let hostWidth = host.widthAnchor.constraint(equalToConstant: 1100)
        let hostHeight = host.heightAnchor.constraint(equalToConstant: 720)
        hostWidth.isActive = true
        hostHeight.isActive = true
        let controller = BrowserChatOverlayController()
        controller.install(in: host)
        controller.debugOpenOverlay()
        host.layoutSubtreeIfNeeded()
        let overlay = controller.debugOverlay
        XCTAssertFalse(overlay.isHidden)
        XCTAssertEqual(overlay.frame.minX, host.bounds.minX, accuracy: 0.5)
        XCTAssertEqual(overlay.frame.minY, host.bounds.minY, accuracy: 0.5)
        XCTAssertEqual(overlay.frame.width, host.bounds.width, accuracy: 0.5)
        XCTAssertEqual(overlay.frame.height, host.bounds.height, accuracy: 0.5)
        XCTAssertEqual(overlay.layer?.cornerRadius ?? 0, 0)

        hostWidth.constant = 320
        hostHeight.constant = 540
        host.setFrameSize(NSSize(width: 320, height: 540))
        host.layout()
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(overlay.frame.minX, host.bounds.minX, accuracy: 0.5)
        XCTAssertEqual(overlay.frame.minY, host.bounds.minY, accuracy: 0.5)
        XCTAssertEqual(overlay.frame.width, host.bounds.width, accuracy: 0.5)
        XCTAssertEqual(overlay.frame.height, host.bounds.height, accuracy: 0.5)

        hostWidth.constant = 1440
        hostHeight.constant = 900
        host.setFrameSize(NSSize(width: 1440, height: 900))
        host.layout()
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(overlay.frame.minX, host.bounds.minX, accuracy: 0.5)
        XCTAssertEqual(overlay.frame.minY, host.bounds.minY, accuracy: 0.5)
        XCTAssertEqual(overlay.frame.width, host.bounds.width, accuracy: 0.5)
        XCTAssertEqual(overlay.frame.height, host.bounds.height, accuracy: 0.5)
    }

    private func layoutOverlayAtDesignSize(_ overlay: BrowserChatOverlayView, name: String) {
        let size = NSSize(width: 1100, height: 720)
        container.setFrameSize(size)
        window.setContentSize(size)
        container.addSubview(overlay)
        overlay.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: container.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        container.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
        container.layoutSubtreeIfNeeded()
        XCTAssertFalse(overlay.hasAmbiguousLayout, "\(name) 存在歧义布局")
        if let rep = overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds) {
            overlay.cacheDisplay(in: overlay.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: "/tmp/pinbar-snapshots/\(name).png"))
            }
        }
    }

    func testBrowserChatOverlayRenders() {
        let overlay = BrowserChatOverlayView()
        overlay.updateState(hasProvider: true, streaming: false)
        overlay.updatePageContext(title: "PinBar 设计评审", host: "127.0.0.1")
        overlay.renderTranscript(conversation: Self.sampleConversation)
        layoutOverlayAtDesignSize(overlay, name: "browser-chat-overlay")
        XCTAssertFalse(overlay.hasAmbiguousLayout, "AI 覆盖层存在歧义布局")
        XCTAssertTrue(overlay.closeButton.isEnabled, "关闭按钮应可用")
        teardown(overlay)
    }

    func testBrowserChatOverlayEmptyState() {
        let overlay = BrowserChatOverlayView()
        overlay.updateState(hasProvider: false, streaming: false)
        layoutOverlayAtDesignSize(overlay, name: "browser-chat-overlay-empty")
        XCTAssertTrue(overlay.inputCard.isHidden, "无服务时输入卡应隐藏")
        XCTAssertTrue(overlay.showsUnavailableState)
        XCTAssertFalse(overlay.showsEmptySuggestions)
        teardown(overlay)
    }

    func testBrowserChatOverlaySuggestionsErrorAndDraftPreservation() {
        let overlay = BrowserChatOverlayView()
        overlay.updateState(hasProvider: true, streaming: false)
        overlay.updatePageContext(title: "设计评审", host: "127.0.0.1")
        overlay.renderTranscript(conversation: nil)
        layoutOverlayAtDesignSize(overlay, name: "browser-chat-overlay-suggestions")
        XCTAssertTrue(overlay.showsEmptySuggestions)
        XCTAssertEqual(overlay.suggestionTitles, ["总结当前页面", "提取待办与关键结论", "解释页面中的技术内容"])
        let suggestionHeights = overlay.debugSuggestionFrames().map(\.height)
        XCTAssertEqual(suggestionHeights.count, 3)
        for height in suggestionHeights { XCTAssertEqual(height, 33, accuracy: 0.5) }
        XCTAssertEqual(overlay.pageContextText, "正在引用当前页面：设计评审")
        var suggestionTriggered = false
        overlay.onSuggestion = { _ in suggestionTriggered = true }
        overlay.debugClickSuggestion(at: 0)
        XCTAssertTrue(suggestionTriggered)
        XCTAssertTrue(overlay.inputText.contains("总结当前页面"))

        overlay.inputText = "保留这段尚未发送完成的输入"
        overlay.showConnectionError("请求超时")
        overlay.updateState(hasProvider: true, streaming: false)
        overlay.renderTranscript(conversation: Self.sampleConversation)
        layoutOverlayAtDesignSize(overlay, name: "browser-chat-overlay-error")
        XCTAssertTrue(overlay.showsConnectionError)
        XCTAssertEqual(overlay.visibleErrorMessage, "请求超时")
        XCTAssertEqual(overlay.inputText, "保留这段尚未发送完成的输入")
        XCTAssertFalse(overlay.showsEmptySuggestions)
        overlay.clearConnectionError()
        XCTAssertFalse(overlay.showsConnectionError)
        teardown(overlay)
    }

    func testAssistantParagraphAndListSpacingMatchesDesign() throws {
        var conversation = Conversation(title: "排版")
        conversation.messages = [
            AIMessage(role: .user, content: "请给出设计建议"),
            AIMessage(role: .assistant, content: "第一段说明。\n\n第二段说明。\n\n- 第一项\n- 第二项")
        ]
        let stream = ChatMessageStreamView(visualStyle: .assistant)
        stream.render(conversation: conversation)
        layoutAndSnapshot(stream, name: "assistant-message-paragraphs")
        let rows = stream.bubbleRowsForTesting
        XCTAssertEqual(rows.count, 2)
        let attributed = try XCTUnwrap(rows[1].textLabel.attributedStringValue)
        let text = attributed.string as NSString
        var location = 0
        var checkedLines = 0
        while location < text.length {
            let range = text.lineRange(for: NSRange(location: location, length: 0))
            let line = text.substring(with: range).trimmingCharacters(in: .newlines)
            if !line.isEmpty {
                let style = try XCTUnwrap(attributed.attribute(.paragraphStyle, at: range.location,
                                                               effectiveRange: nil) as? NSParagraphStyle)
                let isList = line.hasPrefix("-")
                XCTAssertEqual(style.minimumLineHeight, 21)
                XCTAssertEqual(style.maximumLineHeight, 21)
                XCTAssertEqual(style.paragraphSpacing, isList ? 3 : 8)
                checkedLines += 1
            }
            location = NSMaxRange(range)
        }
        XCTAssertEqual(checkedLines, 4)
        XCTAssertEqual(rows[1].textLabel.font?.pointSize ?? 0, 12.5, accuracy: 0.01)
        teardown(stream)
    }

    func testOverlayControllerFailurePreservesDraftWithoutDuplicatingMessage() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PinBarOverlayFailure-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConversationStore(directoryURL: directory)
        let controller = BrowserChatOverlayController(conversationStore: store)
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 600))
        controller.install(in: host)
        controller.debugOpenOverlay()
        let requestID = UUID()
        var conversation = try store.create(title: "失败请求")
        conversation.messages = [AIMessage(role: .user, content: "保留草稿")]
        conversation = try store.save(conversation)
        controller.debugSetConversationID(conversation.id)
        controller.debugSetLastFailedInput("保留草稿")
        controller.debugHandleEvent(.started(requestID: requestID, conversation: conversation))
        controller.debugOverlay.inputText = ""
        controller.debugHandleEvent(.failed(requestID: requestID,
                                            conversationID: conversation.id,
                                            error: .timedOut,
                                            conversation: conversation))
        XCTAssertTrue(controller.debugOverlay.showsConnectionError)
        XCTAssertTrue(controller.debugCanRetryLastMessage)
        XCTAssertEqual(controller.debugOverlay.inputText, "保留草稿")
        XCTAssertEqual(controller.debugOverlay.visibleErrorMessage, AIError.timedOut.localizedDescription)
        XCTAssertEqual(try store.load(id: conversation.id)?.messages.count, 1)
    }

    func testChatMessageStreamUsesDistinctAssistantAndOverlayInsets() {
        let assistant = ChatMessageStreamView(visualStyle: .assistant)
        let overlay = ChatMessageStreamView(visualStyle: .overlay)
        XCTAssertEqual(assistant.contentInsets.top, 22)
        XCTAssertEqual(assistant.contentInsets.left, 28)
        XCTAssertEqual(assistant.contentInsets.bottom, 10)
        XCTAssertEqual(assistant.contentInsets.right, 28)
        XCTAssertEqual(overlay.contentInsets.top, 15)
        XCTAssertEqual(overlay.contentInsets.left, 14)
        XCTAssertEqual(overlay.contentInsets.bottom, 8)
        XCTAssertEqual(overlay.contentInsets.right, 14)
        XCTAssertEqual(assistant.messageSpacing, 22)
        XCTAssertEqual(overlay.messageSpacing, 16)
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

        var skillAnchor: NSButton?
        var modelAnchor: NSButton?
        card.onSkillPickerRequested = { skillAnchor = $0 }
        card.onModelPickerRequested = { modelAnchor = $0 }
        card.skillButton.performClick(nil)
        card.modelButton.performClick(nil)
        XCTAssertTrue(skillAnchor === card.skillButton)
        XCTAssertTrue(modelAnchor === card.modelButton)

        card.updateSkill(title: "网页总结")
        card.updateModel(title: "test-model")
        XCTAssertEqual(card.skillButton.title, "网页总结")
        XCTAssertEqual(card.modelButton.title, "test-model")
    }

    func testAIInputPickerHeightIsBounded() {
        XCTAssertEqual(AIInputPickerMetrics.height(itemCount: 0, availableScreenHeight: 900), 48)
        XCTAssertEqual(AIInputPickerMetrics.height(itemCount: 1, availableScreenHeight: 900), 48)
        XCTAssertEqual(AIInputPickerMetrics.height(itemCount: 2, availableScreenHeight: 900), 96)
        XCTAssertEqual(AIInputPickerMetrics.height(itemCount: 10, availableScreenHeight: 900), 380)
        XCTAssertEqual(AIInputPickerMetrics.height(itemCount: 56, availableScreenHeight: 900), 380)
        XCTAssertEqual(AIInputPickerMetrics.height(itemCount: 56, availableScreenHeight: 200), 120)
        XCTAssertEqual(AIInputPickerMetrics.height(itemCount: 1, availableScreenHeight: 100), 48)
    }

    func testAIInputPickerAlwaysPicksUpwardEdge() {
        XCTAssertEqual(AIInputPickerMetrics.upwardEdge, .minY)
    }

    func testAIInputPickerWindowGeometry() throws {
        window.setContentSize(NSSize(width: 780, height: 140))
        let card = BrowserChatInputCard()
        container.addSubview(card)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            card.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
            card.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: 12),
            card.heightAnchor.constraint(equalToConstant: 89)
        ])
        window.makeKeyAndOrderFront(nil)
        window.layoutIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        let anchor = card.modelButton

        for spaceAbove in [CGFloat(40), 60, 80, 100, 160, 400] {
            window.layoutIfNeeded()
            let oldAnchorRect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            window.setFrameOrigin(NSPoint(x: window.frame.origin.x,
                                          y: window.frame.origin.y + oldAnchorRect.maxY - spaceAbove - oldAnchorRect.maxY))
            window.layoutIfNeeded()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.03))
            let items = [AIInputPickerItem(identifier: "one", title: "ark-code-latest", detail: "ark-code")]
            AIInputPickerPresenter.shared.present(items: items,
                                                   selectedIdentifier: "one",
                                                   anchor: anchor,
                                                   accessibilityLabel: "Model") { _ in }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))

            let anchorScreen = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            let popoverWindow = try XCTUnwrap(NSApp.windows.first { $0.className.contains("Popover") && $0.isVisible })
            // popoverWindow.minY 应 ≥ anchorScreen.maxY - 2（允许箭头贴锚点）
            XCTAssertGreaterThanOrEqual(popoverWindow.frame.minY,
                                        anchorScreen.maxY - 2,
                                        "spaceAbove=\(spaceAbove) 时模型弹窗必须向上弹出")
            popoverWindow.close()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
        }
    }

    func testBrowserChatPickerButtonsFitNarrowCard() {
        for width in [CGFloat(320), CGFloat(540)] {
            let card = BrowserChatInputCard()
            let widthConstraint = card.widthAnchor.constraint(equalToConstant: width)
            let heightConstraint = card.heightAnchor.constraint(equalToConstant: 89)
            NSLayoutConstraint.activate([widthConstraint, heightConstraint])
            card.layoutSubtreeIfNeeded()

            XCTAssertFalse(card.hasAmbiguousLayout, "宽度 \(width) 的悬浮输入卡存在歧义布局")
            XCTAssertGreaterThan(card.skillButton.bounds.width, 0)
            XCTAssertGreaterThan(card.modelButton.bounds.width, 0)
            let modelFrame = card.convert(card.modelButton.bounds, from: card.modelButton)
            XCTAssertLessThanOrEqual(modelFrame.maxX, card.bounds.width)
        }
    }

    func testToolWindowsHaveVisibleEscapeActions() {
        let cases: [(NSViewController, String)] = [
            (RecipeSettingsViewController(), "ai.recipe.close"),
            (KnowledgeSettingsViewController(), "ai.knowledge.close"),
            (ModelRoutingViewController(profiles: []), "ai.routing.cancel")
        ]
        for (controller, identifier) in cases {
            _ = controller.view
            let button = controller.view.descendants().compactMap { $0 as? NSButton }.first {
                $0.accessibilityIdentifier() == identifier
            }
            XCTAssertNotNil(button, "\(identifier) 缺少可见关闭/取消按钮")
            XCTAssertEqual(button?.keyEquivalent, "\u{1b}", "\(identifier) 未接通 Escape")
        }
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
