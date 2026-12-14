import SwiftUI

/// 1～4 个面板的自适应布局，带可拖动分隔条。
///
/// 切换布局时为保证流畅：
/// - 面板内容直接以最终尺寸布局一次（不做逐帧布局动画，表格/网格不会在动画中反复重排）；
/// - 只有圆角卡片（裁切形状、背景、边框、投影）从旧位置平滑变化到新位置，属于纯图形动画；
/// - 四个面板始终保留在视图层级中。未使用的面板把卡片形状收缩到中心点来隐藏，
///   出现/消失时卡片从中心展开/收拢；不使用透明度或缩放（它们在 1 与非 1 之间切换时，
///   SwiftUI 会增删包装层，导致其中的原生表格被移出再插回窗口，代价很高）。
///
/// 容器尺寸由 AppKit 逐帧改变时（例如侧边栏展开/收起），卡片跟随实时尺寸，
/// 内容保持上一次的稳定尺寸，尺寸停止变化后再统一重新布局一次；用户拖动窗口大小时仍实时重排。
struct PaneGridView: View {
    @Environment(WorkspaceState.self) private var workspace
    @State private var containerOrigin: CGPoint = .zero
    @State private var settledSize: CGSize = .zero
    @State private var settleTask: Task<Void, Never>?
    private let gap: CGFloat = 10

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let contentSize = settledSize == .zero ? size : settledSize
            let layout = workspace.layout
            let frames = layout.frames(in: size, ratios: workspace.ratios, gap: gap)
            let contentFrames = layout.frames(in: contentSize, ratios: workspace.ratios, gap: gap)
            // 未显示的面板停在四宫格中的位置
            let parked = PaneLayout.grid.frames(in: size, ratios: workspace.ratios, gap: gap)
            let parkedContent = PaneLayout.grid.frames(in: contentSize, ratios: workspace.ratios, gap: gap)

            ZStack(alignment: .topLeading) {
                ForEach(workspace.panes) { pane in
                    let visible = pane.id < layout.paneCount
                    let frame = visible ? frames[pane.id] : parked[pane.id]
                    PaneCard(pane: pane,
                             frame: frame,
                             contentSize: (visible ? contentFrames[pane.id] : parkedContent[pane.id]).size,
                             isVisible: visible,
                             isActive: visible && workspace.activePaneID == pane.id,
                             showsActiveRing: layout.paneCount > 1)
                        .frame(width: size.width, height: size.height, alignment: .topLeading)
                        .allowsHitTesting(visible)
                        .accessibilityHidden(!visible)
                }

                if layout.hasVerticalDivider {
                    let x = frames[0].maxX
                    SplitHandle(axis: .vertical, length: size.height) { location in
                        workspace.ratios.horizontal = clamp((location - gap / 2) / (size.width - gap))
                    } onEnd: {
                        workspace.saveRatios()
                    } onReset: {
                        withAnimation(.smooth) { workspace.ratios.horizontal = 0.5 }
                        workspace.saveRatios()
                    }
                    .frame(width: gap, height: size.height)
                    .offset(x: x, y: 0)
                    .zIndex(2)
                }

                if layout.hasHorizontalDivider {
                    let y = frames[layout == .three ? 1 : 0].maxY
                    let startX = layout == .three ? frames[1].minX : 0
                    SplitHandle(axis: .horizontal, length: size.width - startX) { location in
                        workspace.ratios.vertical = clamp((location - gap / 2) / (size.height - gap))
                    } onEnd: {
                        workspace.saveRatios()
                    } onReset: {
                        withAnimation(.smooth) { workspace.ratios.vertical = 0.5 }
                        workspace.saveRatios()
                    }
                    .frame(width: size.width - startX, height: gap)
                    .offset(x: startX, y: y)
                    .zIndex(2)
                }
            }
            .coordinateSpace(.named("paneGrid"))
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { containerOrigin = $0 }
            .onChange(of: frames, initial: true) { _, newFrames in publishFrames(newFrames) }
            .onChange(of: containerOrigin) { publishFrames(frames) }
            .onChange(of: size, initial: true) { _, newSize in settle(newSize) }
        }
    }

    /// 用户拖动窗口时立即采用新尺寸；其他情况（侧边栏动画等）等尺寸稳定后再重新布局内容。
    private func settle(_ size: CGSize) {
        settleTask?.cancel()
        var immediate = settledSize == .zero || workspace.mainWindow?.inLiveResize == true
        #if DEBUG
        if ProcessInfo.processInfo.environment["PATHFINDER_NO_SETTLE"] != nil { immediate = true }
        #endif
        if immediate {
            settledSize = size
            return
        }
        settleTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            settledSize = size
        }
    }

    /// 供鼠标路由判断点在哪个面板上（窗口坐标，左上角为原点）。
    private func publishFrames(_ frames: [CGRect]) {
        var result: [Int: CGRect] = [:]
        for (id, f) in frames.enumerated() {
            result[id] = f.offsetBy(dx: containerOrigin.x, dy: containerOrigin.y)
        }
        workspace.paneFrames = result
    }

    private func clamp(_ value: CGFloat) -> CGFloat { min(max(value, 0.18), 0.82) }
}

// MARK: - 面板卡片

/// 一个面板图层：内容按最终位置布局（不参与布局动画），外面的圆角卡片形状负责动画。
private struct PaneCard: View {
    let pane: PaneState
    let frame: CGRect
    /// 内容的布局尺寸；容器尺寸在动画中变化时可能暂时与卡片尺寸不同
    let contentSize: CGSize
    let isVisible: Bool
    let isActive: Bool
    let showsActiveRing: Bool

    private let radius: CGFloat = 18

    /// 卡片外形：隐藏时收缩为中心点
    private var cardRect: CGRect {
        isVisible ? frame : CGRect(x: frame.midX, y: frame.midY, width: 0, height: 0)
    }

    var body: some View {
        let shape = CardShape(rect: cardRect, radius: radius)
        PaneView(pane: pane, isActive: isActive)
            .frame(width: contentSize.width, height: contentSize.height)
            .offset(x: frame.minX, y: frame.minY)
            // 内容直接跳到最终位置与尺寸，只布局一次
            .animation(nil, value: frame)
            .animation(nil, value: contentSize)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipShape(shape)
            .contentShape(shape)
            .background {
                shape
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .shadow(color: .black.opacity(isActive && showsActiveRing ? 0.14 : 0.06),
                            radius: isActive && showsActiveRing ? 12 : 5, y: 3)
            }
            .overlay {
                CardShape(rect: cardRect, radius: radius, inset: isActive && showsActiveRing ? 0.8 : 0.5)
                    .stroke(borderColor, lineWidth: isActive && showsActiveRing ? 1.6 : 1)
                    .allowsHitTesting(false)
            }
            .overlay {
                // 落点是某个文件夹时由那个文件夹高亮，面板不再整体高亮
                if pane.isDropTargeted && pane.dropTargetFolder == nil {
                    ZStack {
                        shape.fill(Color.accentColor.opacity(0.08))
                        CardShape(rect: cardRect, radius: radius, inset: 1.25)
                            .stroke(Color.accentColor, lineWidth: 2.5)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .animation(.smooth(duration: 0.2), value: isActive)
    }

    private var borderColor: Color {
        if isActive && showsActiveRing { return Color.accentColor.opacity(0.65) }
        return Color.primary.opacity(0.08)
    }
}

/// 位于容器坐标中的圆角矩形；`rect` 可动画，用于卡片的裁切、背景与边框。
private struct CardShape: Shape {
    var rect: CGRect
    var radius: CGFloat
    var inset: CGFloat = 0

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { .init(.init(rect.minX, rect.minY), .init(rect.width, rect.height)) }
        set {
            rect = CGRect(x: newValue.first.first, y: newValue.first.second,
                          width: newValue.second.first, height: newValue.second.second)
        }
    }

    func path(in _: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        guard r.width > 0, r.height > 0 else { return Path() }
        // 卡片很小时（展开/收拢过程中）圆角随之缩小
        let corner = min(max(radius - inset, 0), min(r.width, r.height) / 2)
        return Path(roundedRect: r, cornerRadius: corner, style: .continuous)
    }
}

struct SplitHandle: View {
    let axis: Axis
    let length: CGFloat
    let onChange: (CGFloat) -> Void
    let onEnd: () -> Void
    let onReset: () -> Void

    @State private var isHovering = false
    @State private var isDragging = false

    var body: some View {
        ZStack {
            Capsule()
                .fill(Color.accentColor.opacity(isDragging ? 0.9 : 0.55))
                .frame(width: axis == .vertical ? 4 : 44, height: axis == .vertical ? 44 : 4)
                .opacity(isHovering || isDragging ? 1 : 0)
                .scaleEffect(isDragging ? 1.15 : 1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .pointerStyle(axis == .vertical ? .columnResize : .rowResize)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named("paneGrid"))
                .onChanged { value in
                    if !isDragging { withAnimation(.easeOut(duration: 0.12)) { isDragging = true } }
                    onChange(axis == .vertical ? value.location.x : value.location.y)
                }
                .onEnded { _ in
                    withAnimation(.easeOut(duration: 0.2)) { isDragging = false }
                    onEnd()
                }
        )
        .simultaneousGesture(TapGesture(count: 2).onEnded { onReset() })
        .help("拖动调整大小，双击恢复均分")
    }
}
