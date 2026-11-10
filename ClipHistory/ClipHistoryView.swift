import SwiftUI

/// หน้าหลักของ ClipHistory — เปิด/ปิด, หยุดชั่วคราว, เปิดหน้าต่างประวัติ, ล้าง (ค่าละเอียดอยู่ในหมวดตั้งค่า ⚙️)
struct ClipHistoryView: View {
    @ObservedObject var h: ClipHistory
    @Environment(\.openSettingsPage) private var openSettingsPage
    @State private var confirmClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ClipBadge(h: h)
                Text(h.statusText).font(.caption).foregroundStyle(.secondary)
            }

            Toggle("เปิดใช้งาน (บันทึกประวัติคลิปบอร์ด)", isOn: $h.enabled)

            if h.enabled {
                HStack {
                    Button(h.paused ? "บันทึกต่อ" : "หยุดบันทึกชั่วคราว") { h.paused.toggle() }
                    Button("เปิดประวัติ (\(h.hotKey.display))") { h.panel.show() }
                }
            }

            if h.enabled && !h.hasAccessibility {
                AccessibilityHint(h: h)
            }
            if let error = h.hotKeyError {
                VStack(alignment: .leading, spacing: 4) {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.red)
                    Button("เปลี่ยนปุ่มลัด") { openSettingsPage("hotkey") }.controlSize(.small)
                }
            }

            Text("\(h.items.count) รายการ" + (pinnedCount > 0 ? " · ปักหมุด \(pinnedCount)" : ""))
                .font(.caption).foregroundStyle(.secondary)
            if let event = h.lastEvent {
                Text(event).font(.caption2).foregroundStyle(.secondary)
            }

            if confirmClear {
                HStack {
                    Text("ล้างทั้งหมด รวมที่ปักหมุด?").font(.caption)
                    Button("ล้างเลย", role: .destructive) { h.clearAll(); confirmClear = false }
                    Button("ยกเลิก") { confirmClear = false }
                }
                .controlSize(.small)
            } else {
                Button("ล้างประวัติทั้งหมด") { confirmClear = true }
                    .buttonStyle(.link)
                    .disabled(h.items.isEmpty)
            }
        }
        .onAppear { h.refreshPermissions() }
    }

    private var pinnedCount: Int { h.items.filter(\.pinned).count }
}

/// เตือนว่ายังไม่มีสิทธิ์ Accessibility + ปุ่มพาไปให้สิทธิ์
struct AccessibilityHint: View {
    @ObservedObject var h: ClipHistory

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("ยังไม่ได้สิทธิ์ Accessibility — วางอัตโนมัติไม่ได้ (ยังก็อปลงคลิปบอร์ดแล้วกด ⌘V เองได้)",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange)
            HStack {
                Button("ขอสิทธิ์") { Accessibility.request() }
                Button("เปิด System Settings") { Accessibility.openSettings() }
                Button("เช็กอีกครั้ง") { h.refreshPermissions() }
            }
            .controlSize(.small)
        }
    }
}

// MARK: - หมวด: การเก็บประวัติ

struct ClipStorageSettings: View {
    @ObservedObject var h: ClipHistory

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Stepper("เก็บสูงสุด \(h.maxItems) รายการ", value: $h.maxItems, in: 20...2000, step: 20)
            Stepper("เก็บไว้ \(h.keepDays) วัน", value: $h.keepDays, in: 1...90)
            Text("รายการที่ปักหมุดไม่ถูกลบตามจำนวนและอายุ")
                .font(.caption2).foregroundStyle(.secondary)

            Divider()
            Stepper("ขนาดสูงสุดต่อรายการ \(h.maxItemMB) MB", value: $h.maxItemMB, in: 1...100)
            Text("รูปหรือข้อความที่ใหญ่กว่านี้จะไม่ถูกเก็บ")
                .font(.caption2).foregroundStyle(.secondary)

            Divider()
            Text("เก็บในเครื่องนี้เท่านั้น ไม่มีการส่งออกเน็ต:").font(.caption)
            Text("~/Library/Application Support/\(AppFiles.appName)/ClipHistory/")
                .font(.caption2.monospaced()).foregroundStyle(.secondary)
                .textSelection(.enabled)
            Button("เปิดโฟลเดอร์") { h.openFolder() }.buttonStyle(.link).font(.caption)
        }
    }
}

// MARK: - หมวด: ปุ่มลัดและการวาง

struct ClipHotKeySettings: View {
    @ObservedObject var h: ClipHistory

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ปุ่มเปิดหน้าต่างประวัติ").font(.subheadline.weight(.semibold))
            HotKeyRecorder(h: h)
            if let conflict = h.hotKey.conflict {
                Label("ชนกับปุ่มลัดที่รู้จัก: \(conflict)", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let error = h.hotKeyError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
            }
            if h.hotKey != .defaultSpec {
                Button("คืนค่าเริ่มต้น (\(HotKeySpec.defaultSpec.display))") { h.setHotKey(.defaultSpec) }
                    .buttonStyle(.link).font(.caption)
            }

            Divider()
            Text("การวางตรงเคอร์เซอร์").font(.subheadline.weight(.semibold))
            if h.hasAccessibility {
                Label("ได้สิทธิ์ Accessibility แล้ว — เลือกรายการแล้ววางให้อัตโนมัติ", systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(.green)
            } else {
                AccessibilityHint(h: h)
            }

            Divider()
            Text("ในหน้าต่างประวัติ").font(.subheadline.weight(.semibold))
            VStack(alignment: .leading, spacing: 2) {
                shortcut("พิมพ์", "ค้นหา")
                shortcut("↑ ↓", "เลือกรายการ")
                shortcut("↩", "วาง")
                shortcut("⇧↩", "วางเป็นข้อความธรรมดา")
                shortcut("⌘1–⌘9", "วางรายการที่ 1–9 ทันที")
                shortcut("⌘P", "ปักหมุด / เลิกปักหมุด")
                shortcut("⌘⌫", "ลบรายการ")
                shortcut("Esc", "ปิด")
            }
        }
        .onAppear { h.refreshPermissions() }
    }

    private func shortcut(_ key: String, _ text: String) -> some View {
        HStack {
            Text(key).font(.caption.monospaced()).frame(width: 60, alignment: .leading)
            Text(text).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// กดปุ่ม "เปลี่ยน" แล้วกดปุ่มลัดใหม่ — Esc ยกเลิก
struct HotKeyRecorder: View {
    @ObservedObject var h: ClipHistory
    @State private var recording = false
    @State private var monitor: Any?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(recording ? "กดปุ่มลัดใหม่…" : h.hotKey.display)
                    .font(.body.monospaced())
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6)
                        .stroke(recording ? Color.accentColor : Color.secondary.opacity(0.4)))
                Button(recording ? "ยกเลิก" : "เปลี่ยน") { recording ? stop() : start() }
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
        h.suspendHotKey(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let spec = HotKeySpec(event: event)
            MainActor.assumeIsolated {
                if spec.keyCode == 53 { stop(); return }   // Esc
                guard spec.hasRequiredModifier else {
                    message = "ต้องมี ⌃ ⌥ หรือ ⌘ อย่างน้อยหนึ่งปุ่ม"
                    return
                }
                h.setHotKey(spec)
                stop()
            }
            return nil   // กลืนทุกปุ่มระหว่างบันทึก
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording { h.suspendHotKey(false) }
        recording = false
    }
}

/// เทา = ปิด, เขียว = บันทึกอยู่, เหลือง = หยุดชั่วคราว,
/// ส้ม ⚠︎ = บันทึกได้แต่ยังไม่มีสิทธิ์ Accessibility (วางอัตโนมัติไม่ได้), แดง ⚠︎ = ปุ่มลัดใช้ไม่ได้
struct ClipBadge: View {
    @ObservedObject var h: ClipHistory

    var body: some View {
        switch h.health {
        case .off: Circle().fill(Color.secondary.opacity(0.3)).frame(width: 8, height: 8)
        case .running: Circle().fill(Color.green).frame(width: 8, height: 8)
        case .paused: Circle().fill(Color.yellow).frame(width: 8, height: 8)
        case .limited:
            Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
        case .problem:
            Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
        }
    }
}
