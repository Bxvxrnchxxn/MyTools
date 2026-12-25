import Foundation

/// รวมค่าแบตจากทุกแหล่ง แล้วจำค่าล่าสุดของแต่ละเครื่องไว้ใน UserDefaults
/// (AirPods ตัดการเชื่อมต่อเองตอนอยู่ในเคส จึงต้องจำค่าเดิมพร้อมเวลา ไม่ลบแถวทิ้ง)
@MainActor
final class BatteryMonitor: ObservableObject {
    enum Health { case empty, ok, low, problem }

    /// แหล่งข้อมูลทั้งหมด: เพิ่มแหล่งใหม่ตรงนี้ที่เดียว ↓
    static func defaultSources() -> [any BatterySource] {
        [
            MacSource(),
            BluetoothSource(),
            NearbySource(),
        ]
    }

    /// แหล่ง BLE ใกล้ตัว (หน้าตั้งค่าใช้แสดงและเพิ่มเครื่อง)
    var nearby: NearbySource? { sources.lazy.compactMap { $0 as? NearbySource }.first }

    static let lowLevel = 20

    struct SourceInfo: Identifiable {
        let kind: BatterySourceKind
        let title: String
        let status: BatterySourceStatus
        var id: String { title }
    }

    // MARK: การตั้งค่า (เก็บใน UserDefaults)

    /// ข้อมูลเก่ากว่านี้ (ชั่วโมง) แสดงเป็นสีจาง
    @Published var staleHours: Int { didSet { UserDefaults.standard.set(staleHours, forKey: Self.key("staleHours")) } }

    // MARK: สถานะ

    /// เครื่องละหนึ่งแถว (ถ้ามีหลายแหล่ง ใช้ค่าที่ใหม่กว่า) เรียงตามประเภท
    @Published private(set) var devices: [BatteryReading] = []
    @Published private(set) var sourceInfo: [SourceInfo] = []
    /// อุปกรณ์ Bluetooth ที่จับคู่ไว้ แต่ไม่มีค่าแบต (ไม่ซ้ำกับ devices)
    @Published private(set) var pairedWithoutBattery: [PairedDevice] = []

    /// id ของค่าที่แหล่งข้อมูลเห็นในรอบล่าสุด (ไม่ใช่ค่าที่จำไว้จากครั้งก่อน)
    private var liveIDs: Set<String> = []
    /// ค่าจาก BLE ใกล้ตัวถือว่ายังสดภายในเวลานี้ (ใช้แบตสแกนทุก 5 นาที จึงเผื่อไว้)
    private static let liveSeconds: TimeInterval = 6 * 60
    private var viewers = 0

    private let sources: [any BatterySource]
    private var stored: [String: BatteryReading] = [:]   // key = BatteryReading.id

    init(sources: [any BatterySource]) {
        self.sources = sources
        staleHours = UserDefaults.standard.object(forKey: Self.key("staleHours")) as? Int ?? 6
        stored = Self.loadStored()

        for (index, source) in sources.enumerated() {
            source.onChange = { [weak self] in self?.absorb(index) }
        }
        for source in sources { source.start() }
        rebuild()
    }

    /// ปิดเครื่องมือ Batteries: หยุดอ่านทุกแหล่ง (Bluetooth ฯลฯ) ค่าที่จำไว้ยังอยู่
    func stop() {
        for source in sources { source.stop() }
    }

    /// เปิดกลับมา
    func start() {
        for source in sources { source.start() }
    }

    // MARK: ใช้ในหน้าจอ

    func isStale(_ r: BatteryReading, now: Date = Date()) -> Bool {
        now.timeIntervalSince(r.updatedAt) > Double(staleHours) * 3600
    }

    /// อ่านได้สด ๆ ตอนนี้ (แบต Mac, อุปกรณ์ Bluetooth ที่ต่ออยู่, iPhone/AirPods ใกล้ตัวรอบล่าสุด)
    func isLive(_ r: BatteryReading, now: Date = Date()) -> Bool {
        if r.source == .internalBattery { return true }
        return liveIDs.contains(r.id) && now.timeIntervalSince(r.updatedAt) < Self.liveSeconds
    }

    /// หน้า Batteries เปิด/ปิด → ให้แหล่งข้อมูลอ่านถี่ขึ้นระหว่างที่มีคนดู
    func setViewing(_ viewing: Bool) {
        let before = viewers > 0
        viewers = max(0, viewers + (viewing ? 1 : -1))
        let after = viewers > 0
        guard before != after else { return }
        sources.forEach { $0.setViewing(after) }
    }

    /// เครื่องที่แบตต่ำสุด (ใช้ค่าที่ยังไม่เก่าก่อน ถ้าไม่มีเลยค่อยใช้ค่าเก่า)
    var lowest: BatteryReading? {
        let withLevel = devices.filter { $0.lowestLevel != nil }
        let fresh = withLevel.filter { !isStale($0) }
        return (fresh.isEmpty ? withLevel : fresh).min { $0.lowestLevel! < $1.lowestLevel! }
    }

    /// ประเภทที่ควรมีแถวรอตั้งค่า (ยังไม่มีข้อมูลเลย)
    var missingKinds: [BatteryDeviceKind] {
        [.iphone, .ipad, .airpods].filter { kind in !devices.contains { $0.kind == kind } }
    }

    var problems: [SourceInfo] {
        sourceInfo.filter { if case .problem = $0.status { true } else { false } }
    }

    var health: Health {
        if !problems.isEmpty { return .problem }
        guard let level = lowest?.lowestLevel else { return .empty }
        return level < Self.lowLevel ? .low : .ok
    }

    /// ลบค่าที่จำไว้ทั้งหมด (แหล่งที่อ่านสดอยู่จะเติมกลับมาเอง)
    func forgetAll() {
        stored = [:]
        for index in sources.indices { absorb(index) }
        if sources.isEmpty { rebuild(); save() }
    }

    // MARK: - ภายใน

    private func absorb(_ index: Int) {
        let source = sources[index]
        if source.replacesMissing {
            let keep = Set(source.readings.map(\.id))
            stored = stored.filter { $0.value.source != source.kind || keep.contains($0.key) }
        }
        for var reading in source.readings {
            // เคส AirPods ไม่ได้ส่งค่ามาทุกครั้ง → ใช้ค่าเคสเดิมต่อพร้อมเวลาที่อ่านได้จริง
            if var parts = reading.parts, parts.caseLevel == nil,
               let old = stored.values.first(where: { $0.deviceKey == reading.deviceKey && $0.parts?.caseLevel != nil }),
               let oldParts = old.parts {
                parts.caseLevel = oldParts.caseLevel
                parts.caseUpdatedAt = oldParts.caseUpdatedAt ?? old.updatedAt
                parts.caseCharging = nil   // ค่าเก่า ไม่รู้ว่าตอนนี้ยังชาร์จอยู่ไหม
                reading.parts = parts
            }
            stored[reading.id] = reading
        }
        rebuild()
        save()
    }

    private func rebuild() {
        sourceInfo = sources.map { SourceInfo(kind: $0.kind, title: $0.title, status: $0.status) }

        var newest: [String: BatteryReading] = [:]
        for reading in stored.values {
            let key = reading.deviceKey
            if let other = newest[key], other.updatedAt >= reading.updatedAt { continue }
            newest[key] = reading
        }
        devices = newest.values.sorted {
            ($0.kind.order, $0.name.localizedLowercase) < ($1.kind.order, $1.name.localizedLowercase)
        }

        liveIDs = Set(sources.flatMap { $0.readings.map(\.id) })
        let paired = sources.lazy.compactMap { $0 as? BluetoothSource }.first?.paired ?? []
        pairedWithoutBattery = paired
            .filter { p in !devices.contains { $0.deviceID == p.address || $0.name == p.name } }
            .sorted { ($0.connected ? 0 : 1, $0.name.localizedLowercase) < ($1.connected ? 0 : 1, $1.name.localizedLowercase) }
    }

    private static func key(_ name: String) -> String { "batteries." + name }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(Array(stored.values)) {
            UserDefaults.standard.set(data, forKey: Self.key("readings"))
        }
    }

    private static func loadStored() -> [String: BatteryReading] {
        guard let data = UserDefaults.standard.data(forKey: key("readings")) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let list = (try? decoder.decode([BatteryReading].self, from: data)) ?? []
        return Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.updatedAt > b.updatedAt ? a : b })
    }
}
