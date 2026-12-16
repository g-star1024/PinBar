import Cocoa

// MARK: - NSTableViewDataSource / Delegate

extension SkillsSettingsViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        filteredSkills.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < filteredSkills.count else { return nil }
        let skill = filteredSkills[row]
        let cell = (tableView.makeView(withIdentifier: SkillRowView.reuseID, owner: self) as? SkillRowView)
            ?? SkillRowView()
        cell.configure(skill: skill,
                       selected: tableView.selectedRow == row,
                       target: self,
                       action: #selector(toggleChanged(_:)))
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateVisibleRowSelection()
        handleTableSelectionChange()
    }
}
