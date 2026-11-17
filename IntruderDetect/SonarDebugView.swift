import SwiftUI

/// หมวด: Sonar (ดีบัก) — ทดสอบ Sonar แยกเดี่ยว ยังไม่เชื่อมกับกล้องหรือการล็อคจอ
struct SonarDebugSettings: View {
    @ObservedObject var s: SonarEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ทดสอบว่าลำโพงและไมค์ในตัวใช้ทำ Sonar ได้ไหม (ยังไม่ล็อคจอ ไม่เปิดกล้อง ไม่บันทึกเสียง)")
                .font(.caption2).foregroundStyle(.secondary)

            HStack {
                Button(s.running ? "หยุด Sonar" : "เริ่ม Sonar") { s.running ? s.stop() : s.start() }
                    .buttonStyle(.borderedProminent)
                    .tint(s.running ? .red : .accentColor)
                if s.running {
                    Label("ไมค์ทำงานอยู่ (จุดสีส้มบนแถบเมนู)", systemImage: "mic.fill")
                        .font(.caption2).foregroundStyle(.orange)
                }
            }
            if let error = s.error {
                VStack(alignment: .leading, spacing: 4) {
                    Label(error, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
                    if s.micAuth == .denied || s.micAuth == .restricted {
                        Button("เปิด System Settings") { SonarEngine.openMicrophoneSettings() }.controlSize(.small)
                    }
                }
            }
            if s.speakerMuted == true && !s.manageSpeaker {
                Label("ลำโพงในตัวถูกปิดเสียงอยู่ และปิดตัวเลือกจัดการเสียงไว้ (หน้า Sonar)", systemImage: "speaker.slash.fill")
                    .font(.caption).foregroundStyle(.orange)
            }

            deviceInfo

            if s.running {
                Divider()
                signalQuality
                SpectrumView(frame: s.frame)
                    .frame(height: 90)
                meters
                stateRow
                eventLog
            }

            Divider()
            controls
        }
        .onAppear { s.refreshDevices() }
        .onDisappear { s.stop() }   // ปิดหน้า/ปิดเมนู = หยุดเสียง ไม่ปล่อยลำโพงค้าง
    }

    private var deviceInfo: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("ลำโพง: \(s.outputName ?? "ไม่พบ")" + (s.speakerVolume.map { String(format: " · ระดับเสียง %.0f%%", $0 * 100) } ?? ""))
            Text("ไมค์: \(s.inputName ?? "ไม่พบ")" + (s.sampleRate > 0 ? " · \(Int(s.sampleRate)) Hz" : ""))
            if s.running, s.actualFrequency > 0 {
                Text(String(format: "ส่งจริงที่ %.1f Hz (ปัดให้ตรงช่อง FFT)", s.actualFrequency))
            }
            if let cpu = s.cpuPercent, s.running {
                Text(String(format: "CPU ทั้งแอป: %.1f%% ของหนึ่ง core", cpu))
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
    }

    /// ไมค์ได้ยินเสียง Sonar ชัดแค่ไหน (เทียบกับพื้นเสียงรบกวน)
    private var signalQuality: some View {
        let snr = s.frame.map { $0.carrierDB - $0.floorDB } ?? 0
        let (text, color): (String, Color) = snr >= 30 ? ("ชัดมาก", .green) : snr >= 15 ? ("พอใช้", .yellow) : ("แทบไม่ได้ยิน", .red)
        return VStack(alignment: .leading, spacing: 2) {
            Label("ไมค์รับเสียง Sonar: \(text)", systemImage: "waveform").foregroundStyle(color)
            Text(String(format: "สัญญาณ %.0f dB · พื้นเสียง %.0f dB · ห่างกัน %.0f dB",
                        s.frame?.carrierDB ?? 0, s.frame?.floorDB ?? 0, snr))
                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            if snr < 15 {
                Text("ลองเพิ่มความดัง หรือเปลี่ยนความถี่ด้านล่าง ถ้าไม่ขึ้นเลย ลำโพงหรือไมค์เครื่องนี้อาจไม่ผ่านความถี่สูงขนาดนี้")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .font(.caption)
    }

    private var meters: some View {
        VStack(alignment: .leading, spacing: 4) {
            Meter(title: "เข้าใกล้ (ความถี่สูงกว่า)", value: s.upRise, peak: s.upPeak, threshold: Float(s.thresholdDB), color: .green)
            Meter(title: "ออกห่าง (ความถี่ต่ำกว่า)", value: s.downRise, peak: s.downPeak, threshold: Float(s.thresholdDB), color: .blue)
            if s.noiseRejected {
                Text("ตัดทิ้ง: เสียงรบกวนแบบกว้าง (เช่น เพลง)").font(.caption2).foregroundStyle(.orange)
            }
        }
    }

    private var stateRow: some View {
        HStack {
            Text("สถานะ:").font(.caption)
            Text(s.state.title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8).padding(.vertical, 2)
                .background(Capsule().fill(s.state == .still ? Color.secondary.opacity(0.2) : Color.orange.opacity(0.3)))
        }
    }

    private var eventLog: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("เหตุการณ์ล่าสุด").font(.caption.weight(.semibold))
                Spacer()
                Button("ล้าง") { s.clearLog() }.buttonStyle(.link).font(.caption2)
            }
            ForEach(s.log.prefix(8)) { entry in
                Text("\(entry.time.formatted(date: .omitted, time: .standard))  \(entry.event.title)")
                    .font(.caption2.monospacedDigit())
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Stepper("ความถี่ \(Int(s.frequency)) Hz", value: $s.frequency, in: 17_000...21_000, step: 250)
            VStack(alignment: .leading) {
                Text(String(format: "ความดังจริง %.0f dB (สัญญาณ %.0f%% × ระดับเสียงลำโพง)", s.toneDB, s.signalAmplitude * 100))
                Slider(value: $s.toneDB, in: -60 ... -16, step: 1)
            }
            VStack(alignment: .leading) {
                Text(String(format: "ความไว: เกินพื้นหลัง %.1f dB", s.thresholdDB))
                Slider(value: $s.thresholdDB, in: 2...20, step: 0.5)
            }
            Stepper("ต้องเกินติดกัน \(s.framesRequired) เฟรม", value: $s.framesRequired, in: 1...10)
            Text("ปรับตรงนี้เพื่อทดลองเท่านั้น ค่าที่ใช้จริงมาจากการสอบเทียบในหน้า Sonar")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .font(.caption)
    }
}

/// มาตรวัด: dB ที่เกินพื้นหลัง + เส้นเกณฑ์
private struct Meter: View {
    let title: String
    let value: Float
    let peak: Float
    let threshold: Float
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: "%+.1f dB · สูงสุดใน 5 วิ %+.1f", value, peak)).monospacedDigit()
            }
            .font(.caption2)
            GeometryReader { geo in
                let maxDB: Float = 30
                let fraction = CGFloat(min(max(value, 0), maxDB) / maxDB)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule().fill(value > threshold ? color : color.opacity(0.4))
                        .frame(width: geo.size.width * fraction)
                    Rectangle().fill(Color.red)
                        .frame(width: 1.5)
                        .offset(x: geo.size.width * CGFloat(threshold / maxDB))
                }
            }
            .frame(height: 6)
        }
    }
}

/// กราฟสเปกตรัมรอบความถี่ Sonar: แถบเทาเข้ม = ช่องกลางที่ตัดทิ้ง, แถบจาง = ช่วงที่ใช้ตรวจ ±200 Hz
private struct SpectrumView: View {
    let frame: SonarFrame?

    var body: some View {
        Canvas { context, size in
            guard let frame, !frame.spectrum.isEmpty else { return }
            let count = frame.spectrum.count
            let barWidth = size.width / CGFloat(count)
            let minDB: Float = -130, maxDB: Float = -10
            let band = Int((SonarDSP.bandHz / frame.binHz).rounded())

            func x(_ index: Int) -> CGFloat { CGFloat(index) * barWidth }
            // ช่วงที่ใช้ตรวจ
            context.fill(Path(CGRect(x: x(frame.centerIndex - band), y: 0, width: barWidth * CGFloat(band * 2 + 1), height: size.height)),
                         with: .color(.accentColor.opacity(0.08)))
            // ช่องกลางที่ตัดทิ้ง
            let skip = SonarDSP.centerSkip
            context.fill(Path(CGRect(x: x(frame.centerIndex - skip), y: 0, width: barWidth * CGFloat(skip * 2 + 1), height: size.height)),
                         with: .color(.secondary.opacity(0.15)))

            for (i, db) in frame.spectrum.enumerated() {
                let fraction = CGFloat((min(max(db, minDB), maxDB) - minDB) / (maxDB - minDB))
                let h = fraction * size.height
                let color: Color = i == frame.centerIndex ? .orange : (i > frame.centerIndex ? .green : .blue)
                context.fill(Path(CGRect(x: x(i) + 0.5, y: size.height - h, width: max(1, barWidth - 1), height: h)),
                             with: .color(color.opacity(0.8)))
            }
        }
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
        .overlay(alignment: .bottom) {
            HStack {
                Text("−350 Hz"); Spacer(); Text("ความถี่ Sonar"); Spacer(); Text("+350 Hz")
            }
            .font(.system(size: 9)).foregroundStyle(.secondary).padding(.horizontal, 4)
        }
    }
}
