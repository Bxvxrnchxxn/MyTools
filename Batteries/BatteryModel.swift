import Foundation

/// ประเภทอุปกรณ์
enum BatteryDeviceKind: String, Codable, CaseIterable {
    case mac, iphone, ipad, airpods, watch, other

    var icon: String {
        switch self {
        case .mac: "laptopcomputer"
        case .iphone: "iphone"
        case .ipad: "ipad"
        case .airpods: "airpodspro"
        case .watch: "applewatch"
        case .other: "battery.75percent"
        }
    }

    var label: String {
        switch self {
        case .mac: "Mac"
        case .iphone: "iPhone"
        case .ipad: "iPad"
        case .airpods: "AirPods"
        case .watch: "Apple Watch"
        case .other: "อุปกรณ์อื่น"
        }
    }

    /// ลำดับในรายการ
    var order: Int { Self.allCases.firstIndex(of: self) ?? 99 }
}

/// ข้อมูลมาจากช่องทางไหน
enum BatterySourceKind: String, Codable {
    case internalBattery   // แบตของ Mac เอง
    case bluetooth
    case icloud

    var icon: String? {
        switch self {
        case .internalBattery: nil
        case .bluetooth: "antenna.radiowaves.left.and.right"
        case .icloud: "icloud"
        }
    }

    var label: String {
        switch self {
        case .internalBattery: "ในเครื่อง"
        case .bluetooth: "Bluetooth"
        case .icloud: "iCloud"
        }
    }
}

/// ค่าแบตหนึ่งครั้งของอุปกรณ์หนึ่งเครื่อง: ทุกแหล่งข้อมูลคืนค่ารูปแบบนี้
struct BatteryReading: Codable, Equatable, Identifiable {
    /// หูฟัง: ซ้าย / ขวา / เคส (ข้างที่อ่านไม่ได้ = nil)
    struct Parts: Codable, Equatable {
        var left: Int?
        var right: Int?
        var caseLevel: Int?
        /// เคสไม่ได้ส่งค่ามาทุกครั้ง: มีค่า = เป็นค่าเก่าจากเวลานี้ (nil = ค่าเพิ่งอ่านพร้อมกับหูฟัง)
        var caseUpdatedAt: Date?
        /// กำลังชาร์จ (nil = ไม่ทราบ)
        var leftCharging: Bool?
        var rightCharging: Bool?
        var caseCharging: Bool?
    }

    var deviceID: String          // ไม่ซ้ำกันภายในแหล่งเดียวกัน
    var name: String
    var kind: BatteryDeviceKind
    var level: Int?               // 0–100 (หูฟังใช้ parts แทน)
    var parts: Parts?
    var charging: Bool?
    /// true = สถานะชาร์จเป็นค่าประมาณ (เช่น iPhone ผ่าน Bluetooth ไม่บอกสถานะชาร์จ จึงดูจาก % ที่เพิ่มขึ้น)
    var chargingEstimated: Bool?
    var pluggedIn: Bool?          // เสียบสายแต่ไม่ได้ชาร์จ (เช่น macOS พักชาร์จที่ 80%)
    var updatedAt: Date
    var source: BatterySourceKind
    var warning: String?          // ข้อมูลมีปัญหา (เช่น ไฟล์เสีย): แสดงที่แถวนั้น
    var symbol: String?           // ไอคอนเฉพาะ (เช่น เมาส์) ถ้าไม่มีใช้ไอคอนของประเภท

    var id: String { "\(source.rawValue):\(deviceID)" }
    /// ตัวระบุเครื่อง (ไม่สนแหล่งข้อมูล) ใช้รวมแถวและเลือกเครื่องใน widget
    var deviceKey: String { kind.rawValue + "/" + deviceID }
    var icon: String { symbol ?? kind.icon }

    /// % ที่ต่ำสุดของเครื่องนี้ (หูฟังดูที่ตัวหูฟังก่อน เคสใช้เมื่อไม่มีค่าหูฟัง)
    var lowestLevel: Int? {
        if let level { return level }
        if let low = [parts?.left, parts?.right].compactMap({ $0 }).min() { return low }
        return parts?.caseLevel
    }
}

/// สัญญาณล่าสุดที่ AirPods กระจายออกมา (NearbySource เขียน, BluetoothSource อ่าน)
/// macOS ไม่บอกสถานะชาร์จของ AirPods ที่ต่ออยู่ แต่สัญญาณนี้บอก จึงเอามาเติมให้กัน
@MainActor
enum AirPodsAdvertisements {
    /// device address ของ AirPods ที่จับคู่ไว้ → ค่าล่าสุด
    static var latest: [String: (parts: BatteryReading.Parts, date: Date)] = [:]

    /// ค่าที่ยังใหม่พอจะใช้ (ไม่เกิน 2 นาที)
    static func recent(_ address: String, now: Date = Date()) -> BatteryReading.Parts? {
        guard let entry = latest[address], now.timeIntervalSince(entry.date) < 120 else { return nil }
        return entry.parts
    }
}

/// สถานะของแหล่งข้อมูล
enum BatterySourceStatus: Equatable {
    case idle
    case ok
    case notApplicable(String)   // ใช้กับเครื่องนี้ไม่ได้ ซึ่งเป็นเรื่องปกติ (เช่น Mac ไม่มีแบต)
    case problem(String)         // ควรใช้ได้แต่อ่านไม่ได้

    var text: String {
        switch self {
        case .idle: "ยังไม่เริ่ม"
        case .ok: "ทำงานปกติ"
        case .notApplicable(let s), .problem(let s): s
        }
    }
}

/// แหล่งข้อมูลแบตหนึ่งช่องทาง (ปลั๊กอิน)
///
/// ── วิธีเพิ่มแหล่งใหม่ (เช่น Apple Watch) ──
/// 1. สร้างคลาสที่ทำตาม protocol นี้ในโฟลเดอร์ Batteries/
/// 2. เพิ่มลงใน BatteryMonitor.defaultSources()
/// ไม่ต้องแก้หน้าจอหรือ badge เพราะทุกแหล่งคืน BatteryReading แบบเดียวกัน
@MainActor
protocol BatterySource: AnyObject {
    var kind: BatterySourceKind { get }
    var title: String { get }
    var status: BatterySourceStatus { get }
    /// ค่าล่าสุดของทุกเครื่องที่แหล่งนี้เห็นในรอบนี้
    var readings: [BatteryReading] { get }
    /// true = เครื่องที่หายไปจากรอบล่าสุดให้ลบทิ้ง (เช่น แบต Mac ที่อ่านสดตลอด)
    /// false = จำค่าล่าสุดไว้ (เช่น AirPods ที่ตัดการเชื่อมต่อเองตอนอยู่ในเคส)
    var replacesMissing: Bool { get }
    /// แหล่งเรียกเมื่อ readings หรือ status เปลี่ยน
    var onChange: (@MainActor () -> Void)? { get set }
    func start()
    func stop()
    /// มีคนเปิดหน้า Batteries ดูอยู่ → อ่านค่าถี่ขึ้นได้ (ปิดหน้าแล้วกลับไปรอบปกติ)
    func setViewing(_ viewing: Bool)
}

extension BatterySource {
    func setViewing(_ viewing: Bool) {}
}

/// อุปกรณ์ที่จับคู่ Bluetooth กับ Mac ไว้ (รวมที่ไม่ส่งค่าแบต)
struct PairedDevice: Equatable, Identifiable {
    let address: String
    let name: String
    let connected: Bool
    let symbol: String

    var id: String { address }
}
