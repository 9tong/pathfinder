import AppKit
import UniformTypeIdentifiers

/// 读取拖进来的内容。大多数拖放给的是文件路径；“照片”“邮件”、网页里的图片给的则是内容本身（或承诺稍后写出的文件），
/// 先存进临时文件夹，再放到目标位置。
enum DropReader {
    /// 能接受的内容。不含纯文本，免得拖一段选中的文字也变成文件。
    static let acceptedTypes: [UTType] = [.fileURL] + contentTypes
    private static let contentTypes: [UTType] = [.image, .movie, .audio, .pdf, .emailMessage]

    struct Contents: Sendable {
        /// 磁盘上已有的文件
        var files: [URL] = []
        /// 刚写进临时文件夹的文件
        var received: [URL] = []
        /// 临时文件夹，用完要删掉
        var staging: URL?
        /// 有几项没能读到
        var unreadable = 0
    }

    /// 要在松开鼠标的当下调用：所有读取立即开始，拖动剪贴板之后可能就失效了。
    @MainActor
    static func read(_ providers: [NSItemProvider]) -> Task<Contents, Never> {
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("PathfinderDrop-\(UUID().uuidString)", isDirectory: true)
        let pending = providers.map { start($0, staging: staging) }
        return Task {
            var contents = Contents()
            for stream in pending {
                var result = Item.unreadable
                for await item in stream { result = item }
                switch result {
                case .file(let url): contents.files.append(url)
                case .received(let url):
                    contents.received.append(url)
                    contents.staging = staging
                case .unreadable: contents.unreadable += 1
                }
            }
            return contents
        }
    }

    private enum Item: Sendable {
        case file(URL), received(URL), unreadable
    }

    private static func start(_ provider: NSItemProvider, staging: URL) -> AsyncStream<Item> {
        let (stream, continuation) = AsyncStream.makeStream(of: Item.self)
        let finish: @Sendable (Item) -> Void = {
            continuation.yield($0)
            continuation.finish()
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, _ in
                let url: URL? = switch item {
                case let data as Data: URL(dataRepresentation: data, relativeTo: nil)
                case let url as URL: url
                case let string as String: URL(string: string)
                default: nil
                }
                finish(url.flatMap { $0.isFileURL ? .file($0) : nil } ?? .unreadable)
            }
            return stream
        }
        guard let type = provider.registeredTypeIdentifiers.first(where: { id in
            UTType(id).map { type in contentTypes.contains { type.conforms(to: $0) } } == true
        }) else {
            finish(.unreadable)
            return stream
        }
        let suggested = provider.suggestedName
        _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
            // 系统给的文件在这个回调结束后就会被删掉，要马上移走
            guard let url else { return finish(.unreadable) }
            finish(keep(url, name: fileName(suggested: suggested, file: url, type: UTType(type)), in: staging).map(Item.received) ?? .unreadable)
        }
        return stream
    }

    /// 每个文件放进各自的子文件夹，这样同名的文件不会互相覆盖
    private static func keep(_ url: URL, name: String, in staging: URL) -> URL? {
        let folder = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let dest = folder.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            do { try FileManager.default.moveItem(at: url, to: dest) } catch { try FileManager.default.copyItem(at: url, to: dest) }
            return dest
        } catch {
            return nil
        }
    }

    /// 来源建议的名字不一定带扩展名，也可能含有路径分隔符
    static func fileName(suggested: String?, file: URL, type: UTType?) -> String {
        let clean = suggested?.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !clean.isEmpty, !clean.hasPrefix(".") else { return file.lastPathComponent }
        let ext = file.pathExtension.isEmpty ? (type?.preferredFilenameExtension ?? "") : file.pathExtension
        let current = (clean as NSString).pathExtension
        if ext.isEmpty || current.caseInsensitiveCompare(ext) == .orderedSame { return clean }
        if let currentType = UTType(filenameExtension: current), let type, !current.isEmpty, currentType.conforms(to: type) { return clean }
        return "\(clean).\(ext)"
    }
}
