import AppKit
import Observation

struct Crumb: Identifiable, Hashable {
    let url: URL
    let title: String
    var id: URL { url }
}

/// 单个浏览面板的全部状态：位置、历史、条目、选择、显示方式、排序与搜索。
@MainActor
@Observable
final class PaneState: Identifiable {
    let id: Int
    @ObservationIgnored weak var workspace: WorkspaceState?

    // 位置与历史
    private(set) var location: Location
    private(set) var breadcrumbs: [Crumb] = []
    private(set) var backStack: [Location] = []
    private(set) var forwardStack: [Location] = []

    // 条目
    private(set) var items: [FileItem] = []
    private var folderItems: [FileItem] = []
    private var searchItems: [FileItem] = []
    private(set) var isLoading = false
    private(set) var loadError: LoadError?

    // 选择
    var selection: Set<URL> = [] {
        didSet { if oldValue != selection { selectionDidChange() } }
    }
    @ObservationIgnored var anchor: URL?
    @ObservationIgnored var cursor: URL?
    var scrollTarget: URL?

    // 显示
    var viewMode: ViewMode { didSet { persist() } }
    var thumbnailSize: CGFloat { didSet { persist() } }
    private(set) var sortField: SortField
    private(set) var sortOrder: SortOrder
    @ObservationIgnored private var sortBeforeRecents: (SortField, SortOrder)?
    @ObservationIgnored var gridColumns = 1

    // 搜索
    var searchText = "" { didSet { if oldValue != searchText { searchDidChange() } } }
    var searchScope: SearchScope = .currentFolder { didSet { if oldValue != searchScope { searchDidChange() } } }
    var isSearchVisible = false
    /// 路径栏处于可编辑状态
    var isEditingPath = false
    var searchFocusRequest = 0
    private(set) var isSearching = false

    var isDropTargeted = false
    /// 拖动经过的文件夹（或路径栏的一级）：松手就放进它；nil 表示放进当前文件夹
    var dropTargetFolder: URL?
    /// 图标/缩略图视图中各格子、路径栏各级在窗口中的位置（左上角为原点），用于判断拖放落点
    @ObservationIgnored var cellFrames: [URL: CGRect] = [:]
    /// 路径栏会同时备着几种长短不同的排法（只显示放得下的那种），记下是哪个按钮报的位置，消失时只删自己的
    @ObservationIgnored var crumbFrames: [URL: (frame: CGRect, owner: UUID)] = [:]
    /// 面板拖放区域左上角在窗口中的位置：拖放回调给的是相对它的坐标
    @ObservationIgnored var dropAreaOrigin: CGPoint = .zero

    // 就地重命名
    private(set) var renamingURL: URL?
    /// 按下鼠标时的选择与面板是否已是活动面板（由 InputRouter 记录），用于判断“点按已选中的项目”
    @ObservationIgnored var selectionAtMouseDown: Set<URL> = []
    @ObservationIgnored var mouseDownInActivePane = false
    @ObservationIgnored private var renameTask: Task<Void, Never>?
    /// 新建文件夹后，等它出现在列表里再进入重命名
    @ObservationIgnored private var pendingRename: URL?
    var focusRequest = 0

    @ObservationIgnored private var watcher: DirectoryWatcher?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var refreshScheduled = false
    @ObservationIgnored private var lastRefreshStart = Date.distantPast
    /// 每次读取目录取一个递增序号；只采用比当前显示更新的读取结果。
    /// 否则先开始、后完成的读取（如删除前触发的监听刷新）会用旧列表覆盖新列表，界面看起来就像操作没生效。
    @ObservationIgnored private var readCounter = 0
    @ObservationIgnored private var appliedRead = 0
    @ObservationIgnored private var spotlight: SpotlightQuery?
    @ObservationIgnored private var searchQuery: SpotlightQuery?
    @ObservationIgnored private var pendingSelection: URL?
    /// 载入后要一并选中的其他项目（如一次粘贴进来的多个文件）；滚动定位仍以 pendingSelection 为准
    @ObservationIgnored private var pendingSelectionGroup: [URL] = []
    @ObservationIgnored private var typeSelectBuffer = ""
    @ObservationIgnored private var typeSelectTime = Date.distantPast

    init(id: Int, defaultLocation: Location) {
        self.id = id
        let d = UserDefaults.standard
        location = d.string(forKey: "pane.\(id).location").flatMap(Location.init(storageValue:)) ?? defaultLocation
        viewMode = d.string(forKey: "pane.\(id).viewMode").flatMap(ViewMode.init(rawValue:)) ?? .list
        let size = d.double(forKey: "pane.\(id).thumbnailSize")
        thumbnailSize = size > 0 ? size : 104
        sortField = d.string(forKey: "pane.\(id).sortField").flatMap(SortField.init(storage:)) ?? .name
        sortOrder = d.object(forKey: "pane.\(id).sortAscending") as? Bool == false ? .reverse : .forward
    }

    // MARK: - 派生属性

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }
    var canGoUp: Bool {
        guard let url = location.url else { return false }
        return url.path != "/"
    }
    var currentFolder: URL? { location.url }
    var isRecursiveSearch: Bool { searchScope == .subfolders && !trimmedSearch.isEmpty && location.url != nil }
    var trimmedSearch: String { searchText.trimmingCharacters(in: .whitespaces) }

    var selectedItems: [FileItem] { items.filter { selection.contains($0.url) } }
    var selectedURLs: [URL] { selectedItems.map(\.url) }

    func item(for url: URL) -> FileItem? { items.first { $0.url == url } }

    /// 右键某个条目时作用的对象：若该条目在选择内则作用于整个选择，否则只作用于它。
    func targets(for item: FileItem) -> [FileItem] {
        selection.contains(item.url) ? selectedItems : [item]
    }

    func targets(for urls: Set<URL>) -> [FileItem] {
        items.filter { urls.contains($0.url) }
    }

    var sortComparators: [FileSortComparator] {
        get { [FileSortComparator(sortField, order: sortOrder)] }
        set {
            guard let first = newValue.first else { return }
            setSort(first.field, order: first.order)
        }
    }

    // MARK: - 导航

    func navigate(to newLocation: Location, recordHistory: Bool = true, select: URL? = nil) {
        workspace?.activate(id)
        guard newLocation != location else {
            if let select { selectAndReveal(select) }
            return
        }
        if recordHistory {
            backStack.append(location)
            if backStack.count > 100 { backStack.removeFirst() }
            forwardStack.removeAll()
        }
        enter(newLocation, select: select)
    }

    func goBack() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(location)
        enter(previous, select: location.url)
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(location)
        enter(next)
    }

    func goUp() {
        guard let url = location.url, url.path != "/" else { return }
        navigate(to: .folder(Self.parent(of: url)), select: url)
    }

    /// App资源库显示在 iCloud 云盘里，它的上层是 iCloud 云盘，而不是磁盘上的容器目录
    private static func parent(of url: URL) -> URL {
        KnownPlaces.isAppLibrary(url) ? KnownPlaces.iCloudDrive : url.deletingLastPathComponent()
    }

    private func enter(_ newLocation: Location, select: URL? = nil) {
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

    // MARK: - 加载

    func reload() { load(keepSelection: true) }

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

    private func load(keepSelection: Bool = false) {
        loadTask?.cancel()
        refreshTask?.cancel()
        refreshScheduled = false
        spotlight?.stop()
        spotlight = nil
        watcher = nil
        loadError = nil
        isLoading = true

        switch location {
        case .folder(let url):
            readCounter += 1
            let read = readCounter
            loadTask = Task { [weak self] in
                let result = await Task.detached(priority: .userInitiated) {
                    DirectoryLoader.load(url)
                }.value
                guard let self, !Task.isCancelled, self.location == .folder(url) else { return }
                guard read > self.appliedRead else {
                    self.isLoading = false
                    return
                }
                self.appliedRead = read
                switch result {
                case .success(let items):
                    self.folderItems = items
                case .failure(let error):
                    self.folderItems = []
                    self.loadError = error
                }
                self.isLoading = false
                self.rebuild()
                self.applyPendingSelection()
            }
            watcher = DirectoryWatcher(url: url) { [weak self] in self?.scheduleRefresh() }
        case .recents:
            spotlight = SpotlightQuery.recents { [weak self] urls in
                self?.ingest(urls) { items in
                    self?.folderItems = items
                    self?.isLoading = false
                }
            }
        }
    }

    /// 目录变化后去抖刷新，保留当前选择。
    /// 变化后 0.3 秒刷新；持续变化时（如正在下载的文件）最多每秒刷新一次，大文件夹不至于不停重读。
    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        let wait = max(0.3, 1.0 - Date().timeIntervalSince(lastRefreshStart))
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled else { return }
            self.refreshScheduled = false
            self.lastRefreshStart = Date()
            guard case .folder(let url) = self.location else { return }
            self.readCounter += 1
            let read = self.readCounter
            let result = await Task.detached(priority: .utility) { DirectoryLoader.load(url) }.value
            guard !Task.isCancelled, self.location == .folder(url), read > self.appliedRead else { return }
            self.appliedRead = read
            if case .success(let items) = result {
                self.folderItems = items
                self.rebuild()
                self.applyPendingSelection()
            }
        }
    }

    /// 将 Spotlight 返回的 URL 在后台转换为 FileItem。
    private func ingest(_ urls: [URL], apply: @escaping @MainActor ([FileItem]) -> Void) {
        Task { [weak self] in
            let items = await Task.detached(priority: .userInitiated) { DirectoryLoader.makeItems(urls) }.value
            guard self != nil else { return }
            apply(items)
            self?.rebuild()
        }
    }

    // MARK: - 排序 / 过滤

    func setSort(_ field: SortField, order: SortOrder? = nil) {
        let newOrder = order ?? (field == sortField ? (sortOrder == .forward ? .reverse : .forward) : field.defaultOrder)
        guard field != sortField || newOrder != sortOrder else { return }
        sortField = field
        sortOrder = newOrder
        rebuild()
        persist()
    }

    func rebuild() {
        let showHidden = workspace?.showHidden ?? false
        let foldersFirst = (workspace?.foldersFirst ?? true) && location != .recents
        var base: [FileItem]
        if isRecursiveSearch {
            base = searchItems
        } else {
            base = folderItems
            let query = trimmedSearch
            if !query.isEmpty {
                base = base.filter { $0.displayName.localizedCaseInsensitiveContains(query) }
            }
        }
        if !showHidden { base = base.filter { !$0.isHidden } }

        let comparator = FileSortComparator(sortField, order: sortOrder)
        if foldersFirst {
            let folders = base.filter(\.isDirectory).sorted(using: comparator)
            let files = base.filter { !$0.isDirectory }.sorted(using: comparator)
            items = folders + files
        } else {
            items = base.sorted(using: comparator)
        }

        let ids = Set(items.map(\.url))
        if !selection.isSubset(of: ids) { selection = selection.intersection(ids) }
    }

    private func searchDidChange() {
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
                self?.ingest(urls) { items in
                    guard let self, self.trimmedSearch == text else { return }
                    self.searchItems = items
                    self.isSearching = false
                }
            }
        }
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
    private func clickStartsRename(on item: FileItem, flags: NSEvent.ModifierFlags) -> Bool {
        return mouseDownInActivePane
            && selectionAtMouseDown == [item.url]
            && flags.intersection([.command, .shift, .option, .control]).isEmpty
    }

    /// 等过双击间隔再进入重命名，期间若发生双击则改为打开。
    private func scheduleRename(_ item: FileItem) {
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

    private static var appIsActive: Bool {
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
        if let newName, newName != item.name { rename(item, to: newName) }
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
            selection.insert(url)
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

    private func applyPendingSelection() {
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

    private func selectionDidChange() {
        if renameTask != nil, selection.count != 1 { cancelPendingRename() }
        if workspace?.activePaneID == id {
            QuickLookController.shared.refreshIfVisible(urls: selectedURLs)
        }
    }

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
            self?.reload(selectingAll: change.created + change.moves.map(\.to))
        }
        if FileOps.pasteboardIsCut {
            // 剪切的文件移走后，剪贴板改指新位置：再按 ⌘V 就是拷贝一份，而不是找不到文件
            FileOps.clearCut()
            FileOps.move(urls, to: dir, result: { change in
                let moved = change.moves.map(\.to)
                if !moved.isEmpty { FileOps.copyToPasteboard(moved) }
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

    func acceptDrop(_ urls: [URL], into folder: URL? = nil) -> Bool {
        guard let dir = folder ?? currentFolder else { return false }
        FileOps.drop(urls, into: dir) { [weak self] in self?.reload() }
        return true
    }

    // MARK: - 持久化

    private func persist() {
        let d = UserDefaults.standard
        d.set(location.storageValue, forKey: "pane.\(id).location")
        d.set(viewMode.rawValue, forKey: "pane.\(id).viewMode")
        d.set(Double(thumbnailSize), forKey: "pane.\(id).thumbnailSize")
        if location != .recents {
            d.set(sortField.rawValue, forKey: "pane.\(id).sortField")
            d.set(sortOrder == .forward, forKey: "pane.\(id).sortAscending")
        }
    }

    private func updateBreadcrumbs() {
        guard case .folder(let url) = location else {
            breadcrumbs = []
            return
        }
        let iCloud = KnownPlaces.iCloudDrive.standardizedFileURL.path
        var crumbs: [Crumb] = []
        var current = url.standardizedFileURL
        for _ in 0..<64 {
            let path = current.path
            if path == iCloud {
                crumbs.append(Crumb(url: current, title: String(localized: "iCloud 云盘")))
                break
            }
            if CloudStorage.isRoot(current) {
                crumbs.append(Crumb(url: current, title: Location.folder(current).title))
                break
            }
            let values = try? current.resourceValues(forKeys: [.isVolumeKey, .volumeLocalizedNameKey])
            if values?.isVolume == true {
                crumbs.append(Crumb(url: current, title: values?.volumeLocalizedName ?? current.lastPathComponent))
                break
            }
            crumbs.append(Crumb(url: current, title: FileManager.default.displayName(atPath: path)))
            if path == "/" { break }
            current = Self.parent(of: current).standardizedFileURL
        }
        breadcrumbs = crumbs.reversed()
    }
}
