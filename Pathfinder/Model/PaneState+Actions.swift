import AppKit

/// 打开、文件操作与拖放。
extension PaneState {
    // MARK: - 打开

    func open(_ targets: [FileItem]) {
        guard !targets.isEmpty else { return }
        var files: [URL] = []
        var folder: URL?
        for item in targets {
            if item.resolvesToDirectory {
                if folder == nil { folder = item.resolvedURL }
            } else {
                files.append(item.url)
            }
        }
        for url in files { NSWorkspace.shared.open(url) }
        if let folder { navigate(to: .folder(folder)) }
    }

    func open(urls: Set<URL>) { open(targets(for: urls)) }
    func openSelection() { open(selectedItems) }

    // MARK: - 文件操作

    func newFolder() {
        guard let dir = currentFolder else { return }
        do {
            let url = try FileOps.createFolder(in: dir)
            pendingSelection = url
            pendingRename = url
            reload()
        } catch {
            FileOps.present(error)
        }
    }

    func beginRenameSelection() {
        guard selection.count == 1, let item = selectedItems.first else { return }
        beginRename(item.url)
    }

    func rename(_ item: FileItem, to newName: String) {
        do {
            let url = try FileOps.rename(item.url, to: newName)
            pendingSelection = url
            ThumbnailCache.shared.invalidate(item.url)
            reload()
        } catch {
            FileOps.present(error)
        }
    }

    func trashSelection() {
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        FileOps.trash(urls) { [weak self] in self?.reload() }
    }

    func deleteSelectionImmediately() {
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        FileOps.deleteImmediately(urls) { [weak self] in self?.reload() }
    }

    func copySelectionToPasteboard() {
        FileOps.copyToPasteboard(selectedURLs)
    }

    func cutSelectionToPasteboard() {
        FileOps.cutToPasteboard(selectedURLs.filter { !KnownPlaces.isProtected($0) })
    }

    /// ⌘V 粘贴（拷贝）；⌥⌘V，或之前用 ⌘X 剪切的，则是移动。粘贴完选中新来的文件。
    func paste(move: Bool) {
        guard let dir = currentFolder else { return }
        let urls = FileOps.pasteboardFileURLs()
        guard !urls.isEmpty else { return }
        let select: @MainActor (FileChange) -> Void = { [weak self] change in
            self?.reload(selectingAll: change.placed)
        }
        if let cut = FileOps.takeCut() {
            // 剪切的文件移走后，剪贴板改指新位置：再按 ⌘V 就是拷贝一份，而不是找不到文件。
            // 取消了、或一个都没移成，就仍算剪切着，可以换个地方再粘贴
            FileOps.move(urls, to: dir, completion: { FileOps.restoreCut(cut) }, result: { change in
                let moved = change.placed
                if !moved.isEmpty, FileOps.takeCut() != nil { FileOps.copyToPasteboard(moved) }
                select(change)
            })
        } else if move {
            FileOps.move(urls, to: dir, result: select)
        } else {
            FileOps.copy(urls, to: dir, result: select)
        }
    }

    /// 拖放落点下的文件夹：路径栏的某一级，或文件视图里的文件夹。落在别处（含文件上）返回 nil，即放进当前文件夹。
    func dropFolder(at location: CGPoint) -> URL? {
        let p = CGPoint(x: dropAreaOrigin.x + location.x, y: dropAreaOrigin.y + location.y)
        if let crumb = crumbFrames.first(where: { $0.value.frame.contains(p) })?.key { return crumb }
        let item: FileItem?
        if viewMode == .list {
            item = InputRouter.shared.listItem(atWindowPoint: p, pane: self)
        } else {
            item = items.first { cellFrames[$0.url]?.contains(p) == true }
        }
        guard let item, item.resolvesToDirectory else { return nil }
        return item.resolvedURL
    }

    /// 放下拖来的内容。forceCopy 与 dragged 是松开鼠标那一刻记下的（见 FileOps.drop）。
    func acceptDrop(_ contents: DropReader.Contents, into dir: URL, forceCopy: Bool, dragged: [URL]) {
        let reload: FileOps.Completion = { [weak self] in self?.reload() }
        if !contents.files.isEmpty {
            FileOps.drop(contents.files, into: dir, forceCopy: forceCopy, dragged: dragged, completion: reload)
        }
        if !contents.received.isEmpty {
            FileOps.importFiles(contents.received, to: dir) {
                if let staging = contents.staging { try? FileManager.default.removeItem(at: staging) }
                reload()
            }
        }
        if contents.unreadable > 0 { FileOps.presentUnreadableDrop(contents.unreadable) }
    }
}
