// 用法：swift scripts/make-icon.swift <输出 .icns>
// 白玻璃圆角方块 + 石墨圆 + SF Symbol waveform.circle.fill 的声波条，生成各尺寸 iconset 后交给 iconutil。
import AppKit

func render(_ px: Int) -> Data {
    let size = NSSize(width: px, height: px)
    let image = NSImage(size: size, flipped: false) { rect in
        let w = rect.width
        let inset = w * 0.0977                               // macOS 图标的留白
        let body = rect.insetBy(dx: inset, dy: inset)
        let path = NSBezierPath(roundedRect: body, xRadius: body.width * 0.2237, yRadius: body.width * 0.2237)
        func gray(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
            NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
        }
        // 白底在浅色背景上要看得出轮廓：轻阴影 + 极细深色描边 + 内侧白色高光
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.26)
        shadow.shadowBlurRadius = w * 0.024
        shadow.shadowOffset = NSSize(width: 0, height: -w * 0.01)
        shadow.set()
        NSColor.white.setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(colors: [gray(255, 255, 255), gray(228, 231, 236)])!.draw(in: path, angle: -60)
        let edge = max(1, w * 0.008)
        func ring(_ color: NSColor, _ d: CGFloat) {
            let r = body.width * 0.2237 - d
            let p = NSBezierPath(roundedRect: body.insetBy(dx: d, dy: d), xRadius: r, yRadius: r)
            p.lineWidth = edge
            color.setStroke()
            p.stroke()
        }
        ring(gray(30, 34, 45, 0.18), edge / 2)
        ring(NSColor.white.withAlphaComponent(0.9), edge * 1.5)
        // 圆单独画成石墨渐变（位置和大小按原符号量的），符号只画白色声波条
        let d = w * 507 / 1024
        NSGradient(colors: [gray(58, 61, 68), gray(20, 21, 24)])!
            .draw(in: NSBezierPath(ovalIn: NSRect(x: rect.midX - d / 2, y: rect.midY - d / 2, width: d, height: d)), angle: -90)
        let cfg = NSImage.SymbolConfiguration(pointSize: body.width * 0.62, weight: .regular)
            .applying(.init(paletteColors: [.white, .clear]))
        if let sym = NSImage(systemSymbolName: "waveform.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg) {
            let s = sym.size
            sym.draw(in: NSRect(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2, width: s.width, height: s.height))
        }
        return true
    }
    let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
    return rep.representation(using: .png, properties: [:])!
}

let out = CommandLine.arguments[1]
let set = out.replacingOccurrences(of: ".icns", with: ".iconset")
try? FileManager.default.removeItem(atPath: set)
try FileManager.default.createDirectory(atPath: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try render(base).write(to: URL(fileURLWithPath: "\(set)/icon_\(base)x\(base).png"))
    try render(base * 2).write(to: URL(fileURLWithPath: "\(set)/icon_\(base)x\(base)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set, "-o", out]
try p.run(); p.waitUntilExit()
try? FileManager.default.removeItem(atPath: set)
exit(p.terminationStatus)
