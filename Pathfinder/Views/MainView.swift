import SwiftUI

struct MainView: View {
    @Environment(WorkspaceState.self) private var workspace
    @State private var columnVisibility = NavigationSplitViewVisibility.all

    var body: some View {
        @Bindable var workspace = workspace
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 320)
        } detail: {
            PaneGridView()
                .padding(.leading, SidebarCard.isActive && columnVisibility != .detailOnly ? 10 + SidebarCard.inset : 10)
                .padding(.trailing, 10)
                .padding(.bottom, 10)
                .padding(.top, 4)
                .overlay(alignment: .bottomTrailing) { OperationsPanel().padding(24) }
        }
        .navigationTitle(workspace.activePane.location.title)
        .navigationSubtitle(subtitle)
        .toolbar { MainToolbar() }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .sheet(item: $workspace.sheet) { sheet in
            switch sheet {
            case .info(let urls):
                InfoView(urls: urls)
            case .goToFolder(let paneID):
                GoToFolderSheet(pane: workspace.panes[paneID])
            }
        }
        .background(WindowAccessor { workspace.attach(window: $0) })
        .frame(minWidth: 900, minHeight: 560)
    }

    private var subtitle: String {
        let pane = workspace.activePane
        let count = pane.items.count
        return workspace.layout.paneCount > 1 ? String(localized: "面板 \(pane.id + 1) · \(count) 项") : String(localized: "\(count) 项")
    }
}

// MARK: - 工具栏

struct MainToolbar: ToolbarContent {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SidebarStore.self) private var sidebar

    var body: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            LayoutPicker()
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                workspace.activePane.newFolder()
            } label: {
                Label("新建文件夹", systemImage: "folder.badge.plus")
            }
            .help("新建文件夹（⇧⌘N）")
            .disabled(workspace.activePane.currentFolder == nil)

            Button {
                workspace.showHidden.toggle()
            } label: {
                Label("隐藏文件", systemImage: workspace.showHidden ? "eye" : "eye.slash")
            }
            .help(workspace.showHidden ? Text("不显示隐藏文件（⇧⌘.）") : Text("显示隐藏文件（⇧⌘.）"))
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItem(placement: .primaryAction) {
            Menu {
                let pane = workspace.activePane
                if let folder = pane.currentFolder {
                    Button("在 Finder 中显示", systemImage: "macwindow") { FileOps.revealInFinder([folder]) }
                    Button("在终端中打开", systemImage: "terminal") { FileOps.openInTerminal(folder) }
                    Button("拷贝路径", systemImage: "link") { FileOps.copyPaths([folder]) }
                    Divider()
                    if sidebar.isFavorite(folder) {
                        Button("从个人收藏中移除", systemImage: "star.slash") { sidebar.removeFavorite(.folder(folder)) }
                    } else {
                        Button("加入个人收藏", systemImage: "star") { sidebar.addFavorite(folder) }
                    }
                    Divider()
                }
                Button("前往文件夹…", systemImage: "arrow.right.circle") {
                    workspace.sheet = .goToFolder(paneID: workspace.activePaneID)
                }
                Button("显示简介", systemImage: "info.circle") { workspace.showInfo() }
                Divider()
                Toggle("文件夹置顶", isOn: Binding(get: { workspace.foldersFirst }, set: { workspace.foldersFirst = $0 }))
                Divider()
                SettingsLink {
                    Label("设置…", systemImage: "gearshape")
                }
            } label: {
                Label("更多", systemImage: "ellipsis")
            }
            .menuIndicator(.hidden)
        }
    }
}

/// 工具栏中间的布局切换器。
struct LayoutPicker: View {
    @Environment(WorkspaceState.self) private var workspace

    var body: some View {
        Picker("布局", selection: Binding(
            get: { workspace.layout },
            set: { newValue in withAnimation(.smooth(duration: 0.38)) { workspace.layout = newValue } }
        )) {
            ForEach(PaneLayout.allCases) { layout in
                Image(nsImage: layout.glyph)
                    .help(layout.title)
                    .tag(layout)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

/// 取得 SwiftUI 视图所在的 NSWindow。
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = AccessorView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class AccessorView: NSView {
        var onWindow: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }
}
