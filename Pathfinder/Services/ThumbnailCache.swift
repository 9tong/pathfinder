import AppKit
import QuickLookThumbnailing

/// 图标与 Quick Look 缩略图缓存。
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()

    private let icons = NSCache<NSString, NSImage>()
    private let thumbnails = NSCache<NSString, NSImage>()
    /// 生成失败的稍后再试：可能只是文件还没写完，或当时系统正忙
    private var failures: [String: Date] = [:]
    private let retryInterval: TimeInterval = 30

    private init() {
        icons.countLimit = 4000
        thumbnails.countLimit = 1500
    }

    func icon(for url: URL) -> NSImage {
        let key = url.path as NSString
        if let image = icons.object(forKey: key) { return image }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        icons.setObject(image, forKey: key)
        return image
    }

    func cachedThumbnail(for url: URL, side: CGFloat, version: Date?) -> NSImage? {
        thumbnails.object(forKey: key(url, side, version) as NSString)
    }

    func thumbnail(for url: URL, side: CGFloat, scale: CGFloat, version: Date?) async -> NSImage? {
        let k = key(url, side, version)
        if let image = thumbnails.object(forKey: k as NSString) { return image }
        if let failed = failures[k], Date().timeIntervalSince(failed) < retryInterval { return nil }
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: side, height: side), scale: scale,
            representationTypes: .thumbnail)
        do {
            let rep = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            let image = rep.nsImage
            thumbnails.setObject(image, forKey: k as NSString)
            failures[k] = nil
            return image
        } catch {
            if failures.count > 2000 { failures.removeAll() }
            failures[k] = Date()
            return nil
        }
    }

    func invalidate(_ url: URL) {
        icons.removeObject(forKey: url.path as NSString)
    }

    private func key(_ url: URL, _ side: CGFloat, _ version: Date?) -> String {
        "\(url.path)#\(Int(side))#\(Int(version?.timeIntervalSince1970 ?? 0))"
    }
}
