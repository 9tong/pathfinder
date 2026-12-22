import Foundation

/// SwiftUI 拖动文件时做的临时副本。
///
/// 它常常先把每个文件拷贝进 ~/Library/Caches/com.apple.SwiftUI.Drag-<UUID>/，拖动剪贴板里放的是副本的路径。
/// 接收方“移动”的就成了副本，原文件原地不动，看起来像是拷贝了一份。放下时要把副本的路径换回原文件。
enum DragCopies {
    /// 所在文件夹名为 com.apple.SwiftUI.Drag-… 的就是这种副本（也可能是别的 SwiftUI 应用做的）
    static func isDragCopy(_ url: URL) -> Bool {
        url.deletingLastPathComponent().lastPathComponent.hasPrefix("com.apple.SwiftUI.Drag-")
    }

    /// 把副本换回原文件。`originals` 是这次从本应用拖出的文件；名字和大小都对得上才换，
    /// 对不上的（例如来自别的应用）保留副本路径，按普通文件处理。
    static func resolve(_ urls: [URL], originals: [URL]) -> (urls: [URL], copies: [URL]) {
        var used = Set<URL>()
        var copies: [URL] = []
        let resolved = urls.map { url -> URL in
            guard isDragCopy(url), let size = fileSize(url),
                  let original = originals.first(where: {
                      $0.lastPathComponent == url.lastPathComponent && !used.contains($0) && fileSize($0) == size
                  }) else { return url }
            used.insert(original)
            copies.append(url)
            return original
        }
        return (resolved, copies)
    }

    /// 删掉副本及其所在的临时文件夹。
    static func discard(_ copies: [URL]) {
        for copy in copies where isDragCopy(copy) {
            try? FileManager.default.removeItem(at: copy.deletingLastPathComponent())
        }
    }

    /// 文件夹返回 -1；不存在时为 nil
    private static func fileSize(_ url: URL) -> Int? {
        // 重新建一个 URL：避免读到 URL 对象里缓存的旧值
        let fresh = URL(fileURLWithPath: url.path)
        guard let values = try? fresh.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]) else { return nil }
        return values.isDirectory == true ? -1 : values.fileSize
    }
}
