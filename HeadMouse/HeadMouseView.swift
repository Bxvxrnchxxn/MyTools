import SwiftUI

/// หน้าหลักของ HeadMouse — เริ่ม/หยุด และเลือกโหมด (ค่าละเอียดอยู่ในหมวดตั้งค่า ⚙️)
struct HeadMouseView: View {
    @EnvironmentObject var t: HeadTracker

    /// สวิตช์เปิด/ปิด — ถ้าเริ่มไม่สำเร็จ (เช่น ยังไม่ได้สิทธิ์) isRunning ยังเป็น false สวิตช์จะเด้งกลับเอง
    private var running: Binding<Bool> {
        Binding(get: { t.isRunning }, set: { $0 ? t.start() : t.stop() })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            BetaNotice()

            // เปิด/ปิด + สถานะ
            HStack(spacing: 10) {
                Image(systemName: "airpodspro")
                    .font(.title2)
                    .foregroundStyle(t.isRunning ? Color.accentColor : .secondary)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.isRunning ? "กำลังคุมเมาส์" : "ปิดอยู่").font(.body.weight(.medium))
                    HStack(spacing: 5) {
                        Circle()
                            .fill(t.isRunning ? Color.green : Color.secondary.opacity(0.4))
                            .frame(width: 6, height: 6)
                        Text(t.status).lineLimit(2)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: running)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))

            // รูปแบบการควบคุม
            VStack(alignment: .leading, spacing: 6) {
                Text("รูปแบบการควบคุม").font(.subheadline.weight(.semibold))
                Picker("", selection: $t.mode) {
                    ForEach(ControlMode.allCases, id: \.self) { mode in
                        Label(Self.title(mode), systemImage: Self.icon(mode)).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(Self.explain(t.mode))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if t.mode == .head {
                HStack {
                    Button {
                        t.recenter()
                    } label: {
                        Label("ตั้งกลางจอ", systemImage: "scope")
                    }
                    .disabled(!t.isRunning)
                    Text(t.isRunning ? "มองตรงไปที่กลางจอแล้วกด" : "เปิดสวิตช์ก่อน")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if t.mode == .head && t.eyeTrackingEnabled {
                HStack {
                    Button {
                        t.calibrateGaze()
                    } label: {
                        Label("คาลิเบรตสายตา", systemImage: "eye")
                    }
                    .disabled(!t.isRunning || t.isCalibrating)
                    Text(t.isRunning ? t.gazeStatus : "เปิดสวิตช์ก่อน แล้วจึงคาลิเบรต")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private static func title(_ mode: ControlMode) -> String {
        switch mode {
        case .joystick: "จอยสติ๊ก"
        case .head: "ตามหัว"
        }
    }

    private static func icon(_ mode: ControlMode) -> String {
        switch mode {
        case .joystick: "arrow.up.and.down.and.arrow.left.and.right"
        case .head: "person.crop.circle"
        }
    }

    private static func explain(_ mode: ControlMode) -> String {
        switch mode {
        case .joystick: "เอียงหัวค้างไว้ เคอร์เซอร์จะเลื่อนไปทางนั้นเรื่อย ๆ หันกลับตรงเพื่อหยุด"
        case .head: "หันหน้าไปตรงไหน เคอร์เซอร์จะไปอยู่ตรงนั้นบนจอ"
        }
    }
}

/// แถบเตือนว่าเป็นฟีเจอร์ทดลอง
private struct BetaNotice: View {
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "flask.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("ฟีเจอร์ทดลอง (Beta) · ยังไม่เสถียร").font(.caption.weight(.semibold))
                Text("เคอร์เซอร์อาจกระตุก ค้าง หรือขยับเองได้ ถ้าคุมไม่ได้ให้ใช้แทร็กแพดกดปิดสวิตช์ด้านล่าง")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.35)))
    }
}

// MARK: - หมวดตั้งค่า

/// ความไว ความนุ่มนวล แกน และการใช้ trackpad ร่วม
struct HeadMouseControlSettings: View {
    @EnvironmentObject var t: HeadTracker

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if t.mode == .joystick {
                Toggle("ใช้เฉพาะหูฟังขวา (หยุดเมื่อระบบส่งข้างซ้าย)", isOn: $t.rightBudOnly)
            }
            VStack(alignment: .leading) {
                Text(t.mode == .joystick
                     ? "ขยับ \(Int(t.range))° = ครึ่งจอ  (น้อย = ไวขึ้น)"
                     : "ช่วงหันหัว: \(Int(t.range))°  (น้อย = ไวขึ้น)")
                Slider(value: $t.range, in: 8...45)
            }
            VStack(alignment: .leading) {
                Text("ความนุ่มนวล: \(t.smoothing, specifier: "%.2f")")
                Slider(value: $t.smoothing, in: 0...0.95)
            }

            HStack {
                Toggle("กลับแกน X", isOn: $t.invertX)
                Toggle("กลับแกน Y", isOn: $t.invertY)
            }

            Divider()

            Toggle("ใช้ trackpad ร่วมได้ (หัวหยุดคุมชั่วคราว)", isOn: $t.yieldToTrackpad)
            if t.yieldToTrackpad {
                Text("กลับมาคุมด้วยหัวหลังปล่อย \(t.yieldDelay, specifier: "%.1f") วินาที")
                Slider(value: $t.yieldDelay, in: 0.2...2)
            }
        }
    }
}

/// กดหูฟังเพื่อคลิก ปัดเพื่อเลื่อน และคลิกเมื่อจ้องค้าง
struct HeadMouseClickSettings: View {
    @EnvironmentObject var t: HeadTracker

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("กดหูฟังเพื่อคลิก (1 ครั้ง = ซ้าย, 2 ครั้ง = ขวา)", isOn: $t.pressClickEnabled)
            if t.pressClickEnabled {
                Text(t.lastPress).font(.caption).foregroundStyle(.secondary)
            }

            Divider()

            Toggle("ปัดหูฟังเพื่อเลื่อนหน้าจอ (ล็อกระดับเสียงไว้)", isOn: $t.swipeScrollEnabled)
            if t.swipeScrollEnabled {
                Text("เลื่อนครั้งละ \(Int(t.scrollAmount)) บรรทัด")
                Slider(value: $t.scrollAmount, in: 1...15)
            }

            Divider()

            Toggle("คลิกเมื่อจ้องค้าง (Dwell click)", isOn: $t.dwellEnabled)
            if t.dwellEnabled {
                Text("จ้องค้าง \(t.dwellTime, specifier: "%.1f") วินาที")
                Slider(value: $t.dwellTime, in: 0.5...3)
            }
        }
    }
}

/// ใช้กล้องจับสายตา + คลิกด้วยการกะพริบ (ใช้ได้เฉพาะโหมดหัว)
struct HeadMouseEyeSettings: View {
    @EnvironmentObject var t: HeadTracker

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if t.mode != .head {
                Text("Eye tracking ใช้ได้เฉพาะโหมด \"\(ControlMode.head.rawValue)\" — เปลี่ยนโหมดได้ที่หน้าหลักของ HeadMouse")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Toggle("ใช้ Eye tracking ด้วย (เปิดกล้อง)", isOn: $t.eyeTrackingEnabled)
                if t.eyeTrackingEnabled {
                    Button("คาลิเบรตสายตา") { t.calibrateGaze() }
                        .disabled(!t.isRunning || t.isCalibrating)
                    Text(t.isRunning ? t.gazeStatus : "กดเริ่มก่อน แล้วจึงคาลิเบรต")
                        .font(.caption).foregroundStyle(.secondary)

                    Divider()

                    Toggle("กะพริบ 2 ครั้ง = คลิกซ้าย, หลับตาค้าง 2 วิ = คลิกขวา", isOn: $t.blinkClickEnabled)
                    if t.blinkClickEnabled && t.isRunning {
                        Text(t.blinkReading.isEmpty ? "กล้องยังอ่านค่าตาไม่ได้" : t.blinkReading)
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
