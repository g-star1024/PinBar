import Cocoa
import ObjectiveC

/// settings-center-redesign.html 中通用、外观、隐私与功能四页的原生重建。
/// 旧 SettingsPanes.swift 保持不动；本文件只组装已有 Outlet / Action，
/// 并为选项顺序不同的背景与周期清理下拉提供单向映射。

enum PreviewCopy {
    static func t(_ key: String, _ zh: String, _ en: String) -> String {
        let language = Locale.preferredLanguages.first ?? "en"
        let fallback = language.hasPrefix("zh") ? zh : en
        return NSLocalizedString(
            "pinbar.preview.\(key)",
            bundle: .main,
            value: fallback,
            comment: ""
        )
    }

    static func clean(_ value: String) -> String {
        var result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.hasSuffix(":") || result.hasSuffix("：") {
            result.removeLast()
        }
        return result
    }
}

private final class PreviewControlBox: DynamicColorView {
    init(content: NSView, trailingInset: CGFloat) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        identifier = NSUserInterfaceItemIdentifier("PreviewControlBox")
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        dynamicBackgroundColor = PBPreviewAppearance.surfaceSubtle
        dynamicBorderColor = PBPreviewAppearance.lineStrong

        // 旧 wireSwitches() 可能已经给同一个 Outlet 加过宽度约束。
        // 嵌入容器后由容器决定尺寸，避免 150/190/220pt 等旧约束互相冲突。
        content.constraints
            .filter { constraint in
                constraint.firstItem === content &&
                    constraint.secondItem == nil &&
                    (constraint.firstAttribute == .width || constraint.firstAttribute == .height)
            }
            .forEach { $0.isActive = false }

        content.translatesAutoresizingMaskIntoConstraints = false
        // 旧 ClosureControl 可能自带固定 intrinsic height；关闭 autoresizing 后
        // 不再与离屏缓存的零尺寸隐式宽高约束冲突。
        content.setContentHuggingPriority(.defaultLow, for: .vertical)
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -trailingInset),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class PreviewRowView: NSView {
    override func layout() {
        super.layout()
        guard let main = subviews.compactMap({ $0 as? NSStackView }).first else { return }
        let width = max(80, main.bounds.width)
        for case let label as NSTextField in main.arrangedSubviews where label.cell?.wraps == true {
            if label.preferredMaxLayoutWidth != width {
                label.preferredMaxLayoutWidth = width
                label.invalidateIntrinsicContentSize()
            }
        }
    }
}

enum PreviewForm {
    static let contentWidth: CGFloat = 698

    static func fixedSize(_ view: NSView, width: CGFloat? = nil, height: CGFloat? = nil) {
        view.translatesAutoresizingMaskIntoConstraints = false
        if let width {
            let existing = view.constraints.filter {
                $0.firstItem === view && $0.secondItem == nil && $0.firstAttribute == .width
            }
            existing.forEach { $0.isActive = false }
            view.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
        if let height {
            let existing = view.constraints.filter {
                $0.firstItem === view && $0.secondItem == nil && $0.firstAttribute == .height
            }
            existing.forEach { $0.isActive = false }
            view.heightAnchor.constraint(equalToConstant: height).isActive = true
        }
    }

    static func selectBox(for popup: NSPopUpButton, width: CGFloat) -> NSView {
        if let box = popup.superview as? PreviewControlBox {
            fixedSize(box, width: width, height: 28)
            return box
        }
        popup.isBordered = false
        popup.controlSize = .small
        popup.font = .systemFont(ofSize: 11)
        let box = PreviewControlBox(content: popup, trailingInset: 3)
        fixedSize(box, width: width, height: 28)
        return box
    }

    static func inputBox(for field: NSTextField, width: CGFloat) -> NSView {
        if let box = field.superview as? PreviewControlBox {
            fixedSize(box, width: width, height: 28)
            return box
        }
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 11)
        PBTextFieldCellGeometry.install(on: field)
        let box = PreviewControlBox(content: field, trailingInset: 9)
        fixedSize(box, width: width, height: 28)
        return box
    }

    static func button(_ title: String, target: AnyObject?, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.applySubtleStyle()
        button.font = .systemFont(ofSize: 11.5, weight: .semibold)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    static func horizontal(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        // 行尾控件组必须保持内容宽度；.fill 在 Stack 被拉宽时会把第一个
        // 按钮/输入框扩成数百点。弹簧吸收额外宽度，使整组始终贴右。
        stack.distribution = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setContentHuggingPriority(.required, for: .horizontal)
        stack.setContentCompressionResistancePriority(.required, for: .horizontal)
        for view in views {
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.insertArrangedSubview(spacer, at: 0)
        return stack
    }

    static func row(title: String, hint: String? = nil, control: NSView? = nil) -> NSView {
        let row = PreviewRowView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.identifier = NSUserInterfaceItemIdentifier("PreviewRow")
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 53).isActive = true
        let preferredHeight = row.heightAnchor.constraint(equalToConstant: 53)
        preferredHeight.priority = .init(750)
        preferredHeight.isActive = true
        row.setContentHuggingPriority(.required, for: .vertical)
        row.setContentCompressionResistancePriority(.required, for: .vertical)

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        let main = NSStackView(views: [titleLabel])
        main.orientation = .vertical
        main.alignment = .leading
        main.distribution = .fill
        main.spacing = 3
        main.translatesAutoresizingMaskIntoConstraints = false
        main.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        main.setContentCompressionResistancePriority(.required, for: .vertical)
        if let hint, !hint.isEmpty {
            let detail = NSTextField(wrappingLabelWithString: hint)
            detail.font = .systemFont(ofSize: 10.5)
            detail.textColor = .secondaryLabelColor
            detail.preferredMaxLayoutWidth = 430
            detail.lineBreakMode = .byWordWrapping
            detail.maximumNumberOfLines = 0
            detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            detail.setContentCompressionResistancePriority(.required, for: .vertical)
            main.addArrangedSubview(detail)
            let detailWidth = detail.widthAnchor.constraint(equalTo: main.widthAnchor)
            detailWidth.priority = .init(999)
            detailWidth.isActive = true
        }
        row.addSubview(main)

        NSLayoutConstraint.activate([
            main.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 15),
            main.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 10),
            main.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -10),
            main.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])

        if let control {
            let control = preparedControl(control)
            control.translatesAutoresizingMaskIntoConstraints = false
            control.setContentHuggingPriority(.required, for: .horizontal)
            control.setContentCompressionResistancePriority(.required, for: .horizontal)
            row.addSubview(control)
            let trailing = main.trailingAnchor.constraint(
                equalTo: control.leadingAnchor,
                constant: -18
            )
            trailing.priority = .defaultHigh
            NSLayoutConstraint.activate([
                trailing,
                main.trailingAnchor.constraint(lessThanOrEqualTo: control.leadingAnchor, constant: -18),
                control.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -15),
                control.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 10),
                control.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -10),
                control.centerYAnchor.constraint(equalTo: row.centerYAnchor)
            ])
        } else {
            main.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -15).isActive = true
        }
        return row
    }

    static func card(rows: [NSView]) -> NSView {
        let card = DynamicColorView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.layer?.cornerRadius = 10
        card.layer?.cornerCurve = .continuous
        card.layer?.borderWidth = 1
        card.layer?.masksToBounds = true
        card.layer?.shadowOpacity = 0
        dynamicCardColors(card)
        card.setContentHuggingPriority(.required, for: .vertical)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .gravityAreas
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setContentHuggingPriority(.required, for: .vertical)
        card.setContentHuggingPriority(.required, for: .vertical)
        card.setContentCompressionResistancePriority(.required, for: .vertical)
        card.addSubview(stack)

        for (index, row) in rows.enumerated() {
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            row.setContentHuggingPriority(.required, for: .vertical)
            if index < rows.count - 1 {
                let line = DynamicColorView()
                line.translatesAutoresizingMaskIntoConstraints = false
                line.dynamicBackgroundColor = PBPreviewAppearance.line
                line.heightAnchor.constraint(equalToConstant: 1).isActive = true
                stack.addArrangedSubview(line)
                line.leadingAnchor.constraint(equalTo: stack.leadingAnchor).isActive = true
                line.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
            }
        }

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor)
        ])
        return card
    }

    private static func dynamicCardColors(_ card: DynamicColorView) {
        card.dynamicBackgroundColor = PBPreviewAppearance.surface
        card.dynamicBorderColor = PBPreviewAppearance.line
    }

    static func section(_ title: String, rows: [NSView]) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.setContentHuggingPriority(.required, for: .vertical)

        let group = card(rows: rows)
        let stack = NSStackView(views: [label, group])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 7
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setContentHuggingPriority(.required, for: .vertical)
        group.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return stack
    }

    /// 预览首屏只展示主要设置；旧版真实高级选项保留在默认折叠的披露区中。
    static func advancedSection(_ title: String, rows: [NSView]) -> NSStackView {
        let group = card(rows: rows)
        let header = PreviewDisclosureButton(title: title)
        header.setAccessibilityIdentifier("pinbar.settings.advanced.toggle")
        let stack = NSStackView(views: [header, group])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 7
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setContentHuggingPriority(.required, for: .vertical)
        group.identifier = NSUserInterfaceItemIdentifier("PreviewAdvancedGroup")
        group.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        header.alignment = .left
        header.onToggle = { [weak group, weak header, weak stack] expanded in
            group?.isHidden = !expanded
            header?.setExpanded(expanded)
            stack?.invalidateIntrinsicContentSize()
            stack?.window?.layoutIfNeeded()
        }
        group.isHidden = true
        return stack
    }

    static func previewSwitch(_ control: NSSwitch) {
        control.translatesAutoresizingMaskIntoConstraints = false
        control.controlSize = .small
        // AppKit 的 .small NSSwitch 最小布局尺寸为 38×23。保留真实开关及其
        // target/action，在固定容器内按预览的 34×20 等比缩放，避免压缩 intrinsic size。
        control.widthAnchor.constraint(equalToConstant: 38).isActive = true
        control.heightAnchor.constraint(equalToConstant: 23).isActive = true
        let scale = min(34 / control.fittingSize.width, 20 / control.fittingSize.height)
        control.layer?.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        control.layer?.transform = CATransform3DMakeScale(scale, scale, 1)
    }

    static func preparedControl(_ view: NSView) -> NSView {
        if let toggle = view as? NSSwitch {
            return switchBox(toggle)
        }
        if let stack = view as? NSStackView, stack.orientation == .horizontal {
            for (index, arranged) in stack.arrangedSubviews.enumerated() where arranged is NSSwitch {
                guard let toggle = arranged as? NSSwitch else { continue }
                stack.removeArrangedSubview(toggle)
                let box = switchBox(toggle)
                stack.insertArrangedSubview(box, at: index)
            }
        }
        return view
    }

    static func switchBox(_ control: NSSwitch) -> NSView {
        if let box = control.superview, box.identifier?.rawValue == "PreviewSwitchBox" {
            return box
        }
        previewSwitch(control)
        let box = NSView()
        box.identifier = NSUserInterfaceItemIdentifier("PreviewSwitchBox")
        box.translatesAutoresizingMaskIntoConstraints = false
        fixedSize(box, width: 34, height: 20)
        box.addSubview(control)
        NSLayoutConstraint.activate([
            control.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            control.centerYAnchor.constraint(equalTo: box.centerYAnchor)
        ])
        return box
    }

    static func page(sections: [NSView], footer: NSView? = nil) -> NSView {
        let root = FlippedPaneView()
        root.translatesAutoresizingMaskIntoConstraints = false

        var arranged = sections
        if let footer {
            arranged.append(footer)
        }
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        let spacerHeight = spacer.heightAnchor.constraint(equalToConstant: 0)
        spacerHeight.priority = .init(1)
        spacerHeight.isActive = true
        arranged.append(spacer)

        let stack = NSStackView(views: arranged)
        stack.orientation = .vertical
        stack.alignment = .width
        stack.distribution = .fill
        stack.spacing = 19
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setContentHuggingPriority(.required, for: .vertical)
        stack.setContentCompressionResistancePriority(.required, for: .vertical)
        root.setContentHuggingPriority(.required, for: .vertical)
        root.setContentCompressionResistancePriority(.required, for: .vertical)
        root.addSubview(stack)

        for section in sections {
            section.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        if let footer {
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            stack.setCustomSpacing(4, after: sections.last!)
        }
        spacer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        return root
    }

    static func autosave() -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
        icon.contentTintColor = .systemGreen
        icon.translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: PreviewCopy.t(
            "autosave", "所有更改自动保存到本机", "All changes are saved automatically on this Mac"
        ))
        label.font = .systemFont(ofSize: 10)
        label.textColor = .tertiaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(icon)
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -2),
            label.topAnchor.constraint(equalTo: container.topAnchor),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            icon.trailingAnchor.constraint(equalTo: label.leadingAnchor, constant: -6),
            icon.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 11),
            icon.heightAnchor.constraint(equalToConstant: 11)
        ])
        return container
    }
}

final class PreviewStatusView: NSView {
    private let dot = DynamicColorView()
    private let label = NSTextField(labelWithString: "")
    private let rulesLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.layer?.cornerRadius = 2.5
        dot.dynamicBackgroundColor = .tertiaryLabelColor
        label.font = .systemFont(ofSize: 10, weight: .medium)
        label.stringValue = L("settings.adblock.switch.label")
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setAccessibilityIdentifier("pinbar.privacy.adblock.switch_status")
        rulesLabel.font = .systemFont(ofSize: 9)
        rulesLabel.textColor = .secondaryLabelColor
        rulesLabel.translatesAutoresizingMaskIntoConstraints = false
        rulesLabel.setAccessibilityIdentifier("pinbar.privacy.adblock.rules_status")
        addSubview(dot)
        addSubview(label)
        addSubview(rulesLabel)
        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: leadingAnchor),
            dot.topAnchor.constraint(equalTo: label.topAnchor, constant: 5),
            dot.widthAnchor.constraint(equalToConstant: 5),
            dot.heightAnchor.constraint(equalToConstant: 5),
            label.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.topAnchor.constraint(equalTo: topAnchor),
            rulesLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            rulesLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            rulesLabel.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 2),
            rulesLabel.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(loadedRules: Int, totalRules: Int) {
        // 开关自身是唯一的启用状态来源；圆点与文案只表示规则库编译/加载情况。
        dot.dynamicBackgroundColor = .tertiaryLabelColor
        if loadedRules == 0 {
            rulesLabel.stringValue = L("settings.adblock.rules.pending")
        } else if loadedRules >= totalRules {
            rulesLabel.stringValue = L("settings.adblock.rules.ready", loadedRules, totalRules)
        } else {
            rulesLabel.stringValue = L("settings.adblock.rules.partial", loadedRules, totalRules)
        }
        rulesLabel.toolTip = rulesLabel.stringValue
        setAccessibilityLabel(rulesLabel.stringValue)
    }
}

private final class PreviewDisclosureButton: NSButton {
    var onToggle: ((Bool) -> Void)?
    private(set) var expanded = false

    init(title: String) {
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        imagePosition = .imageLeading
        imageScaling = .scaleProportionallyDown
        font = .systemFont(ofSize: 11, weight: .semibold)
        contentTintColor = .secondaryLabelColor
        alignment = .left
        setButtonType(.momentaryChange)
        setContentHuggingPriority(.required, for: .vertical)
        setContentHuggingPriority(.required, for: .horizontal)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 23).isActive = true
        target = self
        action = #selector(toggle)
        setExpanded(false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setExpanded(_ value: Bool) {
        expanded = value
        image = NSImage(
            systemSymbolName: value ? "chevron.down" : "chevron.right",
            accessibilityDescription: nil
        )
        symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        setAccessibilityValue(value ? "expanded" : "collapsed")
    }

    @objc private func toggle() {
        onToggle?(!expanded)
    }
}

private final class PreviewAccentButton: NSButton {
    let themeID: String
    private var themeObserver: NSObjectProtocol?

    init(theme: PinBarTheme, title: String) {
        themeID = theme.id
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        font = .systemFont(ofSize: 9.5, weight: .medium)
        translatesAutoresizingMaskIntoConstraints = false
        identifier = NSUserInterfaceItemIdentifier("pinbar.theme.accent")
        setAccessibilityIdentifier("pinbar.theme.accent")
        heightAnchor.constraint(equalToConstant: 20).isActive = true
        widthAnchor.constraint(greaterThanOrEqualToConstant: 38).isActive = true
        target = self
        action = #selector(chooseTheme)
        themeObserver = NotificationCenter.default.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in self?.render() }
        render()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let themeObserver { NotificationCenter.default.removeObserver(themeObserver) }
    }

    @objc private func chooseTheme() {
        ThemeManager.set(themeID)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        render()
    }

    private func render() {
        let selected = ThemeManager.current.id == themeID
        let accent = ThemeManager.accent
        let background = selected
            ? accent.withDynamicAlphaComponent(0.13)
            : NSColor.controlColor.withDynamicAlphaComponent(0.20)
        layer?.backgroundColor = background.resolvedCGColor(for: effectiveAppearance)
        layer?.borderColor = selected
            ? NSColor.clear.cgColor
            : NSColor.separatorColor.withDynamicAlphaComponent(0.30)
                .resolvedCGColor(for: effectiveAppearance)
        let foreground = selected ? accent : NSColor.secondaryLabelColor
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: font as Any,
            .foregroundColor: foreground
        ])
        contentTintColor = foreground
    }
}

final class PreviewRuntime: NSObject {
    weak var controller: SettingsWindowController?
    weak var adblockStatus: PreviewStatusView?
    weak var backgroundProxy: NSPopUpButton?
    weak var cleanupProxy: NSPopUpButton?
    weak var appearanceModeProxy: NSPopUpButton?

    private let backgroundMap = [3, 0, 1, 2]
    private let cleanupMap = [2, 1, 3, 0]
    private var observers: [NSObjectProtocol] = []

    init(controller: SettingsWindowController) {
        self.controller = controller
        super.init()
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: .pinbarHomeBackgroundChanged, object: nil, queue: .main
        ) { [weak self] _ in self?.refreshBackground() })
        observers.append(center.addObserver(
            forName: .pinbarThemeChanged, object: nil, queue: .main
        ) { [weak self] _ in self?.refreshTheme() })
        observers.append(center.addObserver(
            forName: .adblockListStatesDidChange, object: nil, queue: .main
        ) { [weak self] _ in self?.refreshAdblock() })
        observers.append(center.addObserver(
            forName: .adblockStoreDidChange, object: nil, queue: .main
        ) { [weak self] _ in self?.refreshAdblock() })
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    @objc func switchChanged(_ sender: NSSwitch) {
        controller?.switchChanged(sender)
        if let controller, sender === controller.adblockSwitch {
            refreshAdblock()
        }
    }

    @objc func backgroundModeChanged(_ sender: NSPopUpButton) {
        guard let controller, backgroundMap.indices.contains(sender.indexOfSelectedItem) else { return }
        let oldIndex = backgroundMap[sender.indexOfSelectedItem]
        controller.homeBackgroundPopup.selectItem(at: oldIndex)
        controller.homeBackgroundChanged()
        controller.updateHomeBackgroundControls()
        refreshBackground()
    }

    @objc func cleanupPeriodChanged(_ sender: NSPopUpButton) {
        guard let controller, cleanupMap.indices.contains(sender.indexOfSelectedItem) else { return }
        let oldIndex = cleanupMap[sender.indexOfSelectedItem]
        controller.cacheCleanupPopup.selectItem(at: oldIndex)
        controller.cacheCleanupChanged()
        refreshCleanup()
    }

    @objc func appearanceModeChanged(_ sender: NSPopUpButton) {
        switch sender.indexOfSelectedItem {
        case 1:
            NSApp.appearance = NSAppearance(named: .aqua)
        case 2:
            NSApp.appearance = NSAppearance(named: .darkAqua)
        default:
            NSApp.appearance = nil
        }
    }

    @objc func proxyModeChanged(_ sender: NSPopUpButton) {
        guard let controller else { return }
        controller.proxyFieldEdited()
        controller.applyProxy()
    }

    @objc func chooseWallpaper(_ sender: NSButton) {
        guard let controller else { return }
        controller.homeBackgroundPopup.selectItem(at: 3)
        controller.homeBackgroundChanged()
        controller.updateHomeBackgroundControls()
        backgroundProxy?.selectItem(at: 0)
    }

    func refreshAll() {
        refreshAdblock()
        refreshBackground()
        refreshCleanup()
        refreshAppearanceMode()
        refreshTheme()
    }

    func refreshAdblock() {
        let readiness = AdBlocker.shared.ruleReadiness
        adblockStatus?.update(loadedRules: readiness.loaded, totalRules: readiness.total)
    }

    func refreshBackground() {
        guard let controller, let proxy = backgroundProxy else { return }
        let oldIndex = controller.homeBackgroundPopup.indexOfSelectedItem
        if let index = backgroundMap.firstIndex(of: oldIndex) {
            proxy.selectItem(at: index)
        }
    }

    func refreshCleanup() {
        guard let controller, let proxy = cleanupProxy else { return }
        let oldIndex = controller.cacheCleanupPopup.indexOfSelectedItem
        if let index = cleanupMap.firstIndex(of: oldIndex) {
            proxy.selectItem(at: index)
        }
    }

    func refreshAppearanceMode() {
        guard let proxy = appearanceModeProxy else { return }
        guard let appearance = NSApp.appearance else {
            proxy.selectItem(at: 0)
            return
        }
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        proxy.selectItem(at: dark ? 2 : 1)
    }

    private func refreshTheme() {
        guard let controller else { return }
        let id = Preferences.string(.themeID) ?? "indigo"
        if let index = ThemeManager.themes.firstIndex(where: { $0.id == id }) {
            controller.themePopup.selectItem(at: index)
        }
    }
}

enum PreviewRuntimeKey {
    static var associatedObject: UInt8 = 0
}

private extension SettingsWindowController {
    var previewRuntime: PreviewRuntime {
        if let runtime = objc_getAssociatedObject(self, &PreviewRuntimeKey.associatedObject) as? PreviewRuntime {
            return runtime
        }
        let runtime = PreviewRuntime(controller: self)
        objc_setAssociatedObject(
            self,
            &PreviewRuntimeKey.associatedObject,
            runtime,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
        return runtime
    }

    func previewWireSwitches(_ switches: [NSSwitch], runtime: PreviewRuntime) {
        for item in switches {
            PreviewForm.previewSwitch(item)
            item.target = runtime
            item.action = #selector(PreviewRuntime.switchChanged(_:))
        }
    }

    func previewPopulatePopups() {
        if searchPopup.numberOfItems == 0 {
            searchPopup.addItems(withTitles: SearchEngine.allCases.map { $0.displayName })
        }
        if uaPopup.numberOfItems == 0 {
            uaPopup.addItems(withTitles: Self.uaOptions.map { $0.0 })
        }
        if sizePopup.numberOfItems == 0 {
            sizePopup.addItems(withTitles: Self.sizeOptions.map { "\($0.1)×\($0.2)（\(L($0.0))）" })
        }
        if themePopup.numberOfItems == 0 {
            themePopup.addItems(withTitles: ThemeManager.themes.map { L($0.nameKey) })
        }
        if proxyTypePopup.numberOfItems == 0 {
            proxyTypePopup.addItems(withTitles: [L("proxy.system"), L("proxy.http"), L("proxy.socks5")])
        }
        if homeBackgroundPopup.numberOfItems == 0 {
            homeBackgroundPopup.addItems(withTitles: [
                L("settings.home_background.system"),
                L("settings.home_background.color"),
                L("settings.home_background.image"),
                L("settings.home_background.wallpaper")
            ])
        }
        if cacheCleanupPopup.numberOfItems == 0 {
            cacheCleanupPopup.addItems(withTitles: [
                L("settings.cache_cleanup.never"),
                L("settings.cache_cleanup.daily"),
                L("settings.cache_cleanup.weekly"),
                L("settings.cache_cleanup.monthly")
            ])
        }
    }

    func previewActionButton(_ key: String, _ action: Selector) -> NSButton {
        PreviewForm.button(L(key), target: self, action: action)
    }
}

extension SettingsWindowController {

    // MARK: - 通用

    internal func buildPreviewGeneralPane() -> NSView {
        let runtime = previewRuntime
        previewPopulatePopups()
        previewWireSwitches([
            restoreSessionSwitch, hoverSwitch, bookmarksNewTabSwitch,
            iconRoundedSwitch, newTabExternalSwitch
        ], runtime: runtime)

        homeField.delegate = self
        homeField.target = self
        homeField.action = #selector(saveHomeURL)
        searchPopup.target = self
        searchPopup.action = #selector(searchChanged)
        uaPopup.target = self
        uaPopup.action = #selector(uaChanged)
        sizePopup.target = self
        sizePopup.action = #selector(sizeChanged)

        let shortcut = PreviewForm.button(
            ShortcutCenter.shared.global.displayString,
            target: self,
            action: #selector(showShortcuts)
        )
        let deleteBookmarks = PreviewForm.button(
            PreviewCopy.t("general.delete_bookmarks.button", "删除全部书签…", "Delete All Bookmarks…"),
            target: self,
            action: #selector(deleteAllBookmarks)
        )

        let launch = PreviewForm.section(
            PreviewCopy.t("general.launch", "启动与菜单栏", "Startup & Menu Bar"),
            rows: [
                PreviewForm.row(
                    title: PreviewCopy.t("general.restore.title", "恢复上次会话", "Restore Last Session"),
                    hint: PreviewCopy.t("general.restore.hint", "打开面板时恢复之前的标签页与浏览位置", "Restore previous tabs and browsing positions when opening the panel"),
                    control: restoreSessionSwitch
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("general.hover.title", "悬停打开面板", "Open on Hover"),
                    hint: PreviewCopy.t("general.hover.hint", "鼠标停留在菜单栏图标上时展开", "Expand when the pointer rests on the menu bar icon"),
                    control: hoverSwitch
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("general.shortcut.title", "显示 / 隐藏快捷键", "Show / Hide Shortcut"),
                    hint: PreviewCopy.t("general.shortcut.hint", "使用全局快捷键随时唤起 PinBar", "Use the global shortcut to bring PinBar forward at any time"),
                    control: shortcut
                )
            ]
        )

        let homeSearch = PreviewForm.section(
            PreviewCopy.t("general.home_search", "主页与搜索", "Home & Search"),
            rows: [
                PreviewForm.row(
                    title: PreviewCopy.t("general.home.title", "自定义主页", "Custom Home Page"),
                    hint: PreviewCopy.t("general.home.hint", "留空则使用 PinBar 起始页", "Leave empty to use the PinBar start page"),
                    control: PreviewForm.inputBox(for: homeField, width: 190)
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("general.search.title", "默认搜索引擎", "Default Search Engine"),
                    hint: PreviewCopy.t("general.search.hint", "从地址栏搜索时使用", "Used when searching from the address bar"),
                    control: PreviewForm.selectBox(for: searchPopup, width: 118)
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("general.bookmarks.title", "书签在新标签页打开", "Open Bookmarks in New Tabs"),
                    hint: PreviewCopy.t("general.bookmarks.hint", "保留当前正在浏览的网页", "Keep the current webpage open"),
                    control: bookmarksNewTabSwitch
                )
            ]
        )

        let windowIcon = PreviewForm.section(
            PreviewCopy.t("general.window_icon", "窗口与标识", "Window & Icon"),
            rows: [
                PreviewForm.row(
                    title: PreviewCopy.t("general.size.title", "窗口尺寸", "Window Size"),
                    hint: PreviewCopy.t("general.size.hint", "新面板的默认宽高，可随使用习惯调整", "Default width and height for new panels"),
                    // 真实选项含 430.0×932.0（手机）等长文案，不能为像素对齐而截断。
                    control: PreviewForm.selectBox(for: sizePopup, width: 210)
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("general.icon.title", "圆角菜单栏图标", "Rounded Menu Bar Icons"),
                    hint: PreviewCopy.t("general.icon.hint", "让站点图标与菜单栏视觉更协调", "Match site icons with the menu bar visual style"),
                    control: iconRoundedSwitch
                )
            ]
        )

        let advanced = PreviewForm.advancedSection(
            PreviewCopy.t("advanced", "高级", "Advanced"),
            rows: [
                PreviewForm.row(
                    title: PreviewCopy.clean(L("settings.ua")),
                    control: PreviewForm.selectBox(for: uaPopup, width: 190)
                ),
                PreviewForm.row(
                    title: PreviewCopy.clean(L("settings.newtab_external")),
                    hint: L("settings.newtab_hint"),
                    control: newTabExternalSwitch
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("general.delete_bookmarks.title", "删除全部书签", "Delete All Bookmarks"),
                    hint: PreviewCopy.t("general.delete_bookmarks.hint", "移除本机书签库中的全部书签；操作前会再次确认", "Remove every bookmark from this Mac; confirmation is required"),
                    control: deleteBookmarks
                )
            ]
        )

        syncState()
        runtime.refreshAll()
        return PreviewForm.page(
            sections: [launch, homeSearch, windowIcon, advanced],
            footer: PreviewForm.autosave()
        )
    }

    // MARK: - 外观

    internal func buildPreviewAppearancePane() -> NSView {
        let runtime = previewRuntime
        previewPopulatePopups()
        previewWireSwitches([darkModeSwitch, locationSwitch, mobileOptSwitch], runtime: runtime)

        themePopup.target = self
        themePopup.action = #selector(themeChanged)
        homeBackgroundPopup.target = self
        homeBackgroundPopup.action = #selector(homeBackgroundChanged)
        homeColorWell.target = self
        homeColorWell.action = #selector(homeColorChanged)
        homeColorWell.translatesAutoresizingMaskIntoConstraints = false
        PreviewForm.fixedSize(homeColorWell, width: 52, height: 28)

        let appearanceModes = [
            PreviewCopy.t("appearance.mode.system", "跟随系统", "System"),
            PreviewCopy.t("appearance.mode.light", "浅色", "Light"),
            PreviewCopy.t("appearance.mode.dark", "深色", "Dark")
        ]
        let modePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        modePopup.addItems(withTitles: appearanceModes)
        modePopup.target = runtime
        modePopup.action = #selector(PreviewRuntime.appearanceModeChanged(_:))
        runtime.appearanceModeProxy = modePopup
        PreviewForm.selectBox(for: modePopup, width: 118)

        let accentIDs = ["indigo", "teal", "green", "amber"]
        let accentTitles = [
            PreviewCopy.t("appearance.accent.indigo", "靛蓝", "Indigo"),
            PreviewCopy.t("appearance.accent.teal", "青色", "Teal"),
            PreviewCopy.t("appearance.accent.green", "绿色", "Green"),
            PreviewCopy.t("appearance.accent.amber", "橙色", "Orange")
        ]
        let accentButtons = zip(accentIDs, accentTitles).compactMap { id, title -> NSButton? in
            guard let theme = ThemeManager.themes.first(where: { $0.id == id }) else { return nil }
            return PreviewAccentButton(theme: theme, title: title)
        }
        let accentControl = PreviewForm.horizontal(accentButtons, spacing: 6)

        let backgroundProxy = NSPopUpButton(frame: .zero, pullsDown: false)
        backgroundProxy.addItems(withTitles: [
            PreviewCopy.t("appearance.background.wallpaper", "内置壁纸", "Built-in Wallpaper"),
            PreviewCopy.t("appearance.background.system", "系统材质", "System Material"),
            PreviewCopy.t("appearance.background.color", "纯色", "Solid Color"),
            PreviewCopy.t("appearance.background.image", "自定义图片", "Custom Image")
        ])
        backgroundProxy.target = runtime
        backgroundProxy.action = #selector(PreviewRuntime.backgroundModeChanged(_:))
        runtime.backgroundProxy = backgroundProxy

        let chooseWallpaper = PreviewForm.button(
            PreviewCopy.t("appearance.choose_wallpaper", "选择壁纸", "Choose Wallpaper"),
            target: runtime,
            action: #selector(PreviewRuntime.chooseWallpaper(_:))
        )

        homeImageButtons = [
            previewActionButton("settings.home_background.choose", #selector(chooseHomeBackgroundImage)),
            previewActionButton("settings.home_background.clear", #selector(clearHomeBackgroundImage))
        ]
        let imageActions = PreviewForm.horizontal(homeImageButtons)

        wallpaperButtons.removeAll()
        let wallpaperStack = NSStackView()
        wallpaperStack.orientation = .horizontal
        wallpaperStack.spacing = 6
        wallpaperStack.alignment = .centerY
        wallpaperStack.translatesAutoresizingMaskIntoConstraints = false
        for (index, wallpaper) in HomeWallpaper.allCases.enumerated() {
            let button = NSButton()
            button.isBordered = false
            button.imageScaling = .scaleAxesIndependently
            button.target = self
            button.action = #selector(wallpaperPicked(_:))
            button.tag = index
            button.image = wallpaper.render(size: NSSize(width: 48, height: 32))
            button.wantsLayer = true
            button.layer?.cornerRadius = 6
            button.layer?.cornerCurve = .continuous
            button.layer?.masksToBounds = true
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: 48).isActive = true
            button.heightAnchor.constraint(equalToConstant: 32).isActive = true
            button.toolTip = wallpaper.rawValue
            wallpaperButtons.append(button)
            wallpaperStack.addArrangedSubview(button)
        }

        let wallpaperAdvancedRow = PreviewForm.row(
            title: PreviewCopy.clean(L("settings.home_background.custom_wallpaper")),
            hint: PreviewCopy.t("appearance.wallpaper.hint", "点击缩略图立即应用内置壁纸", "Click a thumbnail to apply a built-in wallpaper"),
            control: wallpaperStack
        )
        wallpaperRow = wallpaperAdvancedRow

        let theme = PreviewForm.section(
            PreviewCopy.t("appearance.theme", "主题", "Theme"),
            rows: [
                PreviewForm.row(
                    title: PreviewCopy.t("appearance.mode.title", "外观模式", "Appearance Mode"),
                    hint: PreviewCopy.t("appearance.mode.hint", "跟随系统，或始终使用浅色 / 深色", "Follow the system, or always use light / dark appearance"),
                    control: PreviewForm.selectBox(for: modePopup, width: 118)
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("appearance.accent.title", "强调色", "Accent Color"),
                    hint: PreviewCopy.t("appearance.accent.hint", "用于选中状态、主要按钮和焦点", "Used for selection, primary buttons and focus"),
                    control: accentControl
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("appearance.web_dark.title", "网页深色模式", "Dark Mode for Webpages"),
                    hint: PreviewCopy.t("appearance.web_dark.hint", "对支持的网页自动应用深色外观", "Automatically apply a dark appearance to supported webpages"),
                    control: darkModeSwitch
                )
            ]
        )

        let background = PreviewForm.section(
            PreviewCopy.t("appearance.background", "起始页背景", "Start Page Background"),
            rows: [
                PreviewForm.row(
                    title: PreviewCopy.t("appearance.source.title", "背景来源", "Background Source"),
                    hint: PreviewCopy.t("appearance.source.hint", "系统材质、纯色、自定义图片或内置壁纸", "System material, solid color, custom image or built-in wallpaper"),
                    control: PreviewForm.selectBox(for: backgroundProxy, width: 118)
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("appearance.wallpaper.title", "壁纸与明暗", "Wallpaper & Contrast"),
                    hint: PreviewCopy.t("appearance.wallpaper.mode_hint", "按当前外观自动调整对比度与遮罩", "Automatically adjust contrast and overlay for the current appearance"),
                    control: chooseWallpaper
                )
            ]
        )

        let advanced = PreviewForm.advancedSection(
            PreviewCopy.t("advanced", "高级", "Advanced"),
            rows: [
                PreviewForm.row(
                    title: PreviewCopy.clean(L("settings.theme")),
                    hint: L("settings.theme.hint"),
                    control: PreviewForm.selectBox(for: themePopup, width: 170)
                ),
                PreviewForm.row(
                    title: PreviewCopy.clean(L("settings.home_background.custom_color")),
                    control: homeColorWell
                ),
                PreviewForm.row(
                    title: PreviewCopy.clean(L("settings.home_background.custom_image")),
                    hint: PreviewCopy.t("appearance.image.hint", "选择或清除起始页自定义背景图片", "Choose or clear a custom start page image"),
                    control: imageActions
                ),
                wallpaperAdvancedRow
            ]
        )

        homeBackgroundPopup.selectItem(at: homeBackgroundIndex())
        homeColorWell.color = Self.homeBackgroundColor()
        syncState()
        updateHomeBackgroundControls()
        runtime.refreshAll()
        return PreviewForm.page(sections: [theme, background, advanced])
    }

    // MARK: - 隐私与广告

    internal func buildPreviewPrivacyPane() -> NSView {
        let runtime = previewRuntime
        previewPopulatePopups()
        previewWireSwitches([
            adblockSwitch, antiTrackingSwitch, privacySwitch,
            autoClearSwitch, clearCacheOnQuitSwitch, autoDestroySwitch
        ], runtime: runtime)

        cacheCleanupPopup.target = self
        cacheCleanupPopup.action = #selector(cacheCleanupChanged)

        let status = PreviewStatusView()
        runtime.adblockStatus = status
        let adblockControl = PreviewForm.horizontal([status, adblockSwitch], spacing: 8)

        let cleanupProxy = NSPopUpButton(frame: .zero, pullsDown: false)
        cleanupProxy.addItems(withTitles: [
            L("settings.cache_cleanup.weekly"),
            L("settings.cache_cleanup.daily"),
            L("settings.cache_cleanup.monthly"),
            L("settings.cache_cleanup.never")
        ])
        cleanupProxy.target = runtime
        cleanupProxy.action = #selector(PreviewRuntime.cleanupPeriodChanged(_:))
        runtime.cleanupProxy = cleanupProxy

        let clearNow = PreviewForm.button(
            PreviewCopy.t("privacy.clear_now", "立即清理…", "Clear Now…"),
            target: self,
            action: #selector(clearCacheOnly)
        )
        let manageRules = previewActionButton(
            "settings.adblock.manage_button", #selector(showAdblockManager)
        )
        let clearData = previewActionButton("settings.clear", #selector(clearBrowsingData))
        let manageSiteData = previewActionButton("site_data.manage", #selector(manageWebsiteData))
        let externalApps = previewActionButton(
            "settings.external_apps.manage", #selector(manageExternalAppPermissions)
        )

        let tracking = PreviewForm.section(
            PreviewCopy.t("privacy.tracking_ads", "跟踪与广告拦截", "Tracking & Ad Blocking"),
            rows: [
                PreviewForm.row(
                    title: PreviewCopy.t("privacy.adblock.title", "广告拦截", "Ad Blocking"),
                    hint: PreviewCopy.t("privacy.adblock.hint", "使用本机内容规则阻止常见广告资源", "Block common advertising resources with on-device content rules"),
                    control: adblockControl
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("privacy.antitrack.title", "防跟踪", "Anti-Tracking"),
                    hint: PreviewCopy.t("privacy.antitrack.hint", "移除跟踪参数并限制跨站追踪", "Remove tracking parameters and limit cross-site tracking"),
                    control: antiTrackingSwitch
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("privacy.mode.title", "隐私保护模式", "Privacy Protection Mode"),
                    hint: PreviewCopy.t("privacy.mode.hint", "退出后面板时销毁临时浏览数据", "Destroy temporary browsing data when the panel closes"),
                    control: privacySwitch
                )
            ]
        )

        let cleanup = PreviewForm.section(
            PreviewCopy.t("privacy.data_cleanup", "数据清理", "Data Cleanup"),
            rows: [
                PreviewForm.row(
                    title: PreviewCopy.t("privacy.periodic.title", "自动清理缓存", "Automatically Clear Cache"),
                    hint: PreviewCopy.t("privacy.periodic.hint", "按设定周期清理网页缓存，不影响书签", "Clear webpage cache on a schedule without affecting bookmarks"),
                    control: PreviewForm.selectBox(for: cleanupProxy, width: 150)
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("privacy.quit.title", "退出时清除缓存", "Clear Cache on Quit"),
                    hint: PreviewCopy.t("privacy.quit.hint", "登录态与 Cookie 的处理以现有提示为准", "Login state and cookies follow the existing confirmation prompts"),
                    control: clearNow
                )
            ]
        )

        let advanced = PreviewForm.advancedSection(
            PreviewCopy.t("advanced", "高级", "Advanced"),
            rows: [
                PreviewForm.row(
                    title: PreviewCopy.clean(L("settings.adblock.manage")),
                    hint: L("settings.adblock.manage_hint"),
                    control: manageRules
                ),
                PreviewForm.row(
                    title: PreviewCopy.clean(L("settings.autoclear")),
                    hint: PreviewCopy.t("privacy.launch_clear.hint", "启动 PinBar 时自动清理网页缓存", "Clear webpage cache when PinBar launches"),
                    control: autoClearSwitch
                ),
                PreviewForm.row(
                    title: PreviewCopy.clean(L("settings.clear_on_quit")),
                    hint: PreviewCopy.t("privacy.quit_switch.hint", "退出应用时按既有清理流程处理缓存", "Follow the existing cache cleanup flow when quitting PinBar"),
                    control: clearCacheOnQuitSwitch
                ),
                PreviewForm.row(
                    title: PreviewCopy.clean(L("settings.autodestroy")),
                    hint: PreviewCopy.t("privacy.autodestroy.hint", "面板闲置时自动销毁页面并释放资源", "Destroy idle panels and release webpage resources"),
                    control: autoDestroySwitch
                ),
                PreviewForm.row(
                    title: L("settings.data"),
                    hint: PreviewCopy.t("privacy.all_data.hint", "清除 Cookie、缓存及其他网站数据；执行前会确认", "Clear cookies, cache and other website data; confirmation required"),
                    control: clearData
                ),
                PreviewForm.row(
                    title: L("site_data.manage"),
                    hint: L("site_data.manage_hint"),
                    control: manageSiteData
                ),
                PreviewForm.row(
                    title: PreviewCopy.clean(L("settings.external_apps")),
                    hint: L("settings.external_apps.hint"),
                    control: externalApps
                )
            ]
        )

        syncState()
        runtime.refreshAll()
        return PreviewForm.page(sections: [tracking, cleanup, advanced])
    }

    // MARK: - 功能

    internal func buildPreviewFeaturesPane() -> NSView {
        let runtime = previewRuntime
        previewPopulatePopups()
        previewWireSwitches([
            mobileOptSwitch, inspectorSwitch, scriptToolbarSwitch, locationSwitch
        ], runtime: runtime)

        proxyTypePopup.target = runtime
        proxyTypePopup.action = #selector(PreviewRuntime.proxyModeChanged(_:))
        proxyHostField.target = self
        proxyHostField.action = #selector(proxyFieldEdited)
        proxyPortField.target = self
        proxyPortField.action = #selector(proxyFieldEdited)
        proxyHostField.placeholderString = "proxy.example.com"
        proxyPortField.placeholderString = "8080"

        let proxyFields = PreviewForm.horizontal([
            PreviewForm.inputBox(for: proxyHostField, width: 160),
            PreviewForm.inputBox(for: proxyPortField, width: 64)
        ], spacing: 7)
        let applyProxy = previewActionButton("settings.proxy_action", #selector(applyProxy))
        proxyStatusField.font = .systemFont(ofSize: 10.5)
        proxyStatusField.textColor = .secondaryLabelColor
        proxyStatusField.lineBreakMode = .byWordWrapping
        proxyStatusField.maximumNumberOfLines = 0
        proxyStatusField.preferredMaxLayoutWidth = 230
        proxyStatusField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let proxyApplyControl = PreviewForm.horizontal([proxyStatusField, applyProxy], spacing: 8)

        let downloads = previewActionButton("settings.downloads.open", #selector(showDownloadManager))
        let scripts = previewActionButton("settings.scripts.open", #selector(showScripts))
        let export = previewActionButton("settings.export", #selector(exportConfig))
        let importConfig = previewActionButton("settings.import", #selector(importConfig))
        let configActions = PreviewForm.horizontal([export, importConfig], spacing: 8)

        PreviewForm.previewSwitch(icloudSwitch)
        icloudSwitch.isEnabled = false

        let browsing = PreviewForm.section(
            PreviewCopy.t("features.browsing", "浏览增强", "Browsing Enhancements"),
            rows: [
                PreviewForm.row(
                    title: PreviewCopy.t("features.mobile.title", "移动端优化", "Mobile Optimization"),
                    hint: PreviewCopy.t("features.mobile.hint", "允许站点使用移动设备布局与触摸交互", "Allow sites to use mobile layouts and touch interactions"),
                    control: mobileOptSwitch
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("features.inspector.title", "开发者检查器", "Developer Inspector"),
                    hint: PreviewCopy.t("features.inspector.hint", "在网页右键菜单中显示检查元素", "Show Inspect Element in the webpage context menu"),
                    control: inspectorSwitch
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("features.script_toolbar.title", "工具栏脚本入口", "Script Toolbar Entry"),
                    hint: PreviewCopy.t("features.script_toolbar.hint", "快速查看和运行当前站点匹配的脚本", "Quickly view and run scripts matching the current site"),
                    control: scriptToolbarSwitch
                )
            ]
        )

        let manageLocations = PreviewForm.button(
            L("location.manage"), target: self, action: #selector(showLocationOverrides)
        )
        manageLocations.setAccessibilityLabel(L("location.manage.accessibility"))
        manageLocations.setAccessibilityIdentifier("pinbar.settings.location.manage")
        let locationControl = PreviewForm.horizontal([locationSwitch, manageLocations], spacing: 8)

        let network = PreviewForm.section(
            PreviewCopy.t("features.network", "网络与代理", "Network & Proxy"),
            rows: [
                PreviewForm.row(
                    title: PreviewCopy.t("features.proxy.title", "代理模式", "Proxy Mode"),
                    hint: PreviewCopy.t("features.proxy.hint", "默认跟随系统代理，可单独指定 HTTP 或 SOCKS5", "Follow the system proxy by default, or choose HTTP / SOCKS5"),
                    control: PreviewForm.selectBox(for: proxyTypePopup, width: 150)
                ),
                PreviewForm.row(
                    title: PreviewCopy.t("features.location.title", "位置模拟", "Location Spoofing"),
                    hint: PreviewCopy.t("features.location.hint", "总开关开启后，仅对明确配置并启用的站点注入自定义坐标", "When enabled, custom coordinates apply only to sites explicitly configured and enabled"),
                    control: locationControl
                )
            ]
        )

        let advanced = PreviewForm.advancedSection(
            PreviewCopy.t("advanced", "高级", "Advanced"),
            rows: [
                PreviewForm.row(
                    title: PreviewCopy.clean(L("settings.proxy_addr")),
                    hint: PreviewCopy.t("features.proxy.server_hint", "HTTP / SOCKS5 代理主机与端口", "HTTP / SOCKS5 proxy host and port"),
                    control: proxyFields
                ),
                PreviewForm.row(
                    title: PreviewCopy.clean(L("settings.proxy_apply")),
                    hint: PreviewCopy.t("features.proxy.apply_hint", "应用当前代理配置；状态会显示在右侧", "Apply the current proxy configuration; status appears at the right"),
                    control: proxyApplyControl
                ),
                PreviewForm.row(
                    title: PreviewCopy.clean(L("settings.downloads")),
                    hint: L("settings.downloads.hint"),
                    control: downloads
                ),
                PreviewForm.row(
                    title: L("settings.scripts"),
                    hint: L("settings.scripts.hint"),
                    control: scripts
                ),
                PreviewForm.row(
                    title: L("settings.config"),
                    control: configActions
                ),
                PreviewForm.row(
                    title: PreviewCopy.clean(L("settings.icloud")),
                    hint: PreviewCopy.t("features.icloud.hint", "当前版本未启用 iCloud / CloudKit 同步", "iCloud / CloudKit sync is not enabled in this build"),
                    control: icloudSwitch
                ),
                PreviewForm.row(
                    title: PreviewCopy.clean(L("settings.compat")),
                    hint: L("settings.compat_hint")
                )
            ]
        )

        syncState()
        proxyHostField.isEnabled = proxyTypePopup.indexOfSelectedItem > 0
        proxyPortField.isEnabled = proxyTypePopup.indexOfSelectedItem > 0
        runtime.refreshAll()
        return PreviewForm.page(sections: [browsing, network, advanced])
    }
}


extension SettingsWindowController {
    @objc func showLocationOverrides() {
        WebLocationSettingsWindowController.shared.show()
    }
}