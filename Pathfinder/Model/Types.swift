import AppKit
import SwiftUI

// MARK: - 位置

enum Location: Hashable, Codable, Sendable {
    case folder(URL)
    case recents

    var url: URL? {
        if case .folder(let u) = self { return u }
        return nil
    }

    /// 用于比较/查表：统一为标准化路径（目录 URL 可能带或不带末尾斜杠）
    var normalized: Location {
        guard case .folder(let u) = self else { return self }
        return .folder(URL(fileURLWithPath: u.standardizedFileURL.path))
    }

    var title: String {
        switch self {
        case .recents: return String(localized: "最近使用")
        case .folder(let url):
            if url.standardizedFileURL.path == KnownPlaces.iCloudDrive.standardizedFileURL.path { return String(localized: "iCloud 云盘") }
            if CloudStorage.isRoot(url) { return CloudStorage.title(for: url, among: CloudStorage.roots()) }
            if url.path == "/" {
                return (try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? "Macintosh HD"
            }
            return FileManager.default.displayName(atPath: url.path)
        }
    }

    /// 持久化用的字符串表示
    var storageValue: String {
        switch self {
        case .recents: "recents:"
        case .folder(let url): url.path
        }
    }

    /// 个人收藏里保存的位置，现在不一定访问得到
    init(favorite s: String) {
        self = s == "recents:" ? .recents : .folder(URL(fileURLWithPath: s, isDirectory: true))
    }

    /// 位置已不存在时返回 nil
    init?(storageValue s: String) {
        if s == "recents:" { self = .recents; return }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: s, isDirectory: &isDir), isDir.boolValue else { return nil }
        self = .folder(URL(fileURLWithPath: s, isDirectory: true))
    }
}

enum KnownPlaces {
    static let fm = FileManager.default
    static var home: URL { fm.homeDirectoryForCurrentUser }
    static var desktop: URL { fm.urls(for: .desktopDirectory, in: .userDomainMask).first ?? home.appendingPathComponent("Desktop") }
    static var documents: URL { fm.urls(for: .documentDirectory, in: .userDomainMask).first ?? home.appendingPathComponent("Documents") }
    static var downloads: URL { fm.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? home.appendingPathComponent("Downloads") }
    static var applications: URL { URL(fileURLWithPath: "/Applications", isDirectory: true) }
    static var trash: URL { fm.urls(for: .trashDirectory, in: .userDomainMask).first ?? home.appendingPathComponent(".Trash") }
    static var iCloudDrive: URL { home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true) }
    static var iCloudAvailable: Bool { fm.fileExists(atPath: iCloudDrive.path) }
    static var root: URL { URL(fileURLWithPath: "/", isDirectory: true) }

    /// 各 App 的 iCloud 容器与 iCloud 云盘并列放在这里；Finder 把其中公开的容器显示在 iCloud 云盘里，种类为“App资源库”
    private static var mobileDocuments: URL { iCloudDrive.deletingLastPathComponent() }

    /// 公开的 App资源库。系统会给不公开的容器加上隐藏标记，这里据此筛选。
    static func appLibraries() -> [URL] {
        let containers = (try? fm.contentsOfDirectory(at: mobileDocuments, includingPropertiesForKeys: [.isHiddenKey])) ?? []
        return containers.compactMap { container in
            guard container.lastPathComponent != iCloudDrive.lastPathComponent,
                  (try? container.resourceValues(forKeys: [.isHiddenKey]).isHidden) != true else { return nil }
            let documents = container.appendingPathComponent("Documents", isDirectory: true)
            return fm.fileExists(atPath: documents.path) ? documents : nil
        }
    }

    /// App资源库的真身是“容器/Documents”：改名、移动或删除它会带走这个 App 的全部文稿，所以这些操作都不允许。
    static func isAppLibrary(_ url: URL) -> Bool {
        guard url.lastPathComponent == "Documents" else { return false }
        let container = url.standardizedFileURL.deletingLastPathComponent()
        return container.lastPathComponent != iCloudDrive.lastPathComponent
            && container.deletingLastPathComponent().path == mobileDocuments.standardizedFileURL.path
    }

    /// 不能改名、移动或删除的文件夹：App资源库，以及云盘账号的根文件夹。
    static func isProtected(_ url: URL) -> Bool { isAppLibrary(url) || CloudStorage.isRoot(url) }

    static func isTrash(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.standardizedFileURL.path == trash.standardizedFileURL.path
    }
}

// MARK: - 显示方式

enum ViewMode: String, CaseIterable, Identifiable, Codable {
    case tiles, list, thumbnails

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tiles: String(localized: "平铺")
        case .list: String(localized: "列表")
        case .thumbnails: String(localized: "缩略图")
        }
    }

    var symbol: String {
        switch self {
        case .tiles: "square.grid.3x1.below.line.grid.1x2"
        case .list: "list.bullet"
        case .thumbnails: "square.grid.2x2"
        }
    }

    var isGrid: Bool { self != .list }
}

enum SearchScope: String, Codable {
    case currentFolder
    case subfolders
}

// MARK: - 多面板布局

struct SplitRatios: Codable, Equatable {
    var horizontal: CGFloat = 0.5
    var vertical: CGFloat = 0.5
}

enum PaneLayout: String, CaseIterable, Identifiable, Codable {
    case single, columns, rows, three, grid

    var id: String { rawValue }

    var paneCount: Int {
        switch self {
        case .single: 1
        case .columns, .rows: 2
        case .three: 3
        case .grid: 4
        }
    }

    var title: String {
        switch self {
        case .single: String(localized: "单面板")
        case .columns: String(localized: "左右双栏")
        case .rows: String(localized: "上下双栏")
        case .three: String(localized: "三面板")
        case .grid: String(localized: "四宫格")
        }
    }

    var hasVerticalDivider: Bool { self == .columns || self == .three || self == .grid }
    var hasHorizontalDivider: Bool { self == .rows || self == .three || self == .grid }

    /// 计算各面板在容器中的位置。
    func frames(in size: CGSize, ratios r: SplitRatios, gap g: CGFloat) -> [CGRect] {
        let W = max(size.width, 1), H = max(size.height, 1)
        let leftW = ((W - g) * r.horizontal).rounded()
        let rightX = leftW + g, rightW = W - rightX
        let topH = ((H - g) * r.vertical).rounded()
        let botY = topH + g, botH = H - botY
        switch self {
        case .single:
            return [CGRect(x: 0, y: 0, width: W, height: H)]
        case .columns:
            return [CGRect(x: 0, y: 0, width: leftW, height: H),
                    CGRect(x: rightX, y: 0, width: rightW, height: H)]
        case .rows:
            return [CGRect(x: 0, y: 0, width: W, height: topH),
                    CGRect(x: 0, y: botY, width: W, height: botH)]
        case .three:
            return [CGRect(x: 0, y: 0, width: leftW, height: H),
                    CGRect(x: rightX, y: 0, width: rightW, height: topH),
                    CGRect(x: rightX, y: botY, width: rightW, height: botH)]
        case .grid:
            return [CGRect(x: 0, y: 0, width: leftW, height: topH),
                    CGRect(x: rightX, y: 0, width: rightW, height: topH),
                    CGRect(x: 0, y: botY, width: leftW, height: botH),
                    CGRect(x: rightX, y: botY, width: rightW, height: botH)]
        }
    }

    /// 用于工具栏的模板图标（与真实布局使用同一套几何计算）。
    @MainActor
    var glyph: NSImage {
        if let cached = Self.glyphCache[self] { return cached }
        let size = NSSize(width: 20, height: 15)
        let layout = self
        let image = NSImage(size: size, flipped: true) { rect in
            let inner = rect.insetBy(dx: 1, dy: 1)
            let frames = layout.frames(in: inner.size, ratios: SplitRatios(), gap: 1.6)
            NSColor.black.setFill()
            for f in frames {
                let r = f.offsetBy(dx: inner.minX, dy: inner.minY)
                NSBezierPath(roundedRect: r, xRadius: 2, yRadius: 2).fill()
            }
            return true
        }
        image.isTemplate = true
        Self.glyphCache[self] = image
        return image
    }

    @MainActor private static var glyphCache: [PaneLayout: NSImage] = [:]
}

// MARK: - 弹出的表单

enum WorkspaceSheet: Identifiable {
    case goToFolder(paneID: Int)
    case info([URL])

    var id: String {
        switch self {
        case .goToFolder(let p): "goto-\(p)"
        case .info(let urls): "info-" + urls.map(\.path).joined(separator: "|")
        }
    }
}
