import AppKit

/// “共享”菜单中的共享方式。
@MainActor
enum ShareCatalog {
    /// 共享进行期间（如隔空投送的面板）要留住服务对象：菜单关闭后就没有别的地方引用它了
    private static var active: NSSharingService?

    /// 这个接口已标记为弃用，但系统给的替代品（standardShareMenuItem）只有一个点开再弹窗的菜单项，列不出各个方式
    static func services(for urls: [URL]) -> [NSSharingService] {
        NSSharingService.sharingServices(forItems: urls)
    }

    static func icon(of service: NSSharingService) -> NSImage {
        // 拷贝一份再改尺寸，服务的图标是系统共用的
        let icon = service.image.copy() as? NSImage ?? service.image
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }

    static func perform(_ service: NSSharingService, with urls: [URL]) {
        active = service
        service.perform(withItems: urls)
    }
}

/// “打开方式”菜单中的应用列表。
@MainActor
enum AppCatalog {
    struct App: Identifiable {
        let url: URL
        let name: String
        let icon: NSImage
        let isDefault: Bool
        var id: URL { url }
    }

    private static var cache: [String: (apps: [App], time: Date)] = [:]
    /// 菜单反复弹出时不必重查；过一会儿就重查，这样新装的应用、改过的默认应用很快会反映出来
    private static let lifetime: TimeInterval = 60

    static func applications(for url: URL) -> [App] {
        let key = url.pathExtension.isEmpty ? url.path : url.pathExtension.lowercased()
        if let cached = cache[key], Date().timeIntervalSince(cached.time) < lifetime { return cached.apps }
        let ws = NSWorkspace.shared
        let defaultApp = ws.urlForApplication(toOpen: url)
        var seen = Set<String>()
        var apps: [App] = []
        for appURL in ws.urlsForApplications(toOpen: url) {
            let bundleID = Bundle(url: appURL)?.bundleIdentifier ?? appURL.path
            guard seen.insert(bundleID).inserted else { continue }
            let icon = ws.icon(forFile: appURL.path)
            icon.size = NSSize(width: 16, height: 16)
            apps.append(App(url: appURL,
                            name: FileManager.default.displayName(atPath: appURL.path).replacingOccurrences(of: ".app", with: ""),
                            icon: icon,
                            isDefault: appURL == defaultApp))
        }
        apps.sort { a, b in
            if a.isDefault != b.isDefault { return a.isDefault }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        let result = Array(apps.prefix(24))
        cache[key] = (result, Date())
        return result
    }
}
