import AppKit
import ImageIO

// 生成 GitHub 仓库的社交预览图（1280×640，Settings → Social preview）
// 用法: swift scripts/make-social-preview.swift [输出路径]
// 默认输出到仓库根目录的 .github/social-preview.png
//
// 设计：深色渐变底 + App 图标 + 名称 + 中文定位 + 特性标签，与 App 图标的深蓝黄配色一致。

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let root = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
let logoPath = root.appendingPathComponent("docs/assets/logo.png").path
let outPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : root.appendingPathComponent(".github/social-preview.png").path

let W: CGFloat = 1280
let H: CGFloat = 640

guard let logo = NSImage(contentsOfFile: logoPath) else {
    fputs("无法读取图标: \(logoPath)\n", stderr)
    exit(1)
}

guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W), pixelsHigh: Int(H),
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
    fputs("无法创建画布\n", stderr)
    exit(1)
}

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
}

// 顶部坐标系辅助（y 从上往下）
func topRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
    NSRect(x: x, y: H - y - h, width: w, height: h)
}

func roundedPath(_ rect: NSRect, radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = ctx

// 背景：对角深色渐变
let bg = NSGradient(starting: color(0x273146), ending: color(0x0C1018))!
bg.draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: -35)

// 图标背后的暖色光晕
let center = NSPoint(x: 210, y: H - 320)
let glow = NSGradient(starting: color(0xFFD447, 0.20), ending: color(0xFFD447, 0.0))!
glow.draw(fromCenter: center, radius: 0, toCenter: center, radius: 300, options: [])

// 右侧极淡的装饰斜线（呼应图标的"禁用"斜杠）
let slash = NSBezierPath()
slash.move(to: NSPoint(x: 1110, y: H - 470))
slash.line(to: NSPoint(x: 1230, y: H - 170))
slash.lineWidth = 10
slash.lineCapStyle = .round
color(0xFFD447, 0.10).setStroke()
slash.stroke()

// App 图标
let iconSize: CGFloat = 216
let iconRect = topRect(92, 208, iconSize, iconSize)
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
shadow.shadowBlurRadius = 34
shadow.shadowOffset = NSSize(width: 0, height: -12)
NSGraphicsContext.saveGraphicsState()
shadow.set()
logo.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: false, hints: [.interpolation: NSImageInterpolation.high.rawValue])
NSGraphicsContext.restoreGraphicsState()

func line(_ string: String, font: NSFont, color: NSColor, tracking: CGFloat = 0) -> NSAttributedString {
    NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .kern: tracking])
}

// 标题
let title = line("TurboGuard", font: .systemFont(ofSize: 96, weight: .bold), color: color(0xF7F9FC), tracking: -1.5)
let titleSize = title.size()
title.draw(at: NSPoint(x: 364, y: H - 176 - titleSize.height))

// 副标题
let subtitle = line("Intel Mac 睿频管理 · 菜单栏 App + CLI",
                    font: .systemFont(ofSize: 36, weight: .medium), color: color(0xC8D2E1))
let subtitleSize = subtitle.size()
subtitle.draw(at: NSPoint(x: 368, y: H - 318 - subtitleSize.height))

// 特性标签（药丸形）
let chips: [(String, Bool)] = [
    ("开机 / 唤醒自动禁用", true),
    ("轻量零依赖", false),
    ("MIT 开源", false),
]
var chipX: CGFloat = 368
let chipY: CGFloat = 408
let chipH: CGFloat = 56
let chipFont = NSFont.systemFont(ofSize: 26, weight: .medium)
for (text, accent) in chips {
    let attr = line(text, font: chipFont, color: accent ? color(0xFFE08A) : color(0xE3EAF4))
    let size = attr.size()
    let padH: CGFloat = 26
    let w = ceil(size.width) + padH * 2
    let rect = topRect(chipX, chipY, w, chipH)
    let path = roundedPath(rect, radius: chipH / 2)
    (accent ? color(0xFFD447, 0.14) : color(0xFFFFFF, 0.07)).setFill()
    path.fill()
    (accent ? color(0xFFD447, 0.50) : color(0xFFFFFF, 0.16)).setStroke()
    path.lineWidth = 1.5
    path.stroke()
    let ty = (H - chipY - chipH) + (chipH - size.height) / 2
    attr.draw(at: NSPoint(x: chipX + padH, y: ty))
    chipX += w + 18
}

// 底部信息
let repo = line("github.com/HearyShen/TurboGuard",
                font: .systemFont(ofSize: 24, weight: .regular), color: color(0x8491A5))
let repoSize = repo.size()
repo.draw(at: NSPoint(x: 96, y: 52))

let platform = line("macOS 13+ · Intel · Swift",
                    font: .systemFont(ofSize: 24, weight: .regular), color: color(0x8491A5))
let platformSize = platform.size()
platform.draw(at: NSPoint(x: W - 96 - platformSize.width, y: 52))

NSGraphicsContext.restoreGraphicsState()

// 转为不带透明通道的 RGB 画布并编码 PNG（体积更小、跨平台预览更稳）
guard let cgImage = rep.cgImage else {
    fputs("生成图像失败\n", stderr)
    exit(1)
}
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
guard let opaqueCtx = CGContext(data: nil, width: Int(W), height: Int(H),
                                bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
      let opaqueImg = { () -> CGImage? in
          opaqueCtx.draw(cgImage, in: CGRect(x: 0, y: 0, width: W, height: H))
          return opaqueCtx.makeImage()
      }() else {
    fputs("生成 RGB 图像失败\n", stderr)
    exit(1)
}
let outURL = URL(fileURLWithPath: outPath)
try? FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
guard let dest = CGImageDestinationCreateWithURL(outURL as CFURL, "public.png" as CFString, 1, nil) else {
    fputs("无法创建输出文件: \(outPath)\n", stderr)
    exit(1)
}
CGImageDestinationAddImage(dest, opaqueImg, nil)
guard CGImageDestinationFinalize(dest) else {
    fputs("写入失败: \(outPath)\n", stderr)
    exit(1)
}
let bytes = (try? FileManager.default.attributesOfItem(atPath: outPath)[.size] as? Int) ?? 0
print("已生成 \(outPath) (\(Int(W))×\(Int(H)), \(bytes) bytes)")
