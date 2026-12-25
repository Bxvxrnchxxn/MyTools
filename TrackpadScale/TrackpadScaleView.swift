import SwiftUI

/// หน้าหลักของ TrackpadScale — เครื่องชั่ง (เปิดหน้านี้ = เริ่มอ่านแทร็กแพด, ปิดเมนู/กดกลับ = หยุด)
struct TrackpadScaleView: View {
    @ObservedObject var scale: TrackpadScale
    @ObservedObject var sensor: TrackpadSensor
    @Environment(\.openSettingsPage) private var openSettingsPage

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            BetaNotice(
                title: "ใช้ชั่งคร่าว ๆ เท่านั้น",
                message: "ค่าที่ได้ใกล้เคียง แต่ไม่แม่นเท่าเครื่องชั่งจริง อย่าใช้กับงานที่ต้องแม่นยำ เช่น ชั่งยา "
                    + "หรือชั่งของซื้อขาย และอย่าวางของหนักเกิน \(Int(scale.maxGrams)) g",
                icon: "exclamationmark.triangle.fill")

            HStack(spacing: 6) {
                TrackpadScaleBadge(scale: scale, sensor: sensor)
                Text(scale.statusText).font(.caption).foregroundStyle(.secondary)
            }

            if sensor.health != .unavailable && sensor.health != .limited {
                display
                steps
                controls
                warnings
            }
        }
        .onAppear { scale.activate("main") }
        .onDisappear { scale.deactivate("main") }
    }

    // MARK: - ตัวเลข

    private var display: some View {
        VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(scale.format(scale.displayGrams))
                    .font(.system(size: 56, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(scale.isOverloaded ? .red : (scale.displayGrams == nil ? .secondary : .primary))
                    .contentTransition(.numericText())
                Text(scale.unit.rawValue).font(.title2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)

            HStack(spacing: 8) {
                if scale.phase == .ready {
                    tag(scale.stable ? "นิ่งแล้ว" : "กำลังวัด…",
                        icon: scale.stable ? "checkmark.circle.fill" : "waveform",
                        color: scale.stable ? .green : .orange)
                }
                if scale.held != nil {
                    tag("HOLD", icon: "pause.circle.fill", color: .orange)
                }
                if scale.locked {
                    tag("ล็อคเมาส์", icon: "lock.fill", color: .blue)
                }
            }
            .frame(minHeight: 18)
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(scale.isOverloaded ? Color.red.opacity(0.6) : Color.clear, lineWidth: 2))
    }

    private func tag(_ text: String, icon: String, color: Color) -> some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
    }

    // MARK: - ขั้นตอน

    /// 1 แตะนิ้ว → 2 ตั้งศูนย์ → 3 วางของ (ไฮไลต์ขั้นปัจจุบัน)
    private var steps: some View {
        let current: Int
        switch scale.phase {
        case .off, .noFinger: current = 1
        case .settling: current = 2
        case .ready: current = 3
        }
        return VStack(alignment: .leading, spacing: 6) {
            step(1, current: current, "แตะนิ้วเบา ๆ ค้างไว้ที่มุมแทร็กแพด",
                 detail: "แทร็กแพดอ่านแรงกดได้เฉพาะตอนเจอนิ้ว")
            step(2, current: current, "วางนิ้วนิ่ง ๆ รอตั้งศูนย์")
            step(3, current: current, "วางของบนแทร็กแพดได้เลย",
                 detail: "ยกของออกก่อนแล้วค่อยยกนิ้ว")
        }
    }

    private func step(_ n: Int, current: Int, _ title: String, detail: String? = nil) -> some View {
        let done = n < current
        let active = n == current
        return HStack(alignment: .top, spacing: 8) {
            ZStack {
                Circle().fill(done ? Color.green : (active ? Color.accentColor : Color.secondary.opacity(0.25)))
                if done {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                } else {
                    Text("\(n)").font(.system(size: 10, weight: .bold)).foregroundStyle(active ? .white : .secondary)
                }
            }
            .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.caption.weight(active ? .semibold : .regular))
                    .foregroundStyle(active ? .primary : .secondary)
                if active, let detail {
                    Text(detail).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - ปุ่ม

    private var controls: some View {
        HStack {
            Button { scale.tareNow() } label: { Label("ตั้งศูนย์", systemImage: "arrow.counterclockwise") }
                .keyboardShortcut("t", modifiers: [])
                .disabled(scale.phase != .ready)
                .help("Tare: ตั้งค่าปัจจุบันเป็นศูนย์ (กด T)")
            Button { scale.toggleHold() } label: {
                Label(scale.held == nil ? "ค้างค่า" : "ปล่อย", systemImage: scale.held == nil ? "pause" : "play")
            }
                .keyboardShortcut("h", modifiers: [])
                .disabled(scale.grams == nil && scale.held == nil)
                .help("Hold: ค้างตัวเลขไว้ ยกของออกได้ (กด H)")
            Button { scale.copyValue() } label: { Label("ก็อป", systemImage: "doc.on.doc") }
                .keyboardShortcut("c", modifiers: .command)
                .disabled(scale.displayGrams == nil)
                .help("ก็อปตัวเลข (⌘C)")
            Spacer()
            Picker("", selection: $scale.unit) {
                ForEach(TrackpadScale.Unit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 80)
        }
        .controlSize(.small)
    }

    // MARK: - คำเตือน

    @ViewBuilder private var warnings: some View {
        if scale.isOverloaded {
            Label("เกิน \(Int(scale.maxGrams)) g — ยกของออกเพื่อไม่ให้แทร็กแพดเสียหาย", systemImage: "exclamationmark.octagon.fill")
                .font(.caption.weight(.semibold)).foregroundStyle(.red)
        }
        if let event = scale.lastEvent {
            Text(event).font(.caption2).foregroundStyle(.secondary)
        }
        if scale.blockClicks && !scale.hasAccessibility {
            VStack(alignment: .leading, spacing: 4) {
                Label("ไม่ได้สิทธิ์ Accessibility — บล็อกคลิกไม่ได้ ชี้เมาส์ไว้บนหน้านี้ก่อนวางของ",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
                HStack {
                    Button("ขอสิทธิ์") { Accessibility.request() }
                    Button("เปิด System Settings") { Accessibility.openSettings() }
                    Button("เช็กอีกครั้ง") { scale.refreshPermissions() }
                }
                .controlSize(.small)
            }
        }
        if !scale.isCalibrated {
            HStack(spacing: 8) {
                Image(systemName: "dial.medium").foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 1) {
                    Text("ยังไม่ได้ calibrate").font(.caption.weight(.semibold))
                    Text("ชั่งของที่รู้น้ำหนัก (เช่น เหรียญ) เพื่อให้ใกล้เคียงขึ้น").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Calibrate") { openSettingsPage("calibration") }.controlSize(.small)
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.blue.opacity(0.08)))
        }
    }
}

// MARK: - หมวด: การชั่ง

struct TrackpadScaleSettings: View {
    @ObservedObject var scale: TrackpadScale

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("หน่วย", selection: $scale.unit) {
                Text("กรัม (g)").tag(TrackpadScale.Unit.grams)
                Text("ออนซ์ (oz)").tag(TrackpadScale.Unit.ounces)
            }
            .pickerStyle(.segmented)

            Stepper("เตือนเมื่อเกิน \(Int(scale.maxGrams)) g", value: $scale.maxGrams, in: 100...3000, step: 100)
            Text("แทร็กแพดไม่ได้ออกแบบมารับน้ำหนักมาก — ห้ามวางของเหลวหรือของเปียกโดยไม่มีภาชนะ")
                .font(.caption2).foregroundStyle(.secondary)

            Divider()
            Toggle("บล็อกคลิกและเคอร์เซอร์ขณะชั่ง", isOn: $scale.blockClicks)
            Text("ล็อคเมื่อวางนิ้วนิ่งจนตั้งศูนย์แล้ว · ปลดเมื่อขยับนิ้ว ยกนิ้ว กด Esc ปิดเมนู หรือครบ 5 นาที · ต้องใช้สิทธิ์ Accessibility")
                .font(.caption2).foregroundStyle(.secondary)
            if scale.blockClicks {
                if scale.hasAccessibility {
                    Label("ได้สิทธิ์ Accessibility แล้ว", systemImage: "checkmark.circle.fill")
                        .font(.caption).foregroundStyle(.green)
                } else {
                    HStack {
                        Button("ขอสิทธิ์") { Accessibility.request() }
                        Button("เปิด System Settings") { Accessibility.openSettings() }
                        Button("เช็กอีกครั้ง") { scale.refreshPermissions() }
                    }
                    .controlSize(.small)
                }
            }
        }
        .onAppear { scale.refreshPermissions() }
    }
}

// MARK: - หมวด: Calibration

struct TrackpadCalibrationSettings: View {
    @ObservedObject var scale: TrackpadScale
    @State private var actual = ""
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("1. แตะนิ้วค้างไว้ รอจน \"เจอนิ้ว\" และค่าเป็น 0\n2. วางของที่รู้น้ำหนักแน่นอน (แนะนำ 50–500 กรัม)\n3. รอ \"นิ่งแล้ว\" แล้วใส่น้ำหนักจริง → กดคำนวณ")
                .font(.caption)

            HStack {
                Circle().fill(scale.phase == .ready ? Color.green : Color.orange).frame(width: 8, height: 8)
                Text(scale.rawNet.map { String(format: "ค่าดิบสุทธิ %.1f", $0) } ?? "ยังอ่านค่าไม่ได้")
                    .font(.body.monospacedDigit())
                if scale.phase == .ready {
                    Text(scale.stable ? "นิ่งแล้ว" : "กำลังวัด…").font(.caption).foregroundStyle(.secondary)
                }
            }

            HStack {
                TextField("น้ำหนักจริง", text: $actual).frame(width: 100)
                Text("กรัม")
                Button("คำนวณ") {
                    guard let grams = Double(actual.replacingOccurrences(of: ",", with: ".")) else {
                        message = "ใส่ตัวเลข"
                        return
                    }
                    message = scale.calibrate(actualGrams: grams) ?? "บันทึกแล้ว"
                }
                .disabled(actual.isEmpty)
            }
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }

            Divider()
            Text(scale.isCalibrated ? String(format: "ตัวคูณปัจจุบัน %.3f", scale.calibration) : "ยังไม่ได้ calibrate (ตัวคูณ 1.000)")
                .font(.caption)
            if scale.isCalibrated {
                Button("รีเซ็ต calibration") { scale.resetCalibration(); message = nil }
                    .buttonStyle(.link).font(.caption)
            }
        }
        .onAppear { scale.activate("calibration") }
        .onDisappear { scale.deactivate("calibration") }
    }
}

// MARK: - หมวด: ค่าดิบ (ตรวจสอบเซนเซอร์)

struct TrackpadRawView: View {
    @ObservedObject var sensor: TrackpadSensor
    static let client = "trackpadscale.raw"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(sensor.statusText).font(.caption).foregroundStyle(.secondary)
            ForEach(sensor.devices) { device in
                Text("\(device.title) · Force Touch \(forceText(device.supportsForce)) · family \(device.familyID)")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if sensor.touches.isEmpty {
                Text("ไม่เจอนิ้ว").font(.caption).foregroundStyle(.orange)
            }
            ForEach(sensor.touches) { t in
                VStack(alignment: .leading, spacing: 1) {
                    HStack {
                        Circle().fill(t.isTouching ? Color.green : Color.secondary.opacity(0.4)).frame(width: 6, height: 6)
                        Text("นิ้ว #\(t.identifier) · \(t.phase?.title ?? "สถานะ \(t.phaseRaw)")").font(.caption.weight(.medium))
                        Spacer()
                        Text(String(format: "%.1f", t.pressure)).font(.caption.monospacedDigit())
                    }
                    Text(String(format: "x %.2f  y %.2f  ·  พื้นที่ %.2f  ·  density %.2f", t.x, t.y, t.capacitance, t.density))
                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .onAppear { sensor.acquire(Self.client) }
        .onDisappear { sensor.release(Self.client) }
    }

    private func forceText(_ value: Bool?) -> String {
        switch value { case true?: "✓"; case false?: "✗"; case nil: "ไม่ทราบ" }
    }
}

/// เทา = พร้อม, เขียว = กำลังชั่ง, ส้ม ⚠︎ = ไม่มี Force Touch หรือไม่มีสิทธิ์ Accessibility (บล็อกคลิกไม่ได้),
/// แดง ⚠︎ = อ่านแทร็กแพดไม่ได้
struct TrackpadScaleBadge: View {
    @ObservedObject var scale: TrackpadScale
    @ObservedObject var sensor: TrackpadSensor

    var body: some View {
        switch scale.health {
        case .idle: Circle().fill(Color.secondary.opacity(0.3)).frame(width: 8, height: 8)
        case .running: Circle().fill(Color.green).frame(width: 8, height: 8)
        case .limited:
            Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
        case .unavailable:
            Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
        }
    }
}
