import AppKit
import CoreGraphics

// 生成 TurboGuard 的 App 图标：深色 squircle 底 + 黄色闪电带斜杠（寓意"禁用睿频"）
// 用法: swift scripts/make-icon.swift <输出目录.iconset>
// 随后用 iconutil -c icns 合成 .icns
//
// 说明：macOS 应用图标用 squircle（连续圆角），这里用超椭圆公式生成，避免依赖特定 SDK API。

guard CommandLine.arguments.count >= 2 else {
    fputs("usage: make-icon.swift <output.iconset>\n", stderr)
    exit(1)
}
let outDir = CommandLine.arguments[1]
guard outDir.hasSuffix(".iconset") else {
    fputs("错误: 输出目录名必须以 .iconset 结尾（iconutil 要求）\n", stderr)
    exit(1)
}
do {
    try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
} catch {
    fputs("无法创建 \(outDir): \(error.localizedDescription)\n", stderr)
    exit(1)
}

let sizes: [(Int, Bool)] = [
    (16, false), (16, true), (32, false), (32, true),
    (128, false), (128, true), (256, false), (256, true), (512, false), (512, true),
]

let base: CGFloat = 1024  // 超采样基准画布

// 超椭圆（squircle）：|x/a|^n + |y/b|^n = 1，n 越大越接近方形（n=4 视觉接近 macOS 图标）
func squirclePath(center: CGPoint, radius r: CGFloat, n: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let steps = 240
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * CGFloat.pi
        let c = cos(t), s = sin(t)
        let x = center.x + r * sgn(c) * pow(abs(c), 2 / n)
        let y = center.y + r * sgn(s) * pow(abs(s), 2 / n)
        if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
        else { path.addLine(to: CGPoint(x: x, y: y)) }
    }
    path.closeSubpath()
    return path
}
func sgn(_ v: CGFloat) -> CGFloat { v < 0 ? -1 : 1 }

func render(_ px: Int) -> CGImage? {
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8,
                              bytesPerRow: 0, space: cs,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    // 先画到 base 画布，再缩到 px（超采样，边缘更锐利）
    guard let big = CGContext(data: nil, width: Int(base), height: Int(base), bitsPerComponent: 8,
                              bytesPerRow: 0, space: cs,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }

    let pad = base * 0.055
    let r = (base - 2 * pad) / 2
    let center = CGPoint(x: base / 2, y: base / 2)
    let tile = squirclePath(center: center, radius: r, n: 4.2)

    // 1) 裁剪到 squircle（四角透明）
    big.saveGState()
    big.addPath(tile)
    big.clip()

    // 2) 深色渐变底：顶部略亮
    let top = CGColor(red: 0.20, green: 0.23, blue: 0.28, alpha: 1)
    let bottom = CGColor(red: 0.06, green: 0.07, blue: 0.10, alpha: 1)
    let grad = CGGradient(colorsSpace: cs, colors: [top, bottom] as CFArray, locations: [0, 1])!
    big.drawLinearGradient(grad, start: CGPoint(x: 0, y: base), end: CGPoint(x: 0, y: 0), options: [])

    // 3) 顶部细高光，增加立体质感
    let hi = CGGradient(colorsSpace: cs,
                        colors: [CGColor(red: 1, green: 1, blue: 1, alpha: 0.18),
                                 CGColor(red: 1, green: 1, blue: 1, alpha: 0)] as CFArray,
                        locations: [0, 1])!
    big.drawLinearGradient(hi, start: CGPoint(x: 0, y: base), end: CGPoint(x: 0, y: base * 0.7), options: [])

    // 4) 闪电：黄色带斜杠，居中，约占底图 60%
    guard let bolt = NSImage(systemSymbolName: "bolt.slash.fill", accessibilityDescription: nil) else { return nil }
    var cfg = NSImage.SymbolConfiguration(pointSize: r * 1.20, weight: .bold)
    cfg = cfg.applying(NSImage.SymbolConfiguration(paletteColors: [
        NSColor(red: 1.0, green: 0.84, blue: 0.20, alpha: 1)
    ]))
    guard let styled = bolt.withSymbolConfiguration(cfg) else { return nil }
    let sz = styled.size
    let ix = (base - sz.width) / 2
    let iy = (base - sz.height) / 2
    // 转成 CGImage 后用 CoreGraphics 直接绘制：CGContext 是左下原点，不会再被 NSImage 翻转
    guard let boltCG = styled.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    big.draw(boltCG, in: CGRect(x: ix, y: iy, width: sz.width, height: sz.height))

    big.restoreGState()
    guard let bigImg = big.makeImage() else { return nil }

    // 5) 高质量缩放到目标尺寸
    ctx.interpolationQuality = .high
    ctx.draw(bigImg, in: CGRect(x: 0, y: 0, width: px, height: px))
    return ctx.makeImage()
}

for (size, is2x) in sizes {
    let px = size * (is2x ? 2 : 1)
    guard let cg = render(px) else { fputs("渲染失败: \(px)\n", stderr); exit(1) }
    let rep = NSBitmapImageRep(cgImage: cg)
    guard let png = rep.representation(using: .png, properties: [:]) else { fputs("PNG 编码失败\n", stderr); exit(1) }
    let name = is2x ? "icon_\(size)x\(size)@2x.png" : "icon_\(size)x\(size).png"
    let file = URL(fileURLWithPath: outDir).appendingPathComponent(name)
    do {
        try png.write(to: file, options: .atomic)
    } catch {
        fputs("无法写入 \(file.path): \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}
print("iconset 已生成: \(outDir)")
