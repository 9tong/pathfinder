import AppKit

/// 选择、键盘移动与就地重命名。
extension PaneState {
    // MARK: - 选择

    /// 网格视图中点按条目；点按已单独选中的条目会进入重命名。
    func handleClick(on item: FileItem) {
        guard renamingURL != item.url else { return }
        workspace?.activate(id)
        let event = NSApp.currentEvent
        let flags = event?.modifierFlags ?? []
        if (event?.clickCount ?? 1) >= 2 {
            cancelPendingRename()
            open([item])
            return
        }
        if clickStartsRename(on: item, flags: flags) {
            scheduleRename(item)
        } else {
            cancelPendingRename()
        }
        if flags.contains(.command) {
            if selection.contains(item.url) { selection.remove(item.url) } else { selection.insert(item.url) }
            anchor = item.url
        } else if flags.contains(.shift), let anchor,
                  let a = items.firstIndex(where: { $0.url == anchor }),
                  let b = items.firstIndex(where: { $0.url == item.url }) {
            selection = Set(items[min(a, b)...max(a, b)].map(\.url))
        } else {
            selection = [item.url]
            anchor = item.url
        }
        cursor = item.url
    }

    /// 列表视图中按下鼠标时点在某行的“名称”列上（由 InputRouter 对原生表格做命中测试后调用）。
    func handleNameClickInList(_ item: FileItem, event: NSEvent) {
        guard renamingURL != item.url else { return }
        if event.clickCount >= 2 {
            cancelPendingRename()
        } else if clickStartsRename(on: item, flags: event.modifierFlags) {
            scheduleRename(item)
        }
    }

    /// 点按的是“按下鼠标前就已单独选中”的项目，且面板已处于活动状态、未按修饰键。
    func clickStartsRename(on item: FileItem, flags: NSEvent.ModifierFlags) -> Bool {
        return mouseDownInActivePane
            && selectionAtMouseDown == [item.url]
            && flags.intersection([.command, .shift, .option, .control]).isEmpty
    }

    /// 等过双击间隔再进入重命名，期间若发生双击则改为打开。
    func scheduleRename(_ item: FileItem) {
        renameTask?.cancel()
        let url = item.url
        renameTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.05))
            // 鼠标仍按着说明在拖动文件，不进入重命名
            guard let self, !Task.isCancelled, self.selection == [url], Self.appIsActive,
                  NSEvent.pressedMouseButtons & 1 == 0 else { return }
            self.beginRename(url)
        }
    }

    static var appIsActive: Bool {
        #if DEBUG
        if DebugSnapshot.assumeActive { return true }
        #endif
        return NSApp.isActive
    }

    func cancelPendingRename() {
        renameTask?.cancel()
        renameTask = nil
    }

    func beginRename(_ url: URL) {
        cancelPendingRename()
        guard !KnownPlaces.isProtected(url) else { return }
        workspace?.activate(id)
        if selection != [url] { selection = [url] }
        anchor = url
        cursor = url
        scrollTarget = url
        renamingURL = url
    }

    /// 结束就地重命名；`newName` 为 nil 表示取消。
    func finishRename(_ item: FileItem, newName: String?) {
        guard renamingURL == item.url else { return }
        renamingURL = nil
        if let newName, !newName.isEmpty, newName != item.name {
            if newName.contains("/") || newName.contains(":") {
                FileOps.presentInvalidName(newName)
            } else {
                rename(item, to: newName)
            }
        }
        focusRequest += 1
    }

    func clearSelection() {
        workspace?.activate(id)
        selection = []
    }

    func selectAll() {
        selection = Set(items.map(\.url))
    }

    func selectAndReveal(_ url: URL) {
        selection = [url]
        anchor = url
        cursor = url
        scrollTarget = url
    }

    /// 键盘方向键移动选择。dx/dy 以网格单元为单位。
    func moveSelection(dx: Int, dy: Int, extend: Bool) {
        guard !items.isEmpty else { return }
        let columns = viewMode.isGrid ? max(1, gridColumns) : 1
        let current = cursor.flatMap { c in items.firstIndex { $0.url == c } }
            ?? items.lastIndex { selection.contains($0.url) }
        let target: Int
        if let current {
            target = min(max(current + dx + dy * columns, 0), items.count - 1)
        } else {
            target = (dx < 0 || dy < 0) ? items.count - 1 : 0
        }
        let url = items[target].url
        if extend {
            // 从锚点到目标整段选中；往回走时多出来的部分随之取消
            let from = anchor.flatMap { a in selection.contains(a) ? items.firstIndex { $0.url == a } : nil } ?? current ?? target
            anchor = items[from].url
            selection = Set(items[SelectionRange.indices(anchor: from, target: target)].map(\.url))
        } else {
            selection = [url]
            anchor = url
        }
        cursor = url
        scrollTarget = url
    }

    /// 输入文件名开头的字母快速选中。
    func typeSelect(_ characters: String) {
        let now = Date()
        if now.timeIntervalSince(typeSelectTime) > 1.0 { typeSelectBuffer = "" }
        typeSelectTime = now
        typeSelectBuffer += characters.lowercased()
        let prefix = typeSelectBuffer
        if let match = items.first(where: { $0.displayName.lowercased().hasPrefix(prefix) }) {
            selectAndReveal(match.url)
        }
    }

    func applyPendingSelection() {
        if let target = pendingRename, let match = items.first(where: { $0.url.standardizedFileURL.path == target.standardizedFileURL.path }) {
            pendingRename = nil
            pendingSelection = nil
            beginRename(match.url)
            return
        }
        guard let target = pendingSelection else { return }
        if items.contains(where: { $0.url.standardizedFileURL.path == target.standardizedFileURL.path }),
           let match = items.first(where: { $0.url.standardizedFileURL.path == target.standardizedFileURL.path }) {
            selectAndReveal(match.url)
            pendingSelection = nil
            if !pendingSelectionGroup.isEmpty {
                let paths = Set(pendingSelectionGroup.map(\.standardizedFileURL.path))
                selection = Set(items.filter { paths.contains($0.url.standardizedFileURL.path) }.map(\.url))
                pendingSelectionGroup = []
            }
        }
    }

    func selectionDidChange() {
        if renameTask != nil, selection.count != 1 { cancelPendingRename() }
        if workspace?.activePaneID == id {
            QuickLookController.shared.refreshIfVisible(urls: selectedURLs)
        }
    }
}
