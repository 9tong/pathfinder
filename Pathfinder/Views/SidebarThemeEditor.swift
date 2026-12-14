import SwiftUI

/// 侧边栏外观编辑器（右键侧边栏 › 侧边栏外观…），布局参考 Arc 的 Space 配色面板：
/// 点阵画布上直接拖动颜色点配色，下方色板快速取色，滑动条调浓度与透明度，旋钮调颗粒。改动即时预览并自动保存。
struct SidebarThemeEditor: View {
    @Environment(SidebarStore.self) private var store
    @State private var selected = 0
    @State private var page = 0

    private var theme: SidebarTheme { store.theme }

    var body: some View {
        @Bindable var store = store
        VStack(spacing: 18) {
            ColorCanvas(tints: $store.theme.tints, selected: $selected)
                .overlay(alignment: .top) { tonePicker.padding(.top, 12) }
                .overlay(alignment: .bottom) { addRemove.padding(.bottom, 10) }
                .frame(height: 272)

            palette

            HStack(spacing: 14) {
                VStack(spacing: 4) {
                    sliderRow("drop.fill", value: $store.theme.intensity, range: 0.1...1).help("浓度")
                    sliderRow("checkerboard.rectangle", value: $store.theme.transparency, range: 0...1).help("透明度")
                }
                GrainKnob(value: $store.theme.grain)
                    .help("颗粒")
            }
            .padding(.horizontal, 6)
        }
        .padding(14)
        .padding(.bottom, 6)
        .frame(width: 300)
        .onChange(of: theme.tints.count) { selected = min(selected, max(theme.tints.count - 1, 0)) }
    }

    private func sliderRow(_ symbol: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            PillSlider(value: value, range: range)
        }
    }

    // MARK: 画布上的控件

    private var tonePicker: some View {
        HStack(spacing: 4) {
            ForEach(SidebarTheme.Tone.allCases) { tone in
                Button {
                    withAnimation(.snappy(duration: 0.2)) { store.theme.tone = tone }
                } label: {
                    Image(systemName: tone.symbol)
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 34, height: 30)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(.primary.opacity(theme.tone == tone ? 0.09 : 0)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.tone == tone ? .primary : .secondary)
                .help(tone.title)
            }
        }
    }

    private var addRemove: some View {
        HStack(spacing: 18) {
            Button {
                store.theme.tints.remove(at: selected)
            } label: {
                Image(systemName: "minus").frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .disabled(theme.tints.count <= 1)
            .help("移除所选颜色")
            Button {
                var tint = theme.tints[min(selected, theme.tints.count - 1)]
                tint.id = UUID()
                tint.hue = (tint.hue + 0.15).truncatingRemainder(dividingBy: 1)
                store.theme.tints.append(tint)
                selected = store.theme.tints.count - 1
            } label: {
                Image(systemName: "plus").frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .disabled(theme.tints.count >= SidebarTheme.maxTints)
            .help("添加颜色")
        }
        .buttonStyle(.plain)
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(.secondary)
    }

    // MARK: 色板（两页单色 + 一页多色预设）

    private var pageCount: Int { SidebarTheme.swatches.count + 1 }

    private var palette: some View {
        HStack(spacing: 0) {
            pageButton("chevron.left", delta: -1)
            ZStack {
                if page < SidebarTheme.swatches.count {
                    swatchRow(SidebarTheme.swatches[page].map { [$0] }, names: nil) { tints in
                        guard var tint = tints.first, theme.tints.indices.contains(selected) else { return }
                        tint.id = theme.tints[selected].id
                        tint.weight = theme.tints[selected].weight
                        store.theme.tints[selected] = tint
                    }
                    .id(page)
                } else {
                    swatchRow(SidebarTheme.Preset.all.map(\.tints), names: SidebarTheme.Preset.all.map(\.name)) { tints in
                        store.theme.tints = tints
                        selected = 0
                    }
                    .id(page)
                }
            }
            .frame(maxWidth: .infinity)
            .clipped()
            pageButton("chevron.right", delta: 1)
        }
    }

    private func pageButton(_ symbol: String, delta: Int) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.25)) { page = (page + delta + pageCount) % pageCount }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 20, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }

    private func swatchRow(_ sets: [[SidebarTheme.Tint]], names: [String]?,
                           apply: @escaping ([SidebarTheme.Tint]) -> Void) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(sets.enumerated()), id: \.offset) { index, tints in
                Button {
                    withAnimation(.snappy(duration: 0.25)) { apply(tints) }
                } label: {
                    Circle()
                        .fill(tints.count == 1
                              ? AnyShapeStyle(tints[0].color(for: .light))
                              : AnyShapeStyle(LinearGradient(colors: tints.map { $0.color(for: .light) },
                                                             startPoint: .topLeading, endPoint: .bottomTrailing)))
                        .overlay(Circle().strokeBorder(.black.opacity(0.12), lineWidth: 2))
                        .frame(width: 22, height: 22)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(names?[index] ?? "")
            }
        }
        .transition(.push(from: .trailing).combined(with: .opacity))
    }
}

private extension SidebarTheme.Tone {
    var symbol: String {
        switch self {
        case .auto: "sparkles"
        case .light: "sun.max.fill"
        case .dark: "moon.stars.fill"
        }
    }

    var title: String {
        switch self {
        case .auto: String(localized: "自动")
        case .light: String(localized: "浅色")
        case .dark: String(localized: "深色")
        }
    }
}

// MARK: - 点阵画布

/// 以画布中心为圆心：方向决定色相，离中心越远颜色越浓。拖动颜色点配色，按下时自动选中最近的点。
private struct ColorCanvas: View {
    @Binding var tints: [SidebarTheme.Tint]
    @Binding var selected: Int
    @State private var dragging: Int?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(scheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.045))
                Canvas { ctx, size in
                    let step: CGFloat = 6
                    let dot = Color.primary.opacity(scheme == .dark ? 0.16 : 0.2)
                    var path = Path()
                    for x in stride(from: step, to: size.width - step / 2, by: step) {
                        for y in stride(from: step, to: size.height - step / 2, by: step) {
                            path.addEllipse(in: CGRect(x: x - 0.6, y: y - 0.6, width: 1.2, height: 1.2))
                        }
                    }
                    ctx.fill(path, with: .color(dot))
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                ForEach(Array(tints.enumerated()), id: \.element.id) { index, tint in
                    let isSelected = index == selected
                    let d: CGFloat = isSelected ? 42 : 26
                    Circle()
                        .fill(tint.color(for: .light))
                        .frame(width: d, height: d)
                        .overlay(Circle().strokeBorder(.white, lineWidth: isSelected ? 5 : 3.5))
                        .shadow(color: .black.opacity(0.14), radius: isSelected ? 6 : 3, y: 1)
                        .position(point(for: tint, in: size))
                        .zIndex(isSelected ? 1 : 0)
                        .animation(.snappy(duration: 0.2), value: isSelected)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if dragging == nil {
                        let nearest = tints.indices.min {
                            distance(point(for: tints[$0], in: size), value.startLocation)
                                < distance(point(for: tints[$1], in: size), value.startLocation)
                        }
                        if let nearest, distance(point(for: tints[nearest], in: size), value.startLocation) < 26 {
                            dragging = nearest
                        } else {
                            dragging = selected
                        }
                        selected = dragging ?? selected
                    }
                    guard let i = dragging, tints.indices.contains(i) else { return }
                    let c = CGPoint(x: size.width / 2, y: size.height / 2)
                    let dx = value.location.x - c.x, dy = value.location.y - c.y
                    var hue = atan2(dy, dx) / (2 * .pi)
                    if hue < 0 { hue += 1 }
                    tints[i].hue = hue
                    tints[i].saturation = min(1, hypot(dx, dy) / radius(in: size))
                }
                .onEnded { _ in dragging = nil })
        }
    }

    private func radius(in size: CGSize) -> CGFloat { min(size.width, size.height) / 2 - 24 }

    private func point(for tint: SidebarTheme.Tint, in size: CGSize) -> CGPoint {
        let angle = tint.hue * 2 * .pi
        let d = tint.saturation * radius(in: size)
        return CGPoint(x: size.width / 2 + cos(angle) * d, y: size.height / 2 + sin(angle) * d)
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
}

// MARK: - 滑动条

/// 细轨道 + 白色竖向胶囊滑块
private struct PillSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>

    private let thumb = CGSize(width: 16, height: 30)

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let t = min(max((value - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
            let x = (w - thumb.width) * t
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.primary.opacity(0.08))
                    .frame(height: 14)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(.primary.opacity(0.28))
                            .frame(width: max(x + thumb.width / 2, 8), height: 4)
                            .padding(.leading, 5)
                    }
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.white)
                    .frame(width: thumb.width, height: thumb.height)
                    .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.black.opacity(0.05)))
                    .offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let t = min(max((g.location.x - thumb.width / 2) / (w - thumb.width), 0), 1)
                value = range.lowerBound + t * (range.upperBound - range.lowerBound)
            })
        }
        .frame(height: 34)
    }
}

// MARK: - 颗粒旋钮

/// 磨砂金属旋钮，外圈点阵刻度；上下或左右拖动旋转（-135°…135°）
private struct GrainKnob: View {
    @Binding var value: Double
    @State private var start: Double?

    private let ticks = 24
    private let sweep = 270.0

    var body: some View {
        ZStack {
            // 外圈刻度：已到达的刻度更深
            // 指示条所在位置让出空位
            ForEach(0..<ticks, id: \.self) { i in
                let t = Double(i) / Double(ticks - 1)
                let a = angle(for: t)
                Circle()
                    .fill(.primary.opacity(t <= value + 0.001 ? 0.5 : 0.18))
                    .frame(width: 4, height: 4)
                    .offset(x: cos(a) * 33, y: sin(a) * 33)
                    .opacity(abs(t - value) * Double(ticks - 1) < 1.2 ? 0 : 1)
            }
            // 旋钮本体
            Circle()
                .fill(RadialGradient(colors: [Color(white: 0.86), Color(white: 0.66)],
                                     center: UnitPoint(x: 0.35, y: 0.3), startRadius: 2, endRadius: 30))
                .overlay(GrainLayer(cellPixels: 1).opacity(0.5).clipShape(Circle()))
                .overlay(Circle().strokeBorder(.white.opacity(0.5), lineWidth: 1))
                .frame(width: 46, height: 46)
                .shadow(color: .black.opacity(0.28), radius: 3, y: 2)
            // 指示条
            let a = angle(for: value)
            Capsule()
                .fill(.white)
                .frame(width: 5, height: 13)
                .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                .rotationEffect(.radians(a + .pi / 2))
                .offset(x: cos(a) * 33, y: sin(a) * 33)
        }
        .frame(width: 76, height: 76)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { g in
                if start == nil { start = value }
                let delta = (g.translation.width - g.translation.height) / 160
                value = min(max((start ?? value) + delta, 0), 1)
            }
            .onEnded { _ in start = nil })
    }

    /// 0 → 左下（-225°），1 → 右下（45°），中间经过正上方
    private func angle(for t: Double) -> Double {
        (135 + sweep * t) * .pi / 180
    }
}
