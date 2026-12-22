import AppKit
import Observation

struct Crumb: Identifiable, Hashable {
    let url: URL
    let title: String
    var id: URL { url }
}

/// 单个浏览面板的状态。行为按职责分在几个扩展里：
/// Navigation（跳转、路径）、Loading（读取、搜索、排序）、Selection（选择、重命名）、Actions（打开、文件操作、拖放）。
@MainActor
@Observable
final class PaneState: Identifiable {
    let id: Int
    @ObservationIgnored weak var workspace: WorkspaceState?

    // 位置与历史
    var location: Location
    var breadcrumbs: [Crumb] = []
    var history = NavigationHistory()

    // 条目
    var items: [FileItem] = []
    var folderItems: [FileItem] = []
    var searchItems: [FileItem] = []
    var isLoading = false
    var loadError: LoadError?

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
    var sortField: SortField
    var sortOrder: SortOrder
    @ObservationIgnored var sortBeforeRecents: (SortField, SortOrder)?
    @ObservationIgnored var gridColumns = 1

    // 搜索
    var searchText = "" { didSet { if oldValue != searchText { searchDidChange() } } }
    var searchScope: SearchScope = .currentFolder { didSet { if oldValue != searchScope { searchDidChange() } } }
    var isSearchVisible = false
    /// 路径栏处于可编辑状态
    var isEditingPath = false
    var searchFocusRequest = 0
    var isSearching = false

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
    var renamingURL: URL?
    /// 按下鼠标时的选择与面板是否已是活动面板（由 InputRouter 记录），用于判断“点按已选中的项目”
    @ObservationIgnored var selectionAtMouseDown: Set<URL> = []
    @ObservationIgnored var mouseDownInActivePane = false
    @ObservationIgnored var renameTask: Task<Void, Never>?
    /// 新建文件夹后，等它出现在列表里再进入重命名
    @ObservationIgnored var pendingRename: URL?
    var focusRequest = 0

    // 内容来源
    @ObservationIgnored var feed: FolderFeed?
    @ObservationIgnored var searchTask: Task<Void, Never>?
    /// Spotlight 结果要在后台转换，可能晚到：只采用最新一次的
    @ObservationIgnored var ingestCounter = 0
    /// 列表视图是否显示着“上次打开日期”列
    @ObservationIgnored var showsLastOpenedColumn = false
    @ObservationIgnored var spotlight: SpotlightQuery?
    @ObservationIgnored var searchQuery: SpotlightQuery?
    @ObservationIgnored var pendingSelection: URL?
    /// 载入后要一并选中的其他项目（如一次粘贴进来的多个文件）；滚动定位仍以 pendingSelection 为准
    @ObservationIgnored var pendingSelectionGroup: [URL] = []
    @ObservationIgnored var typeSelectBuffer = ""
    @ObservationIgnored var typeSelectTime = Date.distantPast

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

    /// 当前是否用得到“上次打开日期”
    var needsLastOpened: Bool { location == .recents || sortField == .dateLastOpened || showsLastOpenedColumn }

    // MARK: - 派生属性

    var canGoBack: Bool { !history.back.isEmpty }
    var canGoForward: Bool { !history.forward.isEmpty }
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

    // MARK: - 持久化

    func persist() {
        let d = UserDefaults.standard
        d.set(location.storageValue, forKey: "pane.\(id).location")
        d.set(viewMode.rawValue, forKey: "pane.\(id).viewMode")
        d.set(Double(thumbnailSize), forKey: "pane.\(id).thumbnailSize")
        if location != .recents {
            d.set(sortField.rawValue, forKey: "pane.\(id).sortField")
            d.set(sortOrder == .forward, forKey: "pane.\(id).sortAscending")
        }
    }

    func updateBreadcrumbs() {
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
