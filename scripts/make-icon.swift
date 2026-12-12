import AppKit
import CoreGraphics

// 生成 TurboGuard 的 App 图标：深色圆角底 + 黄色闪电带斜杠（寓意"禁用睿频"）
// 用法: swift scripts/make-icon.swift <输出 iconset 目录>
// 随后用 iconutil -c icns 合成 .icns

guard CommandLine.arguments.count >= 2 else {
    fputs("usage: make-icon.swift <output.iconset>\n", stderr)
    exit(1)
}
let outDir = CommandLine.arguments[1]
// iconutil 要求目录名以 .iconset 结尾，否则报 Invalid Iconset
guard outDir.hasSuffix(".iconset") else {
    fputs("错误: 输出目录名必须以 .iconset 结尾（iconutil 要求）\n", stderr)
    exit(1)
}
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

let sizes: [(Int, Bool)] = [
    (16, false), (16, true), (32, false), (32, true),
    (128, false), (128, true), (256, false), (256, true), (512, false), (512, true),
]

func render(_ px: Int) -> CGImage? {
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8,
                              bytesPerRow: 0, space: cs,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }

    // 背景：深墨色渐变（顶部略亮）
    let top = CGColor(red: 0.16, green: 0.18, blue: 0.22, alpha: 1)
    let bottom = CGColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1)
    let grad = CGGradient(colorsSpace: cs, colors: [top, bottom] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: px), end: CGPoint(x: 0, y: 0), options: [])

    // 圆角矩形蒙版（macOS 图标惯例，约 22% 圆角）
    let radius = CGFloat(px) * 0.22
    let rect = CGRect(x: 0, y: 0, width: px, height: px)
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.addPath(path)
    ctx.clip()
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: px), end: CGPoint(x: 0, y: 0), options: [])

    // 闪电：黄色，居中占约 62% 高度
    guard let bolt = NSImage(systemSymbolName: "bolt.slash.fill", accessibilityDescription: nil) else { return nil }
    var cfg = NSImage.SymbolConfiguration(pointSize: CGFloat(px) * 0.62, weight: .bold)
    // paletteColors 是 macOS 12+ 给 SF Symbol 着色的官方方式
    cfg = cfg.applying(NSImage.SymbolConfiguration(paletteColors: [
        NSColor(red: 1.0, green: 0.82, blue: 0.18, alpha: 1)
    ]))
    guard let styled = bolt.withSymbolConfiguration(cfg) else { return nil }
    let imgSize = styled.size
    let x = (CGFloat(px) - imgSize.width) / 2
    let y = (CGFloat(px) - imgSize.height) / 2
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    styled.draw(in: CGRect(x: x, y: y, width: imgSize.width, height: imgSize.height))
    NSGraphicsContext.restoreGraphicsState()

    return ctx.makeImage()
}

for (base, is2x) in sizes {
    let px = base * (is2x ? 2 : 1)
    guard let cg = render(px) else {
        fputs("渲染失败: \(px)\n", stderr); exit(1)
    }
    let rep = NSBitmapImageRep(cgImage: cg)
    guard let png = rep.representation(using: .png, properties: [:]) else {
        fputs("PNG 编码失败: \(px)\n", stderr); exit(1)
    }
    let name = is2x ? "icon_\(base)x\(base)@2x.png" : "icon_\(base)x\(base).png"
    let url = URL(fileURLWithPath: outDir).appendingPathComponent(name)
    try? png.write(to: url)
}
print("iconset 已生成: \(outDir)")
