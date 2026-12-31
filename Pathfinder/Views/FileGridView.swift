import SwiftUI

/// 平铺与缩略图视图。
struct FileGridView: View {
    @Bindable var pane: PaneState
    let isActive: Bool

    @State private var width: CGFloat = 600
    /// 头部与底部之间看得见的高度：内容不足一屏时，空白处也要铺满
    @State private var visibleHeight: CGFloat = 0
    @State private var band = RubberBand()
    @FocusState private var focused: Bool

    private let padding: CGFloat = 14

    private var spacing: CGFloat { pane.viewMode == .tiles ? 8 : 10 }

    private var minCellWidth: CGFloat {
        pane.viewMode == .tiles ? 230 : pane.thumbnailSize + 30
    }

    private var columnCount: Int {
        max(1, Int((width - padding * 2 + spacing) / (minCellWidth + spacing)))
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top), count: columnCount),
                          alignment: .leading, spacing: pane.viewMode == .tiles ? 8 : 14) {
                    ForEach(pane.items) { item in
                        cell(for: item)
                            .id(item.url)
                    }
                }
                .padding(padding)
                .frame(maxWidth: .infinity, minHeight: visibleHeight, alignment: .topLeading)
                // 放在滚动内容里面：放在 ScrollView 背后的话，点击会被滚动视图接走
                .background { BlankArea(pane: pane, band: band).contextMenu { BackgroundContextMenu(pane: pane) } }
                .dragContainer(for: URL.self, itemID: \.self) { ids in DragSource.record(ids); return ids }
                .dragContainerSelection(Array(pane.selection))
            }
            .scrollIndicators(.automatic)
            .overlay { RubberBandOverlay(band: band) }
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { newWidth in
                width = newWidth
            }
            .onGeometryChange(for: CGFloat.self) { max(0, $0.size.height - $0.safeAreaInsets.top - $0.safeAreaInsets.bottom) } action: { height in
                visibleHeight = height
            }
            .onChange(of: columnCount, initial: true) { _, count in pane.gridColumns = count }
            .onChange(of: pane.scrollTarget) { _, target in
                guard let target else { return }
                withAnimation(.smooth(duration: 0.2)) { proxy.scrollTo(target) }
            }
            .onChange(of: pane.focusRequest) { focused = true }
            .onChange(of: isActive) { _, active in if active { focused = true } }
            .onAppear { if isActive { focused = true } }
        }
    }

    @ViewBuilder
    private func cell(for item: FileItem) -> some View {
        let selected = pane.selection.contains(item.url)
        Group {
            switch pane.viewMode {
            case .tiles:
                TileCell(item: item, pane: pane, isSelected: selected, isEmphasized: isActive,
                         isRenaming: pane.renamingURL == item.url)
            default:
                ThumbnailCell(item: item, pane: pane, side: pane.thumbnailSize, isSelected: selected,
                              isEmphasized: isActive, isRenaming: pane.renamingURL == item.url)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { pane.handleClick(on: item) }
        .contextMenu { FileContextMenu(pane: pane, targets: pane.targets(for: item)) }
        .draggable(containerItemID: item.url)
        .modifier(FolderDropHighlight(item: item, pane: pane))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { pane.cellFrames[item.url] = $0 }
        .onDisappear { pane.cellFrames[item.url] = nil }
    }
}

/// 框选时的半透明选框。单独的视图：选框变化时不必重算整个网格。
private struct RubberBandOverlay: View {
    let band: RubberBand

    var body: some View {
        GeometryReader { geometry in
            if let rect = band.rect {
                let origin = geometry.frame(in: .global).origin
                Rectangle()
                    .fill(Color.accentColor.opacity(0.14))
                    .overlay { Rectangle().strokeBorder(Color.accentColor.opacity(0.6), lineWidth: 1) }
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX - origin.x, y: rect.minY - origin.y)
            }
        }
        .clipped()
        .allowsHitTesting(false)
    }
}

/// 拖动经过文件夹时的高亮（落点判断与放入由面板的拖放处理完成）。
private struct FolderDropHighlight: ViewModifier {
    let item: FileItem
    let pane: PaneState

    func body(content: Content) -> some View {
        if item.isDirectory {
            content
                .overlay {
                    if pane.dropTargetFolder == item.url {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 2)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.12)))
                            .allowsHitTesting(false)
                    }
                }
        } else {
            content
        }
    }
}

// MARK: - 平铺单元

struct TileCell: View {
    let item: FileItem
    let pane: PaneState
    let isSelected: Bool
    let isEmphasized: Bool
    let isRenaming: Bool
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 10) {
            FileThumbnail(item: item, side: 46)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if isRenaming {
                        InlineRenameField(item: item, pane: pane, font: .systemFont(ofSize: 12.5, weight: .medium))
                    } else {
                        Text(item.displayName)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if item.cloudStatus == .notDownloaded {
                        Image(systemName: "icloud.and.arrow.down")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                Text(item.kind)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .monospacedDigit()
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(height: 62)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(background)
        }
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(isEmphasized ? 0.55 : 0.25), lineWidth: 1)
            }
        }
        .opacity(item.isHidden ? 0.6 : 1)
        .onHover { isHovering = $0 }
    }

    private var detail: String {
        if item.isDirectory { return Formatters.date(item.date) }
        return "\(Formatters.size(item.size)) · \(Formatters.date(item.date))"
    }

    private var background: Color {
        if isSelected { return Color.accentColor.opacity(isEmphasized ? 0.2 : 0.1) }
        if isHovering { return Color.primary.opacity(0.05) }
        return .clear
    }
}

// MARK: - 缩略图单元

struct ThumbnailCell: View {
    let item: FileItem
    let pane: PaneState
    let side: CGFloat
    let isSelected: Bool
    let isEmphasized: Bool
    let isRenaming: Bool
    @State private var isHovering = false

    var body: some View {
        VStack(spacing: 6) {
            FileThumbnail(item: item, side: side)
                .padding(7)
                .background {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isSelected ? Color.primary.opacity(0.1) : (isHovering ? Color.primary.opacity(0.05) : .clear))
                }
            if isRenaming {
                InlineRenameField(item: item, pane: pane, font: .systemFont(ofSize: 11.5), alignment: .center)
                    .frame(maxWidth: side + 20)
            } else {
                Text(item.displayName)
                    .font(.system(size: 11.5, weight: isSelected ? .medium : .regular))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .foregroundStyle(isSelected && isEmphasized ? Color.white : .primary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isEmphasized ? Color.accentColor : Color.primary.opacity(0.12))
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity)
        .opacity(item.isHidden ? 0.6 : 1)
        .onHover { isHovering = $0 }
    }
}

// MARK: - 缩略图

/// 先显示系统图标，Quick Look 缩略图生成后平滑替换。
struct FileThumbnail: View {
    let item: FileItem
    let side: CGFloat

    @Environment(\.displayScale) private var scale
    @State private var thumbnail: NSImage?

    private struct Key: Hashable {
        let url: URL
        let bucket: Int
        let version: Date?
        let wanted: Bool
    }

    /// 以 64pt 为档位请求，拖动缩放滑块时复用缓存。
    private var bucket: Int { max(64, Int((side / 64).rounded(.up)) * 64) }
    private var wantsThumbnail: Bool {
        // 第三方云盘里未下载的文件不取缩略图，免得浏览一遍文件夹就把内容都下载下来
        !item.isDirectory && !item.isPackage && !item.isApplication
            && !(item.cloudStatus == .notDownloaded && CloudStorage.contains(item.url))
    }

    var body: some View {
        ZStack {
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: max(3, side * 0.035), style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: max(3, side * 0.035), style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
                    }
                    .shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5)
                    .transition(.opacity)
            } else {
                Image(nsImage: ThumbnailCache.shared.icon(for: item.url))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            }
        }
        .frame(width: side, height: side)
        .task(id: Key(url: item.url, bucket: bucket, version: item.dateModified, wanted: wantsThumbnail)) {
            guard wantsThumbnail else { return }
            let s = CGFloat(bucket)
            if let cached = ThumbnailCache.shared.cachedThumbnail(for: item.url, side: s, version: item.dateModified) {
                thumbnail = cached
                return
            }
            let image = await ThumbnailCache.shared.thumbnail(for: item.url, side: s, scale: scale, version: item.dateModified)
            guard !Task.isCancelled, let image else { return }
            withAnimation(.easeOut(duration: 0.18)) { thumbnail = image }
        }
    }
}
