import ImageIO
import SwiftUI

/// “显示简介”：在当前窗口以表单弹出；选中多个项目时可左右切换。
struct InfoView: View {
    let urls: [URL]

    @Environment(\.dismiss) private var dismiss
    @State private var index = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("简介", systemImage: "info.circle")
                    .font(.headline)
                Spacer()
                if urls.count > 1 {
                    HStack(spacing: 2) {
                        Button { index = max(0, index - 1) } label: {
                            Image(systemName: "chevron.left").frame(width: 24, height: 22)
                        }
                        .disabled(index == 0)
                        Text("\(index + 1) / \(urls.count)")
                            .font(.callout)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 44)
                        Button { index = min(urls.count - 1, index + 1) } label: {
                            Image(systemName: "chevron.right").frame(width: 24, height: 22)
                        }
                        .disabled(index == urls.count - 1)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 6)
                    .frame(height: 28)
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
            }

            InfoContent(url: urls[index])
                .id(urls[index])
                .transition(.opacity)

            HStack {
                Button("在 Finder 中显示") { FileOps.revealInFinder([urls[index]]) }
                    .buttonStyle(.glass)
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
            }
            .controlSize(.large)
        }
        .padding(22)
        .frame(width: 440)
        .animation(.smooth(duration: 0.2), value: index)
        .onKeyPress(.leftArrow) { index = max(0, index - 1); return .handled }
        .onKeyPress(.rightArrow) { index = min(urls.count - 1, index + 1); return .handled }
    }
}

private struct InfoContent: View {
    let url: URL

    @State private var item: FileItem?
    @State private var loaded = false
    @State private var folderSize: Int64?
    @State private var folderCount: Int?
    @State private var dimensions: String?
    @State private var defaultApp: String?

    var body: some View {
        Group {
            if let item {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 14) {
                        FileThumbnail(item: item, side: 72)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.displayName)
                                .font(.title3.weight(.semibold))
                                .lineLimit(2)
                                .textSelection(.enabled)
                            Text(item.kind).foregroundStyle(.secondary)
                            Text(sizeText).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }

                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 9) {
                        row("种类", item.kind)
                        row("大小", sizeText)
                        if let folderCount { row("包含", String(localized: "\(folderCount) 个项目")) }
                        if let dimensions { row("尺寸", dimensions) }
                        row("位置", (item.parentURL.path as NSString).abbreviatingWithTildeInPath)
                        Divider().gridCellUnsizedAxes(.horizontal)
                        row("创建时间", long(item.dateCreated))
                        row("修改时间", long(item.dateModified))
                        row("添加时间", long(item.dateAdded))
                        row("上次打开", long(item.dateLastOpened))
                        if let defaultApp {
                            Divider().gridCellUnsizedAxes(.horizontal)
                            row("打开方式", defaultApp)
                        }
                    }
                    .font(.callout)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            } else if loaded {
                ContentUnavailableView("无法读取项目", systemImage: "questionmark.folder")
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .task(id: url) { await load() }
    }

    private var sizeText: String {
        if let size = item?.size {
            // 小于 1000 字节时，取整后的大小已经是精确值，不再重复显示
            return size < 1000 ? Formatters.size(size)
                : String(localized: "\(Formatters.size(size))（\(size.formatted()) 字节）")
        }
        if let folderSize { return Formatters.size(folderSize) }
        if CloudStorage.contains(url), CloudStorage.isDataless(url) { return "--" }
        return item?.isDirectory == true || item?.isPackage == true ? String(localized: "正在计算…") : "--"
    }

    private func row(_ title: LocalizedStringKey, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).textSelection(.enabled).lineLimit(3)
        }
    }

    private func long(_ date: Date?) -> String {
        guard let date else { return "--" }
        return Formatters.longDate.string(from: date)
    }

    private func load() async {
        let target = url
        item = await Task.detached { FileItem(url: target) }.value
        loaded = true
        guard let item else { return }

        if !item.isDirectory, let app = NSWorkspace.shared.urlForApplication(toOpen: target) {
            defaultApp = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
        }
        // 第三方云盘里未下载的内容不去读，否则看一眼简介就会触发下载
        if CloudStorage.contains(target), CloudStorage.isDataless(target) { return }
        if let type = item.contentType, type.conforms(to: .image) {
            dimensions = await Task.detached { Self.imageDimensions(target) }.value
        }
        if item.isDirectory || item.isPackage {
            // 关掉简介或切到别的项目时停止统计，否则大文件夹会在后台继续扫很久
            let scan = Task.detached(priority: .utility) { Self.folderStats(target) }
            let (size, count) = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
            guard !Task.isCancelled else { return }
            folderSize = size
            if item.isDirectory { folderCount = count }
        }
    }

    nonisolated private static func imageDimensions(_ url: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return "\(w) × \(h)"
    }

    nonisolated private static func folderStats(_ url: URL) -> (Int64, Int) {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        let direct = (try? FileManager.default.contentsOfDirectory(atPath: url.path).count) ?? 0
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return (0, direct) }
        var total: Int64 = 0
        let inCloud = CloudStorage.contains(url)
        for case let file as URL in enumerator {
            if Task.isCancelled { break }
            if inCloud, CloudStorage.isDataless(file) { enumerator.skipDescendants() }
            let v = try? file.resourceValues(forKeys: Set(keys))
            total += Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? 0)
        }
        return (total, direct)
    }
}
