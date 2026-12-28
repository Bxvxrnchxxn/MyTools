import AppKit

/// ไอคอนบน menu bar: รูปทรงเดียวกับไอคอนแอป (วงกลม 2×2, วงขวาล่างเป็นสไลเดอร์) แต่เป็นสีเดียว
/// วาดด้วยโค้ดเป็น template image → macOS ระบายสีให้เอง (ดำบนพื้นสว่าง, ขาวบนพื้นมืด)
enum MenuBarIcon {
    static let image: NSImage = {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let diameter: CGFloat = 7.6
            let gap: CGFloat = 1.4
            let origin = (size.width - diameter * 2 - gap) / 2
            func circle(_ col: Int, _ row: Int) -> CGRect {
                CGRect(x: origin + CGFloat(col) * (diameter + gap),
                       y: origin + CGFloat(row) * (diameter + gap),
                       width: diameter, height: diameter)
            }

            context.setFillColor(NSColor.black.cgColor)
            for (col, row) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                context.fillEllipse(in: circle(col, row))
            }

            // เจาะสไลเดอร์ 3 เส้นในวงขวาล่าง (เหมือนวงสีแดงในไอคอนแอป)
            context.setBlendMode(.clear)
            let slot = circle(1, 1)
            let lineWidth = slot.width * 0.62
            let lineX = slot.midX - lineWidth / 2
            let knobs: [CGFloat] = [0.65, 0.3, 0.55]   // ตำแหน่งปุ่มบนแต่ละเส้น
            for (i, knob) in knobs.enumerated() {
                let y = slot.midY + CGFloat(i - 1) * 1.9
                context.fill(CGRect(x: lineX, y: y - 0.45, width: lineWidth, height: 0.9))
                context.fillEllipse(in: CGRect(x: lineX + lineWidth * knob - 0.95, y: y - 0.95, width: 1.9, height: 1.9))
            }
            return true
        }
        image.isTemplate = true
        return image
    }()
}
