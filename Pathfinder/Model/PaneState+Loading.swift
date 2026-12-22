import AppKit

/// 读取文件夹、搜索、排序与筛选。
extension PaneState {
    // MARK: - 加载

    func reload() { load() }

    /// 重新加载，并在载入后选中这些项目（如刚粘贴进来的文件）。
    func reload(selectingAll urls: [URL]) {
        guard let first = urls.first else { return reload() }
        pendingSelection = first
        pendingSelectionGroup = urls
        reload()
    }

    /// 重新加载，并在载入后选中指定项目（如撤销后放回原处的文件）。
    func reload(selecting url: URL?) {
        if let url { pendingSelection = url }
        reload()
    }

    func load() {
        loadError = nil
        isLoading = true
        spotlight?.stop()
        spotlight = nil

        switch location {
        case .folder(let url):
            if feed?.url != url {
                feed?.stop()
                feed = FolderFeed(url: url, includesLastOpened: needsLastOpened) { [weak self] in self?.receive($0) }
            }
            feed?.includesLastOpened = needsLastOpened
            feed?.reload()
            // 搜索结果来自 Spotlight，删除、移动后它要过一会儿才更新；先把已经不在的去掉
            if isRecursiveSearch { ingest(searchItems.map(\.url)) { $0.searchItems = $1 } }
        case .recents:
            feed?.stop()
            feed = nil
            spotlight = SpotlightQuery.recents { [weak self] urls in
                self?.ingest(urls) { pane, items in
                    pane.folderItems = items
                    pane.isLoading = false
                }
            }
        }
    }

    /// 文件夹有了新内容，或者读不到了（被删除、宗卷被推出、没有权限）。
    func receive(_ result: Result<[FileItem], LoadError>) {
        switch result {
        case .success(let items):
            folderItems = items
            loadError = nil
        case .failure(let error):
            folderItems = []
            loadError = error
        }
        isLoading = false
        rebuild()
        applyPendingSelection()
    }

    /// 将 Spotlight 返回的 URL 在后台转换为 FileItem。转换期间若已去了别处、或又来了新结果，就丢弃这一批，
    /// 否则“最近使用”的文件会混进刚打开的文件夹里。
    func ingest(_ urls: [URL], apply: @escaping @MainActor (PaneState, [FileItem]) -> Void) {
        ingestCounter += 1
        let ticket = ingestCounter
        let origin = location, query = trimmedSearch
        let includesLastOpened = needsLastOpened
        Task { [weak self] in
            let items = await Task.detached(priority: .userInitiated) {
                DirectoryLoader.makeItems(urls, includesLastOpened: includesLastOpened)
            }.value
            guard let self, ticket == self.ingestCounter, self.location == origin, self.trimmedSearch == query else { return }
            apply(self, items)
            self.rebuild()
        }
    }

    /// 列表视图显示或隐藏了“上次打开日期”列。
    func setShowsLastOpenedColumn(_ shows: Bool) {
        guard shows != showsLastOpenedColumn else { return }
        let had = needsLastOpened
        showsLastOpenedColumn = shows
        if needsLastOpened, !had { reload() }
    }

    // MARK: - 排序 / 过滤

    func setSort(_ field: SortField, order: SortOrder? = nil) {
        let newOrder = order ?? (field == sortField ? (sortOrder == .forward ? .reverse : .forward) : field.defaultOrder)
        guard field != sortField || newOrder != sortOrder else { return }
        let had = needsLastOpened
        sortField = field
        sortOrder = newOrder
        rebuild()
        persist()
        if needsLastOpened, !had { reload() }
    }

    func rebuild() {
        // 子文件夹搜索的结果已经按名称筛过，不再筛
        let arrangement = ItemArrangement(
            filter: isRecursiveSearch ? "" : trimmedSearch,
            showsHidden: workspace?.showHidden ?? false,
            foldersFirst: (workspace?.foldersFirst ?? true) && location != .recents,
            sort: FileSortComparator(sortField, order: sortOrder))
        items = arrangement.apply(to: isRecursiveSearch ? searchItems : folderItems)

        let ids = Set(items.map(\.url))
        if !selection.isSubset(of: ids) { selection = selection.intersection(ids) }
    }

    func searchDidChange() {
        searchTask?.cancel()
        searchQuery?.stop()
        searchQuery = nil
        guard isRecursiveSearch, let root = location.url else {
            isSearching = false
            searchItems = []
            rebuild()
            return
        }
        let text = trimmedSearch
        isSearching = true
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled else { return }
            self.searchQuery = SpotlightQuery.search(text, in: root) { [weak self] urls in
                self?.ingest(urls) { pane, items in
                    pane.searchItems = items
                    pane.isSearching = false
                }
            }
        }
    }
}
