import AppKit

/// 文件操作的撤销 / 重做（⌘Z / ⇧⌘Z），登记在主窗口的 UndoManager 上，
/// 因此“编辑”菜单会显示“撤销重命名”等标题；正在编辑文本时 ⌘Z 仍先撤销输入。
///
/// 还原在后台进行（把大文件移回另一个宗卷可能要很久）。而 UndoManager 要求在撤销的当下就登记重做，
/// 所以先登记一个空位，等还原完成再填入实际做了什么。
@MainActor
final class FileUndo {
    static let shared = FileUndo()

    private final class Entry {
        var change: FileChange
        init(_ change: FileChange = FileChange()) { self.change = change }
    }

    /// 连按几次 ⌘Z 时依次还原：后一步可能依赖前一步的结果
    private var last: Task<Void, Never>?
    private var manager: UndoManager? { WorkspaceState.shared.mainWindow?.undoManager }

    func record(_ change: FileChange, actionName: String) {
        guard !change.isEmpty else { return }
        register(Entry(change), actionName: actionName)
    }

    private func register(_ entry: Entry, actionName: String) {
        guard let manager else { return }
        manager.registerUndo(withTarget: self) { $0.revert(entry, actionName: actionName) }
        manager.setActionName(actionName)
    }

    /// 还原一次变化，并把它的逆操作登记为重做（撤销期间登记的操作会进入重做栈）。
    private func revert(_ entry: Entry, actionName: String) {
        let inverse = Entry()
        register(inverse, actionName: actionName)
        let previous = last
        last = Task {
            await previous?.value
            let change = entry.change
            guard !change.isEmpty else { return }
            var restored: [URL] = []
            let outcome = await FileOperationCenter.shared.run(String(localized: "正在还原“\(actionName)”")) { control in
                FileEngine.revert(change, control: control).outcome
            }
            inverse.change = outcome.change
            for case .moved(_, let to) in outcome.change.steps { restored.append(to) }
            FileOps.present(outcome.failures, of: change.steps.count)
            refreshPanes(selecting: restored)
        }
    }

    private func refreshPanes(selecting urls: [URL]) {
        for pane in WorkspaceState.shared.visiblePanes {
            let target = urls.first { $0.deletingLastPathComponent().path == pane.currentFolder?.path }
            pane.reload(selecting: target)
        }
    }
}
