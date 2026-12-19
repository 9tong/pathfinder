import AppKit

/// 文件操作：拷贝、移动、废纸篓、压缩等。耗时操作在后台执行，出错时弹出提示。
@MainActor
enum FileOps {
    // MARK: 执行与错误

    /// 在后台执行文件操作。给出 actionName 时，操作中记录下的变化（即使中途出错）会登记为可撤销。
    static func perform(_ actionName: String? = nil,
                        _ work: @escaping @Sendable (FileChangeRecorder) throws -> Void,
                        completion: (@MainActor () -> Void)? = nil,
                        result: (@MainActor (FileChange) -> Void)? = nil) {
        let recorder = FileChangeRecorder()
        Task.detached(priority: .userInitiated) {
            let failure: Error?
            do {
                try work(recorder)
                failure = nil
            } catch {
                failure = error
            }
            await MainActor.run {
                if let actionName { FileUndo.shared.record(recorder.result, actionName: actionName) }
                if let failure { present(failure) }
                completion?()
                result?(recorder.result)
            }
        }
    }

    static func present(_ error: Error) {
        show(NSAlert(error: error))
    }

    /// 弹出提示：挂在窗口上作为表单（sheet），没有可见窗口时才用全局模态。
    /// 全局模态的提示框是单独的窗口，不属于全屏窗口所在的桌面；在别的桌面点 Dock 图标时，
    /// 系统会去找那个提示框，切不回全屏的 Pathfinder。
    static func show(_ alert: NSAlert, on window: NSWindow? = nil,
                     completion: (@MainActor (NSApplication.ModalResponse) -> Void)? = nil) {
        if let window = window ?? WorkspaceState.shared.mainWindow, window.isVisible {
            alert.beginSheetModal(for: window) { response in
                MainActor.assumeIsolated { completion?(response) }
            }
        } else {
            let response = alert.runModal()
            completion?(response)
        }
    }

    // MARK: 命名

    nonisolated static func uniqueDestination(for name: String, in dir: URL, asCopy: Bool = false) -> URL {
        let fm = FileManager.default
        let first = dir.appendingPathComponent(name)
        if !asCopy && !fm.fileExists(atPath: first.path) { return first }
        let ns = name as NSString
        let ext = ns.pathExtension
        let base = ns.deletingPathExtension
        var i = 1
        while true {
            let candidate: String
            if asCopy {
                candidate = i == 1 ? String(localized: "\(base) 副本") : String(localized: "\(base) 副本 \(i)")
            } else {
                candidate = "\(base) \(i + 1)"
            }
            let url = dir.appendingPathComponent(ext.isEmpty ? candidate : "\(candidate).\(ext)")
            if !fm.fileExists(atPath: url.path) { return url }
            i += 1
        }
    }

    // MARK: 拷贝 / 移动

    static func copy(_ urls: [URL], to dir: URL, actionName: String = String(localized: "拷贝"),
                     completion: (@MainActor () -> Void)? = nil, result: (@MainActor (FileChange) -> Void)? = nil) {
        perform(actionName, { recorder in
            for src in urls {
                let sameFolder = src.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL
                let dest = uniqueDestination(for: src.lastPathComponent, in: dir, asCopy: sameFolder)
                try FileManager.default.copyItem(at: src, to: dest)
                recorder.created(dest)
            }
        }, completion: completion, result: result)
    }

    static func move(_ urls: [URL], to dir: URL, completion: (@MainActor () -> Void)? = nil,
                     result: (@MainActor (FileChange) -> Void)? = nil) {
        let target = dir.resolvingSymlinksInPath().path
        let sources = urls.filter { src in
            // 同一个文件夹可能经由符号链接有两条路径，要按原身比较；src 自己若是链接则不解析，移动的是链接本身
            let s = src.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(src.lastPathComponent)
            // 跳过原地移动与“把文件夹移进自身”
            return s.deletingLastPathComponent().path != target
                && s.path != target
                && !target.hasPrefix(s.path + "/")
                && !KnownPlaces.isProtected(s)
        }
        guard !sources.isEmpty else { return }
        perform(String(localized: "移动"), { recorder in
            for src in sources {
                let dest = uniqueDestination(for: src.lastPathComponent, in: dir)
                try FileManager.default.moveItem(at: src, to: dest)
                recorder.moved(src, to: dest)
            }
        }, completion: completion, result: result)
    }

    /// 与 Finder 相同的拖放语义：同一宗卷默认移动，跨宗卷默认拷贝；按住 ⌥ 强制拷贝。
    /// 例外：从云盘拖到别处也默认拷贝。它与本机文件同属一个宗卷，移动会把文件从云端（和其他设备上）一并拿走。
    static func drop(_ urls: [URL], into dir: URL, completion: (@MainActor () -> Void)? = nil) {
        // 从本应用拖来的文件可能是 SwiftUI 做的副本：换回原文件，否则“移动”的只是副本
        let (files, dragCopies) = DragSource.resolve(urls.filter(\.isFileURL))
        DragSource.discard(dragCopies)
        guard !files.isEmpty else { return }
        // 别的应用拖来的副本移走后，SwiftUI 的临时文件夹空了，顺手删掉
        let leftovers = files.filter(DragSource.isDragCopy).map { $0.deletingLastPathComponent() }
        let completion: @MainActor () -> Void = {
            for folder in leftovers where (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
                try? FileManager.default.removeItem(at: folder)
            }
            completion?()
        }
        if KnownPlaces.isTrash(dir) {
            trash(files, completion: completion)
            return
        }
        let forceCopy = NSEvent.modifierFlags.contains(.option)
        let destVolume = volumeID(of: dir)
        let sameVolume = files.allSatisfy { volumeID(of: $0) == destVolume }
        let destCloud = CloudStorage.syncedRoot(of: dir)
        let leavesCloud = files.contains { src in
            guard let root = CloudStorage.syncedRoot(of: src) else { return false }
            return root != destCloud
        }
        #if DEBUG
        NSLog("PFDROP into=%@ files=%@ dragCopiesResolved=%d option=%d sameVolume=%d leavesCloud=%d",
              dir.path, files.map(\.path).joined(separator: ","), dragCopies.count, forceCopy, sameVolume, leavesCloud)
        #endif
        if forceCopy || !sameVolume || leavesCloud {
            copy(files, to: dir, completion: completion)
        } else {
            move(files, to: dir, completion: completion)
        }
    }

    private static func volumeID(of url: URL) -> String? {
        guard let v = try? url.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier else { return nil }
        return String(describing: v)
    }

    static func duplicate(_ urls: [URL], completion: (@MainActor () -> Void)? = nil) {
        let urls = urls.filter { !KnownPlaces.isProtected($0) }
        guard let dir = urls.first?.deletingLastPathComponent() else { return }
        copy(urls, to: dir, actionName: String(localized: "复制副本"), completion: completion)
    }

    static func trash(_ urls: [URL], completion: (@MainActor () -> Void)? = nil) {
        let urls = urls.filter { !KnownPlaces.isProtected($0) }
        guard !urls.isEmpty else { return }
        perform(String(localized: "移到废纸篓"), { recorder in
            for url in urls {
                var trashed: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
                if let trashed { recorder.moved(url, to: trashed as URL) }
            }
        }, completion: completion)
    }

    /// 立即删除（不经过废纸篓，不能撤销），先确认。确认框里回车是“取消”，免得误按就删掉。
    static func deleteImmediately(_ urls: [URL], completion: (@MainActor () -> Void)? = nil) {
        let urls = urls.filter { !KnownPlaces.isProtected($0) }
        guard let first = urls.first else { return }
        let alert = NSAlert()
        if urls.count == 1 {
            let name = FileManager.default.displayName(atPath: first.path)
            alert.messageText = String(localized: "确定要立即删除“\(name)”吗？")
        } else {
            alert.messageText = String(localized: "确定要立即删除这 \(urls.count) 个项目吗？")
        }
        alert.informativeText = String(localized: "此操作不能撤销。")
        alert.alertStyle = .warning
        let delete = alert.addButton(withTitle: String(localized: "删除"))
        let cancel = alert.addButton(withTitle: String(localized: "取消"))
        delete.hasDestructiveAction = true
        delete.keyEquivalent = ""
        cancel.keyEquivalent = "\r"
        show(alert) { response in
            #if DEBUG
            NSLog("PFDELETE response=%ld confirmed=%d event=%@", response.rawValue, response == .alertFirstButtonReturn ? 1 : 0, NSApp.currentEvent?.description ?? "nil")
            #endif
            guard response == .alertFirstButtonReturn else { return }
            perform(nil, { _ in
                for url in urls { try FileManager.default.removeItem(at: url) }
            }, completion: completion)
        }
    }

    static func emptyTrash() {
        let alert = NSAlert()
        alert.messageText = String(localized: "确定要永久抹掉废纸篓中的项目吗？")
        alert.informativeText = String(localized: "此操作不能撤销。")
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(localized: "清倒废纸篓"))
        alert.addButton(withTitle: String(localized: "取消"))
        alert.buttons.first?.hasDestructiveAction = true
        show(alert) { response in
            guard response == .alertFirstButtonReturn else { return }
            let trash = KnownPlaces.trash
            perform(nil, { _ in
                let fm = FileManager.default
                for url in try fm.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil) {
                    try fm.removeItem(at: url)
                }
            })
        }
    }

    // MARK: 新建 / 重命名

    static func createFolder(in dir: URL) throws -> URL {
        let url = uniqueDestination(for: String(localized: "未命名文件夹"), in: dir)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        FileUndo.shared.record(FileChange(created: [url]), actionName: String(localized: "新建文件夹"))
        return url
    }

    static func rename(_ url: URL, to newName: String) throws -> URL {
        if KnownPlaces.isProtected(url) { return url }
        let dest = url.deletingLastPathComponent().appendingPathComponent(newName)
        if dest.lastPathComponent == url.lastPathComponent { return url }
        // 仅大小写不同的重命名在不区分大小写的卷上也能工作
        try FileManager.default.moveItem(at: url, to: dest)
        FileUndo.shared.record(FileChange(moves: [.init(from: url, to: dest)]), actionName: String(localized: "重命名"))
        return dest
    }

    // MARK: 压缩

    static func compress(_ urls: [URL], completion: (@MainActor () -> Void)? = nil) {
        guard let first = urls.first else { return }
        let parent = first.deletingLastPathComponent()
        let sameParent = urls.allSatisfy { $0.deletingLastPathComponent() == parent }
        if urls.count == 1 || !sameParent {
            perform(String(localized: "压缩"), { recorder in
                for src in urls {
                    let dir = src.deletingLastPathComponent()
                    let dest = uniqueDestination(for: src.lastPathComponent + ".zip", in: dir)
                    try runTool("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", src.path, dest.path])
                    recorder.created(dest)
                }
            }, completion: completion)
        } else {
            perform(String(localized: "压缩"), { recorder in
                let dest = uniqueDestination(for: String(localized: "归档.zip"), in: parent)
                try runTool("/usr/bin/zip", ["-r", "-y", "-q", dest.path] + urls.map(\.lastPathComponent), cwd: parent)
                recorder.created(dest)
            }, completion: completion)
        }
    }

    static func decompress(_ url: URL, completion: (@MainActor () -> Void)? = nil) {
        perform(String(localized: "解压缩"), { recorder in
            let fm = FileManager.default
            let parent = url.deletingLastPathComponent()
            let temp = parent.appendingPathComponent(".pathfinder-unzip-\(UUID().uuidString)")
            try runTool("/usr/bin/ditto", ["-x", "-k", url.path, temp.path])
            let contents = try fm.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent != "__MACOSX" }
            if contents.count == 1, let only = contents.first {
                let dest = uniqueDestination(for: only.lastPathComponent, in: parent)
                try fm.moveItem(at: only, to: dest)
                recorder.created(dest)
                try fm.removeItem(at: temp)
            } else {
                let dest = uniqueDestination(for: url.deletingPathExtension().lastPathComponent, in: parent)
                try fm.moveItem(at: temp, to: dest)
                recorder.created(dest)
            }
        }, completion: completion)
    }

    nonisolated static func runTool(_ path: String, _ args: [String], cwd: URL? = nil) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        if let cwd { process.currentDirectoryURL = cwd }
        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            let message = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(domain: "Pathfinder", code: Int(process.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: message?.isEmpty == false ? message! : String(localized: "操作失败（\(Int(process.terminationStatus))）"),
            ])
        }
    }

    // MARK: 剪贴板

    /// 文件用的剪贴板。调试时可用环境变量 PATHFINDER_PASTEBOARD 换成独立的剪贴板，测试不会覆盖系统剪贴板。
    static var pasteboard: NSPasteboard {
        #if DEBUG
        if let name = ProcessInfo.processInfo.environment["PATHFINDER_PASTEBOARD"] { return NSPasteboard(name: .init(name)) }
        #endif
        return .general
    }

    static func copyToPasteboard(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let pb = pasteboard
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
    }

    /// 剪切（⌘X）：照常放进剪贴板（别的 App 看到的就是拷贝），并记下这次剪贴板的版本；
    /// 只要剪贴板没被别的内容替换，接下来的 ⌘V 就是移动。
    private static var cutChangeCount: Int?

    static func cutToPasteboard(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        copyToPasteboard(urls)
        cutChangeCount = pasteboard.changeCount
    }

    /// 剪贴板里是不是 ⌘X 剪切下来、还没粘贴过的文件。
    static var pasteboardIsCut: Bool { cutChangeCount == pasteboard.changeCount }

    /// 剪切的文件粘贴（移动）一次之后就不再是剪切状态，与 Windows 和多数文件管理器一致。
    static func clearCut() { cutChangeCount = nil }

    static func copyPaths(_ urls: [URL]) {
        let pb = pasteboard
        pb.clearContents()
        pb.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
    }

    static func pasteboardFileURLs() -> [URL] {
        let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return (objects as? [URL]) ?? []
    }

    static var pasteboardHasFiles: Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    // MARK: 其他

    static func revealInFinder(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    static func openInTerminal(_ dir: URL) {
        let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
            ?? URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([dir], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    static func open(_ urls: [URL], with app: URL) {
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    static func chooseApplicationAndOpen(_ urls: [URL]) {
        let panel = NSOpenPanel()
        panel.directoryURL = KnownPlaces.applications
        panel.allowedContentTypes = [.application]
        panel.prompt = String(localized: "打开")
        panel.message = String(localized: "选择用来打开文稿的应用程序")
        let choose: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK, let app = panel.url { open(urls, with: app) }
        }
        if let window = WorkspaceState.shared.mainWindow, window.isVisible {
            panel.beginSheetModal(for: window, completionHandler: choose)
        } else {
            choose(panel.runModal())
        }
    }

    static func downloadFromCloud(_ urls: [URL], completion: (@MainActor () -> Void)? = nil) {
        changeCloudState(urls.filter(CloudStorage.isDataless), toDataless: false, completion) {
            try FileManager.default.startDownloadingUbiquitousItem(at: $0)
        }
    }

    static func evictFromCloud(_ urls: [URL], completion: (@MainActor () -> Void)? = nil) {
        changeCloudState(urls.filter { !CloudStorage.isDataless($0) }, toDataless: true, completion) {
            try FileManager.default.evictUbiquitousItem(at: $0)
        }
    }

    /// 下载与移除都由系统在后台完成，且不改动所在文件夹，目录监听收不到；等状态真正变了（最多一分钟）再回调刷新。
    private static func changeCloudState(_ urls: [URL], toDataless: Bool, _ completion: (@MainActor () -> Void)?,
                                         action: @escaping @Sendable (URL) throws -> Void) {
        Task.detached(priority: .userInitiated) {
            do {
                for url in urls { try action(url) }
            } catch {
                await MainActor.run {
                    present(error)
                    completion?()
                }
                return
            }
            for _ in 0..<120 {
                if urls.allSatisfy({ CloudStorage.isDataless($0) == toDataless }) { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
            await MainActor.run { completion?() }
        }
    }
}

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

    private static var cache: [String: [App]] = [:]

    static func applications(for url: URL) -> [App] {
        let key = url.pathExtension.isEmpty ? url.path : url.pathExtension.lowercased()
        if let cached = cache[key] { return cached }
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
        cache[key] = result
        return result
    }
}
