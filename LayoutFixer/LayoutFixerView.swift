import SwiftUI

/// หน้าหลักของ LayoutFixer: ช่องทดลองแปลงข้อความ (ใช้ได้แม้ไม่มีสิทธิ์ Accessibility)
struct LayoutFixerView: View {
    @ObservedObject var f: LayoutFixer
    @State private var input = ""
    @State private var forced: ConversionDirection?
    @State private var copied = false

    @Environment(\.openSettingsPage) private var openSettingsPage

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                LayoutFixerBadge(f: f)
                Text(f.statusText).font(.caption).foregroundStyle(.secondary)
            }
            if !f.hasAccessibility {
                LayoutFixerAccessibilityHint(f: f)
            }
            if !f.hotKeyErrors.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(LayoutFixer.Shortcut.allCases.filter { f.hotKeyErrors[$0] != nil }) { s in
                        Label("\(s.title): \(f.hotKeyErrors[s]!)", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.red)
                    }
                    Button("เปลี่ยนปุ่มลัด") { openSettingsPage("hotkey") }.controlSize(.small)
                }
            }
            Label("ทำงานเฉพาะตอนกดปุ่มลัด ไม่ได้ดักจับการพิมพ์ตลอดเวลา", systemImage: "hand.raised")
                .font(.caption).foregroundStyle(.secondary)
            if let event = f.lastEvent {
                Text(event).font(.caption2).foregroundStyle(.secondary)
            }

            Divider()
            Text("ช่องทดลอง").font(.subheadline.weight(.semibold))
            TextEditor(text: $input)
                .font(.body)
                .frame(height: 64)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                .overlay(alignment: .topLeading) {
                    if input.isEmpty {
                        Text("พิมพ์หรือวางข้อความ เช่น l;ylfu หรือ ้ำสสน")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .allowsHitTesting(false)
                    }
                }

            Picker("ทิศทาง", selection: $forced) {
                Text("อัตโนมัติ").tag(ConversionDirection?.none)
                Text("→ ไทย").tag(ConversionDirection?.some(.toThai))
                Text("→ อังกฤษ").tag(ConversionDirection?.some(.toEnglish))
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if let result = f.convert(input, direction: forced) {
                HStack {
                    Text(result.mixed ? "แปลงสลับภาษา (ไทย ↔ อังกฤษ ตามแต่ละคำ)" : "แปลง\(result.direction.title)")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(copied ? "ก็อปแล้ว ✓" : "ก็อปผลลัพธ์") { copy(result.text) }
                        .controlSize(.small)
                }
                Text(result.text)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.1)))
            } else if !input.isEmpty {
                Text("ไม่มีตัวอักษรที่แปลงได้").font(.caption).foregroundStyle(.secondary)
            }

            if f.usingFallback {
                Label(f.layoutNote, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .onChange(of: input) { copied = false }
        .onAppear { f.refreshPermissions() }
    }

    private func copy(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        copied = true
    }
}

// MARK: - หมวด: การแปลง

struct LayoutFixerConversionSettings: View {
    @ObservedObject var f: LayoutFixer

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ผังคีย์บอร์ดไทย").font(.subheadline.weight(.semibold))
            Picker("ผังไทย", selection: $f.thaiLayout) {
                ForEach(KeyboardLayouts.Thai.allCases) { layout in
                    Text(layout.title + (f.enabledThaiLayouts.contains(layout) ? "  (เปิดใช้อยู่)" : "")).tag(layout)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            Text(f.layoutNote).font(.caption2).foregroundStyle(f.usingFallback ? .orange : .secondary)

            Divider()
            Toggle("ไม่แปลงตัวเลข 0–9 เมื่อแปลงเป็นไทย", isOn: $f.keepDigits)
            Text("คงไว้เฉพาะคำที่เป็นตัวเลขล้วน เช่น 123, 12.5, 10:30, 2026-11-13 ส่วนตัวเลขที่ติดกับตัวอักษรยังแปลง เพราะแถวตัวเลขในผังไทยคือ ๅ / _ ภ ถ ุ ึ ค ต จ ข เช่น 8iy[ → ครับ")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// เตือนว่ายังไม่มีสิทธิ์ Accessibility + ปุ่มพาไปให้สิทธิ์
struct LayoutFixerAccessibilityHint: View {
    @ObservedObject var f: LayoutFixer

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("ต้องให้สิทธิ์ Accessibility เพื่ออ่านและแทนที่ข้อความที่เลือก", systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange)
            HStack {
                Button("ขอสิทธิ์") { Accessibility.request() }
                Button("เปิด System Settings") { Accessibility.openSettings() }
                Button("เช็กอีกครั้ง") { f.refreshPermissions() }
            }
            .controlSize(.small)
        }
    }
}

// MARK: - หมวด: ปุ่มลัด

struct LayoutFixerHotKeySettings: View {
    @ObservedObject var f: LayoutFixer

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(LayoutFixer.Shortcut.allCases) { shortcut in
                VStack(alignment: .leading, spacing: 4) {
                    Text(shortcut.title).font(.subheadline.weight(.semibold))
                    HotKeyField(
                        spec: f.hotKeys[shortcut],
                        onSuspend: { f.suspendHotKeys($0) },
                        onSet: { f.setHotKey($0, for: shortcut) },
                        onClear: { f.clearHotKey(shortcut) })
                    if let spec = f.hotKeys[shortcut], let conflict = spec.conflict {
                        Label("ชนกับปุ่มลัดที่รู้จัก: \(conflict)", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if let error = f.hotKeyErrors[shortcut] {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.red)
                    }
                }
            }
            Text("เลือกข้อความในแอปไหนก็ได้ แล้วกดปุ่มลัด ข้อความจะถูกแทนที่ด้วยผลการแปลง ปุ่มบังคับทิศทางไม่ได้ตั้งไว้ ตั้งเพิ่มได้ถ้าต้องการ")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

// MARK: - หมวด: หลังแปลง

struct LayoutFixerAfterSettings: View {
    @ObservedObject var f: LayoutFixer

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("สลับภาษาคีย์บอร์ดเป็นภาษาปลายทาง", isOn: $f.switchInputSource)
            Text("ใช้ภาษาของคำสุดท้ายที่แปลง เพื่อให้พิมพ์ต่อได้ถูกภาษา (ต้องเปิดผังนั้นไว้ในเมนูภาษาของ macOS)")
                .font(.caption2).foregroundStyle(.secondary)
            Divider()
            Toggle("แสดงป้ายแจ้งผล เช่น \"แปลงเป็นไทยแล้ว\"", isOn: $f.showHUD)
            Text("ข้อความเตือน เช่น \"เลือกข้อความก่อน\" ยังแสดงเสมอ")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

// MARK: - badge

struct LayoutFixerBadge: View {
    @ObservedObject var f: LayoutFixer

    var body: some View {
        switch f.health {
        case .ready: Circle().fill(Color.green).frame(width: 8, height: 8)
        case .limited: Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
        case .problem: Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
        }
    }
}
