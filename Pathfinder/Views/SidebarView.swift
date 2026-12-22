import SwiftUI

struct SidebarView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SidebarStore.self) private var store
    @AppStorage("sidebar.favoritesExpanded") private var favoritesExpanded = true
    @AppStorage("sidebar.recentExpanded") private var recentExpanded = true
    @AppStorage("sidebar.locationsExpanded") private var locationsExpanded = true

    var body: some View {
        List(selection: selection) {
            Section(isExpanded: $favoritesExpanded) {
                ForEach(store.favoriteEntries) { row($0) }
                    .onMove { store.moveFavorites(from: $0, to: $1) }
                    .dropDestination(for: URL.self) { urls, index in
                        // 把文件夹拖进“个人收藏”即可加入
                        let (urls, copies) = DragCopies.resolve(urls, originals: DragSource.current)
                        DragCopies.discard(copies)
                        for url in urls.reversed() where isFolder(url) {
                            store.addFavorite(url, at: index)
                        }
                    }
            } header: {
                Text("个人收藏").modifier(SidebarInk(level: .secondary))
            }

            if !store.cloud.isEmpty {
                Section {
                    ForEach(store.cloud) { row($0) }
                } header: {
                    Text("云盘").modifier(SidebarInk(level: .secondary))
                }
            }

            if !store.recentEntries.isEmpty {
                Section(isExpanded: $recentExpanded) {
                    ForEach(store.recentEntries) { row($0) }
                } header: {
                    Text("最近访问").modifier(SidebarInk(level: .secondary))
                }
            }

            Section(isExpanded: $locationsExpanded) {
                ForEach(store.volumes) { row($0) }
                row(store.trash)
            } header: {
                Text(String(localized: "sidebar.locations", defaultValue: "位置")).modifier(SidebarInk(level: .secondary))
            }
        }
        .listStyle(.sidebar)
        .modifier(SidebarToggleInCard())
        .modifier(SidebarToneModifier(tone: store.theme.isEnabled ? store.theme.tone : .auto))
        .scrollContentBackground(.hidden)
        .background {
            // macOS 27 上渐变在玻璃之下（见 SidebarCard），这里只画颗粒与边缘高光；macOS 26 上全部铺在列表背后
            if SidebarCard.isActive {
                SidebarThemeLayer(layers: .grain, cornerRadius: SidebarCard.cornerRadius).ignoresSafeArea()
            } else {
                SidebarThemeLayer().ignoresSafeArea()
            }
        }
        // 右键侧边栏空白处（行上的菜单末尾也有同一项）
        .contextMenu { themeMenuItem }
        .popover(isPresented: Binding(get: { store.isThemeEditorPresented },
                                      set: { store.isThemeEditorPresented = $0 }),
                 arrowEdge: .trailing) {
            SidebarThemeEditor()
                .environment(store)
        }
    }

    @ViewBuilder
    private var themeMenuItem: some View {
        Button("侧边栏外观…", systemImage: "paintpalette") {
            if !store.theme.isEnabled { store.theme.isEnabled = true }
            store.isThemeEditorPresented = true
        }
        if store.theme.isEnabled {
            Button("关闭侧边栏配色", systemImage: "circle.slash") { store.theme.isEnabled = false }
        }
    }

    // MARK: - 选择 = 让活动面板跳转

    private var selection: Binding<String?> {
        Binding(
            get: { store.entryID(for: workspace.activePane.location) },
            set: { id in
                guard let id, let entry = store.entry(withID: id) else { return }
                workspace.activePane.navigate(to: entry.location)
            }
        )
    }

    // MARK: - 行

    /// 松手那一刻是否按着 ⌥。系统读完拖来的内容才调用放入动作，那时 ⌥ 可能已经松开了
    @State private var optionAtDrop: Bool?

    @ViewBuilder
    private func row(_ entry: SidebarEntry) -> some View {
        HStack(spacing: 0) {
            Label {
                Text(entry.title).lineLimit(1).modifier(SidebarInk())
            } icon: {
                Image(systemName: entry.symbol)
            }
            Spacer(minLength: 4)
            if entry.isEjectable {
                Button {
                    store.eject(entry)
                } label: {
                    Image(systemName: "eject")
                        .font(.system(size: 11, weight: .semibold))
                        .modifier(SidebarInk(level: .secondary))
                }
                .buttonStyle(.plain)
                .help("推出")
            }
        }
        // 所在宗卷没有连接、或文件夹已不存在的收藏：保留，但显示为灰色
        .opacity(entry.isAvailable ? 1 : 0.45)
        .help(entry.isAvailable ? Text(verbatim: "") : Text("找不到“\(entry.title)”：文件夹已不存在，或所在的宗卷没有连接。"))
        .tag(entry.id)
        .contextMenu { menu(for: entry) }
        .dropDestination(for: URL.self) { urls, _ in
            let option = optionAtDrop ?? NSEvent.modifierFlags.contains(.option)
            optionAtDrop = nil
            guard let url = entry.location.url, entry.isAvailable else { return false }
            FileOps.drop(urls, into: url, forceCopy: option) { workspace.panes.forEach { $0.reload() } }
            return true
        } isTargeted: { targeted in
            optionAtDrop = targeted ? nil : NSEvent.modifierFlags.contains(.option)
        }
    }

    @ViewBuilder
    private func menu(for entry: SidebarEntry) -> some View {
        let visible = workspace.visiblePanes
        if visible.count > 1 {
            ForEach(visible) { pane in
                Button("在面板 \(pane.id + 1) 中打开", systemImage: "rectangle.portrait") { workspace.open(entry.location, inPane: pane.id) }
            }
            Divider()
        }
        if let url = entry.location.url {
            Button("在 Finder 中显示", systemImage: "macwindow") { FileOps.revealInFinder([url]) }
            Button("显示简介", systemImage: "info.circle") { workspace.showInfo([url]) }
        }
        switch entry.kind {
        case .favorite:
            Divider()
            Button("从个人收藏中移除", systemImage: "star.slash") { store.removeFavorite(entry.location) }
            Button("恢复默认个人收藏", systemImage: "arrow.counterclockwise") { store.restoreDefaultFavorites() }
        case .recent:
            Divider()
            if let u = entry.location.url, !store.isFavorite(u) {
                Button("加入个人收藏", systemImage: "star") { store.addFavorite(u) }
            }
            Button("从列表中移除", systemImage: "minus.circle") { if let u = entry.location.url { store.removeRecent(u) } }
            Button("清除最近访问", systemImage: "clock.badge.xmark") { store.clearRecents() }
        case .trash:
            Divider()
            Button("清倒废纸篓…", systemImage: "trash.slash") { FileOps.emptyTrash() }
        case .volume, .cloud:
            if let u = entry.location.url, !store.isFavorite(u) {
                Divider()
                Button("加入个人收藏", systemImage: "star") { store.addFavorite(u) }
            }
            if entry.isEjectable {
                Divider()
                Button("推出", systemImage: "eject") { store.eject(entry) }
            }
        }
        Divider()
        themeMenuItem
    }

    private func isFolder(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}

/// 侧边栏的文字用实色：列表默认的文字颜色会与背景混合，配色变浅、变透明时字也跟着发淡。图标仍交给系统。
/// 选中行如果由系统画成强调色底（backgroundProminence 为 increased），仍用系统的文字颜色。
private struct SidebarInk: ViewModifier {
    enum Level { case primary, secondary }

    var level: Level = .primary
    @Environment(\.colorScheme) private var scheme
    @Environment(\.backgroundProminence) private var prominence

    private var color: Color {
        switch (level, scheme) {
        case (.primary, .dark): Color(white: 0.94)
        case (.primary, _): Color(white: 0.1)
        case (.secondary, .dark): Color(white: 0.74)
        case (.secondary, _): Color(white: 0.3)
        }
    }

    func body(content: Content) -> some View {
        if prominence == .increased {
            content
        } else {
            content.foregroundStyle(color)
        }
    }
}

/// 配色固定为浅色或深色时，侧边栏（玻璃、文字、选中样式）随之切换明暗，与应用其余部分无关。
private struct SidebarToneModifier: ViewModifier {
    let tone: SidebarTheme.Tone
    @Environment(WorkspaceState.self) private var workspace

    func body(content: Content) -> some View {
        Group {
            if let scheme = tone.colorScheme {
                content.environment(\.colorScheme, scheme)
            } else {
                content
            }
        }
        .onChange(of: tone, initial: true) { applyAppKitAppearance() }
        .onChange(of: workspace.layout) { applyAppKitAppearance() }
    }

    private func applyAppKitAppearance() {
        DispatchQueue.main.async {
            guard let window = workspace.mainWindow,
                  let wrapper = SidebarCard.sidebarWrapper(in: window) else { return }
            wrapper.appearance = tone.appearance
        }
    }
}

/// macOS 27 上系统的侧边栏按钮带 36pt 的玻璃底座，上沿正好贴住卡片（卡片也留 8pt 边）。
/// 这里换成一个小一点的玻璃圆圈（侧边栏收起后它仍留在工具栏上）；macOS 26 保持系统按钮。
private struct SidebarToggleInCard: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 27, *) {
            content
                .toolbar(removing: .sidebarToggle)
                .toolbar {
                    ToolbarSpacer(.flexible)
                    ToolbarItem(placement: .automatic) { SidebarToggleButton() }
                        .sharedBackgroundVisibility(.hidden)
                }
        } else {
            content
        }
    }
}

private struct SidebarToggleButton: View {
    var body: some View {
        Button {
            SidebarCard.toggleSidebar()
        } label: {
            Image(systemName: "sidebar.left")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 26, height: 26)
                .contentShape(Circle())
                .glassEffect(.regular.interactive(), in: Circle())
                // 卡片比分栏外框向右多出 8pt，圆圈跟着靠过去
                .offset(x: SidebarCard.inset - 2)
        }
        .buttonStyle(.plain)
        .help("显示或隐藏侧边栏")
    }
}
