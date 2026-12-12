import Cocoa

// MARK: - 技能设置页：表格构建与数据源

extension SkillsSettingsViewController {

    /// 仅构建表格与滚动视图，不激活任何约束（此时尚未加入视图层级）。
    func makeTableScrollView() -> NSScrollView {
        tableView.style = .plain
        tableView.selectionHighlightStyle = .none
        tableView.headerView = nil
        tableView.rowHeight = 62
        tableView.intercellSpacing = NSSize(width: 0, height: 4)
        tableView.usesAutomaticRowHeights = false
        tableView.dataSource = self
        tableView.delegate = self
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("skill"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        let listScroll = NSScrollView()
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        listScroll.hasVerticalScroller = true
        listScroll.borderType = .noBorder
        listScroll.drawsBackground = false
        listScroll.documentView = tableView
        return listScroll
    }

    /// listScroll 加入视图层级后调用，统一激活列表区约束。
    func activateTableConstraints(_ listScroll: NSScrollView, listCard: SettingsCard) {
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyLabel)
        view.addLayoutGuide(detailPaneGuide)

        NSLayoutConstraint.activate([
            pageHeader.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),
            pageHeader.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            pageHeader.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            statusLabel.topAnchor.constraint(equalTo: pageHeader.bottomAnchor, constant: Spacing.s),

            invalidLabel.leadingAnchor.constraint(equalTo: statusLabel.leadingAnchor),
            invalidLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Spacing.l),
            invalidLabel.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: Spacing.xs),

            listCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Spacing.l),
            listCard.topAnchor.constraint(equalTo: invalidLabel.bottomAnchor, constant: Spacing.s),
            listCard.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -Spacing.l),
            listCard.widthAnchor.constraint(equalToConstant: Self.listWidth),

            // 详情面板参考线：列表右边 + 列间距，顶边与列表对齐。
            detailPaneGuide.leadingAnchor.constraint(
                equalTo: listCard.trailingAnchor, constant: Spacing.l),
            detailPaneGuide.trailingAnchor.constraint(
                equalTo: view.trailingAnchor, constant: -Spacing.l),
            detailPaneGuide.topAnchor.constraint(equalTo: listCard.topAnchor),
            detailPaneGuide.bottomAnchor.constraint(equalTo: listCard.bottomAnchor),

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
        cell.configure(skill: skills[row], row: row,
                       selected: tableView.selectedRow == row,
                       target: self, action: #selector(toggleChanged(_:)))
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        for row in 0..<skills.count {
            (tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? SkillRowView)?
                .setRowSelected(row == tableView.selectedRow)
        }
        let row = tableView.selectedRow
        guard row >= 0, row < skills.count else { return }
        showDetail(skills[row])
    }
}
