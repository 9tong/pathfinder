import Foundation
import Testing

/// 每个测试各用一个临时文件夹，结束时删掉；移进废纸篓的测试文件也一并清掉。
final class Sandbox {
    let root: URL
    private var trashed: [URL] = []

    init() throws {
        // 用真实路径：/var 是指向 /private/var 的链接
        let base = FileEngine.realPath(FileManager.default.temporaryDirectory)
        root = URL(fileURLWithPath: base).appendingPathComponent("PathfinderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        for url in trashed { try? FileManager.default.removeItem(at: url) }
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    func file(_ path: String, _ content: String = "x") throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
        return url
    }

    @discardableResult
    func folder(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func names(_ url: URL? = nil) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: (url ?? root).path)) ?? []).sorted()
    }

    func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    /// 记下操作放进废纸篓的东西，测试结束时清掉
    func track(_ change: FileChange) {
        for step in change.steps {
            switch step {
            case .moved(_, let to) where to.path.contains("/.Trash"): trashed.append(to)
            case .replaced(_, let url): trashed.append(url)
            default: break
            }
        }
    }
}

/// 挂载一个小磁盘映像，用来测试跨宗卷的拷贝与移动。
final class TestVolume {
    let url: URL
    private let image: URL

    init(in sandbox: Sandbox, megabytes: Int) throws {
        image = sandbox.root.appendingPathComponent("volume.dmg")
        url = try sandbox.folder("volume")
        try FileEngine.runTool("/usr/bin/hdiutil", ["create", "-quiet", "-size", "\(megabytes)m", "-fs", "HFS+", "-volname", "PFTest", image.path])
        try FileEngine.runTool("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-noautoopen", "-mountpoint", url.path, image.path])
    }

    deinit { try? FileEngine.runTool("/usr/bin/hdiutil", ["detach", "-quiet", "-force", url.path]) }
}

/// 等条件成立，最多等 timeout 秒
@MainActor
func eventually(_ timeout: Double = 5, _ condition: @MainActor () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return condition()
}
