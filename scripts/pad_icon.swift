// 把 Icon Composer 导出的满幅图标放进 macOS 标准图标网格（1024 画布中 824 的图标 + 投影），
// 用作运行时的 Dock 图标，使其与其他应用图标大小一致。
// 用法：swift scripts/pad_icon.swift <输入.png> <输出.png>
import AppKit

let args = CommandLine.arguments
let image = NSBitmapImageRep(data: try! Data(contentsOf: URL(fileURLWithPath: args[1])))!.cgImage!
let S = 1024
let ctx = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: S * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.interpolationQuality = .high
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: CGColor(gray: 0, alpha: 0.3))
ctx.draw(image, in: CGRect(x: 100, y: 100, width: 824, height: 824))
try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: args[2]))
print("wrote", args[2])
