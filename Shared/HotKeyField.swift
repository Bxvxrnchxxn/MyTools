import SwiftUI

/// ช่องบันทึกปุ่มลัด: กด "เปลี่ยน" แล้วกดปุ่มใหม่ (Esc = ยกเลิก) ใช้ร่วมกันได้ทุกเครื่องมือ
struct HotKeyField: View {
    let spec: HotKeySpec?
    var placeholder = "ไม่ได้ตั้ง"
    /// ระหว่างบันทึก ต้องปล่อยปุ่มเดิมก่อน ไม่งั้นกดปุ่มเดิมจะไปสั่งงานแทน
    let onSuspend: (Bool) -> Void
    let onSet: (HotKeySpec) -> Void
    /// มีค่า = แสดงปุ่ม "ล้าง" (ปุ่มลัดเสริมที่ไม่บังคับ)
    var onClear: (() -> Void)?

    @State private var recording = false
    @State private var monitor: Any?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(recording ? "กดปุ่มลัดใหม่…" : spec?.display ?? placeholder)
                    .font(.body.monospaced())
                    .foregroundStyle(spec == nil && !recording ? .secondary : .primary)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6)
                        .stroke(recording ? Color.accentColor : Color.secondary.opacity(0.4)))
                Button(recording ? "ยกเลิก" : (spec == nil ? "ตั้ง" : "เปลี่ยน")) { recording ? stop() : start() }
                if let onClear, spec != nil, !recording {
                    Button("ล้าง") { onClear() }
                }
            }
            if let message {
                Text(message).font(.caption).foregroundStyle(.orange)
            }
        }
        .onDisappear { stop() }
    }

    private func start() {
        message = nil
        recording = true
        onSuspend(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let new = HotKeySpec(event: event)
            MainActor.assumeIsolated {
                if new.keyCode == 53 { stop(); return }   // Esc
                guard new.hasRequiredModifier else {
                    message = "ต้องมี ⌃ ⌥ หรือ ⌘ อย่างน้อยหนึ่งปุ่ม"
                    return
                }
                onSet(new)
                stop()
            }
            return nil   // กลืนทุกปุ่มระหว่างบันทึก
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording { onSuspend(false) }
        recording = false
    }
}
