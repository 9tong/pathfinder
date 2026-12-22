import Foundation

/// 一个文件夹的内容来源：读取、监听变化、自动刷新。每次读到新内容（或读不到了）就通知一次。
@MainActor
final class FolderFeed {
    let url: URL
    /// “上次打开日期”要逐个查 Spotlight，占去读取文件夹的大部分时间，用得到时才取
    var includesLastOpened: Bool

    private let onUpdate: (Result<[FileItem], LoadError>) -> Void
    private var watcher: DirectoryWatcher?
    private var readTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var lastRefreshStart = Date.distantPast
    private var isStopped = false
    /// 每次读取目录取一个递增序号；只采用比当前显示更新的读取结果。
    /// 否则先开始、后完成的读取（如删除前触发的监听刷新）会用旧列表覆盖新列表，界面看起来就像操作没生效。
    private var readCounter = 0
    private var appliedRead = 0

    init(url: URL, includesLastOpened: Bool, onUpdate: @escaping (Result<[FileItem], LoadError>) -> Void) {
        self.url = url
        self.includesLastOpened = includesLastOpened
        self.onUpdate = onUpdate
    }

    /// 立即重新读取，并重新开始监听（文件夹可能刚被重新创建）。
    func reload() {
        refreshTask?.cancel()
        refreshTask = nil
        readTask?.cancel()
        readTask = Task { [weak self] in await self?.read(priority: .userInitiated) }
        watcher = DirectoryWatcher(url: url) { [weak self] in
            MainActor.assumeIsolated { self?.scheduleRefresh() }
        }
    }

    func stop() {
        isStopped = true
        readTask?.cancel()
        refreshTask?.cancel()
        watcher = nil
    }

    /// 变化后 0.3 秒刷新；持续变化时（如正在下载的文件）最多每秒刷新一次，大文件夹不至于不停重读。
    private func scheduleRefresh() {
        guard refreshTask == nil, !isStopped else { return }
        let wait = max(0.3, 1.0 - Date().timeIntervalSince(lastRefreshStart))
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled else { return }
            self.refreshTask = nil
            self.lastRefreshStart = Date()
            await self.read(priority: .utility)
        }
    }

    private func read(priority: TaskPriority) async {
        readCounter += 1
        let read = readCounter
        let url = url, includesLastOpened = includesLastOpened
        let result = await Task.detached(priority: priority) {
            DirectoryLoader.load(url, includesLastOpened: includesLastOpened)
        }.value
        guard !isStopped, read > appliedRead else { return }
        appliedRead = read
        // 读不到也要通知：文件夹被删除、宗卷被推出后，不能让界面停在旧内容上
        onUpdate(result)
    }
}
