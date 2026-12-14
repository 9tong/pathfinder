import SwiftUI

/// 面板顶部浮动的液态玻璃控制条：前进后退、路径、搜索、显示方式、排序。
struct PaneHeader: View {
    @Bindable var pane: PaneState
    let isActive: Bool

    @Namespace private var glassNS
    @FocusState private var searchFocused: Bool
    @State private var width: CGFloat = 800

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            bar(compact: width < 620)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .padding(.horizontal, 10)
        .padding(.top, 9)
        .padding(.bottom, 6)
        .onChange(of: pane.searchFocusRequest) {
            withAnimation(.bouncy(duration: 0.35)) { pane.isSearchVisible = true }
            searchFocused = true
        }
        .onChange(of: searchFocused) { _, focused in
            if !focused, pane.searchText.isEmpty {
                withAnimation(.bouncy(duration: 0.35)) { pane.isSearchVisible = false }
            }
        }
    }

    private func bar(compact: Bool) -> some View {
        HStack(spacing: 8) {
            navigationButtons
            PathBar(pane: pane)
                .padding(.horizontal, 10)
                .frame(maxWidth: pane.isEditingPath ? .infinity : nil, alignment: .leading)
                .frame(height: 30)
                // 点按路径栏的空白处进入编辑
                .contentShape(Capsule())
                .onTapGesture { pane.beginPathEdit() }
                .glassEffect(.regular.interactive(), in: .capsule)
                .overlay {
                    if pane.isEditingPath {
                        Capsule().strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 1.5)
                            .allowsHitTesting(false)
                    }
                }
                .layoutPriority(pane.isEditingPath ? 2 : 1)
                .animation(.smooth(duration: 0.2), value: pane.isEditingPath)
            Spacer(minLength: 0)
            searchControl(compact: compact)
            if compact {
                viewModeMenu
            } else {
                viewModeSegments
            }
            sortMenu(compact: compact)
        }
    }

    // MARK: 导航

    private var navigationButtons: some View {
        HStack(spacing: 0) {
            iconButton("chevron.left", help: "返回（⌘[）", enabled: pane.canGoBack) { pane.goBack() }
            iconButton("chevron.right", help: "前进（⌘]）", enabled: pane.canGoForward) { pane.goForward() }
        }
        .padding(.horizontal, 2)
        .frame(height: 30)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func iconButton(_ symbol: String, help: LocalizedStringKey, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? .primary : .tertiary)
        .disabled(!enabled)
        .help(help)
    }

    // MARK: 搜索

    @ViewBuilder
    private func searchControl(compact: Bool) -> some View {
        if pane.isSearchVisible || !pane.searchText.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("搜索", text: $pane.searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($searchFocused)
                    .onSubmit { if pane.searchScope == .currentFolder, pane.items.count == 1 { pane.selectAll() } }
                    .onExitCommand { pane.closeSearch() }
                if pane.location != .recents {
                    Button {
                        pane.searchScope = pane.searchScope == .currentFolder ? .subfolders : .currentFolder
                    } label: {
                        Image(systemName: pane.searchScope == .subfolders ? "folder.fill.badge.gearshape" : "folder.badge.gearshape")
                            .font(.system(size: 12))
                            .foregroundStyle(pane.searchScope == .subfolders ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(pane.searchScope == .subfolders ? Text("正在搜索所有子文件夹（Spotlight）") : Text("仅搜索当前文件夹；点按以包含子文件夹"))
                }
                if !pane.searchText.isEmpty {
                    Button {
                        pane.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .frame(width: compact ? 150 : 210, height: 30)
            .glassEffect(.regular.interactive(), in: .capsule)
            .glassEffectID("search", in: glassNS)
        } else {
            Button {
                pane.requestSearchFocus()
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .glassEffectID("search", in: glassNS)
            .help("搜索（⌘F）")
        }
    }

    // MARK: 显示方式

    private var viewModeSegments: some View {
        HStack(spacing: 2) {
            ForEach(ViewMode.allCases) { mode in
                Button {
                    withAnimation(.smooth(duration: 0.25)) { pane.viewMode = mode }
                } label: {
                    Image(systemName: mode.symbol)
                        .font(.system(size: 12.5, weight: .medium))
                        .frame(width: 30, height: 26)
                        .contentShape(Rectangle())
                        .foregroundStyle(pane.viewMode == mode ? Color.white : .primary)
                        .background {
                            if pane.viewMode == mode {
                                Capsule()
                                    .fill(Color.accentColor.gradient)
                                    .matchedGeometryEffect(id: "modePill", in: glassNS)
                            }
                        }
                }
                .buttonStyle(.plain)
                .help(mode.title)
            }
        }
        .padding(2)
        .frame(height: 30)
        .glassEffect(.regular, in: .capsule)
    }

    private var viewModeMenu: some View {
        Menu {
            Picker("显示方式", selection: $pane.viewMode) {
                ForEach(ViewMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.symbol).tag(mode)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: pane.viewMode.symbol)
                .font(.system(size: 12.5, weight: .medium))
                .frame(width: 30, height: 30)
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .glassEffect(.regular.interactive(), in: .circle)
        .help("显示方式")
    }

    // MARK: 排序

    private func sortMenu(compact: Bool) -> some View {
        Menu {
            SortMenuItems(pane: pane)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: pane.sortOrder == .forward ? "arrow.up" : "arrow.down")
                    .font(.system(size: 11, weight: .bold))
                    .contentTransition(.symbolEffect(.replace))
                if !compact {
                    Text(pane.sortField.title)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, compact ? 0 : 11)
            .frame(minWidth: 30, minHeight: 30)
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .glassEffect(.regular.interactive(), in: .capsule)
        .help("排序方式：\(pane.sortField.title)（\(pane.sortOrder == .forward ? String(localized: "升序") : String(localized: "降序"))）")
    }
}

/// 排序菜单项：点按当前字段会切换升/降序。
struct SortMenuItems: View {
    let pane: PaneState
    @Environment(WorkspaceState.self) private var workspace

    var body: some View {
        Section("排序方式") {
            ForEach(SortField.allCases) { field in
                Toggle(isOn: Binding(get: { pane.sortField == field }, set: { _ in pane.setSort(field) })) {
                    Label(field.title, systemImage: field.symbol)
                }
            }
        }
        Section("顺序") {
            Toggle("升序", isOn: Binding(get: { pane.sortOrder == .forward }, set: { _ in pane.setSort(pane.sortField, order: .forward) }))
            Toggle("降序", isOn: Binding(get: { pane.sortOrder == .reverse }, set: { _ in pane.setSort(pane.sortField, order: .reverse) }))
        }
        Divider()
        Toggle("文件夹置顶", isOn: Binding(get: { workspace.foldersFirst }, set: { workspace.foldersFirst = $0 }))
    }
}

// MARK: - 路径栏

struct PathBar: View {
    let pane: PaneState

    var body: some View {
        if pane.isEditingPath {
            PathEditField(pane: pane)
        } else if pane.location == .recents {
            Label("最近使用", systemImage: "clock")
                .font(.system(size: 12.5, weight: .semibold))
                .lineLimit(1)
        } else {
            let crumbs = pane.breadcrumbs
            ViewThatFits(in: .horizontal) {
                crumbRow(crumbs, visible: crumbs.count)
                if crumbs.count > 3 { crumbRow(crumbs, visible: 3) }
                if crumbs.count > 2 { crumbRow(crumbs, visible: 2) }
                crumbRow(crumbs, visible: 1)
                    .truncationMode(.middle)
            }
        }
    }

    private func crumbRow(_ crumbs: [Crumb], visible: Int) -> some View {
        let hidden = Array(crumbs.dropLast(visible))
        let shown = Array(crumbs.suffix(visible))
        return HStack(spacing: 3) {
            if !hidden.isEmpty {
                Menu {
                    ForEach(hidden.reversed()) { crumb in
                        Button {
                            pane.navigate(to: .folder(crumb.url))
                        } label: {
                            Label { Text(crumb.title) } icon: { Image(nsImage: ThumbnailCache.shared.icon(for: crumb.url)) }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 22)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                chevron
            }
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, crumb in
                let isLast = index == shown.count - 1
                CrumbButton(crumb: crumb, isLast: isLast, pane: pane)
                if !isLast { chevron }
            }
        }
        .fixedSize(horizontal: visible > 1, vertical: false)
    }

    private var chevron: some View {
        Image(systemName: "chevron.compact.right")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.tertiary)
    }
}

private struct CrumbButton: View {
    let crumb: Crumb
    let isLast: Bool
    let pane: PaneState
    @State private var isTargeted = false
    @State private var frameOwner = UUID()

    var body: some View {
        Button {
            // 点按当前文件夹进入路径编辑，点按上层文件夹则跳转
            if isLast { pane.beginPathEdit() } else { pane.navigate(to: .folder(crumb.url)) }
        } label: {
            HStack(spacing: 4) {
                if isLast {
                    Image(nsImage: ThumbnailCache.shared.icon(for: crumb.url))
                        .resizable()
                        .frame(width: 15, height: 15)
                }
                Text(crumb.title)
                    .font(.system(size: 12.5, weight: isLast ? .semibold : .regular))
                    .foregroundStyle(isLast ? .primary : .secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background {
                if isTargeted || pane.dropTargetFolder == crumb.url {
                    Capsule().fill(Color.accentColor.opacity(0.25))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dropDestination(for: URL.self) { urls, _ in
            pane.acceptDrop(urls, into: crumb.url)
        } isTargeted: { isTargeted = $0 }
        // 内层的拖放目标收不到时，面板的拖放处理按这些位置判断落点
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { pane.crumbFrames[crumb.url] = ($0, frameOwner) }
        .onDisappear { if pane.crumbFrames[crumb.url]?.owner == frameOwner { pane.crumbFrames[crumb.url] = nil } }
        .help(isLast ? Text("\(crumb.url.path)\n点按以编辑路径") : Text(verbatim: crumb.url.path))
    }
}

/// 可编辑的路径：默认显示并全选当前文件夹的完整路径。回车前往，Esc 或点到别处取消。
private struct PathEditField: View {
    let pane: PaneState

    @State private var text: String
    @State private var invalid = false
    @State private var finished = false
    @FocusState private var focused: Bool

    init(pane: PaneState) {
        self.pane = pane
        _text = State(initialValue: pane.currentFolder?.path ?? "")
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: invalid ? "exclamationmark.circle.fill" : "folder")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(invalid ? Color.red : .secondary)
                .contentTransition(.symbolEffect(.replace))
            TextField("输入路径", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(invalid ? Color.red : .primary)
                .focused($focused)
                .onSubmit(go)
                .onExitCommand(perform: cancel)
                .onChange(of: text) { invalid = false }
                .onChange(of: focused) { _, isFocused in
                    if !isFocused { cancel() }
                }
        }
        .task {
            // 等文本框挂到窗口上再聚焦，然后全选路径
            try? await Task.sleep(for: .milliseconds(30))
            focused = true
            try? await Task.sleep(for: .milliseconds(30))
            (WorkspaceState.shared.mainWindow?.firstResponder as? NSTextView)?.selectAll(nil)
        }
    }

    private func go() {
        if pane.goToPath(text) {
            finished = true
        } else {
            withAnimation(.smooth(duration: 0.15)) { invalid = true }
            NSSound.beep()
        }
    }

    private func cancel() {
        guard !finished else { return }
        finished = true
        pane.endPathEdit()
    }
}
