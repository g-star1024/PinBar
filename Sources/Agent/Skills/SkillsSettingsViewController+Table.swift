import Cocoa

// MARK: - 技能设置页：表格构建与数据源

extension SkillsSettingsViewController {

    /// 仅构建表格与滚动视图，不激活任何约束（此时尚未加入视图层级）。
    func makeTableScrollView() -> NSScrollView {
        tableView.style = .inset
        tableView.headerView = nil
        tableView.rowHeight = 58
        tableView.usesAutomaticRowHeights = false
        tableView.dataSource = self
        tableView.delegate = self
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("skill"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        let listScroll = NSScrollView()
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        listScroll.hasVerticalScroller = true
        listScroll.borderType = .bezelBorder
        listScroll.documentView = tableView
        return listScroll
    }

    /// listScroll 加入视图层级后调用，统一激活列表区约束。
    func activateTableConstraints(_ listScroll: NSScrollView) {
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyLabel)
        view.addLayoutGuide(detailPaneGuide)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Spacing.l),
            titleLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: Spacing.l),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Spacing.l),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: Spacing.xs),

            importButton.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            importButton.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: Spacing.m),
            rescanButton.leadingAnchor.constraint(equalTo: importButton.trailingAnchor, constant: Spacing.s),
            rescanButton.centerYAnchor.constraint(equalTo: importButton.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: rescanButton.trailingAnchor, constant: Spacing.m),
            statusLabel.centerYAnchor.constraint(equalTo: importButton.centerYAnchor),

            invalidLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            invalidLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Spacing.l),
            invalidLabel.topAnchor.constraint(equalTo: importButton.bottomAnchor, constant: Spacing.s),

            listScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Spacing.l),
            listScroll.topAnchor.constraint(equalTo: invalidLabel.bottomAnchor, constant: Spacing.s),
            listScroll.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -Spacing.l),
            listScroll.widthAnchor.constraint(equalToConstant: Self.listWidth),

            // 详情面板参考线：列表右边 + 列间距，顶边与列表对齐。
            detailPaneGuide.leadingAnchor.constraint(
                equalTo: listScroll.trailingAnchor, constant: Spacing.l),
            detailPaneGuide.trailingAnchor.constraint(
                equalTo: view.trailingAnchor, constant: -Spacing.l),
            detailPaneGuide.topAnchor.constraint(equalTo: listScroll.topAnchor),
            detailPaneGuide.bottomAnchor.constraint(equalTo: listScroll.bottomAnchor),

            emptyLabel.leadingAnchor.constraint(equalTo: listScroll.leadingAnchor, constant: Spacing.m),
            emptyLabel.trailingAnchor.constraint(equalTo: listScroll.trailingAnchor, constant: -Spacing.m),
            emptyLabel.topAnchor.constraint(equalTo: listScroll.topAnchor, constant: Spacing.xl)
        ])
    }
}

// MARK: - NSTableViewDataSource / Delegate

extension SkillsSettingsViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        skills.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < skills.count else { return nil }
        let cell = (tableView.makeView(withIdentifier: SkillRowView.reuseID, owner: self) as? SkillRowView)
            ?? SkillRowView()
        cell.configure(skill: skills[row], row: row, target: self, action: #selector(toggleChanged(_:)))
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = tableView.selectedRow
        guard row >= 0, row < skills.count else { return }
        showDetail(skills[row])
    }
}
