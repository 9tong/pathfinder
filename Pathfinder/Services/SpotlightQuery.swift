import Foundation

/// NSMetadataQuery 的轻量封装，用于“最近使用”和子文件夹搜索。
@MainActor
final class SpotlightQuery: NSObject {
    private let query = NSMetadataQuery()
    private let limit: Int
    private let onResults: ([URL]) -> Void

    init(predicate: NSPredicate, scopes: [Any], sortKey: String?, limit: Int, onResults: @escaping ([URL]) -> Void) {
        self.limit = limit
        self.onResults = onResults
        super.init()
        query.predicate = predicate
        query.searchScopes = scopes
        if let sortKey {
            query.sortDescriptors = [NSSortDescriptor(key: sortKey, ascending: false)]
        }
        query.notificationBatchingInterval = 0.25
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(gathered(_:)), name: .NSMetadataQueryDidFinishGathering, object: query)
        nc.addObserver(self, selector: #selector(gathered(_:)), name: .NSMetadataQueryDidUpdate, object: query)
        query.start()
    }

    @objc private func gathered(_ note: Notification) {
        query.disableUpdates()
        defer { query.enableUpdates() }
        let count = min(query.resultCount, limit)
        var urls: [URL] = []
        urls.reserveCapacity(count)
        for i in 0..<count {
            guard let item = query.result(at: i) as? NSMetadataItem,
                  let path = item.value(forAttribute: NSMetadataItemPathKey) as? String else { continue }
            urls.append(URL(fileURLWithPath: path))
        }
        onResults(urls)
    }

    func stop() {
        query.stop()
        NotificationCenter.default.removeObserver(self)
    }

    /// 近 30 天打开过的文稿（不含文件夹与 App），与 Finder“最近使用”一致。
    static func recents(onResults: @escaping ([URL]) -> Void) -> SpotlightQuery {
        let since = Date().addingTimeInterval(-30 * 24 * 3600) as NSDate
        let predicate = NSPredicate(
            format: "kMDItemLastUsedDate >= %@ AND kMDItemContentType != 'public.folder' AND kMDItemContentType != 'com.apple.application-bundle'",
            since)
        return SpotlightQuery(predicate: predicate, scopes: [NSMetadataQueryUserHomeScope],
                              sortKey: "kMDItemLastUsedDate", limit: 300, onResults: onResults)
    }

    /// 按文件名在某目录及其子目录中搜索。
    static func search(_ text: String, in url: URL, onResults: @escaping ([URL]) -> Void) -> SpotlightQuery {
        let predicate = NSPredicate(format: "%K LIKE[cd] %@", NSMetadataItemFSNameKey, "*\(text)*")
        // iCloud 云盘里显示的 App资源库在磁盘上不属于它，要单独列入搜索范围
        let isDrive = url.standardizedFileURL.path == KnownPlaces.iCloudDrive.standardizedFileURL.path
        return SpotlightQuery(predicate: predicate, scopes: isDrive ? [url] + KnownPlaces.appLibraries() : [url],
                              sortKey: nil, limit: 1000, onResults: onResults)
    }
}
