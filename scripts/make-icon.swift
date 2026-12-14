// 用法：swift scripts/make-icon.swift <输出 .icns>
// 渐变圆角方块 + SF Symbol waveform.circle.fill（白色），生成各尺寸 iconset 后交给 iconutil。
import AppKit

func render(_ px: Int) -> Data {
    let size = NSSize(width: px, height: px)
    let image = NSImage(size: size, flipped: false) { rect in
        let inset = rect.width * 0.0977                      // macOS 图标的留白
        let body = rect.insetBy(dx: inset, dy: inset)
        let path = NSBezierPath(roundedRect: body, xRadius: body.width * 0.2237, yRadius: body.width * 0.2237)
        NSGradient(colors: [NSColor(red: 0.98, green: 0.36, blue: 0.40, alpha: 1),
                            NSColor(red: 0.55, green: 0.20, blue: 0.85, alpha: 1)])!
            .draw(in: path, angle: -60)
        let cfg = NSImage.SymbolConfiguration(pointSize: body.width * 0.62, weight: .regular)
            .applying(.init(paletteColors: [NSColor(red: 0.76, green: 0.28, blue: 0.62, alpha: 1), .white]))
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
