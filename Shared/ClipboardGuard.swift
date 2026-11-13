import AppKit

/// ใช้คลิปบอร์ดชั่วคราว (เช่น LayoutFixer จำลอง ⌘C/⌘V) โดยไม่ให้ ClipHistory บันทึก และคืนของเดิมให้ครบ
enum ClipboardGuard {
    /// ป้ายมาตรฐานของ nspasteboard.org: "ข้อมูลชั่วคราว ไม่ต้องเก็บประวัติ"
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    /// ClipHistory ฟังอยู่ → ไม่บันทึกการเปลี่ยนแปลงจนถึงเวลา userInfo["until"]
    static let busyNotification = Notification.Name("local.mytools.clipboardBusy")

    /// บอกเครื่องมืออื่นว่ากำลังยืมคลิปบอร์ด (ใช้กับข้อมูลที่แอปอื่นเขียนลงมา ซึ่งเราติดป้ายเองไม่ได้ เช่น ตอนจำลอง ⌘C)
    static func markBusy(for seconds: TimeInterval) {
        NotificationCenter.default.post(name: busyNotification, object: nil,
                                        userInfo: ["until": Date().addingTimeInterval(seconds)])
    }

    /// เขียนข้อความลงคลิปบอร์ดพร้อมป้ายชั่วคราว
    static func writeTransient(_ text: String, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: transientType)
        pasteboard.writeObjects([item])
    }

    /// สำเนาของคลิปบอร์ดทุก item ทุกชนิด (ข้อความ รูป ไฟล์ ฯลฯ) ไว้คืนทีหลัง
    struct Snapshot {
        private let items: [[(type: NSPasteboard.PasteboardType, data: Data)]]

        init(_ pasteboard: NSPasteboard = .general) {
            items = (pasteboard.pasteboardItems ?? []).map { item in
                item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
            }
        }

        /// คืนของเดิม (ติดป้ายชั่วคราวด้วย ClipHistory จะได้ไม่บันทึกซ้ำ) — ของเดิมว่างก็ล้างให้ว่าง
        func restore(to pasteboard: NSPasteboard = .general) {
            pasteboard.clearContents()
            let restored: [NSPasteboardItem] = items.map { entries in
                let item = NSPasteboardItem()
                for entry in entries { item.setData(entry.data, forType: entry.type) }
                if !entries.contains(where: { $0.type == transientType }) {
                    item.setData(Data(), forType: transientType)
                }
                return item
            }
            if !restored.isEmpty { pasteboard.writeObjects(restored) }
        }
    }
}
