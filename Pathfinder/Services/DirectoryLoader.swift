import Foundation

enum LoadError: Error, Equatable {
    case permission(URL)
    case notFound(URL)
    case other(String)
}

enum DirectoryLoader {
    /// 在后台线程读取目录内容；条目的元数据并发获取。
    static func load(_ url: URL, includesLastOpened: Bool = false) -> Result<[FileItem], LoadError> {
        var urls: [URL]
        // 列目录的接口不接受指向文件夹的符号链接：读它的原身，再把条目换回链接下的路径，这样面包屑和上层文件夹仍沿着链接走
        let isLink = (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
        do {
            urls = try FileManager.default.contentsOfDirectory(
                at: isLink ? url.resolvingSymlinksInPath() : url,
                includingPropertiesForKeys: Array(FileItem.resourceKeys),
                options: [])
        } catch let error as NSError {
            return .failure(classify(error, url: url))
        }
        if isLink { urls = urls.map { url.appendingPathComponent($0.lastPathComponent, isDirectory: $0.hasDirectoryPath) } }
        if url.standardizedFileURL.path == KnownPlaces.iCloudDrive.standardizedFileURL.path {
            urls += KnownPlaces.appLibraries()
        }
        return .success(makeItems(urls, includesLastOpened: includesLastOpened))
    }

    static func makeItems(_ urls: [URL], includesLastOpened: Bool = false) -> [FileItem] {
        var results = [FileItem?](repeating: nil, count: urls.count)
        results.withUnsafeMutableBufferPointer { buffer in
            DispatchQueue.concurrentPerform(iterations: urls.count) { i in
                buffer[i] = FileItem(url: urls[i], includeLastOpened: includesLastOpened)
            }
        }
        return results.compactMap { $0 }
    }

    private static func classify(_ error: NSError, url: URL) -> LoadError {
        if error.domain == NSCocoaErrorDomain {
            switch error.code {
            case NSFileReadNoPermissionError: return .permission(url)
            case NSFileReadNoSuchFileError, NSFileNoSuchFileError: return .notFound(url)
            default: break
            }
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSPOSIXErrorDomain,
           underlying.code == Int(EPERM) || underlying.code == Int(EACCES) {
            return .permission(url)
        }
        return .other(error.localizedDescription)
    }
}

/// 监听文件夹的变化，用于实时刷新。用 FSEvents 而不是只盯文件夹本身：文件夹本身只在增删、改名时变化，
/// 文件内容被修改（大小、日期变了）或子文件夹里有增删都察觉不到。只关心两层以内，免得大目录深处的变化引起频繁重载。
final class DirectoryWatcher {
    private var stream: FSEventStreamRef?
    private let root: String
    private let onChange: () -> Void

    init?(url: URL, onChange: @escaping () -> Void) {
        // FSEvents 报告的是真实路径（解析符号链接、保留 /private），用 realpath 取同样的写法来比较
        guard let real = realpath(url.path, nil) else { return nil }
        root = String(cString: real)
        free(real)
        self.onChange = onChange

        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            watcher.handle(list, flags: Array(UnsafeBufferPointer(start: flags, count: count)))
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                           | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(nil, callback, &context, [root] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25, flags) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    private func handle(_ paths: [String], flags: [FSEventStreamEventFlags]) {
        let rescan = UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
                            | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped)
        let prefix = root == "/" ? "/" : root + "/"
        let relevant = zip(paths, flags).contains { path, flag in
            if flag & rescan != 0 || path == root { return true }
            guard path.hasPrefix(prefix) else { return false }
            // 直接子项本身的变化，或子文件夹里一层的增删（Finder 会因此更新子文件夹的日期）
            return path.dropFirst(prefix.count).split(separator: "/").count <= 2
        }
        if relevant { onChange() }
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
