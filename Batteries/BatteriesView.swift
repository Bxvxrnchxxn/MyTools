import SwiftUI

/// หน้าหลักของ Batteries: แท็บ ตอนนี้ (อ่านสด) / ทั้งหมด (ทุกเครื่องที่เคยเห็น) / Widget
struct BatteriesView: View {
    @ObservedObject var m: BatteryMonitor
    let widgets: DesktopWidgetManager
    @Environment(\.openSettingsPage) private var openSettingsPage
    @AppStorage("batteries.tab") private var tab: Tab = .now

    enum Tab: String, CaseIterable {
        case now, all, widgets
    }

    var body: some View {
        // อัปเดตทุก 5 วิ: ข้อความ "x นาที", สีจาง และเครื่องที่หลุดจากแท็บ ตอนนี้
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let now = context.date
            let live = m.devices.filter { m.isLive($0, now: now) }
            let connectedOnly = m.pairedWithoutBattery.filter(\.connected)

            VStack(alignment: .leading, spacing: 10) {
                Picker("", selection: $tab) {
                    Text("ตอนนี้ (\(live.count + connectedOnly.count))").tag(Tab.now)
                    Text("ทั้งหมด (\(m.devices.count + m.pairedWithoutBattery.count))").tag(Tab.all)
                    Text("Widget").tag(Tab.widgets)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                switch tab {
                case .now: nowTab(live: live, connectedOnly: connectedOnly, now: now)
                case .all: allTab(now: now)
                case .widgets: WidgetGallery(manager: widgets, monitor: m)
                }

                ForEach(m.problems) { info in
                    Label("\(info.title): \(info.status.text)", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .onAppear { m.setViewing(true) }
        .onDisappear { m.setViewing(false) }
    }

    // MARK: แท็บ ตอนนี้

    private func nowTab(live: [BatteryReading], connectedOnly: [PairedDevice], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Circle().fill(Color.green).frame(width: 6, height: 6)
                Text("ค่าสด · อัปเดตอัตโนมัติขณะเปิดหน้านี้")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)

            if live.isEmpty && connectedOnly.isEmpty {
                Text("ไม่มีอุปกรณ์ที่เชื่อมต่ออยู่ตอนนี้")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 16)
            } else {
                scrolling {
                    ForEach(live) { reading in
                        BatteryRow(reading: reading, now: now, stale: false, live: true)
                    }
                    ForEach(connectedOnly) { PairedRow(device: $0) }
                }
            }
        }
    }

    // MARK: แท็บ ทั้งหมด

    private func allTab(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            scrolling {
                ForEach(m.devices) { reading in
                    BatteryRow(reading: reading, now: now, stale: m.isStale(reading, now: now),
                               live: m.isLive(reading, now: now))
                }
                if !m.pairedWithoutBattery.isEmpty {
                    Text("จับคู่ไว้ · ไม่ส่งค่าแบต").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.top, 4)
                    ForEach(m.pairedWithoutBattery) { PairedRow(device: $0) }
                }
                ForEach(m.missingKinds, id: \.self) { kind in
                    PlaceholderBatteryRow(kind: kind) {
                        if kind == .airpods {
                            Text("เชื่อมต่อกับ Mac ครั้งแรก").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Button("ตั้งค่า") { openSettingsPage("sources") }.controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    /// รายการยาวเลื่อนในกรอบ ไม่ให้เมนูยืดยาวจนล้นจอ
    private func scrolling<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) { content() }
                .padding(.trailing, 4)
        }
        .frame(maxHeight: 360)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// อุปกรณ์ Bluetooth ที่จับคู่ไว้แต่ไม่ส่งค่าแบต (เช่น ลำโพง คีย์บอร์ดบางรุ่น)
private struct PairedRow: View {
    let device: PairedDevice

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: device.symbol)
                .font(.title3)
                .frame(width: 26)
                .foregroundStyle(.secondary)
            Text(device.name).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(device.connected ? .primary : .secondary)
            Spacer()
            if device.connected {
                Label("เชื่อมต่ออยู่", systemImage: "circle.fill")
                    .labelStyle(TightLabel())
                    .font(.caption).foregroundStyle(.green)
            } else {
                Text("ไม่ได้เชื่อมต่อ").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 3)
    }
}

/// ไอคอนจุดเล็กชิดข้อความ
private struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(.system(size: 6))
            configuration.title
        }
    }
}

/// แถวแบตหนึ่งเครื่อง
struct BatteryRow: View {
    let reading: BatteryReading
    let now: Date
    let stale: Bool
    var live = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: reading.icon)
                .font(.title3)
                .frame(width: 26)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(reading.name).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 4)
                    Group {
                        if stale {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                                .help("ข้อมูลเก่า อาจไม่ตรงกับตอนนี้")
                        }
                        if let icon = reading.source.icon {
                            Image(systemName: icon).help("ข้อมูลจาก \(reading.source.label)")
                        }
                        if live {
                            Text("สด").foregroundStyle(.green)
                        } else {
                            Text(Self.ago(reading.updatedAt, now: now))
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                if let parts = reading.parts {
                    HStack(spacing: 8) {
                        PartLevel(label: "ซ้าย", level: parts.left, charging: parts.leftCharging == true && !stale)
                        PartLevel(label: "ขวา", level: parts.right, charging: parts.rightCharging == true && !stale)
                        PartLevel(label: "เคส", level: parts.caseLevel, charging: parts.caseCharging == true && !stale,
                                  age: parts.caseUpdatedAt.map { Self.ago($0, now: now) })
                    }
                } else if let level = reading.level {
                    HStack(spacing: 6) {
                        BatteryBar(level: level)
                        LevelText(level: level, charging: reading.charging == true && !stale, pluggedIn: reading.pluggedIn == true,
                                  estimated: reading.chargingEstimated == true)
                    }
                } else {
                    Text("ไม่มีค่า").font(.caption).foregroundStyle(.secondary)
                }

                if let warning = reading.warning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2).foregroundStyle(.orange)
                }
            }
        }
        .padding(.vertical, 3)
        .opacity(stale ? 0.45 : 1)
    }

    /// "ตอนนี้", "5 นาที", "2 ชม.", "3 วัน"
    static func ago(_ date: Date, now: Date) -> String {
        let s = max(0, now.timeIntervalSince(date))
        switch s {
        case ..<90: return "ตอนนี้"
        case ..<3600: return "\(Int(s / 60)) นาที"
        case ..<86_400: return "\(Int(s / 3600)) ชม."
        default: return "\(Int(s / 86_400)) วัน"
        }
    }
}

/// ซ้าย / ขวา / เคส ของหูฟัง
private struct PartLevel: View {
    let label: String
    let level: Int?
    var charging = false
    var age: String? = nil     // ค่าเก่ากว่าแถว (เช่น เคสที่ไม่ได้ส่งค่ามารอบนี้)

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 2) {
                Text(label)
                if let age, age != "ตอนนี้" {
                    Text("(\(age))").foregroundStyle(.tertiary).help("ค่าล่าสุดที่อ่านได้เมื่อ \(age)ที่แล้ว")
                }
                Spacer(minLength: 0)
                if charging {
                    Image(systemName: "bolt.fill").foregroundStyle(.yellow).help("กำลังชาร์จ")
                }
                Text(level.map { "\($0)%" } ?? "–").monospacedDigit()
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            BatteryBar(level: level ?? 0).opacity(level == nil ? 0.3 : 1)
        }
    }
}

private struct LevelText: View {
    let level: Int
    let charging: Bool
    let pluggedIn: Bool
    var estimated = false

    var body: some View {
        HStack(spacing: 2) {
            if charging {
                // ค่าประมาณ (iPhone/iPad ผ่าน Bluetooth): สายฟ้าแบบเส้น ไม่ทึบ
                Image(systemName: estimated ? "bolt" : "bolt.fill").foregroundStyle(.yellow)
                    .help(estimated ? "น่าจะกำลังชาร์จ (ประมาณจาก % ที่เพิ่มขึ้น เพราะเครื่องไม่ส่งสถานะชาร์จผ่าน Bluetooth)" : "กำลังชาร์จ")
            } else if pluggedIn {
                Image(systemName: "powerplug.fill").foregroundStyle(.secondary).help("เสียบสายอยู่ แต่ไม่ได้ชาร์จ")
            }
            Text("\(level)%").monospacedDigit()
        }
        .font(.callout)
        .frame(minWidth: 52, alignment: .trailing)
    }
}

/// แถบแบต: เขียว ≥ 50%, เหลือง 20–49%, แดง < 20%
struct BatteryBar: View {
    let level: Int

    static func color(_ level: Int) -> Color {
        level >= 50 ? .green : level >= BatteryMonitor.lowLevel ? .yellow : .red
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule()
                    .fill(Self.color(level))
                    .frame(width: geo.size.width * CGFloat(min(100, max(0, level))) / 100)
            }
        }
        .frame(height: 6)
    }
}

/// แถวของอุปกรณ์ที่ยังไม่มีข้อมูล
private struct PlaceholderBatteryRow<Trailing: View>: View {
    let kind: BatteryDeviceKind
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: kind.icon)
                .font(.title3)
                .frame(width: 26)
                .foregroundStyle(.secondary)
            Text(kind.label).foregroundStyle(.secondary)
            Spacer()
            trailing()
        }
        .padding(.vertical, 4)
    }
}

// MARK: - หมวด: แหล่งข้อมูล

struct BatterySourcesSettings: View {
    @ObservedObject var m: BatteryMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(m.sourceInfo) { info in
                HStack(alignment: .top, spacing: 8) {
                    statusIcon(info.status)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(info.title)
                        Text(info.status.text).font(.caption).foregroundStyle(.secondary)
                        if info.kind == .bluetooth, case .problem = info.status {
                            Button("เปิด System Settings") { BluetoothSource.openSettings() }
                                .controlSize(.small)
                        }
                    }
                }
            }
            if let nearby = m.nearby {
                Divider()
                NearbyDevicesSection(n: nearby)
            }
            Divider()
            Text("AirPods ที่ตัดการเชื่อมต่อ (เช่น เก็บเข้าเคส) จะแสดงค่าล่าสุดพร้อมเวลา เปิดฝาเคสใกล้ Mac แล้วค่าจะอัปเดต")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func statusIcon(_ status: BatterySourceStatus) -> some View {
        switch status {
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .idle: Image(systemName: "circle").foregroundStyle(.secondary)
        case .notApplicable: Image(systemName: "minus.circle").foregroundStyle(.secondary)
        case .problem: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}

/// iPhone / iPad ที่อ่านผ่าน BLE ใกล้ตัว: เครื่องที่จับคู่กับ Mac ใช้ได้เลย ที่เหลือให้ผู้ใช้กดเพิ่มเอง
private struct NearbyDevicesSection: View {
    @ObservedObject var n: NearbySource

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("iPhone / iPad ใกล้ตัว").font(.subheadline.weight(.semibold))
            Text("อ่านเฉพาะเครื่องที่จับคู่ Bluetooth กับ Mac ไว้ หรือที่คุณเพิ่มเอง วางเครื่องใกล้ Mac แล้วรอสักครู่")
                .font(.caption2).foregroundStyle(.secondary)

            ForEach(n.manualNames, id: \.self) { name in
                HStack {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(name).lineLimit(1)
                    Spacer()
                    Button("เอาออก") { n.removeManual(name) }.controlSize(.small)
                }
                .font(.caption)
            }

            if !n.discovered.isEmpty {
                Text("พบใกล้ ๆ (เพิ่มเฉพาะเครื่องของคุณ):").font(.caption)
                ForEach(n.discovered, id: \.self) { name in
                    HStack {
                        Image(systemName: "plus.circle").foregroundStyle(.secondary)
                        Text(name).lineLimit(1)
                        Spacer()
                        Button("เพิ่ม") { n.addManual(name) }.controlSize(.small)
                    }
                    .font(.caption)
                }
            }
        }
    }
}

// MARK: - หมวด: การแสดงผล

struct BatteryDisplaySettings: View {
    @ObservedObject var m: BatteryMonitor
    @State private var confirmForget = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Stepper("ข้อมูลเก่าเกิน \(m.staleHours) ชม. แสดงสีจาง", value: $m.staleHours, in: 1...72)
            Text("ใช้กับเครื่องที่ไม่ได้อ่านค่าสด เช่น AirPods ที่เก็บในเคส หรือค่าจาก iCloud")
                .font(.caption2).foregroundStyle(.secondary)

            Divider()
            if confirmForget {
                HStack {
                    Text("ลบค่าที่จำไว้ทุกเครื่อง?").font(.caption)
                    Button("ลบเลย", role: .destructive) { m.forgetAll(); confirmForget = false }
                    Button("ยกเลิก") { confirmForget = false }
                }
                .controlSize(.small)
            } else {
                Button("ลบค่าที่จำไว้ทั้งหมด") { confirmForget = true }
                    .buttonStyle(.link)
                Text("เครื่องที่อ่านค่าสดได้อยู่จะกลับมาเอง")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - badge

/// ชื่อและ % ของเครื่องที่แบตต่ำสุด (แดงเมื่อต่ำกว่า 20%)
struct BatteriesBadge: View {
    @ObservedObject var m: BatteryMonitor

    var body: some View {
        if let r = m.lowest, let level = r.lowestLevel {
            HStack(spacing: 3) {
                if m.health == .problem {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                Text(r.name).lineLimit(1).truncationMode(.tail)
                Text("\(level)%").monospacedDigit().fixedSize()
            }
            .font(.caption)
            .foregroundStyle(level < BatteryMonitor.lowLevel ? Color.red : Color.secondary)
            .frame(maxWidth: 110, alignment: .trailing)
        } else if m.health == .problem {
            Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
        } else {
            Circle().fill(Color.secondary.opacity(0.3)).frame(width: 8, height: 8)
        }
    }
}
