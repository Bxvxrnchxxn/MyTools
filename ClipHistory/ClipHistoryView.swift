import SwiftUI

/// หน้าหลักของ ClipHistory — เปิด/ปิด, หยุดชั่วคราว, เปิดหน้าต่างประวัติ, ล้าง (ค่าละเอียดอยู่ในหมวดตั้งค่า ⚙️)
struct ClipHistoryView: View {
    @ObservedObject var h: ClipHistory
    @Environment(\.openSettingsPage) private var openSettingsPage
    @State private var confirmClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ToolPowerCard(icon: "doc.on.clipboard",
                          title: powerTitle,
                          status: h.statusText,
                          statusColor: statusColor,
                          isOn: $h.enabled)

            if h.enabled {
                // ปุ่มหลัก: เปิดหน้าต่างประวัติ
                Button {
                    h.panel.show()
                } label: {
                    HStack {
                        Label("เปิดประวัติคลิปบอร์ด", systemImage: "list.bullet.rectangle")
                        Spacer()
                        Text(h.hotKey.display)
                            .font(.caption.monospaced())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.2)))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    h.paused.toggle()
                } label: {
                    Label(h.paused ? "บันทึกต่อ" : "หยุดบันทึกชั่วคราว",
                          systemImage: h.paused ? "play.fill" : "pause.fill")
                }
                .help("หยุดเก็บสิ่งที่ก็อปชั่วคราว เช่น ตอนก็อปรหัสผ่าน (เปิดแอปใหม่จะกลับมาบันทึกเอง)")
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

            Divider()

            // ข้อมูลที่เก็บไว้
            HStack(spacing: 12) {
                Label("\(h.items.count) รายการ", systemImage: "tray.full")
                if pinnedCount > 0 {
                    Label("ปักหมุด \(pinnedCount)", systemImage: "pin.fill")
                }
                Spacer()
                Label("เก็บในเครื่องเท่านั้น", systemImage: "lock.fill")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if let event = h.lastEvent {
                Text(event).font(.caption2).foregroundStyle(.secondary)
            }

            if confirmClear {
                HStack {
                    Text("ล้างทั้งหมด รวมที่ปักหมุด?").font(.caption)
                    Spacer()
                    Button("ล้างเลย", role: .destructive) { h.clearAll(); confirmClear = false }
                    Button("ยกเลิก") { confirmClear = false }
                }
                .controlSize(.small)
            } else {
                Button(role: .destructive) {
                    confirmClear = true
                } label: {
                    Label("ล้างประวัติทั้งหมด", systemImage: "trash")
                }
                .buttonStyle(.link)
                .foregroundStyle(.red)
                .disabled(h.items.isEmpty)
            }
        }
        .onAppear { h.refreshPermissions() }
    }

    private var pinnedCount: Int { h.items.filter(\.pinned).count }

    private var powerTitle: String {
        switch h.health {
        case .off: "ปิดอยู่"
        case .paused: "หยุดบันทึกชั่วคราว"
        case .running, .limited: "กำลังบันทึก"
        case .problem: "มีปัญหา"
        }
    }

    private var statusColor: Color {
        switch h.health {
        case .off: .secondary.opacity(0.4)
        case .running: .green
        case .paused: .yellow
        case .limited: .orange
        case .problem: .red
        }
    }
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

    var body: some View {
        HotKeyField(spec: h.hotKey, onSuspend: { h.suspendHotKey($0) }, onSet: { h.setHotKey($0) })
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
