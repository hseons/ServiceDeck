// 生成 AppIcon.icns 所需的各尺寸 PNG
// 用法: swift gen_icon.swift <输出目录>
import AppKit
import Foundation

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "./AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func drawIcon(size: CGFloat) -> NSImage {
    let img = NSImage(size: NSSize(width: size, height: size))
    img.lockFocus()
    guard let ctx = NSGraphicsContext.current else { img.unlockFocus(); return img }
    ctx.imageInterpolation = .high

    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    // macOS 图标规范：内容区留边（约 10%）
    let inset = size * 0.085
    let card = rect.insetBy(dx: inset, dy: inset)
    let radius = card.width * 0.235

    // 背景渐变
    let path = NSBezierPath(roundedRect: card, xRadius: radius, yRadius: radius)
    path.addClip()
    let grad = NSGradient(colors: [
        NSColor(srgbRed: 0.18, green: 0.24, blue: 0.42, alpha: 1),
        NSColor(srgbRed: 0.10, green: 0.13, blue: 0.24, alpha: 1)
    ])!
    grad.draw(in: card, angle: -90)

    // 顶部高光
    let glow = NSBezierPath(roundedRect: card, xRadius: radius, yRadius: radius)
    glow.addClip()
    let glowGrad = NSGradient(colors: [
        NSColor(white: 1, alpha: 0.16),
        NSColor(white: 1, alpha: 0.0)
    ])!
    glowGrad.draw(fromCenter: NSPoint(x: card.midX, y: card.maxY),
                  radius: 0,
                  toCenter: NSPoint(x: card.midX, y: card.midY),
                  radius: card.width * 0.75,
                  options: [])

    // 三个"服务机架"横条 + 状态灯
    let barW = card.width * 0.56
    let barH = card.height * 0.115
    let gap = card.height * 0.055
    let totalH = barH * 3 + gap * 2
    var y = card.midY - totalH / 2
    let x = card.midX - barW / 2

    for i in 0..<3 {
        let r = NSRect(x: x, y: y, width: barW, height: barH)
        let bp = NSBezierPath(roundedRect: r, xRadius: barH * 0.32, yRadius: barH * 0.32)
        NSColor(white: 1, alpha: 0.92).setFill()
        bp.fill()

        // 状态灯：前两个绿，第三个暗
        let dotR = barH * 0.30
        let dotRect = NSRect(x: r.minX + barH * 0.34,
                             y: r.midY - dotR / 2,
                             width: dotR, height: dotR)
        let dot = NSBezierPath(ovalIn: dotRect)
        let color: NSColor = i < 2
            ? NSColor(srgbRed: 0.16, green: 0.80, blue: 0.45, alpha: 1)
            : NSColor(srgbRed: 0.35, green: 0.40, blue: 0.50, alpha: 1)
        color.setFill()
        dot.fill()

        // 右侧两条"内容线"
        for j in 0..<2 {
            let lineW = barW * (j == 0 ? 0.30 : 0.18)
            let lr = NSRect(x: r.minX + barH * 0.95,
                            y: r.midY + (j == 0 ? barH * 0.12 : -barH * 0.22),
                            width: lineW, height: barH * 0.10)
            let lp = NSBezierPath(roundedRect: lr, xRadius: lr.height / 2, yRadius: lr.height / 2)
            NSColor(srgbRed: 0.18, green: 0.24, blue: 0.42, alpha: 1).setFill()
            lp.fill()
        }
        y += barH + gap
    }

    img.unlockFocus()
    return img
}

func writePNG(_ img: NSImage, size: Int, to path: String) {
    guard let tiff = img.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff) else { return }
    rep.size = NSSize(width: size, height: size)
    guard let data = rep.representation(using: .png, properties: [:]) else { return }
    try? data.write(to: URL(fileURLWithPath: path))
}

let variants: [(name: String, px: Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
]

for v in variants {
    let img = drawIcon(size: CGFloat(v.px))
    writePNG(img, size: v.px, to: outDir + "/" + v.name)
}
print("iconset written: \(outDir)")
