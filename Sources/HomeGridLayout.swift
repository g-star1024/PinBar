import Foundation

enum HomeGridLayout {
    static let collapsedRowCount = 2

    static func visibleCount(total: Int, columns: Int, expanded: Bool) -> Int {
        guard total > 0 else { return 0 }
        let columns = max(1, columns)
        if expanded { return total }
        return min(total, columns * collapsedRowCount)
    }

    static func canExpand(total: Int, columns: Int) -> Bool {
        total > visibleCount(total: total, columns: columns, expanded: false)
    }
}
