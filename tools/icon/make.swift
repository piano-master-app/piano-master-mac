// 画程序图标，图案和颜色与安卓端 ic_foreground.xml 相同。用法：swift tools/icon/make.swift Resources/AppIcon.icns
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let set = FileManager.default.temporaryDirectory.appendingPathComponent("pm-\(ProcessInfo.processInfo.processIdentifier).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: set) }
func color(_ v: Int) -> NSColor { NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024, c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: s, y: s)
    // 苹果的图标规格：1024 的画布里，底板 824，圆角约 185
    let plate = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil)
    c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 20 * s, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    c.addPath(plate); c.setFillColor(color(0x1F2A44).cgColor); c.fillPath(); c.restoreGState()
    // 安卓图案在 (30,34)–(78,74)，放大到底板宽度的六成，居中；安卓的 y 轴朝下
    let k: CGFloat = 824 * 0.62 / 48
    func key(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ v: Int) {
        c.setFillColor(color(v).cgColor); c.fill(CGRect(x: 512 + (x - 54) * k, y: 512 - (y + h - 54) * k, width: w * k, height: h * k))
    }
    for x in [30, 46.5, 63] as [CGFloat] { key(x, 34, 15, 40, 0xFFFFFF) }
    for x in [41, 57.5] as [CGFloat] { key(x, 33, 9.5, 25, 0x1F2A44) }  // 和底板同色，上沿多画一点，免得留下细白线
    key(30, 68, 15, 6, 0xF2A33A)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
for n in [16, 32, 128, 256, 512] { for k in [1, 2] { try draw(n * k).write(to: set.appendingPathComponent("icon_\(n)x\(n)\(k == 2 ? "@2x" : "").png")) } }
let p = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"), arguments: ["-c", "icns", set.path, "-o", out.path]); p.waitUntilExit()
exit(p.terminationStatus)
