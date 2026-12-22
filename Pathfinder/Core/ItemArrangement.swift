import Foundation

/// 决定列表里显示哪些条目、按什么顺序。
struct ItemArrangement {
    var filter = ""
    var showsHidden = false
    var foldersFirst = true
    var sort = FileSortComparator(.name)

    func apply(to items: [FileItem]) -> [FileItem] {
        var shown = items
        if !filter.isEmpty { shown = shown.filter { $0.displayName.localizedCaseInsensitiveContains(filter) } }
        if !showsHidden { shown = shown.filter { !$0.isHidden } }
        guard foldersFirst else { return shown.sorted(using: sort) }
        return shown.filter(\.isDirectory).sorted(using: sort) + shown.filter { !$0.isDirectory }.sorted(using: sort)
    }
}

/// 键盘移动选择：从锚点到目标之间的全部条目。往回走时范围随之缩小。
enum SelectionRange {
    static func indices(anchor: Int, target: Int) -> ClosedRange<Int> { min(anchor, target)...max(anchor, target) }
}
