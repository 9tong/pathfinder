import SwiftUI

/// 列表视图：原生 NSTableView 驱动，点击表头即可按字段升/降序排序，右键表头可显示更多列。
struct FileListView: View {
    @Bindable var pane: PaneState
    let isActive: Bool

    @State private var columns = TableColumnCustomization<FileItem>()
    /// 进入“最近使用”之前“上次打开日期”列的显示状态，离开时恢复
    @State private var lastOpenedBeforeRecents: Visibility?
    @FocusState private var focused: Bool

    var body: some View {
        ScrollViewReader { proxy in
            Table(of: FileItem.self, selection: $pane.selection, sortOrder: $pane.sortComparators, columnCustomization: $columns) {
                TableColumn("名称", sortUsing: FileSortComparator(.name)) { item in
                    NameCell(item: item, pane: pane, isRenaming: pane.renamingURL == item.url)
                }
                .width(min: 160, ideal: 280)
                .customizationID("name")
                .disabledCustomizationBehavior(.visibility)

                TableColumn("日期", sortUsing: FileSortComparator(.date)) { item in
                    DateCell(date: item.date)
                }
                .width(min: 100, ideal: 150)
                .customizationID("date")

                TableColumn("上次打开日期", sortUsing: FileSortComparator(.dateLastOpened)) { item in
                    DateCell(date: item.dateLastOpened)
                }
                .width(min: 100, ideal: 150)
                .customizationID("lastOpened")
                .defaultVisibility(.hidden)

                TableColumn("创建日期", sortUsing: FileSortComparator(.dateCreated)) { item in
                    DateCell(date: item.dateCreated)
                }
                .width(min: 100, ideal: 150)
                .customizationID("created")
                .defaultVisibility(.hidden)

                TableColumn("大小", sortUsing: FileSortComparator(.size)) { item in
                    Text(Formatters.size(item.size))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 60, ideal: 80)
                .alignment(.trailing)
                .customizationID("size")

                TableColumn("种类", sortUsing: FileSortComparator(.kind)) { item in
                    Text(item.kind).foregroundStyle(.secondary).lineLimit(1)
                }
                .width(min: 80, ideal: 130)
                .customizationID("kind")

                TableColumn("位置") { item in
                    Text(item.parentDisplayName).foregroundStyle(.secondary).lineLimit(1)
                }
                .width(min: 80, ideal: 140)
                .customizationID("location")
                .defaultVisibility(.hidden)
            } rows: {
                ForEach(pane.items) { item in
                    // 拖到文件夹行上的放入由面板的拖放处理完成（按落点所在的行判断）
                    TableRow(item)
                        .itemProvider { DragSource.provider(for: item.url) }
                }
            }
            .contextMenu(forSelectionType: URL.self) { urls in
                if urls.isEmpty {
                    BackgroundContextMenu(pane: pane)
                } else {
                    FileContextMenu(pane: pane, targets: pane.targets(for: urls))
                }
            } primaryAction: { urls in
                pane.open(urls: urls)
            }
            .tableStyle(.inset(alternatesRowBackgrounds: true))
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 26)
            .focused($focused)
            .onChange(of: pane.scrollTarget) { _, target in
                guard let target else { return }
                proxy.scrollTo(target)
            }
            .onChange(of: pane.focusRequest) { focused = true }
            .onChange(of: isActive) { _, active in if active { focused = true } }
            .onAppear {
                showsLocationColumnIfNeeded()
                if isActive { focused = true }
            }
            .onChange(of: pane.location) { showsLocationColumnIfNeeded() }
            .onChange(of: pane.isRecursiveSearch) { showsLocationColumnIfNeeded() }
            .onChange(of: columns[visibility: "lastOpened"], initial: true) { _, visibility in
                pane.setShowsLastOpenedColumn(visibility == .visible)
            }
            .onDisappear { pane.setShowsLastOpenedColumn(false) }
        }
    }

    /// 在“最近使用”和子文件夹搜索结果中自动显示“位置”列。
    private func showsLocationColumnIfNeeded() {
        let needs = pane.location == .recents || pane.isRecursiveSearch
        columns[visibility: "location"] = needs ? .visible : .hidden
        if pane.location == .recents {
            if lastOpenedBeforeRecents == nil { lastOpenedBeforeRecents = columns[visibility: "lastOpened"] }
            columns[visibility: "lastOpened"] = .visible
        } else if let saved = lastOpenedBeforeRecents {
            columns[visibility: "lastOpened"] = saved
            lastOpenedBeforeRecents = nil
        }
    }
}

struct NameCell: View {
    let item: FileItem
    let pane: PaneState
    let isRenaming: Bool

    var body: some View {
        nameRow
            .background {
                // 拖动经过这个文件夹时高亮
                if pane.dropTargetFolder == item.url {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.accentColor.opacity(0.22))
                        .padding(.horizontal, -4)
                        .padding(.vertical, -2)
                }
            }
    }

    private var nameRow: some View {
        HStack(spacing: 7) {
            Image(nsImage: ThumbnailCache.shared.icon(for: item.url))
                .resizable()
                .interpolation(.high)
                .frame(width: 18, height: 18)
                .opacity(item.isHidden ? 0.5 : 1)
            if isRenaming {
                InlineRenameField(item: item, pane: pane, font: .preferredFont(forTextStyle: .body))
            } else {
                Text(item.displayName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .opacity(item.isHidden ? 0.6 : 1)
            }
            if item.cloudStatus == .notDownloaded {
                Image(systemName: "icloud.and.arrow.down")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct DateCell: View {
    let date: Date?
    var body: some View {
        Text(Formatters.date(date))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .monospacedDigit()
    }
}
