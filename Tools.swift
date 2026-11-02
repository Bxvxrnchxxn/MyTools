import SwiftUI

/// ข้อมูลของเครื่องมือหนึ่งตัวในแอป
struct ToolEntry: Identifiable {
    let id: String
    let name: String
    let subtitle: String
    let icon: String                       // ชื่อ SF Symbol
    let badge: @MainActor () -> AnyView    // จุดสถานะในรายการ
    let panel: @MainActor () -> AnyView    // หน้าตั้งค่าของเครื่องมือ
}

/// ที่รวมเครื่องมือทั้งหมด
///
/// ── วิธีเพิ่มเครื่องมือใหม่ ──
/// 1. สร้างโฟลเดอร์ของเครื่องมือในโฟลเดอร์นี้ แล้วใส่ไฟล์ .swift ไว้ข้างใน (ดู HeadMouse/ เป็นตัวอย่าง)
/// 2. ถ้าเครื่องมือต้องทำงานเบื้องหลัง ให้เพิ่มตัวแปรไว้ด้านล่าง (แบบ headTracker)
/// 3. เพิ่ม ToolEntry หนึ่งก้อนในรายการ tools
/// 4. กด ⌘⇧B — build.sh จะคอมไพล์ทุกไฟล์ .swift ให้เอง
@MainActor
final class ToolBox: ObservableObject {
    // ตัวทำงานของแต่ละเครื่องมือ (อยู่ตลอดที่แอปเปิด แม้ปิดเมนูไปแล้ว)
    let headTracker = HeadTracker()

    var tools: [ToolEntry] {
        [
            ToolEntry(
                id: "headmouse",
                name: "HeadMouse",
                subtitle: "คุมเมาส์ด้วยการหันหัว (AirPods)",
                icon: "airpodspro",
                badge: { AnyView(RunningBadge(source: self.headTracker) { $0.isRunning }) },
                panel: { AnyView(HeadMouseView().environmentObject(self.headTracker)) }
            ),
            // เพิ่มเครื่องมือใหม่ตรงนี้ ↓
        ]
    }
}
