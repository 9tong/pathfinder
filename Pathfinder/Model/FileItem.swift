import AppKit
import CoreServices
import UniformTypeIdentifiers

enum CloudStatus: Hashable, Sendable {
    case notDownloaded
    case downloaded
}

/// 目录中的一个条目（文件、文件夹、包、替身）。
struct FileItem: Identifiable, Hashable, Sendable {
    let url: URL
    /// 磁盘上的真实文件名（用于重命名）
    let name: String
    /// Finder 风格的本地化显示名
    let displayName: String
    /// 可以进入浏览的文件夹（不含 .app 等包）
    let isDirectory: Bool
    let isPackage: Bool
    let isHidden: Bool
    let isAlias: Bool
    let size: Int64?
    let dateModified: Date?
    let dateCreated: Date?
    let dateAdded: Date?
    let dateLastOpened: Date?
    let kind: String
    let typeIdentifier: String?
    let cloudStatus: CloudStatus?
    let isAppLibrary: Bool

    var id: URL { url }
    var isProtected: Bool { KnownPlaces.isProtected(url) }

    /// 合并“修改日期”与“添加日期”：取两者中较新的一个，
    /// 这样新下载/新移入的旧文件与刚编辑过的文件都会排在前面。
    var date: Date? {
        switch (dateModified, dateAdded) {
        case let (m?, a?): max(m, a)
        case let (m, a): m ?? a
        }
    }

    var contentType: UTType? { typeIdentifier.flatMap(UTType.init) }
    var isApplication: Bool { contentType?.conforms(to: .application) ?? false }
    var isArchive: Bool { ["zip"].contains(url.pathExtension.lowercased()) }
    var parentURL: URL { url.deletingLastPathComponent() }
    var parentDisplayName: String { FileManager.default.displayName(atPath: parentURL.path) }

    static let resourceKeys: Set<URLResourceKey> = [
        .nameKey, .localizedNameKey, .isDirectoryKey, .isPackageKey, .isHiddenKey,
        .isAliasFileKey, .isSymbolicLinkKey, .fileSizeKey, .totalFileSizeKey,
        .contentModificationDateKey, .creationDateKey, .addedToDirectoryDateKey,
        .localizedTypeDescriptionKey, .contentTypeKey, .isUbiquitousItemKey,
        .ubiquitousItemDownloadingStatusKey,
    ]

    init?(url: URL, includeLastOpened: Bool = true) {
        guard let v = try? url.resourceValues(forKeys: Self.resourceKeys) else { return nil }
        self.url = url
        name = v.name ?? url.lastPathComponent
        displayName = v.localizedName ?? name
        isPackage = v.isPackage ?? false

        var dir = v.isDirectory ?? false
        if v.isSymbolicLink == true {
            let resolved = url.resolvingSymlinksInPath()
            dir = (try? resolved.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        }
        isDirectory = dir && !isPackage
        isHidden = (v.isHidden ?? false) || name.hasPrefix(".")
        isAlias = (v.isAliasFile ?? false) && v.isSymbolicLink != true
        size = (dir || isPackage) ? nil : Int64(v.totalFileSize ?? v.fileSize ?? 0)
        dateModified = v.contentModificationDate
        dateCreated = v.creationDate
        dateAdded = v.addedToDirectoryDate
        isAppLibrary = KnownPlaces.isAppLibrary(url)
        kind = isAppLibrary
            ? String(localized: "App资源库")
            : v.localizedTypeDescription ?? (dir ? String(localized: "文件夹") : String(localized: "kind.document", defaultValue: "文稿"))
        typeIdentifier = v.contentType?.identifier

        // 名字叫 ubiquitous，但对第三方云盘（已用 Google Drive 验证）同样有效
        if v.isUbiquitousItem == true {
            cloudStatus = v.ubiquitousItemDownloadingStatus == .notDownloaded ? .notDownloaded : .downloaded
        } else {
            cloudStatus = nil
        }
        dateLastOpened = includeLastOpened ? Self.lastUsedDate(for: url) : nil
    }

    /// Finder 的“上次打开日期”来自 Spotlight 元数据 kMDItemLastUsedDate。
    static func lastUsedDate(for url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    /// 如果是替身则解析出原身。
    var resolvedURL: URL {
        guard isAlias, let r = try? URL(resolvingAliasFileAt: url) else { return url }
        return r
    }

    var resolvesToDirectory: Bool {
        if isDirectory { return true }
        guard isAlias else { return false }
        let r = resolvedURL
        let v = try? r.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return (v?.isDirectory ?? false) && !(v?.isPackage ?? false)
    }
}

// MARK: - 排序

enum SortField: String, CaseIterable, Identifiable, Codable, Sendable {
    case name, kind, date, dateCreated, dateLastOpened, size

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: String(localized: "名称")
        case .kind: String(localized: "种类")
        case .date: String(localized: "日期")
        case .dateCreated: String(localized: "创建日期")
        case .dateLastOpened: String(localized: "上次打开日期")
        case .size: String(localized: "大小")
        }
    }

    var symbol: String {
        switch self {
        case .name: "textformat"
        case .kind: "square.stack.3d.up"
        case .date: "calendar"
        case .dateCreated: "calendar.badge.plus"
        case .dateLastOpened: "clock"
        case .size: "externaldrive"
        }
    }

    /// 兼容旧版本保存的 dateModified / dateAdded。
    init?(storage: String) {
        if storage == "dateModified" || storage == "dateAdded" { self = .date; return }
        self.init(rawValue: storage)
    }

    /// 日期与大小默认“新/大”的在前，名称与种类默认 A→Z。
    var defaultOrder: SortOrder {
        switch self {
        case .name, .kind: .forward
        default: .reverse
        }
    }
}

struct FileSortComparator: SortComparator, Hashable, Sendable {
    var field: SortField
    var order: SortOrder

    init(_ field: SortField, order: SortOrder? = nil) {
        self.field = field
        self.order = order ?? field.defaultOrder
    }

    func compare(_ lhs: FileItem, _ rhs: FileItem) -> ComparisonResult {
        let r = Self.ascending(lhs, rhs, by: field)
        return order == .forward ? r : r.flipped
    }

    static func ascending(_ a: FileItem, _ b: FileItem, by field: SortField) -> ComparisonResult {
        let primary: ComparisonResult
        switch field {
        case .name: return a.displayName.localizedStandardCompare(b.displayName)
        case .kind: primary = a.kind.localizedStandardCompare(b.kind)
        case .date: primary = cmp(a.date, b.date)
        case .dateCreated: primary = cmp(a.dateCreated, b.dateCreated)
        case .dateLastOpened: primary = cmp(a.dateLastOpened, b.dateLastOpened)
        case .size: primary = cmp(a.size ?? -1, b.size ?? -1)
        }
        return primary == .orderedSame ? a.displayName.localizedStandardCompare(b.displayName) : primary
    }

    private static func cmp(_ a: Date?, _ b: Date?) -> ComparisonResult {
        cmp(a ?? .distantPast, b ?? .distantPast)
    }

    private static func cmp<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
    }
}

extension ComparisonResult {
    var flipped: ComparisonResult {
        switch self {
        case .orderedAscending: .orderedDescending
        case .orderedDescending: .orderedAscending
        case .orderedSame: .orderedSame
        }
    }
}

// MARK: - 格式化

enum Formatters {
    /// 与应用界面语言一致的区域设置（地区沿用系统设置）
    static let locale: Locale = {
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        let region = Locale.current.region?.identifier ?? "US"
        return Locale(identifier: "\(language)_\(region)")
    }()

    static let date: DateFormatter = {
        let f = DateFormatter()
        f.locale = locale
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    static let longDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = locale
        f.dateStyle = .full
        f.timeStyle = .medium
        return f
    }()

    static func date(_ d: Date?) -> String {
        guard let d else { return "--" }
        return date.string(from: d)
    }

    static func size(_ bytes: Int64?) -> String {
        guard let bytes else { return "--" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
