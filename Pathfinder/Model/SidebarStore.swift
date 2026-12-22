import AppKit
import Observation

struct SidebarEntry: Identifiable, Hashable {
    enum Kind: Hashable { case favorite, cloud, recent, volume, trash }

    let id: String
    let title: String
    let symbol: String
    let location: Location
    let kind: Kind
    var isEjectable = false
    var isAvailable = true
}

/// 侧边栏数据：个人收藏（可增删、排序）、云盘、最近访问、宗卷。
@MainActor
@Observable
final class SidebarStore {
    static let shared = SidebarStore()

    private(set) var favorites: [Location] { didSet { rebuildEntries() } }
    private(set) var recentFolders: [URL] { didSet { rebuildEntries() } }
    private(set) var volumes: [SidebarEntry] = [] { didSet { rebuildEntries() } }
    private var cloudRoots: [URL] = [] { didSet { rebuildEntries() } }
    /// 现在访问不到的收藏与最近访问（宗卷没有连接、已被删除），在后台检查
    private var unavailable: Set<String> = [] { didSet { if oldValue != unavailable { rebuildEntries() } } }
    @ObservationIgnored private var availabilityTask: Task<Void, Never>?
    @ObservationIgnored private var cloudWatcher: DirectoryWatcher?

    // 侧边栏条目只在数据变化时重建：生成标题需要读取文件系统的本地化名称，
    // 不能在每次界面刷新（例如切换活动面板、切换布局）时重复计算。
    private(set) var favoriteEntries: [SidebarEntry] = []
    private(set) var recentEntries: [SidebarEntry] = []
    private(set) var cloud: [SidebarEntry] = []
    let trash = SidebarEntry(id: "trash", title: String(localized: "废纸篓"), symbol: "trash", location: .folder(KnownPlaces.trash), kind: .trash)
    /// 侧边栏背景主题（右键侧边栏 › 侧边栏外观…）
    var theme = SidebarTheme.load() {
        didSet {
            guard theme != oldValue else { return }
            theme.save()
            if let window = WorkspaceState.shared.mainWindow { SidebarCard.apply(in: window) }
        }
    }
    var isThemeEditorPresented = false

    @ObservationIgnored private var entryIDByLocation: [Location: String] = [:]
    @ObservationIgnored private var entriesByID: [String: SidebarEntry] = [:]

    private static var defaultFavorites: [Location] {
        [.recents, .folder(KnownPlaces.home), .folder(KnownPlaces.desktop), .folder(KnownPlaces.documents),
         .folder(KnownPlaces.downloads), .folder(KnownPlaces.applications)]
    }

    init() {
        let d = UserDefaults.standard
        if let saved = d.stringArray(forKey: "favorites") {
            // 不检查是否存在：移动硬盘没插上时，上面的收藏也要留着
            favorites = saved.map(Location.init(favorite:))
        } else {
            // 首次启动：默认位置 + 旧版本“已固定”的文件夹
            let legacy = (d.stringArray(forKey: "pinned") ?? []).compactMap(Location.init(storageValue:))
            favorites = Self.defaultFavorites + legacy.filter { !Self.defaultFavorites.contains($0) }
        }
        recentFolders = (d.stringArray(forKey: "recentFolders") ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) }
        refreshVolumes()
        refreshCloudRoots()
        // 监听不到时（例如 CloudStorage 目录当时还不存在），切回应用时补上
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                SidebarStore.shared.refreshCloudRoots()
                SidebarStore.shared.refreshAvailability()
            }
        }
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    SidebarStore.shared.refreshVolumes()
                    SidebarStore.shared.refreshAvailability()
                }
            }
        }
        rebuildEntries()
        refreshAvailability()
    }

    /// 在后台检查：网络宗卷断线时，查询文件是否存在可能会卡很久。
    private func refreshAvailability() {
        let paths = (favorites.compactMap(\.url) + recentFolders).map(\.path)
        availabilityTask?.cancel()
        availabilityTask = Task {
            let missing = await Task.detached(priority: .utility) {
                Set(paths.filter { !FileManager.default.fileExists(atPath: $0) })
            }.value
            if !Task.isCancelled { unavailable = missing }
        }
    }

    // MARK: - 分组

    private func rebuildEntries() {
        favoriteEntries = favorites.map { location in
            SidebarEntry(id: "fav:\(location.storageValue)", title: location.title,
                         symbol: Self.symbol(for: location), location: location, kind: .favorite,
                         isAvailable: !unavailable.contains(location.url?.path ?? ""))
        }
        cloud = KnownPlaces.iCloudAvailable
            ? [SidebarEntry(id: "cloud:drive", title: String(localized: "iCloud 云盘"), symbol: "icloud",
                            location: .folder(KnownPlaces.iCloudDrive), kind: .cloud)]
            : []
        cloud += cloudRoots.map {
            SidebarEntry(id: "cloud:\($0.path)", title: CloudStorage.title(for: $0, among: cloudRoots), symbol: "cloud",
                         location: .folder($0), kind: .cloud)
        }
        recentEntries = recentFolders.lazy.filter { !self.unavailable.contains($0.path) }.prefix(8).map {
            SidebarEntry(id: "recent:\($0.path)", title: Location.folder($0).title, symbol: "clock.arrow.circlepath",
                         location: .folder($0), kind: .recent)
        }
        // 同一位置可能出现在多个分组中，选中高亮取第一个
        var ids: [Location: String] = [:]
        var byID: [String: SidebarEntry] = [:]
        for entry in favoriteEntries + cloud + recentEntries + volumes + [trash] {
            byID[entry.id] = entry
            let key = entry.location.normalized
            if ids[key] == nil { ids[key] = entry.id }
        }
        entryIDByLocation = ids
        entriesByID = byID
    }

    func entryID(for location: Location) -> String? { entryIDByLocation[location.normalized] }
    func entry(withID id: String) -> SidebarEntry? { entriesByID[id] }

    private static func symbol(for location: Location) -> String {
        guard let url = location.url?.standardizedFileURL else { return "clock" }
        switch url.path {
        case KnownPlaces.home.standardizedFileURL.path: return "house"
        case KnownPlaces.desktop.standardizedFileURL.path: return "menubar.dock.rectangle"
        case KnownPlaces.documents.standardizedFileURL.path: return "doc"
        case KnownPlaces.downloads.standardizedFileURL.path: return "arrow.down.circle"
        case KnownPlaces.applications.standardizedFileURL.path: return "app.dashed"
        case KnownPlaces.iCloudDrive.standardizedFileURL.path: return "icloud"
        default: return CloudStorage.isRoot(url) ? "cloud" : "folder"
        }
    }

    // MARK: - 个人收藏

    func isFavorite(_ url: URL) -> Bool {
        // 按路径比较：目录 URL 可能带或不带末尾斜杠
        let path = url.standardizedFileURL.path
        return favorites.contains { $0.url?.standardizedFileURL.path == path }
    }

    func addFavorite(_ url: URL, at index: Int? = nil) {
        guard !isFavorite(url) else { return }
        favorites.insert(.folder(url.standardizedFileURL), at: min(index ?? favorites.count, favorites.count))
        save()
    }

    func removeFavorite(_ location: Location) {
        let path = location.url?.standardizedFileURL.path
        favorites.removeAll { $0 == location || (path != nil && $0.url?.standardizedFileURL.path == path) }
        save()
    }

    func moveFavorites(from source: IndexSet, to destination: Int) {
        favorites.move(fromOffsets: source, toOffset: destination)
        save()
    }

    func restoreDefaultFavorites() {
        let extras = favorites.filter { !Self.defaultFavorites.contains($0) }
        favorites = Self.defaultFavorites + extras
        save()
    }

    // MARK: - 最近访问

    func recordVisit(_ url: URL) {
        let std = url.standardizedFileURL
        guard recentFolders.first?.path != std.path else { return }
        // 改好再一次赋值：每次赋值都会重建侧边栏条目
        recentFolders = Array(([std] + recentFolders.filter { $0.standardizedFileURL.path != std.path }).prefix(20))
        save()
        refreshAvailability()
    }

    func removeRecent(_ url: URL) {
        recentFolders.removeAll { $0.standardizedFileURL.path == url.standardizedFileURL.path }
        save()
    }

    func clearRecents() {
        recentFolders.removeAll()
        save()
    }

    // MARK: - 云盘

    /// 登录或退出云盘账号时，CloudStorage 里的文件夹会随之增减。
    private func refreshCloudRoots() {
        if cloudWatcher == nil {
            cloudWatcher = DirectoryWatcher(url: CloudStorage.directory) {
                MainActor.assumeIsolated { SidebarStore.shared.refreshCloudRoots() }
            }
        }
        let roots = CloudStorage.roots()
        if roots != cloudRoots { cloudRoots = roots }
    }

    // MARK: - 宗卷

    func refreshVolumes() {
        let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsInternalKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        volumes = urls.compactMap { url in
            let v = try? url.resourceValues(forKeys: Set(keys))
            let name = v?.volumeLocalizedName ?? url.lastPathComponent
            let ejectable = (v?.volumeIsEjectable ?? false) || (v?.volumeIsRemovable ?? false)
            let isInternal = v?.volumeIsInternal ?? false
            return SidebarEntry(id: "volume:\(url.path)", title: name,
                                symbol: isInternal ? "internaldrive" : "externaldrive",
                                location: .folder(url), kind: .volume, isEjectable: ejectable && url.path != "/")
        }
    }

    func eject(_ entry: SidebarEntry) {
        guard let url = entry.location.url else { return }
        // 推出可能要等数据写完，放在后台，免得界面卡住
        Task {
            do {
                try await Task.detached { try NSWorkspace.shared.unmountAndEjectDevice(at: url) }.value
            } catch {
                FileOps.present(error)
            }
        }
    }

    private func save() {
        let d = UserDefaults.standard
        d.set(favorites.map(\.storageValue), forKey: "favorites")
        d.set(recentFolders.map(\.path), forKey: "recentFolders")
    }
}
