import SwiftUI

/// หนึ่งช่องใน widget (AirPods แตกเป็น ซ้าย / ขวา / เคส)
struct WidgetItem: Identifiable {
    let id: String
    let icon: String
    let name: String
    let level: Int?
    let charging: Bool
    let stale: Bool

    @MainActor
    /// alwaysShowCase: แสดงช่องเคสแม้ยังไม่มีค่า (แบบรายการ)
    static func items(monitor: BatteryMonitor, devices: [String]?, now: Date, alwaysShowCase: Bool = false) -> [WidgetItem] {
        monitor.devices
            .filter { devices?.contains($0.deviceKey) ?? true }
            .flatMap { r -> [WidgetItem] in
                let stale = monitor.isStale(r, now: now)
                if let p = r.parts {
                    let caseStale = stale || p.caseUpdatedAt.map { now.timeIntervalSince($0) > Double(monitor.staleHours) * 3600 } ?? false
                    let buds = [
                        p.left.map { WidgetItem(id: r.deviceKey + "/L", icon: "airpodpro.left", name: "ซ้าย", level: $0, charging: p.leftCharging == true && !stale, stale: stale) },
                        p.right.map { WidgetItem(id: r.deviceKey + "/R", icon: "airpodpro.right", name: "ขวา", level: $0, charging: p.rightCharging == true && !stale, stale: stale) },
                    ].compactMap { $0 }
                    let caseItem = (p.caseLevel != nil || alwaysShowCase)
                        ? WidgetItem(id: r.deviceKey + "/C", icon: "airpodspro.chargingcase.wireless", name: "เคส",
                                     level: p.caseLevel, charging: p.caseCharging == true && !caseStale, stale: caseStale)
                        : nil
                    return buds + [caseItem].compactMap { $0 }
                }
                return [WidgetItem(id: r.deviceKey, icon: r.icon, name: r.name, level: r.level,
                                   charging: r.charging == true && !stale, stale: stale)]
            }
    }
}

/// เนื้อหาของ widget ตามแบบและขนาด (ใช้ทั้งบนเดสก์ท็อปและตัวอย่างในแกลเลอรี)
struct BatteryWidgetContent: View {
    let config: DesktopWidgetConfig
    let items: [WidgetItem]

    private var large: Bool { config.size == .large }
    private var showNames: Bool { config.size != .small }

    private var maxItems: Int {
        switch (config.style, config.size) {
        case (.list, .large): 10
        case (.list, _): 6
        case (.rings, .small): 6
        case (.rings, .medium): 5
        case (.rings, .large): 10
        case (.grid, .large): 12
        case (.grid, _): 6
        case (.compact, .small): 5
        case (.compact, _): 6
        }
    }

    var body: some View {
        let shown = Array(items.prefix(maxItems))
        Group {
            if shown.isEmpty {
                VStack(spacing: 4) {
                    Image(systemName: "battery.0percent").font(.title2)
                    Text("ยังไม่มีข้อมูลแบต").font(.caption)
                }
                .foregroundStyle(.secondary)
            } else {
                switch config.style {
                case .list: list(shown)
                case .rings: rings(shown)
                case .grid: grid(shown)
                case .compact: compact(shown)
                }
            }
        }
        .frame(width: config.pixelSize.width, height: config.pixelSize.height)
    }

    // MARK: รายการ: แถบแบตแถวละเครื่อง

    private func list(_ shown: [WidgetItem]) -> some View {
        VStack(alignment: .leading, spacing: large ? 10 : 6) {
            ForEach(shown) { item in
                HStack(spacing: 8) {
                    Image(systemName: item.icon).frame(width: 20)
                    if showNames {
                        Text(item.name).lineLimit(1).frame(width: large ? 110 : 120, alignment: .leading)
                    }
                    BatteryBar(level: item.level ?? 0).opacity(item.level == nil ? 0.4 : 1)
                    levelText(item).frame(width: 46, alignment: .trailing)
                }
                .font(.system(size: large ? 13 : 12))
                .opacity(item.stale ? 0.45 : 1)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    // MARK: วงแหวน

    private func rings(_ shown: [WidgetItem]) -> some View {
        let columns = config.size == .small ? 3 : 5
        let diameter: CGFloat = config.size == .small ? 34 : config.size == .medium ? 48 : 46
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: large ? 16 : 10) {
            ForEach(shown) { item in
                VStack(spacing: 4) {
                    BatteryRing(item: item, diameter: diameter)
                    levelText(item).font(.system(size: config.size == .small ? 11 : 12, weight: .semibold))
                    if large {
                        Text(item.name).font(.system(size: 10)).lineLimit(1).foregroundStyle(.secondary)
                    }
                }
                .opacity(item.stale ? 0.45 : 1)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: การ์ด 2×2

    private func grid(_ shown: [WidgetItem]) -> some View {
        let small = config.size == .small
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: small ? 6 : 8), count: 3), spacing: small ? 6 : 8) {
            ForEach(shown) { item in
                VStack(alignment: .leading, spacing: small ? 6 : 4) {
                    HStack(spacing: 4) {
                        Image(systemName: item.icon)
                        Spacer(minLength: 0)
                        if item.charging { Image(systemName: "bolt.fill").foregroundStyle(.yellow) }
                    }
                    .font(.system(size: small ? 13 : 15))
                    if showNames {
                        Text(item.name).font(.system(size: 11)).lineLimit(1).foregroundStyle(.secondary)
                    }
                    Text(item.level.map { "\($0)%" } ?? "–")
                        .font(.system(size: small ? 12 : 18, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if showNames { BatteryBar(level: item.level ?? 0) }
                }
                .padding(small ? 6 : 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: cardHeight)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.07)))
                .opacity(item.stale ? 0.45 : 1)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var cardHeight: CGFloat {
        switch config.size {
        case .small: 71
        case .medium: 71
        case .large: 74
        }
    }

    // MARK: แถวเล็ก: ไอคอน + % ในแถวเดียว

    private func compact(_ shown: [WidgetItem]) -> some View {
        let small = config.size == .small
        return HStack(spacing: large ? 14 : small ? 6 : 10) {
            ForEach(shown) { item in
                HStack(spacing: 3) {
                    Image(systemName: item.icon)
                    levelText(item)
                }
                .font(.system(size: large ? 15 : small ? 11 : 12, weight: .medium))
                .opacity(item.stale ? 0.45 : 1)
            }
        }
        .padding(.horizontal, small ? 10 : 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func levelText(_ item: WidgetItem) -> some View {
        HStack(spacing: 1) {
            if item.charging && (config.style == .list || config.style == .compact) {   // วงแหวน/การ์ดมีสายฟ้าของตัวเองแล้ว
                Image(systemName: "bolt.fill").foregroundStyle(.yellow).imageScale(.small)
            }
            Text(item.level.map { "\($0)%" } ?? "–").monospacedDigit()
                .foregroundStyle((item.level ?? 100) < BatteryMonitor.lowLevel ? Color.red : Color.primary)
        }
        .lineLimit(1)
        .fixedSize()   // ไม่ให้ "100%" ตัดขึ้นบรรทัดใหม่
    }
}

/// วงแหวนแบตหนึ่งวง
struct BatteryRing: View {
    let item: WidgetItem
    let diameter: CGFloat

    var body: some View {
        let level = item.level ?? 0
        let width = diameter * 0.1
        ZStack {
            Circle().stroke(Color.primary.opacity(0.15), lineWidth: width)
            Circle()
                .trim(from: 0, to: CGFloat(min(100, max(0, level))) / 100)
                .stroke(BatteryBar.color(level), style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: item.icon).font(.system(size: diameter * 0.34))
            if item.charging {
                Image(systemName: "bolt.fill")
                    .font(.system(size: diameter * 0.2))
                    .foregroundStyle(.yellow)
                    .offset(y: -diameter / 2)
            }
        }
        .frame(width: diameter, height: diameter)
        .padding(width / 2)
    }
}

// MARK: - แกลเลอรี (ในหน้า Batteries)

struct WidgetGallery: View {
    @ObservedObject var manager: DesktopWidgetManager
    @ObservedObject var monitor: BatteryMonitor
    @Environment(\.openSettingsPage) private var openSettingsPage

    private static let scale: CGFloat = 0.8

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Widget บนเดสก์ท็อป").font(.subheadline.weight(.semibold))
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(DesktopWidgetConfig.Style.allCases) { style in
                    card(style)
                }
            }
            HStack {
                Text(manager.configs.isEmpty ? "คลิกขวาที่ widget เพื่อแก้ไขหรือลบ" : "วางอยู่ \(manager.configs.count) อัน · คลิกขวาเพื่อแก้ไข")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
                if !manager.configs.isEmpty {
                    Button("จัดการ") { openSettingsPage("widgets") }.buttonStyle(.link).font(.caption)
                }
            }
        }
    }

    private func card(_ style: DesktopWidgetConfig.Style) -> some View {
        let config = DesktopWidgetConfig(style: style)
        let size = config.pixelSize
        let scale = min(Self.scale, 130 / size.width)   // แบบที่กว้าง (แถวเล็ก) ย่อให้พอดีการ์ด
        let boxHeight = 170 * Self.scale
        return VStack(spacing: 6) {
            BatteryWidgetContent(config: config, items: WidgetItem.items(
                monitor: monitor, devices: nil, now: Date(), alwaysShowCase: style == .list))
                .background(RoundedRectangle(cornerRadius: 22).fill(.regularMaterial))
                .scaleEffect(scale)
                .frame(width: size.width * scale, height: size.height * scale)
                .frame(height: boxHeight)
                .allowsHitTesting(false)
            HStack {
                Text(style.title).font(.caption)
                Spacer()
                Button("+ เพิ่ม") { manager.add(style) }.controlSize(.small)
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
    }
}

// MARK: - หมวด: Widget (จัดการ widget ที่วางอยู่)

struct BatteryWidgetSettings: View {
    @ObservedObject var manager: DesktopWidgetManager
    @ObservedObject var monitor: BatteryMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("ล็อกตำแหน่ง widget (ลากไม่ได้)", isOn: $manager.locked)
            Text("กันมือไปโดนแล้ว widget เลื่อน ปิดล็อกเมื่ออยากย้ายตำแหน่ง (หรือคลิกขวาที่ widget)")
                .font(.caption2).foregroundStyle(.secondary)
            Divider()
            if manager.configs.isEmpty {
                Text("ยังไม่มี widget: เพิ่มได้จากแกลเลอรีในหน้า Batteries").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(manager.configs.enumerated()), id: \.element.id) { index, config in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("\(index + 1). \(config.style.title)").font(.subheadline.weight(.semibold))
                        Spacer()
                        Menu("แก้ไข") { WidgetEditMenu(config: config, manager: manager, monitor: monitor) }
                            .fixedSize()
                            .controlSize(.small)
                    }
                    Text("ขนาด\(config.size.title) · ธีม\(config.theme.title) · \(config.devices.map { "\($0.count) เครื่อง" } ?? "ทุกเครื่อง")")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Divider()
            }
            Text("ถ้าถอดจอที่ widget อยู่ widget จะกลับมาที่จอหลักเอง")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}
