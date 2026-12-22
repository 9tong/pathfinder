import AppKit

/// 文件操作的界面一侧：询问、进度、撤销与出错提示。真正动文件的代码在 FileEngine，在后台执行。
@MainActor
enum FileOps {
    // MARK: 执行与错误

    typealias Completion = @MainActor () -> Void

    /// 在后台执行一批文件操作：较久的会显示进度并可取消，做完登记撤销（即使中途出错或取消，已完成的部分仍可撤销），
    /// 没做成的项目一起列出来。actionName 为 nil 时不登记撤销。
    private static func run(_ title: String, actionName: String?, count: Int, completion: Completion? = nil,
                            result: (@MainActor (FileChange) -> Void)? = nil,
                            _ work: @escaping @Sendable (OperationControl) -> BatchOutcome) {
        Task {
            let outcome = await FileOperationCenter.shared.run(title, work)
            if let actionName { FileUndo.shared.record(outcome.change, actionName: actionName) }
            present(outcome.failures, of: count)
            completion?()
            result?(outcome.change)
        }
    }

    static func present(_ error: Error) {
        show(NSAlert(error: error))
    }

    /// 说明一批操作里哪些没做成、为什么。
    static func present(_ failures: [ItemFailure], of count: Int) {
        guard let first = failures.first else { return }
        if count <= 1 { return present(first.error) }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "\(count) 个项目中有 \(failures.count) 个没有完成")
        var lines = failures.prefix(5).map { "• \($0.url.lastPathComponent)：\($0.error.localizedDescription)" }
        if failures.count > 5 { lines.append(String(localized: "…以及另外 \(failures.count - 5) 个")) }
        alert.informativeText = lines.joined(separator: "\n")
        show(alert)
    }

    static func presentInvalidName(_ name: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "不能使用名称“\(name)”")
        alert.informativeText = String(localized: "名称中不能包含“/”或“:”。")
        show(alert)
    }

    static func presentUnreadableDrop(_ count: Int) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "有 \(count) 个拖来的项目无法读取")
        alert.informativeText = String(localized: "可以先在原来的应用里导出，再放到这里。")
        show(alert)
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

    // MARK: 拷贝 / 移动

    static func copy(_ urls: [URL], to dir: URL, actionName: String = String(localized: "拷贝"),
                     completion: Completion? = nil, result: (@MainActor (FileChange) -> Void)? = nil) {
        transfer(.copy, urls, to: dir, actionName: actionName, completion: completion, result: result)
    }

    static func move(_ urls: [URL], to dir: URL, completion: Completion? = nil,
                     result: (@MainActor (FileChange) -> Void)? = nil) {
        let sources = urls.filter { !KnownPlaces.isProtected($0) }
        transfer(.move, sources, to: dir, actionName: String(localized: "移动"), completion: completion, result: result)
    }

    /// 放入刚生成的临时文件（如从“照片”拖来的图片）：撤销时移到废纸篓。
    static func importFiles(_ urls: [URL], to dir: URL, completion: Completion? = nil) {
        transfer(.importing, urls, to: dir, actionName: String(localized: "拷贝"), completion: completion)
    }

    /// 目标文件夹里有同名项目时先问怎么办，再开始。
    private static func transfer(_ kind: FileEngine.TransferKind, _ urls: [URL], to dir: URL, actionName: String,
                                 completion: Completion?, result: (@MainActor (FileChange) -> Void)? = nil) {
        guard !urls.isEmpty else { return }
        Task {
            let conflicts = await Task.detached(priority: .userInitiated) { FileEngine.conflicts(urls, in: dir) }.value
            guard let policy = await askAboutConflicts(conflicts, total: urls.count, in: dir) else {
                completion?()
                return
            }
            let title = kind == .move
                ? String(localized: "正在移动到“\(Location.folder(dir).title)”")
                : String(localized: "正在拷贝到“\(Location.folder(dir).title)”")
            run(title, actionName: actionName, count: urls.count, completion: completion, result: result) { control in
                FileEngine.transfer(kind, urls, to: dir, policy: policy, control: control)
            }
        }
    }

    /// 返回 nil 表示取消整个操作。
    private static func askAboutConflicts(_ conflicts: [URL], total: Int, in dir: URL) async -> FileEngine.ConflictPolicy? {
        guard let first = conflicts.first else { return .keepBoth }
        let folder = Location.folder(dir).title
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = conflicts.count == 1
            ? String(localized: "“\(folder)”中已有名为“\(first.lastPathComponent)”的项目")
            : String(localized: "“\(folder)”中已有 \(conflicts.count) 个同名项目")
        alert.informativeText = String(localized: "“保留两者”会给新来的项目换个名字；“替换”会把原有的项目移到废纸篓，可以撤销。")
        alert.addButton(withTitle: String(localized: "保留两者")).keyEquivalent = "\r"
        let replace = alert.addButton(withTitle: String(localized: "替换"))
        replace.hasDestructiveAction = true
        // 只有这一个项目时，跳过就等于取消
        if total > 1 { alert.addButton(withTitle: String(localized: "跳过")) }
        let cancel = alert.addButton(withTitle: String(localized: "取消"))
        cancel.keyEquivalent = "\u{1b}"
        let response = await withCheckedContinuation { continuation in
            show(alert) { continuation.resume(returning: $0) }
        }
        switch response {
        case .alertFirstButtonReturn: return .keepBoth
        case .alertSecondButtonReturn: return .replace
        case .alertThirdButtonReturn where total > 1: return .skip
        default: return nil
        }
    }

    /// 与 Finder 相同的拖放语义：同一宗卷默认移动，跨宗卷默认拷贝；按住 ⌥ 强制拷贝。
    /// 例外：从云盘拖到别处也默认拷贝。它与本机文件同属一个宗卷，移动会把文件从云端（和其他设备上）一并拿走。
    /// - Parameters:
    ///   - forceCopy: 松开鼠标那一刻是否按着 ⌥。读取拖来的内容需要时间，调用方要在读取之前就记下来。
    ///   - dragged: 松开鼠标那一刻，正从本应用拖出的文件。
    static func drop(_ urls: [URL], into dir: URL, forceCopy: Bool = NSEvent.modifierFlags.contains(.option),
                     dragged: [URL]? = nil, completion: Completion? = nil) {
        // 从本应用拖来的文件可能是 SwiftUI 做的副本：换回原文件，否则“移动”的只是副本
        let (files, dragCopies) = DragCopies.resolve(urls.filter(\.isFileURL), originals: dragged ?? DragSource.current)
        DragCopies.discard(dragCopies)
        guard !files.isEmpty else { return }
        // 别的应用拖来的副本移走后，SwiftUI 的临时文件夹空了，顺手删掉
        let leftovers = files.filter(DragCopies.isDragCopy).map { $0.deletingLastPathComponent() }
        let completion: Completion = {
            for folder in leftovers where (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
                try? FileManager.default.removeItem(at: folder)
            }
            completion?()
        }
        if KnownPlaces.isTrash(dir) {
            trash(files, completion: completion)
            return
        }
        let sameVolume = files.allSatisfy { FileEngine.isSameVolume($0, dir) }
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

    static func duplicate(_ urls: [URL], completion: Completion? = nil) {
        let urls = urls.filter { !KnownPlaces.isProtected($0) }
        guard !urls.isEmpty else { return }
        let name = String(localized: "复制副本")
        run(name, actionName: name, count: urls.count, completion: completion) { control in
            // 搜索结果里的项目可能来自不同文件夹：各自在原处复制
            let folders = Dictionary(grouping: urls) { $0.deletingLastPathComponent() }
            var outcome = BatchOutcome()
            for (folder, items) in folders where !control.isCancelled {
                let part = FileEngine.transfer(.copy, items, to: folder, control: control)
                outcome.change.steps += part.change.steps
                outcome.failures += part.failures
            }
            return outcome
        }
    }

    static func trash(_ urls: [URL], completion: Completion? = nil) {
        let urls = urls.filter { !KnownPlaces.isProtected($0) }
        guard !urls.isEmpty else { return }
        let name = String(localized: "移到废纸篓")
        run(name, actionName: name, count: urls.count, completion: completion) { FileEngine.trash(urls, control: $0) }
    }

    /// 立即删除（不经过废纸篓，不能撤销），先确认。确认框里回车是“取消”，免得误按就删掉。
    static func deleteImmediately(_ urls: [URL], completion: Completion? = nil) {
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
            guard response == .alertFirstButtonReturn else { return }
            run(String(localized: "正在删除"), actionName: nil, count: urls.count, completion: completion) {
                FileEngine.delete(urls, control: $0)
            }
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
            do {
                let items = try FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)
                run(String(localized: "正在清倒废纸篓"), actionName: nil, count: items.count) { FileEngine.delete(items, control: $0) }
            } catch {
                present(error)
            }
        }
    }

    // MARK: 新建 / 重命名

    static func createFolder(in dir: URL) throws -> URL {
        let url = FileEngine.uniqueDestination(for: String(localized: "未命名文件夹"), in: dir)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        FileUndo.shared.record(FileChange(steps: [.created(url)]), actionName: String(localized: "新建文件夹"))
        return url
    }

    static func rename(_ url: URL, to newName: String) throws -> URL {
        if KnownPlaces.isProtected(url) { return url }
        let dest = url.deletingLastPathComponent().appendingPathComponent(newName)
        if dest.lastPathComponent == url.lastPathComponent { return url }
        // 仅大小写不同的重命名在不区分大小写的卷上也能工作
        try FileManager.default.moveItem(at: url, to: dest)
        FileUndo.shared.record(FileChange(steps: [.moved(from: url, to: dest)]), actionName: String(localized: "重命名"))
        return dest
    }

    // MARK: 压缩

    static func compress(_ urls: [URL], completion: Completion? = nil) {
        guard !urls.isEmpty else { return }
        run(String(localized: "正在压缩"), actionName: String(localized: "压缩"), count: urls.count, completion: completion) {
            FileEngine.compress(urls, control: $0)
        }
    }

    static func decompress(_ url: URL, completion: Completion? = nil) {
        run(String(localized: "正在解压缩"), actionName: String(localized: "解压缩"), count: 1, completion: completion) {
            FileEngine.decompress(url, control: $0)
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

    /// 取走剪切标记：剪切的文件粘贴（移动）一次之后就不再是剪切状态，与 Windows 和多数文件管理器一致。
    /// 剪贴板里不是剪切的文件时返回 nil。
    static func takeCut() -> Int? {
        guard pasteboardIsCut else { return nil }
        defer { cutChangeCount = nil }
        return cutChangeCount
    }

    /// 移动没有成功时把标记放回去（期间剪贴板换了内容的话，标记自然无效）。
    static func restoreCut(_ mark: Int) { cutChangeCount = mark }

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
