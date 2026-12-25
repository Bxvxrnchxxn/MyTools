import SwiftUI
import Charts

/// หน้า "การใช้พลังงาน": ยอดรวมที่วัดได้จริงของทั้งแอป + เครื่องมือแต่ละตัวใช้ฮาร์ดแวร์อะไรอยู่
struct EnergyView: View {
    @ObservedObject var m: InfoMonitor
    let box: ToolBox

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                summary
                if m.history.count > 1 { chart }
                Divider()
                Text("แต่ละเครื่องมือ").font(.subheadline.weight(.semibold))
                ToolEnergyList(box: box)
                Divider()
                Text("""
                ตัวเลขด้านบนคือไฟที่ CPU ใช้รันโค้ดของ MyTools วัดจริงจาก macOS \
                ส่วนกล้อง ลำโพง ไมค์ และ Bluetooth ใช้ไฟเพิ่มจากนี้ ซึ่งแยกต่อแอปไม่ได้ \
                ลองเปิด/ปิดเครื่องมือแล้วดู "ทั้งเครื่อง" ว่าเปลี่ยนไปเท่าไหร่
                """)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxHeight: 520)
        .onAppear { m.acquire() }
        .onDisappear { m.release() }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("MyTools ตอนนี้").foregroundStyle(.secondary)
                Spacer()
                Text(m.appWatts.map(Self.watts) ?? "กำลังวัด…")
                    .font(.title2.weight(.semibold).monospacedDigit())
            }
            if let w = m.appWatts, let pct = m.batteryPercentPerHour(w) {
                row("กินแบต", Self.percentPerHour(pct))
            }
            if let w = m.appWatts, let sys = m.systemWatts, sys > 0 {
                row("ทั้งเครื่อง", "\(Self.watts(sys)) · MyTools \(Self.share(w / sys))")
            } else if let sys = m.systemWatts {
                row("ทั้งเครื่อง", Self.watts(sys))
            }
            if let avg = m.averageWatts {
                let perHour = m.batteryPercentPerHour(avg).map { " (\(Self.percentPerHour($0)))" } ?? ""
                row("เฉลี่ยตั้งแต่เปิดแอป", Self.watts(avg) + perHour)
            }
            HStack(spacing: 12) {
                if let cpu = m.cpuPercent { Text("CPU \(cpu, format: .number.precision(.fractionLength(1)))%") }
                if let mem = m.memoryMB { Text("RAM \(Int(mem)) MB") }
                Spacer()
                Text(m.onBattery ? "ใช้แบตอยู่" : "เสียบสายอยู่")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(Self.verdict(m.appWatts ?? m.averageWatts))
                .font(.caption)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
        }
    }

    private var chart: some View {
        Chart(m.history) {
            AreaMark(x: .value("เวลา", $0.time), y: .value("mW", $0.appWatts * 1000))
                .foregroundStyle(Color.accentColor.opacity(0.25))
            LineMark(x: .value("เวลา", $0.time), y: .value("mW", $0.appWatts * 1000))
                .foregroundStyle(Color.accentColor)
        }
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine()
                AxisValueLabel { if let v = value.as(Double.self) { Text("\(v, format: .number.precision(.significantDigits(2))) mW") } }
            }
        }
        .frame(height: 70)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.callout)
    }

    // MARK: - รูปแบบตัวเลข

    static func watts(_ w: Double) -> String {
        if w >= 1 { return String(format: "%.2f W", w) }
        let mw = w * 1000
        return mw >= 10 ? String(format: "%.0f mW", mw) : String(format: "%.1f mW", mw)
    }

    static func percentPerHour(_ p: Double) -> String {
        p < 0.1 ? "< 0.1% ต่อชม." : String(format: "%.1f%% ต่อชม.", p)
    }

    static func share(_ fraction: Double) -> String {
        let p = fraction * 100
        return p < 1 ? "< 1%" : String(format: "%.0f%%", p)
    }

    static func verdict(_ watts: Double?) -> String {
        guard let watts else { return "กำลังวัด…" }
        switch watts {
        case ..<0.05: return "🟢 แทบไม่กินแบต — เปิดทิ้งไว้ได้สบาย"
        case ..<0.3: return "🟢 กินแบตน้อย"
        case ..<1: return "🟡 กินแบตปานกลาง — ปกติถ้าใช้กล้องหรือ Sonar อยู่"
        default: return "🔴 กินแบตเยอะ — ดูว่าเครื่องมือไหนใช้กล้อง/Sonar ตลอดอยู่"
        }
    }
}

// MARK: - รายเครื่องมือ

/// ระดับการใช้ไฟโดยประมาณ ประเมินจากฮาร์ดแวร์ที่เครื่องมือใช้อยู่ตอนนี้ (ไม่ได้วัดแยก)
enum EnergyLevel: Int, Comparable {
    case none, veryLow, low, medium, high

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    var label: String {
        switch self {
        case .none: "ไม่ใช้"
        case .veryLow: "น้อยมาก"
        case .low: "น้อย"
        case .medium: "ปานกลาง"
        case .high: "สูง"
        }
    }

    var color: Color {
        switch self {
        case .none: .secondary
        case .veryLow, .low: .green
        case .medium: .orange
        case .high: .red
        }
    }

    /// จำนวนขีด 0–4
    var bars: Int { rawValue }
}

struct ToolEnergyList: View {
    let box: ToolBox

    var body: some View {
        // แสดงเฉพาะเครื่องมือที่เปิดอยู่ (ที่ปิดอยู่ไม่ถูกสร้างและไม่ใช้ไฟเลย — อย่าแตะตัวเครื่องมือที่ปิดอยู่)
        VStack(alignment: .leading, spacing: 8) {
            if box.isOn("headmouse") { HeadMouseEnergyRow(t: box.headTracker) }
            if box.isOn("intruderdetect") {
                IntruderEnergyRow(d: box.intruderDetector, sonar: box.intruderDetector.sonar)
            }
            if box.isOn("cliphistory") { ClipEnergyRow(h: box.clipHistory) }
            if box.isOn("trackpadscale") { TrackpadEnergyRow(sensor: box.trackpad) }
            if box.isOn("batteries") {
                EnergyRow(name: "Batteries", icon: "battery.75percent", level: .veryLow,
                          detail: "สแกน Bluetooth 8 วิ ทุก 1 นาที (ใช้แบต: ทุก 5 นาที) หยุดตอนพับจอ/ล็อก")
            }
            if box.isOn("layoutfixer") {
                EnergyRow(name: "LayoutFixer", icon: "character.bubble", level: .none,
                          detail: "รอปุ่มลัดเฉย ๆ ไม่มีอะไรทำงานเบื้องหลัง")
            }
            let off = box.allTools.filter { !box.isOn($0.id) }.map(\.name)
            if !off.isEmpty {
                Text("ปิดอยู่ (ไม่ใช้ไฟ): " + off.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct EnergyRow: View {
    let name: String
    let icon: String
    let level: EnergyLevel
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).frame(width: 22).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(name).font(.callout.weight(.medium))
                    Spacer()
                    EnergyBars(level: level)
                    Text(level.label)
                        .font(.caption)
                        .foregroundStyle(level.color)
                        .frame(width: 52, alignment: .trailing)
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct EnergyBars: View {
    let level: EnergyLevel

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...4, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i <= level.bars ? level.color : Color.secondary.opacity(0.2))
                    .frame(width: 3, height: CGFloat(3 + i * 2))
            }
        }
    }
}

private struct HeadMouseEnergyRow: View {
    @ObservedObject var t: HeadTracker

    var body: some View {
        let camera = t.isRunning && t.mode == .head && t.eyeTrackingEnabled
        let (level, detail): (EnergyLevel, String) =
            !t.isRunning ? (.none, "ปิดอยู่")
            : camera ? (.high, "กล้องเปิดตลอดเพื่อจับสายตา + อ่านการหันหัวจาก AirPods")
            : (.low, "อ่านการหันหัวจาก AirPods แล้วขยับเมาส์ (ไม่ใช้กล้อง)")
        EnergyRow(name: "HeadMouse", icon: "airpodspro", level: level, detail: detail)
    }
}

private struct IntruderEnergyRow: View {
    @ObservedObject var d: IntruderDetector
    @ObservedObject var sonar: SonarEngine

    var body: some View {
        let (level, detail) = estimate
        EnergyRow(name: "IntruderDetect", icon: "person.badge.shield.checkmark", level: level, detail: detail)
    }

    private var estimate: (EnergyLevel, String) {
        guard d.health == .running || d.health == .dryRun else { return (.none, "ปิดอยู่") }
        let cameraNow = d.cameraRunning ? " · ตอนนี้กล้องเปิดอยู่" : ""
        switch (d.detectionMode, d.mode) {
        case (.sonar, _) where !sonar.running:
            return (.low, "Sonar ยังไม่ทำงาน" + cameraNow)
        case (.sonar, _):
            return (.medium, "ลำโพงปล่อยเสียงความถี่สูง + ไมค์ฟังตลอด เปิดกล้องเฉพาะตอนจับการเคลื่อนไหวได้" + cameraNow)
        case (.camera, .continuous):
            return (.high, "โหมดเฝ้าตลอด: กล้องเปิดและตรวจหน้าตลอดเวลา" + cameraNow)
        case (.camera, .economy):
            return (.low, "โหมดประหยัด: เปิดกล้องเฉพาะตอนมีคนกลับมาใช้เครื่อง + สุ่มเช็ก" + cameraNow)
        }
    }
}

private struct ClipEnergyRow: View {
    @ObservedObject var h: ClipHistory

    var body: some View {
        EnergyRow(name: "ClipHistory", icon: "doc.on.clipboard",
                  level: h.enabled ? .veryLow : .none,
                  detail: h.enabled ? "เช็กคลิปบอร์ดทุกครึ่งวินาที (งานเบามาก)" : "ปิดอยู่")
    }
}

private struct TrackpadEnergyRow: View {
    @ObservedObject var sensor: TrackpadSensor

    var body: some View {
        EnergyRow(name: "TrackpadScale", icon: "scalemass",
                  level: sensor.isRunning ? .low : .none,
                  detail: sensor.isRunning ? "อ่านแรงกดจากแทร็กแพดอยู่ (เฉพาะตอนเปิดหน้าเครื่องชั่ง)"
                                           : "ไม่ทำงานจนกว่าจะเปิดหน้าเครื่องชั่ง")
    }
}

