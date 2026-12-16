import AppKit

final class ScriptMetadataWindowController: NSWindowController {
    var onSave: ((UserScript) -> Void)?

    private var script: UserScript
    private let versionField = NSTextField()
    private let descriptionField = NSTextField()
    private let updateURLField = NSTextField()
    private let downloadURLField = NSTextField()
    private let includeField = NSTextField()
    private let excludeMatchField = NSTextField()
    private let excludeField = NSTextField()
    private let connectField = NSTextField()
    private let grantField = NSTextField()
    private let noframesButton = NSButton(checkboxWithTitle: "", target: nil, action: nil)

    init(script: UserScript) {
        self.script = script
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 580),
                              styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.title = scriptLocalized("script.metadata.title", fallback: "元数据与权限")
        super.init(window: window)
        window.center()
        setupUI()
        populate()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        guard let content = window?.contentView else { return }
        let titleLabel = NSTextField(labelWithString: script.name)
        titleLabel.font = Typography.subheadline()
        titleLabel.lineBreakMode = .byTruncatingTail

        let hintLabel = NSTextField(wrappingLabelWithString: scriptLocalized(
            "script.metadata.hint",
            fallback: "Include、排除规则、@connect 与 @grant 使用逗号或换行分隔；Include 支持 * 通配和 /正则/。@require 和 @resource 在更新时下载缓存。"))
        hintLabel.font = Typography.mini()
        hintLabel.textColor = .secondaryLabelColor

        let form = NSStackView()
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 8

        for field in [versionField, descriptionField, updateURLField, downloadURLField,
                      includeField, excludeMatchField, excludeField, connectField, grantField] {
            PBTextFieldCellGeometry.install(on: field)
        }

        form.addArrangedSubview(row("@version", versionField))
        form.addArrangedSubview(row("@description", descriptionField))
        form.addArrangedSubview(row("@updateURL", updateURLField))
        form.addArrangedSubview(row("@downloadURL", downloadURLField))
        form.addArrangedSubview(row("@include", includeField))
        form.addArrangedSubview(row("@exclude-match", excludeMatchField))
        form.addArrangedSubview(row("@exclude", excludeField))
        form.addArrangedSubview(row("@connect", connectField))
        form.addArrangedSubview(row("@grant", grantField))

        noframesButton.title = scriptLocalized("script.metadata.noframes", fallback: "仅主框架注入（@noframes）")
        let noframesRow = row("", noframesButton)
        form.addArrangedSubview(noframesRow)

        let requireText = script.require.isEmpty ? "—" : script.require.joined(separator: "\n")
        let requireLabel = NSTextField(wrappingLabelWithString: requireText)
        requireLabel.font = .monospacedSystemFont(ofSize: Typography.mini, weight: .regular)
        requireLabel.textColor = .secondaryLabelColor
        requireLabel.maximumNumberOfLines = 4
        requireLabel.lineBreakMode = .byTruncatingTail
        form.addArrangedSubview(row("@require", requireLabel))

        let resourceText = script.resource.isEmpty
            ? "—"
            : script.resource.map { "\($0.name) = \($0.url)" }.joined(separator: "\n")
        let resourceLabel = NSTextField(wrappingLabelWithString: resourceText)
        resourceLabel.font = .monospacedSystemFont(ofSize: Typography.mini, weight: .regular)
        resourceLabel.textColor = .secondaryLabelColor
        resourceLabel.maximumNumberOfLines = 4
        resourceLabel.lineBreakMode = .byTruncatingTail
        form.addArrangedSubview(row("@resource", resourceLabel))

        let cancel = NSButton(title: scriptLocalized("script.cancel", fallback: "取消"),
                             target: self, action: #selector(cancelPressed))
        cancel.keyEquivalent = "\u{1b}"
        cancel.applySubtleStyle()
        let save = NSButton(title: scriptLocalized("script.save", fallback: "保存"),
                            target: self, action: #selector(savePressed))
        save.keyEquivalent = "\r"
        save.applyPrimaryStyle()
        let bottom = NSStackView(views: [cancel, save])
        bottom.orientation = .horizontal
        bottom.spacing = 10

        [titleLabel, hintLabel, form, bottom].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview($0)
        }
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            titleLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            titleLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),

            hintLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 6),
            hintLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            hintLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),

            form.topAnchor.constraint(equalTo: hintLabel.bottomAnchor, constant: 12),
            form.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            form.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),

            bottom.topAnchor.constraint(greaterThanOrEqualTo: form.bottomAnchor, constant: 14),
            bottom.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16)
        ])
    }

    private func row(_ title: String, _ control: NSView) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.font = .monospacedSystemFont(ofSize: Typography.caption, weight: .regular)
        label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: 126).isActive = true

        control.translatesAutoresizingMaskIntoConstraints = false
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [label, control])
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 10
        row.distribution = .fill
        row.widthAnchor.constraint(equalToConstant: 556).isActive = true
        if !(control is NSButton) {
            control.heightAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
        }
        return row
    }

    private func populate() {
        versionField.stringValue = script.version ?? ""
        descriptionField.stringValue = script.description ?? ""
        updateURLField.stringValue = script.updateURL ?? ""
        downloadURLField.stringValue = script.downloadURL ?? ""
        includeField.stringValue = script.includePatterns.joined(separator: ", ")
        excludeMatchField.stringValue = script.excludeMatchPatterns.joined(separator: ", ")
        excludeField.stringValue = script.excludePatterns.joined(separator: ", ")
        connectField.stringValue = script.connect.joined(separator: ", ")
        grantField.stringValue = script.grant.joined(separator: ", ")
        noframesButton.state = script.noframes ? .on : .off
    }

    @objc private func cancelPressed() {
        window?.close()
    }

    @objc private func savePressed() {
        script.version = trimmed(versionField.stringValue)
        script.description = trimmed(descriptionField.stringValue)
        let sourceBase = URL(string: script.sourceURL ?? "")
        script.updateURL = UserScript.resolved(trimmed(updateURLField.stringValue), relativeTo: sourceBase)
        script.downloadURL = UserScript.resolved(trimmed(downloadURLField.stringValue), relativeTo: sourceBase)
        script.includePatterns = values(includeField.stringValue)
        script.excludeMatchPatterns = values(excludeMatchField.stringValue)
        script.excludePatterns = values(excludeField.stringValue)
        script.connect = values(connectField.stringValue)
        script.grant = values(grantField.stringValue)
        script.noframes = noframesButton.state == .on
        script.updatedAt = Date()
        onSave?(script)
        window?.close()
    }

    private func trimmed(_ value: String) -> String? {
        let result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    private func values(_ value: String) -> [String] {
        value.components(separatedBy: .newlines)
            .flatMap { $0.components(separatedBy: ",") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
