import AppKit
import CoreLocation

/// 站点级自定义位置管理。窗口中的所有保存立即进入当前空间 defaults。
final class WebLocationSettingsWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = WebLocationSettingsWindowController()

    private var hosts: [String] = []
    private let tableView = NSTableView()
    private let hostField = NSTextField()
    private let latitudeField = NSTextField()
    private let longitudeField = NSTextField()
    private let searchField = NSTextField()
    private let searchButton = NSButton()
    private let enabledSwitch = NSSwitch()
    private let geocoder = CLGeocoder()
    private let statusLabel = NSTextField(labelWithString: "")
    private var selectedHost: String?

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 466),
                               styleMask: [.titled, .closable, .miniaturizable],
                               backing: .buffered, defer: false)
        window.title = PreviewCopy.t("location.window.title", "站点位置模拟", "Site Location Overrides")
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.delegate = self
        buildInterface()
        reload(select: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        reload(select: selectedHost)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func buildInterface() {
        guard let content = window?.contentView else { return }
        let listScroll = NSScrollView()
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        listScroll.hasVerticalScroller = true
        listScroll.borderType = .bezelBorder
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.headerView = nil
        tableView.rowHeight = 34
        tableView.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("host")))
        listScroll.documentView = tableView

        let title = NSTextField(labelWithString: PreviewCopy.t("location.site", "站点", "Site"))
        title.font = .systemFont(ofSize: 11, weight: .semibold)
        hostField.placeholderString = "example.com"
        let latTitle = NSTextField(labelWithString: PreviewCopy.t("location.latitude", "纬度 (-90…90)", "Latitude (-90…90)"))
        let lonTitle = NSTextField(labelWithString: PreviewCopy.t("location.longitude", "经度 (-180…180)", "Longitude (-180…180)"))
        let defaultLocation = LocationOverrideStore.defaultLocation
        latitudeField.placeholderString = String(defaultLocation.latitude)
        longitudeField.placeholderString = String(defaultLocation.longitude)
        searchField.placeholderString = PreviewCopy.t("location.search.placeholder", "搜索城市或地址", "Search city or address")
        searchButton.title = PreviewCopy.t("location.search", "查找", "Search")
        searchButton.applySubtleStyle()
        searchButton.font = .systemFont(ofSize: 11.5, weight: .semibold)
        searchButton.target = self
        searchButton.action = #selector(searchPlace)
        let searchBox = PreviewForm.inputBox(for: searchField, width: 220)
        let hostBox = PreviewForm.inputBox(for: hostField, width: 220)
        let latitudeBox = PreviewForm.inputBox(for: latitudeField, width: 220)
        let longitudeBox = PreviewForm.inputBox(for: longitudeField, width: 220)
        let searchRow = NSStackView(views: [searchBox, searchButton])
        searchRow.orientation = .horizontal
        searchRow.alignment = .centerY
        searchRow.spacing = 7
        enabledSwitch.state = .on
        let enabledLabel = NSTextField(labelWithString: PreviewCopy.t("location.enabled", "对此站点启用", "Enable for this site"))

        let save = NSButton(title: PreviewCopy.t("location.save", "保存站点", "Save Site"),
                            target: self, action: #selector(saveSite))
        save.applyPrimaryStyle()
        save.keyEquivalent = "\r"
        let remove = NSButton(title: PreviewCopy.t("location.remove", "清除所选", "Remove Selected"),
                              target: self, action: #selector(removeSelected))
        remove.applySubtleStyle()
        let saveDefault = NSButton(title: PreviewCopy.t("location.saveDefault", "将当前坐标设为默认", "Use Current as Default"),
                                   target: self, action: #selector(saveDefaultLocation))
        saveDefault.applySubtleStyle()
        let close = NSButton(title: PreviewCopy.t("done", "完成", "Done"),
                             target: self, action: #selector(closeWindow))
        close.applySubtleStyle()
        close.keyEquivalent = "\u{1b}"

        let form = NSStackView(views: [searchRow, title, hostBox, latTitle, latitudeBox,
                                       lonTitle, longitudeBox, enabledLabel, enabledSwitch])
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 7
        form.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .systemFont(ofSize: 10.5)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 0
        statusLabel.preferredMaxLayoutWidth = 250
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let right = NSStackView(views: [form, save, saveDefault, remove, statusLabel])
        right.orientation = .vertical
        right.alignment = .leading
        right.spacing = 11
        right.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(listScroll)
        content.addSubview(right)
        NSLayoutConstraint.activate([
            listScroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            listScroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            listScroll.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -62),
            listScroll.widthAnchor.constraint(equalToConstant: 280),
            right.leadingAnchor.constraint(equalTo: listScroll.trailingAnchor, constant: 22),
            right.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -18),
            right.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            save.widthAnchor.constraint(greaterThanOrEqualToConstant: 100),
            statusLabel.widthAnchor.constraint(equalToConstant: 245)
        ])

        let bottom = NSStackView(views: [close])
        bottom.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(bottom)
        NSLayoutConstraint.activate([
            bottom.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16)
        ])
        tableView.target = self
        tableView.action = #selector(selectionChanged)
    }

    private func reload(select host: String?) {
        hosts = LocationOverrideStore.all.keys.sorted()
        tableView.reloadData()
        let target = host ?? selectedHost
        if let target, let row = hosts.firstIndex(of: target) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        selectionChanged()
    }

    @objc private func selectionChanged() {
        let row = tableView.selectedRow
        guard row >= 0, hosts.indices.contains(row) else { return }
        let host = hosts[row]
        selectedHost = host
        hostField.stringValue = host
        if let value = LocationOverrideStore.all[host] {
            latitudeField.stringValue = String(value.latitude)
            longitudeField.stringValue = String(value.longitude)
            enabledSwitch.state = value.enabled ? .on : .off
        }
    }

    @objc private func saveSite() {
        let latText = latitudeField.stringValue.trimmingCharacters(in: .whitespaces)
        let lonText = longitudeField.stringValue.trimmingCharacters(in: .whitespaces)
        do {
            let latitude = try Self.coordinate(latText, fallback: LocationOverrideStore.defaultLocation.latitude)
            let longitude = try Self.coordinate(lonText, fallback: LocationOverrideStore.defaultLocation.longitude)
            let value = try SiteLocationOverride(latitude: latitude, longitude: longitude,
                                                 enabled: enabledSwitch.state == .on)
            try LocationOverrideStore.set(value, for: hostField.stringValue)
            let host = LocationOverrideStore.normalizeHost(hostField.stringValue)
            selectedHost = host
            statusLabel.stringValue = PreviewCopy.t("location.saved", "已保存。重新加载网页后生效。", "Saved. Reload the website to apply.")
            reload(select: host)
            NotificationCenter.default.post(name: .pinbarWebConfigChanged, object: nil)
        } catch LocationOverrideError.invalidCoordinate {
            showInvalidCoordinate()
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
    }

    @objc private func searchPlace() {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        geocoder.cancelGeocode()
        searchButton.isEnabled = false
        statusLabel.stringValue = PreviewCopy.t("location.searching", "正在查找地点…", "Searching…")
        geocoder.geocodeAddressString(query) { [weak self] placemarks, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.searchButton.isEnabled = true
                if let error {
                    self.statusLabel.stringValue = error.localizedDescription
                    return
                }
                guard let coordinate = placemarks?.first?.location?.coordinate,
                      (try? SiteLocationOverride(latitude: coordinate.latitude,
                                                 longitude: coordinate.longitude)) != nil else {
                    self.statusLabel.stringValue = PreviewCopy.t("location.search.empty", "未找到有效地点，请手动输入坐标。", "No valid place found; enter coordinates manually.")
                    return
                }
                self.latitudeField.stringValue = String(coordinate.latitude)
                self.longitudeField.stringValue = String(coordinate.longitude)
                let name = [placemarks?.first?.name, placemarks?.first?.locality,
                            placemarks?.first?.country].compactMap { $0 }.joined(separator: ", ")
                self.statusLabel.stringValue = name.isEmpty
                    ? PreviewCopy.t("location.search.found", "已填入搜索结果坐标。", "Coordinates filled from search result.")
                    : name
            }
        }
    }

    @objc private func saveDefaultLocation() {
        do {
            let latitude = try Self.coordinate(
                latitudeField.stringValue.trimmingCharacters(in: .whitespaces),
                fallback: LocationOverrideStore.defaultLocation.latitude
            )
            let longitude = try Self.coordinate(
                longitudeField.stringValue.trimmingCharacters(in: .whitespaces),
                fallback: LocationOverrideStore.defaultLocation.longitude
            )
            let value = try SiteLocationOverride(latitude: latitude, longitude: longitude)
            try LocationOverrideStore.setDefaultLocation(value)
            latitudeField.placeholderString = String(value.latitude)
            longitudeField.placeholderString = String(value.longitude)
            statusLabel.stringValue = PreviewCopy.t("location.default.saved", "默认位置已保存到当前空间。", "Default location saved for this space.")
        } catch LocationOverrideError.invalidCoordinate {
            showInvalidCoordinate()
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
    }

    private static func coordinate(_ text: String, fallback: Double) throws -> Double {
        guard !text.isEmpty else { return fallback }
        guard let value = Double(text), value.isFinite else {
            throw LocationOverrideError.invalidCoordinate
        }
        return value
    }

    private func showInvalidCoordinate() {
        statusLabel.stringValue = PreviewCopy.t(
            "location.invalidCoordinate",
            "坐标无效：请输入数字，纬度 -90…90、经度 -180…180；只有留空才使用当前默认位置。",
            "Invalid coordinates: enter numbers with latitude -90…90 and longitude -180…180. Only empty fields use the default location."
        )
    }

    @objc private func removeSelected() {
        let host = hostField.stringValue
        do {
            try LocationOverrideStore.remove(for: host)
            selectedHost = nil
            hostField.stringValue = ""
            statusLabel.stringValue = PreviewCopy.t("location.removed", "已清除该站点的位置覆盖。", "The site location override was removed.")
            reload(select: nil)
            NotificationCenter.default.post(name: .pinbarWebConfigChanged, object: nil)
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
    }

    @objc private func closeWindow() { window?.close() }

    func numberOfRows(in tableView: NSTableView) -> Int { hosts.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("hostCell")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTextField
            ?? NSTextField(labelWithString: "")
        cell.identifier = identifier
        cell.font = .systemFont(ofSize: 11.5)
        cell.stringValue = hosts[row]
        return cell
    }
}