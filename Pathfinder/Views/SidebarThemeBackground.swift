import SwiftUI

/// 侧边栏背后的配色层：按主题画网格渐变，再叠一层颗粒噪点。
struct SidebarThemeBackground: View {
    /// 分层绘制：macOS 27 上渐变放在玻璃之下、颗粒放在玻璃之上（否则玻璃边缘的折射会把噪点拉出杂纹）
    enum Layers { case all, gradient, grain }

    let theme: SidebarTheme
    var layers: Layers = .all
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if theme.isEnabled, !theme.tints.isEmpty {
            ZStack {
                if layers != .grain {
                    if theme.solidity > 0 {
                        // 不透明底用中性色，这样透明度不会改变配色本身，颜色多少仍由浓度决定
                        (effectiveScheme == .dark ? Color(white: 0.13) : Color(white: 0.97)).opacity(theme.solidity)
                    }
                    // 在玻璃之下时默认只作淡淡的染色，让玻璃背后的内容透出来
                    gradient.opacity(theme.intensity * theme.colorCoverage(glass: layers == .gradient ? 0.55 : 1))
                }
                if layers != .gradient, theme.grain > 0 {
                    GrainLayer(cellPixels: theme.grainSize)
                        .opacity(theme.grain * (effectiveScheme == .dark ? 0.5 : 0.6) * (layers == .grain ? 0.35 : 1))
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// 固定了明暗时按固定的明暗取色
    private var effectiveScheme: ColorScheme { theme.tone.colorScheme ?? scheme }
    private var colors: [Color] { theme.tints.map { $0.color(for: effectiveScheme) } }

    private var gradient: some View {
        MeshGradient(width: 3, height: 3, points: Self.meshPoints, colors: meshColors,
                     background: colors[0], smoothsColors: true)
    }

    // MARK: 网格渐变

    /// 稍微错开的控制点，让色块更自然
    private static let meshPoints: [SIMD2<Float>] = [
        [0, 0], [0.55, 0], [1, 0],
        [0, 0.42], [0.62, 0.48], [1, 0.38],
        [0, 1], [0.45, 1], [1, 1],
    ]
    /// 按对角线顺序填色，使颜色沿对角方向分布
    private static let diagonalOrder = [0, 1, 3, 2, 4, 6, 5, 7, 8]

    /// 9 个控制点按占比分配给各颜色（最大余数法），每种颜色至少一个点
    private var meshColors: [Color] {
        let weights = theme.normalizedWeights
        let n = colors.count
        var counts = weights.map { max(1, Int(($0 * 9).rounded(.down))) }
        while counts.reduce(0, +) > 9, let i = counts.indices.max(by: { counts[$0] < counts[$1] }) { counts[i] -= 1 }
        while counts.reduce(0, +) < 9 {
            let i = (0..<n).max { weights[$0] * 9 - Double(counts[$0]) < weights[$1] * 9 - Double(counts[$1]) }!
            counts[i] += 1
        }
        var sequence: [Color] = []
        for (color, count) in zip(colors, counts) { sequence += Array(repeating: color, count: count) }
        var result = Array(repeating: colors[0], count: 9)
        for (slot, color) in zip(Self.diagonalOrder, sequence) { result[slot] = color }
        return result
    }
}

/// 平铺的颗粒噪点：黑白像素，透明度随机，任何底色上都可见。
/// 噪点贴图按 2 倍像素生成，在 Retina 屏上与屏幕像素一一对应，不会被插值模糊。
struct GrainLayer: View {
    let cellPixels: Int

    var body: some View {
        Image(decorative: NoiseTile.image(cellPixels: cellPixels), scale: 2)
            .resizable(resizingMode: .tile)
    }
}

@MainActor
enum NoiseTile {
    /// 240 能被 1–6、8、10、12 整除，保证贴图边缘无缝
    private static let size = 240
    private static var cache: [Int: CGImage] = [:]

    static func image(cellPixels: Int) -> CGImage {
        let cell = min(max(cellPixels, 1), 6)
        if let cached = cache[cell] { return cached }
        let s = size
        var pixels = [UInt8](repeating: 0, count: s * s * 4)
        var rng = SystemRandomNumberGenerator()
        let cells = s / cell
        for cy in 0..<cells {
            for cx in 0..<cells {
                let v = Double.random(in: 0...1, using: &rng)
                // 偏亮的点画白色，偏暗的画黑色；越偏离中间越不透明
                let alpha = UInt8(min(255, abs(v - 0.5) * 2 * 255 * 0.45))
                let white: UInt8 = v > 0.5 ? alpha : 0 // 预乘 alpha
                for y in cy * cell..<(cy + 1) * cell {
                    for x in cx * cell..<(cx + 1) * cell {
                        let i = (y * s + x) * 4
                        pixels[i] = white
                        pixels[i + 1] = white
                        pixels[i + 2] = white
                        pixels[i + 3] = alpha
                    }
                }
            }
        }
        let ctx = CGContext(data: &pixels, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let image = ctx.makeImage()!
        cache[cell] = image
        return image
    }
}
