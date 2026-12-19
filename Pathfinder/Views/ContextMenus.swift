import SwiftUI

/// 文件/文件夹的右键菜单。
struct FileContextMenu: View {
    let pane: PaneState
    let targets: [FileItem]

    @Environment(WorkspaceState.self) private var workspace
    @Environment(SidebarStore.self) private var sidebar

    private var urls: [URL] { targets.map(\.url) }
    private var single: FileItem? { targets.count == 1 ? targets.first : nil }
    private var onlyProtected: Bool { targets.allSatisfy(\.isProtected) }
    private var subject: String {
        if let single { return String(localized: "“\(single.displayName)”") }
        return String(localized: "\(targets.count) 个项目")
    }

    var body: some View {
        Button("打开", systemImage: "arrow.up.forward.square") { pane.open(targets) }

        if let single, !single.isDirectory {
            OpenWithMenu(urls: urls, sample: single.url)
        }

        if let folder = targets.first(where: \.resolvesToDirectory), workspace.layout.paneCount > 1 {
            Menu("在其他面板中打开", systemImage: "rectangle.split.2x1") {
                ForEach(workspace.visiblePanes.filter { $0.id != pane.id }) { other in
                    Button("面板 \(other.id + 1) · \(other.location.title)", systemImage: "rectangle.portrait") {
                        workspace.open(.folder(folder.resolvedURL), inPane: other.id)
                    }
                }
            }
        }

        Divider()

        Button("快速查看", systemImage: "eye") {
            QuickLookController.shared.toggle(urls: urls)
        }
        Button("显示简介", systemImage: "info.circle") { workspace.showInfo(urls) }
        Button("重命名…", systemImage: "pencil") {
            if let single { pane.beginRename(single.url) }
        }
        .disabled(single == nil || single?.isProtected == true)

        Divider()

        Button("压缩\(subject)", systemImage: "archivebox") {
            FileOps.compress(urls) { pane.reload() }
        }
        if let single, single.isArchive {
            Button("解压缩", systemImage: "doc.zipper") {
                FileOps.decompress(single.url) { pane.reload() }
            }
        }
        Button("复制副本", systemImage: "plus.square.on.square") {
            FileOps.duplicate(urls) { pane.reload() }
        }
        .disabled(onlyProtected)
        Button("拷贝", systemImage: "doc.on.doc") { FileOps.copyToPasteboard(urls) }
        Button("拷贝路径", systemImage: "link") { FileOps.copyPaths(urls) }
        ShareMenu(urls: urls)

        Divider()

        if let single, single.isDirectory {
            if sidebar.isFavorite(single.url) {
                Button("从个人收藏中移除", systemImage: "star.slash") { sidebar.removeFavorite(.folder(single.url)) }
            } else {
                Button("加入个人收藏", systemImage: "star") { sidebar.addFavorite(single.url) }
            }
            Button("在终端中打开", systemImage: "terminal") { FileOps.openInTerminal(single.url) }
        }
        Button("在 Finder 中显示", systemImage: "macwindow") { FileOps.revealInFinder(urls) }

        if targets.contains(where: { $0.cloudStatus == .notDownloaded }) {
            Button("立即下载", systemImage: "icloud.and.arrow.down") { FileOps.downloadFromCloud(urls) { pane.reload() } }
        } else if targets.contains(where: { $0.cloudStatus == .downloaded }) {
            Button("移除下载项", systemImage: "icloud") { FileOps.evictFromCloud(urls) { pane.reload() } }
        }

        Divider()

        // 在项目上右键也能在当前目录新建文件夹（“最近使用”等非文件夹位置没有当前目录）
        if pane.currentFolder != nil {
            Button("新建文件夹", systemImage: "folder.badge.plus") { pane.newFolder() }
            Divider()
        }

        Button("移到废纸篓", systemImage: "trash", role: .destructive) {
            FileOps.trash(urls) { pane.reload() }
        }
        .disabled(onlyProtected)
        Button("立即删除…", systemImage: "xmark.bin", role: .destructive) {
            FileOps.deleteImmediately(urls) { pane.reload() }
        }
        .disabled(onlyProtected)
    }
}

/// “打开方式”子菜单。
struct OpenWithMenu: View {
    let urls: [URL]
    let sample: URL

    var body: some View {
        Menu("打开方式", systemImage: "arrow.up.forward.app") {
            let apps = AppCatalog.applications(for: sample)
            ForEach(apps) { app in
                Button {
                    FileOps.open(urls, with: app.url)
                } label: {
                    Label {
                        Text(app.isDefault ? String(localized: "\(app.name)（默认）") : app.name)
                    } icon: {
                        Image(nsImage: app.icon)
                    }
                }
                if app.isDefault && apps.count > 1 { Divider() }
            }
            Divider()
            Button("其他…", systemImage: "ellipsis.circle") { FileOps.chooseApplicationAndOpen(urls) }
        }
    }
}

/// “共享”子菜单：直接列出系统的共享方式，不必再经过一次弹窗选择。
struct ShareMenu: View {
    let urls: [URL]

    var body: some View {
        Menu("共享", systemImage: "square.and.arrow.up") {
            let services = ShareCatalog.services(for: urls)
            // 不能用服务对象本身当 ID：同一服务的不同实例 isEqual 为真、哈希却不同，违反 Hashable 约定，SwiftUI 内部的字典会因此崩溃
            ForEach(services, id: \.menuItemTitle) { service in
                Button {
                    ShareCatalog.perform(service, with: urls)
                } label: {
                    Label {
                        Text(service.menuItemTitle)
                    } icon: {
                        Image(nsImage: ShareCatalog.icon(of: service))
                    }
                }
            }
            if services.isEmpty {
                Button("没有可用的共享方式") {}.disabled(true)
            }
        }
    }
}

/// 在面板空白处右键。
struct BackgroundContextMenu: View {
    let pane: PaneState
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SidebarStore.self) private var sidebar

    var body: some View {
        if let folder = pane.currentFolder {
            Button("新建文件夹", systemImage: "folder.badge.plus") { pane.newFolder() }
            Button("粘贴项目", systemImage: "doc.on.clipboard") { pane.paste(move: false) }
                .disabled(!FileOps.pasteboardHasFiles)
            Button("移动项目到这里", systemImage: "arrow.right.doc.on.clipboard") { pane.paste(move: true) }
                .disabled(!FileOps.pasteboardHasFiles)
            Divider()
            Menu("显示方式", systemImage: "eye") {
                Picker("显示方式", selection: Binding(get: { pane.viewMode }, set: { pane.viewMode = $0 })) {
                    ForEach(ViewMode.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                .pickerStyle(.inline)
            }
            Menu("排序方式", systemImage: "arrow.up.arrow.down") {
                SortMenuItems(pane: pane)
            }
            Divider()
            Button("显示简介", systemImage: "info.circle") { workspace.showInfo([folder]) }
            Button("在 Finder 中显示", systemImage: "macwindow") { FileOps.revealInFinder([folder]) }
            Button("在终端中打开", systemImage: "terminal") { FileOps.openInTerminal(folder) }
            Button("拷贝路径", systemImage: "link") { FileOps.copyPaths([folder]) }
            if sidebar.isFavorite(folder) {
                Button("从个人收藏中移除", systemImage: "star.slash") { sidebar.removeFavorite(.folder(folder)) }
            } else {
                Button("加入个人收藏", systemImage: "star") { sidebar.addFavorite(folder) }
            }
            if KnownPlaces.isTrash(folder) {
                Divider()
                Button("清倒废纸篓…", systemImage: "trash.slash") { FileOps.emptyTrash() }
            }
        } else {
            Menu("排序方式", systemImage: "arrow.up.arrow.down") {
                SortMenuItems(pane: pane)
            }
        }
        Divider()
        Button("刷新", systemImage: "arrow.clockwise") { pane.reload() }
    }
}
