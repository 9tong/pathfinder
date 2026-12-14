// 绘制应用图标的各个图层：地球与天空，夜晚是星空、白天是阳光。用于 Icon Composer（AppIcon.icon）。
// 用法：swift scripts/draw_icon.swift <输出目录>
// 输出 1024×1024 图层。夜晚（深色外观）：Stars / Atmosphere / Earth / StarField（以及 drawsRoad 打开时的 Path）；
// 白天（浅色外观）：DaySun / DayAtmosphere / DayEarth / DaySky。
// 形状保持简洁，只带柔和的渐变与辉光；立体感与质感交给 Icon Composer 的液态玻璃。
import AppKit
import CoreImage

let outDir = URL(fileURLWithPath: CommandLine.arguments[1])
let S = 1024

// MARK: - 工具

func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: a)
}

func makeContext() -> CGContext {
    let ctx = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: S * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // 左上角原点
    ctx.translateBy(x: 0, y: CGFloat(S))
    ctx.scaleBy(x: 1, y: -1)
    ctx.setShouldAntialias(true)
    return ctx
}

func gradient(_ colors: [NSColor], _ locations: [CGFloat]? = nil) -> CGGradient {
    let locs = locations ?? colors.indices.map { CGFloat($0) / CGFloat(max(colors.count - 1, 1)) }
    return CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors.map(\.cgColor) as CFArray, locations: locs)!
}

/// 在 path 内铺一层线性渐变
func fill(_ ctx: CGContext, _ path: CGPath, _ colors: [NSColor], _ locations: [CGFloat]? = nil, from a: CGPoint, to b: CGPoint) {
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    ctx.drawLinearGradient(gradient(colors, locations), start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

func save(_ ctx: CGContext, _ name: String) {
    let url = outDir.appendingPathComponent(name)
    try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: url)
    print("wrote", url.path)
}

// MARK: - 构图

/// 是否画通往星星的路（目前的设计不画）
let drawsRoad = false

/// 地平线上方的大星星
let goal = CGPoint(x: 588, y: 280)
let goalRadius: CGFloat = 82

/// 地球占画面下半部，弧顶约在 y = 480
let earthCenter = CGPoint(x: 512, y: 1500)
let earthRadius: CGFloat = 1020
var earthDisc: CGRect {
    CGRect(x: earthCenter.x - earthRadius, y: earthCenter.y - earthRadius, width: 2 * earthRadius, height: 2 * earthRadius)
}
/// 地平线（弧面）在 x 处的高度
func horizon(at x: CGFloat) -> CGFloat {
    earthCenter.y - sqrt(earthRadius * earthRadius - (x - earthCenter.x) * (x - earthCenter.x))
}

// MARK: - 路

/// 路的中线：铺在地球表面，从画面底部蜿蜒延伸到地平线，尽头正对着星星
struct Bezier {
    let p0, p1, p2, p3: CGPoint
    func point(_ t: CGFloat) -> CGPoint {
        let u = 1 - t
        let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
        return CGPoint(x: a * p0.x + b * p1.x + c * p2.x + d * p3.x, y: a * p0.y + b * p1.y + c * p2.y + d * p3.y)
    }
    func tangent(_ t: CGFloat) -> CGPoint {
        let u = 1 - t
        let x = 3 * u * u * (p1.x - p0.x) + 6 * u * t * (p2.x - p1.x) + 3 * t * t * (p3.x - p2.x)
        let y = 3 * u * u * (p1.y - p0.y) + 6 * u * t * (p2.y - p1.y) + 3 * t * t * (p3.y - p2.y)
        let l = max(hypot(x, y), 0.0001)
        return CGPoint(x: x / l, y: y / l)
    }
}

let road = Bezier(p0: CGPoint(x: 470, y: 1210), p1: CGPoint(x: 660, y: 930),
                  p2: CGPoint(x: 450, y: 610), p3: CGPoint(x: goal.x - 4, y: horizon(at: goal.x - 4) - 36))

/// 透视：近处宽、远处窄；尽头保留一定宽度，像是越过地平线继续延伸（半宽）
func halfWidth(_ t: CGFloat) -> CGFloat { 150 * pow(1 - t, 1.35) + 26 }

/// 路的两条边缘（采样点）
func edges(steps: Int = 240) -> (left: [CGPoint], right: [CGPoint]) {
    var left: [CGPoint] = [], right: [CGPoint] = []
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps)
        let p = road.point(t), d = road.tangent(t)
        let n = CGPoint(x: -d.y, y: d.x)
        let w = halfWidth(t)
        left.append(CGPoint(x: p.x + n.x * w, y: p.y + n.y * w))
        right.append(CGPoint(x: p.x - n.x * w, y: p.y - n.y * w))
    }
    return (left, right)
}

func ribbon() -> CGPath {
    let (left, right) = edges()
    let path = CGMutablePath()
    path.addLines(between: left + right.reversed())
    path.closeSubpath()
    return path
}

let roadColors = [hex(0xE6F7FF), hex(0xB9C6FF), hex(0xD9C8FF), hex(0xFFE6B3)]
let roadStops: [CGFloat] = [0, 0.4, 0.75, 1]

func drawPath() -> CGContext {
    let ctx = makeContext()
    let shape = ribbon()
    // 路只铺在地球表面上；越靠近地平线越淡（大气透视）
    ctx.addEllipse(in: earthDisc.insetBy(dx: 4, dy: 4))
    ctx.clip()
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    // 辉光
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 36, color: hex(0x9CC8FF, 0.75).cgColor)
    ctx.addPath(shape)
    ctx.setFillColor(hex(0x9CB4FF, 0.9).cgColor)
    ctx.fillPath()
    ctx.restoreGState()
    // 路面：近处青蓝，渐变为远处的暖金色
    fill(ctx, shape, roadColors, roadStops, from: road.p0, to: road.p3)
    // 发光的路沿
    let (left, right) = edges()
    for side in [left, right] {
        let line = CGMutablePath()
        line.addLines(between: side)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 6, color: hex(0xFFFFFF, 0.9).cgColor)
        ctx.addPath(line)
        ctx.setStrokeColor(hex(0xFFFFFF, 0.85).cgColor)
        ctx.setLineWidth(3.5)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }
    // 中线虚线：随透视变短、变细
    ctx.setFillColor(hex(0xFFFFFF, 0.9).cgColor)
    var t: CGFloat = 0.02
    while t < 0.96 {
        let w = halfWidth(t)
        let length = w * 0.5, thickness = max(w * 0.11, 1.5)
        // 沿曲线按弧长前进
        func advance(_ from: CGFloat, by distance: CGFloat) -> CGFloat {
            var s = from, walked: CGFloat = 0
            var prev = road.point(s)
            while walked < distance && s < 1 {
                s += 0.002
                let p = road.point(s)
                walked += hypot(p.x - prev.x, p.y - prev.y)
                prev = p
            }
            return s
        }
        let end = advance(t, by: length)
        let dash = CGMutablePath()
        dash.move(to: road.point(t))
        var s = t
        while s < end { s += 0.002; dash.addLine(to: road.point(min(s, end))) }
        ctx.addPath(dash.copy(strokingWithWidth: thickness, lineCap: .round, lineJoin: .round, miterLimit: 1))
        ctx.fillPath()
        t = advance(end, by: w * 0.42)
    }
    let far = horizon(at: road.p3.x)
    ctx.setBlendMode(.destinationIn)
    ctx.drawLinearGradient(gradient([hex(0xFFFFFF, 0.55), hex(0xFFFFFF, 1)]), start: CGPoint(x: 0, y: far),
                           end: CGPoint(x: 0, y: far + 160), options: [.drawsAfterEndLocation])
    ctx.endTransparencyLayer()
    return ctx
}

// MARK: - 星星

/// 四角星：尖角之间用内凹曲线相连
func starPath(center c: CGPoint, radius r: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let tips = (0..<4).map { i -> CGPoint in
        let a = CGFloat(i) * .pi / 2 - .pi / 2
        return CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r)
    }
    p.move(to: tips[0])
    for i in 0..<4 {
        let mid = CGFloat(i) * .pi / 2 - .pi / 4
        p.addQuadCurve(to: tips[(i + 1) % 4], control: CGPoint(x: c.x + cos(mid) * r * 0.13, y: c.y + sin(mid) * r * 0.13))
    }
    p.closeSubpath()
    return p
}

let stars: [(CGPoint, CGFloat)] = [(goal, goalRadius), (CGPoint(x: 268, y: 214), 30), (CGPoint(x: 176, y: 330), 16),
                                    (CGPoint(x: 830, y: 186), 22), (CGPoint(x: 408, y: 124), 13)]

func drawStars() -> CGContext {
    let ctx = makeContext()
    for (c, r) in stars {
        let path = starPath(center: c, radius: r)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: r * 0.5, color: hex(0xFFF0D0, 0.85).cgColor)
        ctx.addPath(path)
        ctx.setFillColor(hex(0xFFFFFF).cgColor)
        ctx.fillPath()
        ctx.restoreGState()
        fill(ctx, path, [hex(0xFFFFFF), hex(0xFFEFCB)], from: CGPoint(x: c.x, y: c.y - r), to: CGPoint(x: c.x, y: c.y + r))
    }
    return ctx
}

// MARK: - 地球

/// 用各边中点相连的二次曲线，把多边形顶点连成平滑的闭合轮廓
func smoothClosedPath(_ p: [CGPoint]) -> CGPath {
    func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
    let path = CGMutablePath()
    path.move(to: mid(p[p.count - 1], p[0]))
    for i in p.indices {
        path.addQuadCurve(to: mid(p[i], p[(i + 1) % p.count]), control: p[i])
    }
    path.closeSubpath()
    return path
}

/// 地球本体：干净的海洋渐变与球面明暗，不画表面细节
func drawEarth() -> CGContext {
    let ctx = makeContext()
    let top = earthCenter.y - earthRadius
    ctx.addEllipse(in: earthDisc)
    ctx.clip()
    // 海洋：近地平线处被大气照亮，往下渐渐沉入夜色，衬托边缘的光晕
    ctx.drawLinearGradient(gradient([hex(0x4FA8EE), hex(0x2459D0), hex(0x172C92), hex(0x0F1A5C)], [0, 0.22, 0.6, 1]),
                           start: CGPoint(x: 512, y: top), end: CGPoint(x: 512, y: CGFloat(S)), options: [.drawsAfterEndLocation])
    // 球面的体积：中间亮、四周暗
    ctx.drawRadialGradient(gradient([hex(0x0B1250, 0), hex(0x0B1250, 0.55)]),
                           startCenter: CGPoint(x: 540, y: top + 140), startRadius: 180,
                           endCenter: CGPoint(x: 540, y: top + 140), endRadius: 880, options: [.drawsAfterEndLocation])
    return ctx
}

/// 大气光晕：由内向外的几层光（白色亮线、青白、湛蓝、淡紫），以及星星下方从地平线后透出的暖光。
/// 单独成层且不用玻璃材质，保持柔和通透。
func drawAtmosphere() -> CGContext {
    let ctx = makeContext()
    let R = earthRadius
    func ring(from inner: CGFloat, to outer: CGFloat, _ colors: [NSColor], _ locations: [CGFloat]? = nil) {
        ctx.drawRadialGradient(gradient(colors, locations), startCenter: earthCenter, startRadius: inner,
                               endCenter: earthCenter, endRadius: outer, options: [])
    }
    // 地球外侧：由远及近叠加，越靠近边缘越亮、越偏青
    ring(from: R, to: R + 200, [hex(0x7B6CFF, 0.42), hex(0x5A4FD8, 0.16), hex(0x3A2F9E, 0)], [0, 0.4, 1])
    ring(from: R, to: R + 90, [hex(0x4F8FFF, 0.75), hex(0x4F8FFF, 0)])
    ring(from: R, to: R + 30, [hex(0xB8F0FF, 0.95), hex(0x8FE0FF, 0)])
    // 地球内侧边缘微微泛亮
    ring(from: R - 70, to: R, [hex(0x7FD8FF, 0), hex(0x7FD8FF, 0.45)])

    // 星星下方的地平线后透出的暖光：外圈淡金、内圈近白
    let dawn = CGPoint(x: goal.x, y: horizon(at: goal.x))
    for (radius, colors) in [(CGFloat(420), [hex(0xFFB58A, 0.38), hex(0xFF9E9E, 0.12), hex(0xFF9E9E, 0)]),
                             (CGFloat(220), [hex(0xFFE2B0, 0.8), hex(0xFFD08F, 0.25), hex(0xFFD08F, 0)]),
                             (CGFloat(90), [hex(0xFFFFFF, 0.9), hex(0xFFF1D6, 0)])] {
        ctx.saveGState()
        ctx.translateBy(x: dawn.x, y: dawn.y)
        ctx.scaleBy(x: 1, y: 0.26)
        ctx.drawRadialGradient(gradient(colors), startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: radius, options: [])
        ctx.restoreGState()
    }

    // 地平线亮线
    ctx.addEllipse(in: earthDisc.insetBy(dx: 1.5, dy: 1.5))
    ctx.setStrokeColor(hex(0xF2FBFF, 0.95).cgColor)
    ctx.setLineWidth(3)
    ctx.strokePath()
    return ctx
}

// MARK: - 星空

/// 背景里细小的星点：固定种子的伪随机分布，越靠近地平线越稀、越暗
func drawStarField() -> CGContext {
    let ctx = makeContext()
    var seed: UInt64 = 0x5EED_2026
    func random() -> CGFloat {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat(seed >> 33) / CGFloat(1 << 31)
    }
    // 终点星星的光晕（放在不用玻璃材质的背景层，保持柔和）
    ctx.drawRadialGradient(gradient([hex(0xFFE9C2, 0.5), hex(0xFFD9A0, 0.16), hex(0xFFD9A0, 0)], [0, 0.4, 1]),
                           startCenter: goal, startRadius: 0, endCenter: goal, endRadius: goalRadius * 2.2, options: [])
    for _ in 0..<120 {
        let x = random() * CGFloat(S)
        let y = pow(random(), 1.2) * 520
        let fade = 1 - y / 640
        let r = 1.2 + pow(random(), 3) * 3.2
        let alpha = (0.3 + random() * 0.6) * fade
        if r > 3 {
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: r * 3, color: hex(0xBFD3FF, alpha).cgColor)
        }
        ctx.addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
        ctx.setFillColor(NSColor.white.withAlphaComponent(alpha).cgColor)
        ctx.fillPath()
        if r > 3 { ctx.restoreGState() }
    }
    return ctx
}

// MARK: - 白天

/// 太阳与夜晚的大星星在同一位置，切换外观时构图不变
let sunRadius: CGFloat = 84

/// 高斯模糊，画布大小不变
func blurred(_ ctx: CGContext, radius: CGFloat) -> CGImage {
    let input = CIImage(cgImage: ctx.makeImage()!)
    let output = input.clampedToExtent().applyingGaussianBlur(sigma: Double(radius)).cropped(to: input.extent)
    return CIContext().createCGImage(output, from: input.extent)!
}

/// 把 CGImage 按原始方向铺满画布（ctx 是左上角原点）
func drawFull(_ ctx: CGContext, _ image: CGImage) {
    ctx.saveGState()
    ctx.translateBy(x: 0, y: CGFloat(S))
    ctx.scaleBy(x: 1, y: -1)
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: S, height: S))
    ctx.restoreGState()
}

/// 太阳本体：近白的圆盘，边缘渐暖。不用玻璃材质，否则玻璃的边线会让它像一张贴纸
func drawDaySun() -> CGContext {
    let ctx = makeContext()
    let disc = CGRect(x: goal.x - sunRadius, y: goal.y - sunRadius, width: 2 * sunRadius, height: 2 * sunRadius)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 34, color: hex(0xFFF8DC, 0.95).cgColor)
    ctx.addEllipse(in: disc)
    ctx.setFillColor(hex(0xFFFBEA).cgColor)
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addEllipse(in: disc)
    ctx.clip()
    ctx.drawRadialGradient(gradient([hex(0xFFFFFF), hex(0xFFFEF4), hex(0xFFF3C4)], [0, 0.6, 1]),
                           startCenter: CGPoint(x: goal.x - 16, y: goal.y - 22), startRadius: 0,
                           endCenter: goal, endRadius: sunRadius, options: [.drawsAfterEndLocation])
    ctx.restoreGState()
    return ctx
}

/// 白天的天空：高处湛蓝，近地平线渐白；太阳周围是几层光晕与柔和的光束，再飘两缕高云。
func drawDaySky() -> CGContext {
    let ctx = makeContext()
    ctx.drawLinearGradient(gradient([hex(0x1C74E6), hex(0x3F9CF2), hex(0x8ACDFA), hex(0xD8F1FF)], [0, 0.26, 0.42, 0.52]),
                           start: .zero, end: CGPoint(x: 0, y: CGFloat(S)), options: [.drawsAfterEndLocation])

    // 光束：一圈长短交替的楔形，模糊后叠加，靠近太阳处最亮
    let rays = makeContext()
    let count = 12
    for i in 0..<count {
        let angle = CGFloat(i) / CGFloat(count) * 2 * .pi + 0.13
        let length: CGFloat = i % 2 == 0 ? 620 : 400
        let spread: CGFloat = i % 2 == 0 ? 0.075 : 0.05
        let wedge = CGMutablePath()
        wedge.move(to: goal)
        wedge.addLine(to: CGPoint(x: goal.x + cos(angle - spread) * length, y: goal.y + sin(angle - spread) * length))
        wedge.addLine(to: CGPoint(x: goal.x + cos(angle + spread) * length, y: goal.y + sin(angle + spread) * length))
        wedge.closeSubpath()
        rays.saveGState()
        rays.addPath(wedge)
        rays.clip()
        rays.drawRadialGradient(gradient([hex(0xFFFFFF, 0.48), hex(0xFFFDF0, 0.14), hex(0xFFFFFF, 0)], [0, 0.45, 1]),
                                startCenter: goal, startRadius: sunRadius * 0.6, endCenter: goal, endRadius: length, options: [])
        rays.restoreGState()
    }
    drawFull(ctx, blurred(rays, radius: 14))

    // 光晕：外圈淡金，内圈近白
    for (radius, colors) in [(CGFloat(560), [hex(0xFFF4C9, 0.5), hex(0xFFF0C0, 0.16), hex(0xFFF0C0, 0)]),
                             (CGFloat(300), [hex(0xFFF3C2, 0.85), hex(0xFFEFB8, 0.3), hex(0xFFEFB8, 0)]),
                             (CGFloat(165), [hex(0xFFFFFF, 0.95), hex(0xFFFBE0, 0.45), hex(0xFFFBE0, 0)])] {
        ctx.drawRadialGradient(gradient(colors), startCenter: goal, startRadius: 0, endCenter: goal, endRadius: radius, options: [])
    }

    // 高云：拉长的椭圆团，模糊成一缕
    let clouds = makeContext()
    clouds.setFillColor(hex(0xFFFFFF, 0.62).cgColor)
    for (x, y, w, h) in [(CGFloat(92), CGFloat(232), CGFloat(210), CGFloat(20)), (CGFloat(190), CGFloat(214), CGFloat(170), CGFloat(24)),
                         (CGFloat(150), CGFloat(252), CGFloat(120), CGFloat(13)),
                         (CGFloat(796), CGFloat(372), CGFloat(170), CGFloat(15)), (CGFloat(850), CGFloat(354), CGFloat(120), CGFloat(18))] {
        clouds.fillEllipse(in: CGRect(x: x, y: y, width: w, height: h))
    }
    drawFull(ctx, blurred(clouds, radius: 9))
    return ctx
}

/// 白天的地球：明亮的海洋渐变，往下加深
func drawDayEarth() -> CGContext {
    let ctx = makeContext()
    let top = earthCenter.y - earthRadius
    ctx.addEllipse(in: earthDisc)
    ctx.clip()
    ctx.drawLinearGradient(gradient([hex(0x56C8F5), hex(0x1F86E8), hex(0x1458CC), hex(0x113FA6)], [0, 0.2, 0.58, 1]),
                           start: CGPoint(x: 512, y: top), end: CGPoint(x: 512, y: CGFloat(S)), options: [.drawsAfterEndLocation])
    ctx.drawRadialGradient(gradient([hex(0x0E3A9C, 0), hex(0x0E3A9C, 0.38)]),
                           startCenter: CGPoint(x: goal.x, y: top + 140), startRadius: 200,
                           endCenter: CGPoint(x: goal.x, y: top + 140), endRadius: 880, options: [.drawsAfterEndLocation])
    return ctx
}

/// 白天的大气：贴着地平线的白色亮边向外散成淡青，太阳正下方染上一点暖光
func drawDayAtmosphere() -> CGContext {
    let ctx = makeContext()
    let R = earthRadius
    func ring(from inner: CGFloat, to outer: CGFloat, _ colors: [NSColor], _ locations: [CGFloat]? = nil) {
        ctx.drawRadialGradient(gradient(colors, locations), startCenter: earthCenter, startRadius: inner,
                               endCenter: earthCenter, endRadius: outer, options: [])
    }
    ring(from: R, to: R + 170, [hex(0xFFFFFF, 0.55), hex(0xE6F7FF, 0.2), hex(0xE6F7FF, 0)], [0, 0.4, 1])
    ring(from: R, to: R + 34, [hex(0xFFFFFF, 0.95), hex(0xFFFFFF, 0)])
    ring(from: R - 70, to: R, [hex(0xC8F2FF, 0), hex(0xC8F2FF, 0.3)])

    let noon = CGPoint(x: goal.x, y: horizon(at: goal.x))
    for (radius, colors) in [(CGFloat(430), [hex(0xFFEFC0, 0.5), hex(0xFFEFC0, 0.14), hex(0xFFEFC0, 0)]),
                             (CGFloat(210), [hex(0xFFFBE8, 0.9), hex(0xFFF3CC, 0.3), hex(0xFFF3CC, 0)])] {
        ctx.saveGState()
        ctx.translateBy(x: noon.x, y: noon.y)
        ctx.scaleBy(x: 1, y: 0.26)
        ctx.drawRadialGradient(gradient(colors), startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: radius, options: [])
        ctx.restoreGState()
    }

    ctx.addEllipse(in: earthDisc.insetBy(dx: 1.5, dy: 1.5))
    ctx.setStrokeColor(hex(0xFFFFFF, 0.95).cgColor)
    ctx.setLineWidth(3)
    ctx.strokePath()
    return ctx
}

// MARK: - 输出

save(drawStars(), "Stars.png")
if drawsRoad { save(drawPath(), "Path.png") }
save(drawEarth(), "Earth.png")
save(drawAtmosphere(), "Atmosphere.png")
save(drawStarField(), "StarField.png")
save(drawDaySun(), "DaySun.png")
save(drawDayEarth(), "DayEarth.png")
save(drawDayAtmosphere(), "DayAtmosphere.png")
save(drawDaySky(), "DaySky.png")
