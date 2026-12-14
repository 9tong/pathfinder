import Darwin
import Foundation

/// 第三方云盘（Google Drive、OneDrive、Dropbox 等）：它们的客户端把每个账号放在 ~/Library/CloudStorage 下的一个文件夹里。
enum CloudStorage {
    static var directory: URL { KnownPlaces.home.appendingPathComponent("Library/CloudStorage", isDirectory: true) }

    /// 各账号的根文件夹。
    static func roots() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return urls
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// 所在账号的根文件夹；不在云盘里时为 nil。
    static func root(of url: URL) -> URL? {
        let prefix = directory.standardizedFileURL.path + "/"
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(prefix), let name = path.dropFirst(prefix.count).split(separator: "/").first else { return nil }
        return directory.appendingPathComponent(String(name), isDirectory: true)
    }

    /// 同 root(of:)，另外认得镜像模式：此时云盘里的“My Drive”是指向本机文件夹（如 ~/My Drive）的符号链接，从那个文件夹里操作同样会同步到云端。
    static func syncedRoot(of url: URL) -> URL? {
        if let root = root(of: url) { return root }
        let path = url.standardizedFileURL.path
        let mirrored = roots().first { root in
            let children = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? []
            return children.contains { child in
                guard (try? child.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true else { return false }
                let target = child.resolvingSymlinksInPath().path
                return path == target || path.hasPrefix(target + "/")
            }
        }
        // 与 root(of:) 用同一种写法，两者才能直接比较
        return mirrored.map { directory.appendingPathComponent($0.lastPathComponent, isDirectory: true) }
    }

    static func contains(_ url: URL) -> Bool { root(of: url) != nil }

    static func isRoot(_ url: URL) -> Bool { root(of: url)?.standardizedFileURL.path == url.standardizedFileURL.path }

    /// 显示名：文件夹名是“服务-账号”，同一服务只有一个账号时只显示服务名。
    static func title(for root: URL, among roots: [URL]) -> String {
        let (service, account) = parse(root)
        guard !account.isEmpty, roots.filter({ parse($0).service == service }).count > 1 else { return service }
        return "\(service) · \(account)"
    }

    private static func parse(_ root: URL) -> (service: String, account: String) {
        let parts = root.lastPathComponent.split(separator: "-", maxSplits: 1).map(String.init)
        let service = parts.first ?? root.lastPathComponent
        return (service == "GoogleDrive" ? "Google Drive" : service, parts.count > 1 ? parts[1] : "")
    }

    /// 内容还没下载到本机。读取这样的文件、列出这样的文件夹都会触发下载；这里只看元数据，不会触发。
    static func isDataless(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_flags & UInt32(SF_DATALESS) != 0
    }
}
