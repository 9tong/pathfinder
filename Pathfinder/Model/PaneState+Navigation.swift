import AppKit

/// 跳转、前进后退与路径编辑。
extension PaneState {
    // MARK: - 导航

    func navigate(to newLocation: Location, recordHistory: Bool = true, select: URL? = nil) {
        workspace?.activate(id)
        guard newLocation != location else {
            if let select { selectAndReveal(select) }
            return
        }
        if recordHistory {
            history.leave(location)
        }
        enter(newLocation, select: select)
    }

    func goBack() {
        let current = location
        guard let previous = history.goBack(from: current) else { return }
        enter(previous, select: current.url)
    }

    func goForward() {
        guard let next = history.goForward(from: location) else { return }
        enter(next)
    }

    /// 当前文件夹已不存在时，回到仍然存在的最近一层上级。
    func goToNearestExistingFolder() {
        guard var url = currentFolder else { return }
        while url.path != "/", !FileManager.default.fileExists(atPath: url.path) { url = url.deletingLastPathComponent() }
        navigate(to: .folder(url))
    }

    func goUp() {
        guard let url = location.url, url.path != "/" else { return }
        navigate(to: .folder(Self.parent(of: url)), select: url)
    }

    /// App资源库显示在 iCloud 云盘里，它的上层是 iCloud 云盘，而不是磁盘上的容器目录
    static func parent(of url: URL) -> URL {
        KnownPlaces.isAppLibrary(url) ? KnownPlaces.iCloudDrive : url.deletingLastPathComponent()
    }

    func enter(_ newLocation: Location, select: URL? = nil) {
        let wasRecents = location == .recents
        cancelPendingRename()
        renamingURL = nil
        pendingRename = nil
        isEditingPath = false
        location = newLocation
        selection = []
        anchor = nil
        cursor = nil
        pendingSelection = select
        if !searchText.isEmpty { searchText = "" }
        isSearchVisible = false
        folderItems = []
        searchItems = []
        items = []

        // “最近使用”默认按上次打开时间倒序，离开时恢复原排序
        if newLocation == .recents, !wasRecents {
            sortBeforeRecents = (sortField, sortOrder)
            sortField = .dateLastOpened
            sortOrder = .reverse
        } else if wasRecents, newLocation != .recents, let saved = sortBeforeRecents {
            sortField = saved.0
            sortOrder = saved.1
            sortBeforeRecents = nil
        }

        updateBreadcrumbs()
        load()
        persist()
        if let url = newLocation.url { SidebarStore.shared.recordVisit(url) }
    }

    func start() {
        updateBreadcrumbs()
        load()
    }

    // MARK: - 编辑路径

    func beginPathEdit() {
        workspace?.activate(id)
        isEditingPath = true
    }

    func endPathEdit() {
        guard isEditingPath else { return }
        isEditingPath = false
        focusRequest += 1
    }

    /// 前往输入的路径：支持 ~、相对路径（相对当前文件夹）与 file:// 链接；
    /// 指向文件时打开其所在文件夹并选中它。路径不存在时返回 false。
    @discardableResult
    func goToPath(_ raw: String) -> Bool {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        if text.hasPrefix("file://"), let url = URL(string: text) { text = url.path }
        let expanded = (text as NSString).expandingTildeInPath
        let full = expanded.hasPrefix("/") ? expanded : (currentFolder?.appendingPathComponent(expanded).path ?? expanded)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: full, isDirectory: &isDir) else { return false }
        let url = URL(fileURLWithPath: full).standardizedFileURL
        isEditingPath = false
        if isDir.boolValue {
            navigate(to: .folder(url))
        } else {
            navigate(to: .folder(url.deletingLastPathComponent()), select: url)
        }
        focusRequest += 1
        return true
    }

    func requestSearchFocus() {
        isSearchVisible = true
        searchFocusRequest += 1
    }

    func closeSearch() {
        searchText = ""
        isSearchVisible = false
        focusRequest += 1
    }
}
