import AppKit

/// 一次文件操作造成的变化：移动（含重命名、移到废纸篓）与新建（拷贝、复制副本、新建文件夹、压缩）。
struct FileChange: Sendable {
    struct Move: Sendable {
        var from: URL
        var to: URL
    }

    var moves: [Move] = []
    var created: [URL] = []

    var isEmpty: Bool { moves.isEmpty && created.isEmpty }
}

/// 在后台线程执行的文件操作中逐项记录变化；中途出错时，已完成的部分仍可撤销。
final class FileChangeRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var change = FileChange()

    func moved(_ from: URL, to: URL) { lock.withLock { change.moves.append(.init(from: from, to: to)) } }
    func created(_ url: URL) { lock.withLock { change.created.append(url) } }
    var result: FileChange { lock.withLock { change } }
}

/// 文件操作的撤销 / 重做（⌘Z / ⇧⌘Z），登记在主窗口的 UndoManager 上，
/// 因此“编辑”菜单会显示“撤销重命名”等标题；正在编辑文本时 ⌘Z 仍先撤销输入。
@MainActor
final class FileUndo {
    static let shared = FileUndo()

    private var manager: UndoManager? { WorkspaceState.shared.mainWindow?.undoManager }

    func record(_ change: FileChange, actionName: String) {
        guard !change.isEmpty, let manager else { return }
        manager.registerUndo(withTarget: self) { $0.revert(change, actionName: actionName) }
        manager.setActionName(actionName)
    }

    /// 还原一次变化，并把它的逆操作登记为重做（撤销期间登记的操作会进入重做栈）。
    private func revert(_ change: FileChange, actionName: String) {
        let fm = FileManager.default
        var inverse = FileChange()
        var restored: [URL] = []
        do {
            // 按相反顺序把移动过的项目放回原处
            for move in change.moves.reversed() {
                try fm.moveItem(at: move.to, to: move.from)
                inverse.moves.append(.init(from: move.to, to: move.from))
                restored.append(move.from)
            }
            // 新建的项目移到废纸篓（而非直接删除），重做时再从废纸篓放回
            for url in change.created {
                var trashed: NSURL?
                try fm.trashItem(at: url, resultingItemURL: &trashed)
                if let trashed { inverse.moves.append(.init(from: url, to: trashed as URL)) }
            }
        } catch {
            FileOps.present(error)
        }
        record(inverse, actionName: actionName)
        refreshPanes(selecting: restored)
    }

    private func refreshPanes(selecting urls: [URL]) {
        for pane in WorkspaceState.shared.visiblePanes {
            let target = urls.first { $0.deletingLastPathComponent().path == pane.currentFolder?.path }
            pane.reload(selecting: target)
        }
    }
}
