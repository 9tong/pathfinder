import SwiftUI
import UniformTypeIdentifiers

/// 面板内容（头部、文件视图、底部滑块）。圆角卡片外观（裁切、边框、投影）由 PaneGridView 绘制，
/// 这样切换布局时只需动画卡片外形，内容只重新布局一次。
struct PaneView: View {
    @Bindable var pane: PaneState
    let isActive: Bool

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaBar(edge: .top) {
                PaneHeader(pane: pane, isActive: isActive)
            }
            .safeAreaBar(edge: .bottom) {
                if pane.viewMode == .thumbnails {
                    ThumbnailSizeBar(pane: pane)
                        .transition(.scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity))
                }
            }
            .animation(.smooth(duration: 0.25), value: pane.viewMode)
            .background(Color(nsColor: .controlBackgroundColor))
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { pane.dropAreaOrigin = $0 }
            // 整个面板只用这一个拖放处理：落在文件夹上就放进文件夹，否则放进当前文件夹。
            // 不在每个文件夹上各挂一个拖放目标——它们与外层的拖放目标叠在一起时收不到拖放。
            .onDrop(of: [.fileURL], delegate: PaneDropDelegate(pane: pane))
    }

    @ViewBuilder
    private var content: some View {
        if let error = pane.loadError {
            PaneErrorView(error: error, pane: pane)
        } else if pane.items.isEmpty {
            if pane.isLoading || pane.isSearching {
                ProgressView().controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contextMenu { BackgroundContextMenu(pane: pane) }
            } else {
                emptyState
                    .contextMenu { BackgroundContextMenu(pane: pane) }
            }
        } else {
            switch pane.viewMode {
            case .list:
                FileListView(pane: pane, isActive: isActive)
            case .tiles, .thumbnails:
                FileGridView(pane: pane, isActive: isActive)
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        Group {
            if !pane.trimmedSearch.isEmpty {
                ContentUnavailableView.search(text: pane.trimmedSearch)
            } else if KnownPlaces.isTrash(pane.currentFolder) {
                ContentUnavailableView("废纸篓是空的", systemImage: "trash")
            } else if pane.location == .recents {
                ContentUnavailableView("没有最近使用的项目", systemImage: "clock",
                                       description: Text("最近 30 天打开过的文件会出现在这里。"))
            } else {
                ContentUnavailableView("文件夹为空", systemImage: "folder",
                                       description: Text("可以把文件拖到这里。"))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { pane.clearSelection() }
    }
}

struct PaneErrorView: View {
    let error: LoadError
    let pane: PaneState

    var body: some View {
        switch error {
        case .permission(let url):
            ContentUnavailableView {
                Label("无法访问“\(Location.folder(url).title)”", systemImage: "lock.fill")
            } description: {
                Text("macOS 需要你在“隐私与安全性 › 完全磁盘访问权限”中允许 Pathfinder，才能读取这个位置。")
            } actions: {
                Button("打开系统设置") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                }
                .buttonStyle(.glassProminent)
                Button("重试") { pane.reload() }
                    .buttonStyle(.glass)
            }
        case .notFound:
            ContentUnavailableView {
                Label("文件夹已不存在", systemImage: "questionmark.folder")
            } actions: {
                Button("返回个人文件夹") { pane.navigate(to: .folder(KnownPlaces.home)) }
                    .buttonStyle(.glass)
            }
        case .other(let message):
            ContentUnavailableView {
                Label("无法读取此文件夹", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("重试") { pane.reload() }.buttonStyle(.glass)
            }
        }
    }
}

// MARK: - 缩略图大小滑块

/// 仅在缩略图模式下浮在面板右下角。
struct ThumbnailSizeBar: View {
    @Bindable var pane: PaneState

    var body: some View {
        HStack {
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Image(systemName: "photo").font(.system(size: 9))
                Slider(value: $pane.thumbnailSize, in: 56...240)
                    .controlSize(.mini)
                    .frame(width: 90)
                Image(systemName: "photo").font(.system(size: 13))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .glassEffect(.regular, in: .capsule)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
        .padding(.top, 4)
    }
}

/// 面板的拖放处理。
private struct PaneDropDelegate: DropDelegate {
    let pane: PaneState

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL]) }

    func dropEntered(info: DropInfo) {
        withAnimation(.easeOut(duration: 0.15)) { pane.isDropTargeted = true }
        _ = dropUpdated(info: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let folder = pane.dropFolder(at: info.location)
        if folder != pane.dropTargetFolder { pane.dropTargetFolder = folder }
        return DropProposal(operation: NSEvent.modifierFlags.contains(.option) ? .copy : .move)
    }

    func dropExited(info: DropInfo) {
        withAnimation(.easeOut(duration: 0.15)) { pane.isDropTargeted = false }
        pane.dropTargetFolder = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let folder = pane.dropFolder(at: info.location)
        let providers = info.itemProviders(for: [.fileURL])
        pane.isDropTargeted = false
        pane.dropTargetFolder = nil
        guard !providers.isEmpty else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for provider in providers {
                if let url = await Self.fileURL(from: provider) { urls.append(url) }
            }
            // 把文件夹拖到它自己身上时，不把它算进去
            urls.removeAll { $0.standardizedFileURL.path == folder?.standardizedFileURL.path }
            guard !urls.isEmpty else { return }
            _ = pane.acceptDrop(urls, into: folder)
        }
        return true
    }

    private static func fileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, _ in
                let url: URL? = switch item {
                case let data as Data: URL(dataRepresentation: data, relativeTo: nil)
                case let url as URL: url
                case let string as String: URL(string: string)
                default: nil
                }
                continuation.resume(returning: url?.isFileURL == true ? url : nil)
            }
        }
    }
}
