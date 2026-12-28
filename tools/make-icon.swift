// สร้างไอคอนแอป (AppIcon.icns) จากรูปสี่เหลี่ยม 1024×1024
// ตัดเป็นสี่เหลี่ยมขอบมน เว้นขอบ และใส่เงา ตามแบบไอคอนแอป macOS (Big Sur ขึ้นไป)
// ไม่ได้คอมไพล์เข้าแอป — เรียกผ่าน tools/make-icon.sh
// วิธีใช้: swift tools/make-icon.swift <รูปต้นฉบับ.png> <โฟลเดอร์ .iconset ปลายทาง>
import AppKit

let args = CommandLine.arguments
guard args.count == 3, let source = NSImage(contentsOfFile: args[1]) else {
    FileHandle.standardError.write("ใช้: swift make-icon.swift <source.png> <out.iconset>\n".data(using: .utf8)!)
    exit(1)
}
let outDir = URL(fileURLWithPath: args[2])
try? FileManager.default.removeItem(at: outDir)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

/// วาดไอคอนเต็มขนาด 1024 บนพื้นโปร่งใส
func renderMaster() -> NSBitmapImageRep {
    let size = 1024
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high

    // ตัวไอคอน 824×824 กลางกรอบ ขอบมนรัศมี ~22.5% ตามแม่แบบของ Apple
    let body = NSRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)

    // เงาใต้ไอคอน
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
    shadow.shadowOffset = NSSize(width: 0, height: -10)
    shadow.shadowBlurRadius = 20
    shadow.set()
    NSColor.black.setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    // รูปต้นฉบับ ตัดตามขอบมน
    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    source.draw(in: body, from: .zero, operation: .copy, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func scaled(_ master: NSBitmapImageRep, to pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    master.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let master = renderMaster()
// ทุกขนาดที่ macOS ใช้ (ชื่อไฟล์ตามที่ iconutil ต้องการ)
for base in [16, 32, 128, 256, 512] {
    try scaled(master, to: base).write(to: outDir.appendingPathComponent("icon_\(base)x\(base).png"))
    try scaled(master, to: base * 2).write(to: outDir.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
print("✓ \(outDir.path)")
