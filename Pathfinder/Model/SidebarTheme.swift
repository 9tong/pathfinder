import AppKit
import SwiftUI

/// 侧边栏背景主题（参考 Arc 浏览器的 Space 配色）：1–3 种颜色交融成网格渐变，叠一层颗粒噪点。
/// 颜色以浅色外观为准，深色外观下自动压暗。
struct SidebarTheme: Equatable {
    struct Tint: Codable, Equatable, Identifiable {
        var id = UUID()
        var hue: Double
        var saturation: Double
        var brightness: Double
        /// 占比（相对权重）
        var weight: Double = 1

        init(_ hue: Double, _ saturation: Double, _ brightness: Double, weight: Double = 1) {
            self.hue = hue
            self.saturation = saturation
            self.brightness = brightness
            self.weight = weight
        }

        func color(for scheme: ColorScheme) -> Color {
            switch scheme {
            case .dark: Color(hue: hue, saturation: min(1, saturation * 1.08), brightness: brightness * 0.4 + 0.03)
            default: Color(hue: hue, saturation: saturation, brightness: brightness)
            }
        }
    }

    /// 侧边栏的明暗：自动跟随应用外观，或固定为浅色 / 深色（与 Arc 相同）
    enum Tone: String, Codable, CaseIterable, Identifiable {
        case auto, light, dark
        var id: String { rawValue }

        var colorScheme: ColorScheme? {
            switch self {
            case .auto: nil
            case .light: .light
            case .dark: .dark
            }
        }

        var appearance: NSAppearance? {
            switch self {
            case .auto: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    }

    static let maxTints = 3

    var isEnabled = false
    var tints: [Tint]
    var tone: Tone = .auto
    /// 颜色浓度（0 时只剩系统玻璃）
    var intensity: Double = 0.55
    /// 透明度：桌面透出来多少，与颜色浓度相互独立。0 完全不透；0.5 是默认的玻璃效果；1 几乎只剩玻璃
    var transparency: Double = 0.5
    /// 颗粒强度
    var grain: Double = 0.35
    /// 颗粒粗细（每个噪点的边长，像素）
    var grainSize: Int = 2

    static let `default` = SidebarTheme(tints: Preset.all[0].tints)

    /// 各颜色占比归一化后的权重
    var normalizedWeights: [Double] {
        let total = tints.reduce(0) { $0 + max($1.weight, 0.01) }
        return tints.map { max($0.weight, 0.01) / total }
    }

    /// 给系统玻璃染色用的颜色：各颜色按占比混合，浓度越高染色越明显；深浅随外观变化。
    var glassTint: NSColor? {
        guard isEnabled, !tints.isEmpty else { return nil }
        // 透明度高于默认值时，玻璃本身的染色也一起减弱
        let alpha = (0.12 + 0.3 * intensity) * (1 - 0.8 * max(0, transparency - 0.5) / 0.5)
        let weights = normalizedWeights
        func mix(_ scheme: ColorScheme) -> NSColor {
            var r = 0.0, g = 0.0, b = 0.0
            for (tint, weight) in zip(tints, weights) {
                guard let c = NSColor(tint.color(for: scheme)).usingColorSpace(.sRGB) else { continue }
                r += c.redComponent * weight
                g += c.greenComponent * weight
                b += c.blueComponent * weight
            }
            return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
        }
        let light = mix(.light), dark = mix(.dark)
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }

    // MARK: 透明度

    /// 配色下方不透明底的强度：透明度从 0.5 降到 0 时由无到有，把桌面完全挡住
    var solidity: Double { max(0, 1 - transparency / 0.5) }

    /// 配色层的不透明度系数。`glass` 是默认透明度（0.5）下的取值：往不透明调时升到 1，往透明调时降到很淡
    func colorCoverage(glass: Double) -> Double {
        transparency <= 0.5
            ? 1 + (glass - 1) * transparency / 0.5
            : glass * (1 - 0.85 * (transparency - 0.5) / 0.5)
    }

    // MARK: 色板

    /// 单色色板：点按后替换当前选中的颜色
    static let swatches: [[Tint]] = [
        [Tint(0.08, 0.12, 0.93), Tint(0.93, 0.42, 0.93), Tint(0.83, 0.42, 0.58), Tint(0.98, 0.68, 0.91), Tint(0.05, 0.70, 0.98),
         Tint(0.13, 0.66, 0.96), Tint(0.40, 0.72, 0.88), Tint(0.55, 0.55, 0.80), Tint(0.66, 0.35, 0.45)],
        [Tint(0.00, 0.00, 0.96), Tint(0.60, 0.04, 0.72), Tint(0.97, 0.22, 1.0), Tint(0.75, 0.25, 0.98), Tint(0.08, 0.30, 0.99),
         Tint(0.16, 0.30, 0.99), Tint(0.45, 0.30, 0.95), Tint(0.53, 0.30, 0.98), Tint(0.62, 0.28, 0.98)],
    ]

    /// 多色预设：点按后替换全部颜色
    struct Preset: Identifiable {
        let name: String
        let tints: [Tint]
        var id: String { name }

        static let all: [Preset] = [
            Preset(name: String(localized: "极光"), tints: [Tint(0.47, 0.42, 0.93), Tint(0.72, 0.36, 0.96), Tint(0.58, 0.42, 0.97)]),
            Preset(name: String(localized: "日落"), tints: [Tint(0.07, 0.50, 1.0), Tint(0.96, 0.40, 0.99), Tint(0.80, 0.34, 0.92)]),
            Preset(name: String(localized: "海洋"), tints: [Tint(0.58, 0.52, 0.96), Tint(0.51, 0.42, 0.92), Tint(0.65, 0.36, 0.88)]),
            Preset(name: String(localized: "薄荷"), tints: [Tint(0.42, 0.32, 0.95), Tint(0.53, 0.26, 0.98)]),
            Preset(name: String(localized: "森林"), tints: [Tint(0.33, 0.40, 0.78), Tint(0.22, 0.34, 0.88)]),
            Preset(name: String(localized: "薰衣草"), tints: [Tint(0.74, 0.28, 0.98), Tint(0.86, 0.20, 1.0)]),
            Preset(name: String(localized: "樱花"), tints: [Tint(0.95, 0.26, 1.0), Tint(0.04, 0.18, 1.0)]),
            Preset(name: String(localized: "沙丘"), tints: [Tint(0.09, 0.28, 0.96), Tint(0.06, 0.20, 0.86)]),
            Preset(name: String(localized: "石墨"), tints: [Tint(0.60, 0.06, 0.74), Tint(0.60, 0.03, 0.92)]),
        ]
    }

    // MARK: 存储

    private static let defaultsKey = "sidebar.theme"

    static func load() -> SidebarTheme {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let theme = try? JSONDecoder().decode(SidebarTheme.self, from: data),
              !theme.tints.isEmpty else { return .default }
        return theme
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}

/// 逐项读取并给出默认值，旧版本保存的主题缺少新字段时也能读取。
extension SidebarTheme: Codable {
    private enum CodingKeys: String, CodingKey { case isEnabled, tints, tone, intensity, transparency, grain, grainSize }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tints = try c.decode([Tint].self, forKey: .tints)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        tone = (try? c.decodeIfPresent(Tone.self, forKey: .tone)) ?? .auto
        intensity = try c.decodeIfPresent(Double.self, forKey: .intensity) ?? 0.55
        transparency = try c.decodeIfPresent(Double.self, forKey: .transparency) ?? 0.5
        grain = try c.decodeIfPresent(Double.self, forKey: .grain) ?? 0.35
        grainSize = try c.decodeIfPresent(Int.self, forKey: .grainSize) ?? 2
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(isEnabled, forKey: .isEnabled)
        try c.encode(tints, forKey: .tints)
        try c.encode(tone, forKey: .tone)
        try c.encode(intensity, forKey: .intensity)
        try c.encode(transparency, forKey: .transparency)
        try c.encode(grain, forKey: .grain)
        try c.encode(grainSize, forKey: .grainSize)
    }
}
