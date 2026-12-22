import Darwin
import Foundation

/// 真正动文件的地方。不涉及界面，全部在后台线程调用，可以单独测试。
/// 成批操作逐项进行：一项失败就记下来继续下一项，不会丢下后面的不管。
enum FileEngine {
    enum TransferKind: Sendable {
        case copy
        case move
        /// 移动，但来源是临时文件：撤销时移到废纸篓，而不是放回临时位置
        case importing
    }

    /// 目标位置已有同名项目时怎么办
    enum ConflictPolicy: Sendable { case keepBoth, replace, skip }

    // MARK: - 拷贝 / 移动

    static func transfer(_ kind: TransferKind, _ sources: [URL], to dir: URL, policy: ConflictPolicy = .keepBoth,
                         control: OperationControl = OperationControl()) -> BatchOutcome {
        let copiesData = sources.filter { kind == .copy || !isSameVolume($0, dir) }
        if !copiesData.isEmpty { control.begin(total: totalSize(of: copiesData, control: control)) }

        // 这一批里刚放进去的项目：后面的同名项目不能把它们替换掉
        var placed = Set<String>()
        return batch(sources, control: control) { src, change in
            let name = src.lastPathComponent
            let inPlace = realPath(src.deletingLastPathComponent()) == realPath(dir)
            if inPlace, kind != .copy { return }
            guard !isFolder(src, containing: dir) else { throw FileEngineError.folderIntoItself(name) }

            var dest = dir.appendingPathComponent(name)
            var trashedOriginal: URL?
            if inPlace {
                dest = uniqueDestination(for: name, in: dir, asCopy: true)
            } else if exists(dest) {
                // 被替换的文件夹里若装着来源本身，替换会把来源一起带走，这时保留两者
                let canReplace = !placed.contains(dest.path) && !isFolder(dest, containing: src.deletingLastPathComponent())
                switch policy {
                case .skip where !placed.contains(dest.path):
                    return
                case .replace where canReplace:
                    trashedOriginal = try moveToTrash(dest)
                default:
                    dest = uniqueDestination(for: name, in: dir)
                }
            }

            do {
                switch kind {
                case .copy:
                    try copyItem(at: src, to: dest, control: control)
                case .move, .importing:
                    try moveItem(at: src, to: dest, control: control)
                }
            } catch let error as FileEngineError {
                // 数据已经在新位置，只是原件没删掉：照常记下，撤销时移走新的那份
                if case .copiedButSourceKept = error {
                    if let trashedOriginal { change.steps.append(.replaced(original: dest, trashed: trashedOriginal)) }
                    change.steps.append(.created(dest))
                }
                throw error
            } catch {
                // 没放成，把让位的项目放回去
                if let trashedOriginal, !exists(dest) { try? FileManager.default.moveItem(at: trashedOriginal, to: dest) }
                throw error
            }
            placed.insert(dest.path)
            if let trashedOriginal { change.steps.append(.replaced(original: dest, trashed: trashedOriginal)) }
            change.steps.append(kind == .move ? .moved(from: src, to: dest) : .created(dest))
        }
    }

    /// 会与目标文件夹里已有项目重名的来源（放回原处的不算）。
    static func conflicts(_ sources: [URL], in dir: URL) -> [URL] {
        let target = realPath(dir)
        return sources.filter {
            realPath($0.deletingLastPathComponent()) != target && exists(dir.appendingPathComponent($0.lastPathComponent))
        }
    }

    /// 移动一个项目。跨宗卷时先拷贝，成功后再删除原件。
    static func moveItem(at src: URL, to dest: URL, control: OperationControl) throws {
        if isSameVolume(src, dest.deletingLastPathComponent()) {
            try FileManager.default.moveItem(at: src, to: dest)
            return
        }
        try copyItem(at: src, to: dest, control: control)
        do {
            try FileManager.default.removeItem(at: src)
        } catch {
            throw FileEngineError.copiedButSourceKept(src.lastPathComponent, reason: error.localizedDescription)
        }
    }

    /// 拷贝一个项目（文件夹连同内容），报告进度，可以中途取消。没拷完就停下时，删掉已拷贝的部分。
    static func copyItem(at src: URL, to dest: URL, control: OperationControl) throws {
        try control.checkCancelled()
        guard !exists(dest) else { throw posixError(EEXIST, dest) }

        let context = CopyContext(control: control)
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let callback: copyfile_callback_t = { what, stage, state, source, _, info in
            guard let info else { return COPYFILE_CONTINUE }
            let context = Unmanaged<CopyContext>.fromOpaque(info).takeUnretainedValue()
            return context.handle(what: what, stage: stage, state: state, source: source)
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(context).toOpaque())

        // CLONE：同一 APFS 宗卷上瞬间完成且不多占空间，不支持时自动改为逐字节拷贝
        let flags = copyfile_flags_t(COPYFILE_CLONE) | copyfile_flags_t(COPYFILE_RECURSIVE)
        let status = copyfile(src.path, dest.path, state, flags)
        let code = errno
        if status != 0 {
            try? FileManager.default.removeItem(at: dest)
            try control.checkCancelled()
            throw posixError(context.failure ?? code, context.failedPath.map { URL(fileURLWithPath: $0) } ?? src)
        }
    }

    private final class CopyContext {
        let control: OperationControl
        var failure: Int32?
        var failedPath: String?

        init(control: OperationControl) { self.control = control }

        func handle(what: Int32, stage: Int32, state: copyfile_state_t?, source: UnsafePointer<CChar>?) -> Int32 {
            if control.isCancelled { return COPYFILE_QUIT }
            if stage == COPYFILE_ERR {
                failure = errno
                failedPath = source.map { String(cString: $0) }
                return COPYFILE_QUIT
            }
            switch (what, stage) {
            case (COPYFILE_RECURSE_FILE, COPYFILE_START):
                if let source { control.setCurrent((String(cString: source) as NSString).lastPathComponent) }
            case (COPYFILE_COPY_DATA, COPYFILE_PROGRESS):
                var copied: off_t = 0
                if copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied) == 0 { control.reportCurrent(copied) }
            case (COPYFILE_RECURSE_FILE, COPYFILE_FINISH):
                var info = stat()
                if let source, lstat(source, &info) == 0 { control.finishFile(info.st_size) }
            default:
                break
            }
            return COPYFILE_CONTINUE
        }
    }

    // MARK: - 删除

    static func trash(_ urls: [URL], control: OperationControl = OperationControl()) -> BatchOutcome {
        batch(urls, control: control) { url, change in
            if let trashed = try moveToTrash(url) { change.steps.append(.moved(from: url, to: trashed)) }
        }
    }

    /// 直接删除，不经过废纸篓。
    static func delete(_ urls: [URL], control: OperationControl = OperationControl()) -> BatchOutcome {
        batch(urls, control: control) { url, _ in try FileManager.default.removeItem(at: url) }
    }

    /// 返回在废纸篓里的位置；有的云盘移走后不给位置，这时为 nil，也就无法撤销。
    private static func moveToTrash(_ url: URL) throws -> URL? {
        var trashed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
        return trashed as URL?
    }

    // MARK: - 压缩

    /// 同一文件夹里的多个项目压成一个“归档.zip”，否则各自压缩。
    static func compress(_ urls: [URL], control: OperationControl = OperationControl()) -> BatchOutcome {
        guard let parent = urls.first?.deletingLastPathComponent() else { return BatchOutcome() }
        if urls.count > 1, urls.allSatisfy({ $0.deletingLastPathComponent().path == parent.path }) {
            let dest = uniqueDestination(for: String(localized: "归档.zip"), in: parent)
            return batch([dest], control: control) { dest, change in
                // 名字前加 ./：以“-”开头的文件名否则会被当成选项，文件就悄悄漏掉了
                let names = urls.map { "./" + $0.lastPathComponent }
                try makeArchive(dest, "/usr/bin/zip", ["-r", "-y", "-q", dest.path] + names, cwd: parent, control: control)
                change.steps.append(.created(dest))
            }
        }
        return batch(urls, control: control) { src, change in
            let dest = uniqueDestination(for: src.lastPathComponent + ".zip", in: src.deletingLastPathComponent())
            // keepParent 只用于文件夹：用在单个文件上，会把它所在的文件夹也一并装进去
            let keepParent = isRealDirectory(src) ? ["--keepParent"] : []
            try makeArchive(dest, "/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc"] + keepParent + [src.path, dest.path], control: control)
            change.steps.append(.created(dest))
        }
    }

    private static func makeArchive(_ dest: URL, _ tool: String, _ args: [String], cwd: URL? = nil, control: OperationControl) throws {
        do {
            try runTool(tool, args, cwd: cwd, control: control)
        } catch {
            try? FileManager.default.removeItem(at: dest)
            throw error
        }
    }

    static func decompress(_ archive: URL, control: OperationControl = OperationControl()) -> BatchOutcome {
        batch([archive], control: control) { archive, change in
            let fm = FileManager.default
            let parent = archive.deletingLastPathComponent()
            let temp = parent.appendingPathComponent(".pathfinder-unzip-\(UUID().uuidString)")
            // 成功时内容已经移走；失败或取消时清掉解压到一半的内容
            defer { try? fm.removeItem(at: temp) }
            try runTool("/usr/bin/ditto", ["-x", "-k", archive.path, temp.path], control: control)
            let contents = try fm.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent != "__MACOSX" }
            let dest: URL
            if contents.count == 1, let only = contents.first {
                dest = uniqueDestination(for: only.lastPathComponent, in: parent)
                try fm.moveItem(at: only, to: dest)
            } else {
                dest = uniqueDestination(for: archive.deletingPathExtension().lastPathComponent, in: parent)
                try fm.moveItem(at: temp, to: dest)
            }
            change.steps.append(.created(dest))
        }
    }

    static func runTool(_ path: String, _ args: [String], cwd: URL? = nil, control: OperationControl = OperationControl()) throws {
        try control.checkCancelled()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        if let cwd { process.currentDirectoryURL = cwd }
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        // 先把错误输出读完再等它退出：输出超过管道容量时，工具会停下来等人读，反过来等就会互相等死
        let data = control.withCancelHandler({ process.terminate() }) {
            errors.fileHandleForReading.readDataToEndOfFile()
        }
        process.waitUntilExit()
        try control.checkCancelled()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: data.prefix(600), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw FileEngineError.toolFailed(code: Int(process.terminationStatus), message: message)
        }
    }

    // MARK: - 撤销

    /// 倒着还原一次变化。返回的 outcome.change 是实际做了的还原，再还原它就是重做；restored 是放回原处的项目。
    static func revert(_ change: FileChange, control: OperationControl = OperationControl()) -> (outcome: BatchOutcome, restored: [URL]) {
        var outcome = BatchOutcome()
        var restored: [URL] = []
        steps: for step in change.steps.reversed() {
            if control.isCancelled {
                outcome.isCancelled = true
                break
            }
            do {
                switch step {
                case .moved(let original, let current), .replaced(let original, let current):
                    control.setCurrent(original.lastPathComponent)
                    try moveItem(at: current, to: original, control: control)
                    outcome.change.steps.append(.moved(from: current, to: original))
                    restored.append(original)
                case .created(let url):
                    // 新建的项目移到废纸篓而非直接删除，重做时再放回来
                    if let trashed = try moveToTrash(url) { outcome.change.steps.append(.moved(from: url, to: trashed)) }
                }
            } catch is CancellationError {
                outcome.isCancelled = true
                break steps
            } catch {
                outcome.failures.append(ItemFailure(url: subject(of: step), error: error))
            }
        }
        return (outcome, restored)
    }

    private static func subject(of step: FileChange.Step) -> URL {
        switch step {
        case .moved(_, let to): to
        case .created(let url): url
        case .replaced(let original, _): original
        }
    }

    // MARK: - 命名与路径

    static func uniqueDestination(for name: String, in dir: URL, asCopy: Bool = false) -> URL {
        let first = dir.appendingPathComponent(name)
        if !asCopy && !exists(first) { return first }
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
            if !exists(url) { return url }
            i += 1
        }
    }

    /// 是否存在（失效的符号链接也算，它同样占着名字）
    static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    private static func isRealDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    /// 解析符号链接后的真实路径；同一个文件夹可能有几种写法，要统一了才能比较
    static func realPath(_ url: URL) -> String {
        guard let real = realpath(url.path, nil) else { return url.standardizedFileURL.path }
        defer { free(real) }
        return String(cString: real)
    }

    /// `location` 是否就是文件夹 `folder` 或在它里面。符号链接本身不算文件夹。
    static func isFolder(_ folder: URL, containing location: URL) -> Bool {
        guard isRealDirectory(folder) else { return false }
        let outer = realPath(folder), inner = realPath(location)
        return inner == outer || inner.hasPrefix(outer.hasSuffix("/") ? outer : outer + "/")
    }

    /// 两个位置是否在同一宗卷（`a` 可以是符号链接，按链接本身所在位置算）
    static func isSameVolume(_ a: URL, _ b: URL) -> Bool {
        var x = stat(), y = stat()
        guard lstat(a.path, &x) == 0, stat(b.path, &y) == 0 else { return true }
        return x.st_dev == y.st_dev
    }

    private static func totalSize(of urls: [URL], control: OperationControl) -> Int64 {
        var total: Int64 = 0
        var info = stat()
        for url in urls {
            guard lstat(url.path, &info) == 0 else { continue }
            if info.st_mode & S_IFMT != S_IFDIR {
                total += info.st_size
                continue
            }
            guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in enumerator {
                if control.isCancelled { return total }
                if lstat(file.path, &info) == 0, info.st_mode & S_IFMT != S_IFDIR { total += info.st_size }
            }
        }
        return total
    }

    private static func posixError(_ code: Int32, _ url: URL) -> NSError {
        // 借系统的 Cocoa 错误说明：比“Operation not permitted”更好懂，也会随界面语言变化
        let cocoa: Int = switch code {
        case EACCES, EPERM: NSFileWriteNoPermissionError
        case ENOSPC, EDQUOT: NSFileWriteOutOfSpaceError
        case EEXIST: NSFileWriteFileExistsError
        case EROFS: NSFileWriteVolumeReadOnlyError
        case ENOENT: NSFileReadNoSuchFileError
        default: 0
        }
        let underlying = NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        guard cocoa != 0 else { return NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: url.path]) }
        return NSError(domain: NSCocoaErrorDomain, code: cocoa,
                       userInfo: [NSFilePathErrorKey: url.path, NSURLErrorKey: url, NSUnderlyingErrorKey: underlying])
    }

    // MARK: - 成批执行

    private static func batch(_ urls: [URL], control: OperationControl,
                              _ body: (URL, inout FileChange) throws -> Void) -> BatchOutcome {
        var outcome = BatchOutcome()
        for url in urls {
            if control.isCancelled {
                outcome.isCancelled = true
                break
            }
            control.setCurrent(url.lastPathComponent)
            do {
                try body(url, &outcome.change)
            } catch is CancellationError {
                outcome.isCancelled = true
                break
            } catch {
                outcome.failures.append(ItemFailure(url: url, error: error))
            }
        }
        return outcome
    }
}
