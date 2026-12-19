import AppKit

/// 从本应用拖出的文件。
///
/// SwiftUI 拖动文件时常常先把每个文件拷贝进 ~/Library/Caches/com.apple.SwiftUI.Drag-<UUID>/，拖动剪贴板里放的是副本的路径。
/// 接收方“移动”的就成了副本，原文件原地不动，看起来像是拷贝了一份。所以拖动开始时记下拖的是哪些文件，
/// 放下时把副本的路径换回原文件，并删掉 SwiftUI 留下的副本。
@MainActor
enum DragSource {
    private struct Record {
        let url: URL
        let time: Date
    }

    private static var recent: [Record] = []

    static func provider(for url: URL) -> NSItemProvider {
        record([url])
        return NSItemProvider(object: url as NSURL)
    }

    /// 记下正在拖动的文件（拖动开始时由列表行和网格格子调用）。
    static func record(_ urls: [URL]) {
        let now = Date()
        recent.removeAll { now.timeIntervalSince($0.time) > 600 || urls.contains($0.url) }
        recent.append(contentsOf: urls.map { Record(url: $0, time: now) })
        if recent.count > 2000 { recent.removeFirst(recent.count - 2000) }
    }

    /// SwiftUI 为拖动做的副本：所在文件夹名为 com.apple.SwiftUI.Drag-…
    static func isDragCopy(_ url: URL) -> Bool {
        url.deletingLastPathComponent().lastPathComponent.hasPrefix("com.apple.SwiftUI.Drag-")
    }

    /// 把放下的路径里 SwiftUI 的副本换回原文件。返回换好的路径，以及可以删掉的副本。
    /// 找不到原文件（比如副本来自别的应用）时保留副本路径，此时拖放仍按副本处理。
    static func resolve(_ urls: [URL]) -> (urls: [URL], copies: [URL]) {
        var used = Set<URL>()
        var copies: [URL] = []
        let resolved = urls.map { url -> URL in
            guard isDragCopy(url) else { return url }
            let name = url.lastPathComponent
            let size = fileSize(url)
            let candidates = recent.reversed().map(\.url).filter {
                $0.lastPathComponent == name && !used.contains($0) && FileManager.default.fileExists(atPath: $0.path)
            }
            guard let original = candidates.first(where: { fileSize($0) == size }) ?? candidates.first else { return url }
            used.insert(original)
            copies.append(url)
            return original
        }
        return (resolved, copies)
    }

    /// 删掉 SwiftUI 的副本及其所在的临时文件夹。
    static func discard(_ copies: [URL]) {
        let fm = FileManager.default
        for copy in copies where isDragCopy(copy) {
            try? fm.removeItem(at: copy.deletingLastPathComponent())
        }
    }

    private static func fileSize(_ url: URL) -> Int? {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        return values?.isDirectory == true ? -1 : values?.fileSize
    }
}
