import Cocoa

// MARK: - 首页背景画廊卡片（面板内兄弟覆盖层，规避嵌套 NSPopover 风险）

/// 覆盖在首页网格之上的背景设置卡片：系统/纯色/六张代码生成壁纸/自定义上传，
/// 外加 Opacity、Blur 两个横向滑杆。所有改动实时写偏好并 post 背景通知，
/// 与设置窗外观页双向同步。
final class HomeBackgroundCard: NSView {

    private let card = NSVisualEffectView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let closeButton = NSButton()
    private let thumbnailRow = NSStackView()
    private let scrollView = NSScrollView()
    private let opacitySlider = NSSlider()
    private let blurSlider = NSSlider()
    private let opacityValue = NSTextField(labelWithString: "")
    private let blurValue = NSTextField(labelWithString: "")
    private weak var previousFirstResponder: NSResponder?
    private var thumbnailButtons: [NSButton] = []

    /// 在宿主视图内呈现卡片；宿主负责关闭时移除本视图
    static func present(in host: NSView) -> HomeBackgroundCard {
        let overlay = HomeBackgroundCard()
        overlay.translatesAutoresizingMaskIntoConstraints = false
        overlay.previousFirstResponder = host.window?.firstResponder
        host.addSubview(overlay, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: host.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ])
        return overlay
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        buildCard()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    // MARK: 视图构建

    private func buildCard() {
        wantsLayer = true
        card.material = Glass.popover
        card.blendingMode = .withinWindow
        card.state = .active
        card.wantsLayer = true
        card.layer?.cornerRadius = Radius.card
        card.layer?.cornerCurve = .continuous
        card.layer?.borderWidth = 1
        card.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.3).cgColor
        card.layer?.shadowColor = NSColor.black.cgColor
        card.layer?.shadowOpacity = 0.22
        card.layer?.shadowRadius = 16
        card.layer?.shadowOffset = NSSize(width: 0, height: -4)
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)

        titleLabel.stringValue = LT("Home", "home.bgcard.title")
        titleLabel.font = Typography.headline()
        titleLabel.textColor = .labelColor

        closeButton.image = NSImage(systemSymbolName: "xmark",
                                    accessibilityDescription: LT("Home", "home.bgcard.close"))?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.isBordered = false
        closeButton.bezelStyle = .inline
        closeButton.target = self
        closeButton.action = #selector(close)
        closeButton.setAccessibilityLabel(LT("Home", "home.bgcard.close"))

        buildThumbnailRow()
        let opacityRow = buildSliderRow(
            title: LT("Home", "home.bgcard.opacity"), slider: opacitySlider,
            valueLabel: opacityValue, min: 30, max: 100,
            initial: Int(Preferences.homeBackgroundOpacity * 100),
            action: #selector(opacityChanged))
        let blurRow = buildSliderRow(
            title: LT("Home", "home.bgcard.blur"), slider: blurSlider,
            valueLabel: blurValue, min: 0,
            max: Perf.tier == .standard ? 20 : 30,
            initial: Int(Preferences.homeBackgroundBlur),
            action: #selector(blurChanged))
        updateSliderValueLabels()

        let column = NSStackView(views: [titleLabel, scrollView, opacityRow, blurRow])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Spacing.m
        column.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(column)
        card.addSubview(closeButton)
        closeButton.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.l),
            card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.l),
            card.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.l),

            column.topAnchor.constraint(equalTo: card.topAnchor, constant: Spacing.l),
            column.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Spacing.l),
            column.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -Spacing.l),
            column.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -Spacing.l),
            closeButton.topAnchor.constraint(equalTo: card.topAnchor, constant: Spacing.s + 2),
            closeButton.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -Spacing.m),

            scrollView.heightAnchor.constraint(equalToConstant: 52),
            scrollView.widthAnchor.constraint(equalTo: column.widthAnchor),
            opacityRow.widthAnchor.constraint(equalTo: column.widthAnchor),
            blurRow.widthAnchor.constraint(equalTo: column.widthAnchor)
        ])
    }

    private func buildThumbnailRow() {
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        thumbnailRow.orientation = .horizontal
        thumbnailRow.spacing = Spacing.s
        thumbnailRow.edgeInsets = NSEdgeInsets(top: 2, left: 2, bottom: 2, right: 2)
        thumbnailRow.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = thumbnailRow

        addThumbnail(id: "system", title: LT("Home", "home.bgcard.system"), image: nil)
        addThumbnail(id: "color", title: LT("Home", "home.bgcard.color"),
                     image: colorSwatch())
        for wallpaper in HomeWallpaper.allCases {
            addThumbnail(id: wallpaper.rawValue, title: wallpaper.rawValue,
                         image: wallpaper.render(size: NSSize(width: 112, height: 80)))
        }
        addThumbnail(id: "upload", title: LT("Home", "home.bgcard.upload"), image: uploadGlyph())
    }

    private func addThumbnail(id: String, title: String, image: NSImage?) {
        let button = NSButton()
        button.isBordered = false
        button.image = image
        button.imageScaling = .scaleAxesIndependently
        button.translatesAutoresizingMaskIntoConstraints = false
        button.target = self
        button.action = #selector(thumbnailClicked(_:))
        button.identifier = NSUserInterfaceItemIdentifier(id)
        button.setAccessibilityLabel(title)
        button.wantsLayer = true
        button.layer?.cornerRadius = Radius.sheet
        button.layer?.cornerCurve = .continuous
        button.layer?.masksToBounds = true
        button.layer?.borderWidth = 2
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 64),
            button.heightAnchor.constraint(equalToConstant: 44)
        ])
        thumbnailRow.addArrangedSubview(button)
        thumbnailButtons.append(button)
        refreshThumbnailSelection()
    }

    private func colorSwatch() -> NSImage? {
        guard let color = HomeGridView.color(hex: Preferences.homeBackgroundColorHex) else { return nil }
        let size = NSSize(width: 112, height: 80)
        return NSImage(size: size, flipped: false) { rect in
            color.setFill()
            rect.fill()
            return true
        }
    }

    private func uploadGlyph() -> NSImage {
        NSImage(size: NSSize(width: 112, height: 80), flipped: false) { rect in
            NSColor.windowBackgroundColor.setFill()
            rect.fill()
            let config = NSImage.SymbolConfiguration(pointSize: 16, weight: .regular)
            let plus = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?
                .withSymbolConfiguration(config)
            plus?.draw(in: NSRect(x: rect.midX - 14, y: rect.midY - 14, width: 28, height: 28))
            return true
        }
    }

    private func buildSliderRow(title: String, slider: NSSlider, valueLabel: NSTextField,
                                min: Double, max: Double, initial: Int,
                                action: Selector) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = Typography.caption()
        label.textColor = .secondaryLabelColor
        label.setContentHuggingPriority(.required, for: .horizontal)

        slider.minValue = min
        slider.maxValue = max
        slider.integerValue = initial
        slider.target = self
        slider.action = action
        slider.controlSize = .small

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        valueLabel.textColor = .secondaryLabelColor
        valueLabel.alignment = .right
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)

        let row = NSStackView(views: [label, slider, valueLabel])
        row.orientation = .horizontal
        row.spacing = Spacing.s
        row.alignment = .centerY
        return row
    }

    // MARK: 选中态与交互

    private func refreshThumbnailSelection() {
        let selectedID: String
        switch Preferences.homeBackgroundMode {
        case "color": selectedID = "color"
        case "image": selectedID = "upload"
        case "wallpaper": selectedID = Preferences.homeWallpaperID ?? "system"
        default: selectedID = "system"
        }
        for button in thumbnailButtons {
            let isSelected = button.identifier?.rawValue == selectedID
            button.layer?.borderWidth = isSelected ? 2 : 0
            button.layer?.borderColor = isSelected ? NSColor.controlAccentColor.cgColor : NSColor.clear.cgColor
        }
    }

    @objc private func thumbnailClicked(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        switch id {
        case "system":
            Preferences.homeBackgroundMode = "system"
        case "color":
            Preferences.homeBackgroundMode = "color"
        case "upload":
            guard let path = HomeBackgroundStore.chooseAndImportImage() else { return }
            Preferences.homeBackgroundImagePath = path
            Preferences.homeBackgroundMode = "image"
        default:
            Preferences.homeWallpaperID = id
            Preferences.homeBackgroundMode = "wallpaper"
        }
        refreshThumbnailSelection()
        postBackgroundChanged()
    }

    @objc private func opacityChanged() {
        Preferences.homeBackgroundOpacity = opacitySlider.doubleValue / 100
        updateSliderValueLabels()
        postBackgroundChanged()
    }

    @objc private func blurChanged() {
        Preferences.homeBackgroundBlur = blurSlider.doubleValue
        updateSliderValueLabels()
        postBackgroundChanged()
    }

    private func updateSliderValueLabels() {
        opacityValue.stringValue = "\(Int(Preferences.homeBackgroundOpacity * 100))%"
        blurValue.stringValue = "\(Int(Preferences.homeBackgroundBlur))"
    }

    private func postBackgroundChanged() {
        NotificationCenter.default.post(name: .pinbarHomeBackgroundChanged, object: nil)
    }

    // MARK: 关闭与事件

    @objc private func close() {
        let responder = previousFirstResponder
        removeFromSuperview()
        window?.makeFirstResponder(responder)
    }

    /// 点卡片外任意位置关闭（覆盖层本身拦截全部鼠标事件）
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if !card.frame.contains(point) { close() }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {   // Esc
            close()
        } else {
            super.keyDown(with: event)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            self?.window?.makeFirstResponder(self)
        }
    }
}
