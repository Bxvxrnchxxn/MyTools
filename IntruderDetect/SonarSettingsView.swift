import SwiftUI

/// หมวด: Sonar — สอบเทียบ, จัดการเสียงลำโพง, ความไว, ความถี่ (ใช้กับโหมด Sonar + กล้อง)
struct SonarSettings: View {
    @ObservedObject var d: IntruderDetector
    @ObservedObject var s: SonarEngine
    @ObservedObject var c: SonarCalibrator

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SonarBetaNotice()
            calibration

            Divider()
            Toggle("ให้ IntruderDetect จัดการเสียงลำโพงในตัว", isOn: $s.manageSpeaker)
            Text(s.manageSpeaker
                 ? "ถ้าลำโพงในตัวปิดเสียงอยู่ จะเปิดที่ระดับต่ำสุดที่ใช้ได้ระหว่าง Sonar ทำงาน แล้วคืนค่าเดิมเมื่อหยุด (เพลงยังออก AirPods/หูฟังตามปกติ) ถ้าคุณปรับเสียงลำโพงเองระหว่างนั้น จะใช้ค่าของคุณ"
                 : "ถ้าลำโพงในตัวปิดเสียงอยู่ Sonar จะใช้ไม่ได้ และจะทำงานแบบกล้องอย่างเดียวแทน")
                .font(.caption2).foregroundStyle(.secondary)
            if let muted = s.speakerMuted {
                Text("ลำโพงในตัวตอนนี้: " + (muted ? "ปิดเสียง" : String(format: "เปิด %.0f%%", (s.speakerVolume ?? 0) * 100)))
                    .font(.caption2).foregroundStyle(.secondary)
            }

            if s.calibrated {
                Divider()
                VStack(alignment: .leading) {
                    Text(String(format: "ความไว: เกินพื้นหลัง %.1f dB (น้อย = ไวขึ้น จับได้ไกลขึ้น แต่จับผิดง่ายขึ้น)", s.thresholdDB))
                    Slider(value: $s.thresholdDB, in: 2...15, step: 0.5)
                }
                .font(.caption)
                HStack {
                    Stepper("ความถี่ \(Int(s.frequency)) Hz", value: $s.frequency, in: 17_000...21_000, step: 250)
                    if let auto = s.calibratedFrequency, abs(auto - s.frequency) > 1 {
                        Button("ใช้ค่าจากการสอบเทียบ") { s.frequency = auto }.controlSize(.small)
                    }
                }
                .font(.caption)
                Text(s.calibratedFrequency.map { "อัตโนมัติ (จากการสอบเทียบ): \(Int($0)) Hz" } ?? "")
                    .font(.caption2).foregroundStyle(.secondary)
            }

            Divider()
            Label("ระหว่าง Sonar ทำงาน macOS จะแสดงจุดสีส้ม (ไมค์ทำงาน) บนแถบเมนูตลอดเวลา — ไม่มีการบันทึกเสียง ประมวลผลในเครื่องแล้วทิ้งทันที",
                  systemImage: "mic.fill")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .onAppear { s.refreshDevices() }
        .onDisappear { if c.isBusy { c.cancel() } }
    }

    @ViewBuilder
    private var calibration: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("การสอบเทียบ").font(.subheadline.weight(.semibold))
                Spacer()
                if s.calibrated && !c.isBusy {
                    Label("ผ่านแล้ว", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                }
            }
            switch c.step {
            case .idle:
                Text("ไล่หาความถี่และความดังที่เหมาะกับเครื่องนี้ แล้วให้คุณนั่งนิ่ง โบกมือ และเดินออกแล้วกลับ เพื่อตั้งความไว (ประมาณ 1 นาที)")
                    .font(.caption2).foregroundStyle(.secondary)
                Button(s.calibrated ? "สอบเทียบใหม่" : "เริ่มสอบเทียบ") { c.begin() }
                    .buttonStyle(.borderedProminent)
            case .running(let text):
                ProgressView(value: c.progress)
                Text(text).font(.caption)
                Button("ยกเลิก") { c.cancel() }.controlSize(.small)
            case .askAudible:
                ProgressView(value: c.progress)
                Text("ตอนนี้ได้ยินเสียงแหลม ๆ จากเครื่องไหม?").font(.caption.weight(.semibold))
                Text("ฟังใกล้ ๆ ลำโพงสักครู่ เด็กและสัตว์เลี้ยงบางตัวอาจได้ยินเสียงที่ผู้ใหญ่ไม่ได้ยิน")
                    .font(.caption2).foregroundStyle(.secondary)
                HStack {
                    Button("ไม่ได้ยิน") { c.answerAudible(false) }.buttonStyle(.borderedProminent)
                    Button("ได้ยิน") { c.answerAudible(true) }
                    Button("ยกเลิก") { c.cancel() }
                }
                .controlSize(.small)
            case .instruction(let text, let seconds):
                ProgressView(value: c.progress)
                Text(text).font(.callout.weight(.semibold))
                Text("\(seconds)").font(.system(size: 28, weight: .bold).monospacedDigit())
                Button("ยกเลิก") { c.cancel() }.controlSize(.small)
            case .passed(let summary):
                Label("สอบเทียบผ่าน", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Text(summary).font(.caption2).foregroundStyle(.secondary)
                Button("สอบเทียบใหม่") { c.begin() }.controlSize(.small)
            case .failed(let reason):
                Label("สอบเทียบไม่ผ่าน", systemImage: "xmark.circle.fill").foregroundStyle(.red)
                Text(reason).font(.caption)
                Text("ยังใช้โหมดกล้องอย่างเดียวต่อ").font(.caption2).foregroundStyle(.secondary)
                Button("ลองอีกครั้ง") { c.begin() }.controlSize(.small)
            }
        }
    }
}
