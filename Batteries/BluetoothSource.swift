import AppKit
import CoreBluetooth
import os

/// ดูได้ด้วย: log stream --predicate 'subsystem == "local.mytools" AND category == "batteries"'
private let batteryLog = Logger(subsystem: "local.mytools", category: "batteries")

/// แบตของอุปกรณ์ Bluetooth ที่ต่อกับ Mac อยู่ (AirPods ซ้าย/ขวา/เคส, เมาส์, คีย์บอร์ด ฯลฯ)
///
/// อ่านจาก `system_profiler SPBluetoothDataType -json` ซึ่งเป็นเครื่องมือของ Apple ที่มากับทุกเครื่อง
/// ชื่อช่องข้อมูล (device_batteryLevelLeft ฯลฯ) ไม่ใช่ API ทางการ อาจเปลี่ยนได้หลังอัปเดต macOS
/// ถ้าอ่านไม่ได้จะแจ้งสถานะ ไม่ crash
///
/// AirPods ตัดการเชื่อมต่อเองตอนอยู่ในเคสปิดฝา → replacesMissing = false (จำค่าล่าสุดไว้)
/// สแกนทุก 30 วิ และหยุดตอนเครื่องหลับ
@MainActor
final class BluetoothSource: NSObject, BatterySource {
    let kind = BatterySourceKind.bluetooth
    let title = "Bluetooth (อุปกรณ์ที่ต่อกับ Mac)"
    let replacesMissing = false
    private(set) var status = BatterySourceStatus.idle
    private(set) var readings: [BatteryReading] = []
    var onChange: (@MainActor () -> Void)?

    /// อุปกรณ์ที่จับคู่ไว้ทั้งหมด ทั้งที่ต่ออยู่และไม่ได้ต่อ (หน้า Batteries แท็บ ตอนนี้/ทั้งหมด)
    private(set) var paired: [PairedDevice] = []

    private static let normalInterval: TimeInterval = 30
    private static let viewingInterval: TimeInterval = 5   // เปิดหน้า Batteries ดูอยู่: เกือบเรียลไทม์
    private var viewing = false
    private var timer: Timer?
    private var running = false
    private var busy = false
    private var central: CBCentralManager?          // สร้างเพื่อขอสิทธิ์ Bluetooth เท่านั้น
    private var gate: WakeGate?

    func start() {
        guard !running else { return }
        running = true
        requestPermissionIfNeeded()
        // หยุดตอนเครื่องหลับ / จอดับ / ล็อก ไม่มีใครดูอยู่แล้ว
        gate = WakeGate { [weak self] active in
            if active { self?.resumeTimer() } else { self?.pauseTimer() }
        }
        resumeTimer()
    }

    func stop() {
        running = false
        pauseTimer()
        gate?.invalidate()
        gate = nil
        status = .idle
    }

    private func pauseTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func resumeTimer() {
        guard running, gate?.isActive ?? false, timer == nil else { return }
        let interval = viewing ? Self.viewingInterval : Self.normalInterval
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer?.tolerance = interval / 3
        refresh()
    }

    func setViewing(_ viewing: Bool) {
        guard viewing != self.viewing else { return }
        self.viewing = viewing
        pauseTimer()
        resumeTimer()
    }

    // MARK: สิทธิ์ Bluetooth

    /// build ใหม่แบบ ad-hoc อาจทำให้สิทธิ์หาย จึงเช็กทุกรอบ
    private var permissionProblem: String? {
        switch CBManager.authorization {
        case .denied: "ไม่ได้รับสิทธิ์ Bluetooth: เปิดที่ System Settings → Privacy & Security → Bluetooth"
        case .restricted: "เครื่องนี้ถูกจำกัดการใช้ Bluetooth"
        default: nil
        }
    }

    private func requestPermissionIfNeeded() {
        guard CBManager.authorization == .notDetermined, central == nil else { return }
        // การสร้าง CBCentralManager ทำให้ระบบถามสิทธิ์ (ยังไม่สแกนอะไร)
        central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")!)
    }

    // MARK: อ่านค่า

    func refresh() {
        if let problem = permissionProblem {
            publish(nil, .problem(problem))
            return
        }
        guard !busy else { return }
        busy = true
        DispatchQueue.global(qos: .utility).async {
            let result = Self.runProfiler()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.busy = false
                    self.handle(result)
                }
            }
        }
    }

    private func handle(_ result: Result<ProfilerResult, ProfilerError>) {
        switch result {
        case .failure(let error):
            batteryLog.error("bluetooth: \(error.text, privacy: .public)")
            publish(nil, .problem(error.text))
        case .success(let r):
            let now = Date()
            let list = r.devices.filter(\.connected).compactMap { reading(from: $0, now: now) }
            batteryLog.info("bluetooth: powered=\(r.powered) paired=\(r.devices.count) connected=\(r.devices.filter(\.connected).count) withBattery=\(list.count) auth=\(CBManager.authorization.rawValue)")
            paired = r.powered ? r.devices.map {
                PairedDevice(address: $0.address, name: $0.name, connected: $0.connected,
                             symbol: Self.symbol(for: $0.minorType) ?? "dot.radiowaves.left.and.right")
            } : []
            if !r.powered {
                publish([], .notApplicable("Bluetooth ปิดอยู่"))
            } else {
                publish(list, .ok)
            }
        }
    }

    private func reading(from d: ProfilerDevice, now: Date) -> BatteryReading? {
        let left = d.left, right = d.right
        // เคสที่ไม่ได้ส่งค่ามารอบนี้: BatteryMonitor ใช้ค่าเดิมที่จำไว้ต่อให้เอง
        let hasBuds = left != nil || right != nil || d.caseLevel != nil
        guard hasBuds || d.main != nil else { return nil }   // อุปกรณ์ที่ไม่ส่งค่าแบต ไม่ต้องแสดง

        let isAppleHeadphones = d.vendorID?.lowercased() == "0x004c" && (d.minorType?.contains("Head") ?? false)
        var r = BatteryReading(
            deviceID: d.address,
            name: d.name,
            kind: isAppleHeadphones || hasBuds ? .airpods : .other,
            level: hasBuds ? nil : d.main,
            updatedAt: now,
            source: .bluetooth)
        if hasBuds {
            var parts = BatteryReading.Parts(left: left, right: right, caseLevel: d.caseLevel)
            // สถานะชาร์จ: macOS ไม่บอก แต่สัญญาณที่หูฟังกระจายออกมาบอก (NearbySource เก็บไว้ให้)
            if let advert = AirPodsAdvertisements.recent(d.address, now: now) {
                parts.leftCharging = advert.leftCharging
                parts.rightCharging = advert.rightCharging
                parts.caseCharging = advert.caseCharging
                if parts.caseLevel == nil { parts.caseLevel = advert.caseLevel }
            }
            r.parts = parts
        }
        if r.kind == .other { r.symbol = Self.symbol(for: d.minorType) }
        return r
    }

    private func publish(_ new: [BatteryReading]?, _ newStatus: BatterySourceStatus) {
        if let new { readings = new }
        status = newStatus
        onChange?()
    }

    private static func symbol(for minorType: String?) -> String? {
        switch minorType?.lowercased() ?? "" {
        case let t where t.contains("mouse"): "computermouse"
        case let t where t.contains("keyboard"): "keyboard"
        case let t where t.contains("trackpad"): "rectangle.and.hand.point.up.left"
        case let t where t.contains("head"): "headphones"
        case let t where t.contains("speaker"): "hifispeaker"
        case let t where t.contains("gamepad"), let t where t.contains("game"): "gamecontroller"
        default: nil
        }
    }

    // MARK: - system_profiler (เรียกจากคิวเบื้องหลัง)

    struct ProfilerDevice {
        var name: String
        var address: String
        var connected: Bool
        var vendorID: String?
        var productID: String?
        var minorType: String?
        var left: Int?
        var right: Int?
        var caseLevel: Int?
        var main: Int?
    }

    struct ProfilerResult {
        var powered: Bool
        var devices: [ProfilerDevice]
    }

    enum ProfilerError: Error {
        case launch(String), timeout, badOutput

        var text: String {
            switch self {
            case .launch(let s): "เรียก system_profiler ไม่ได้ (\(s))"
            case .timeout: "system_profiler ไม่ตอบ"
            case .badOutput: "รูปแบบข้อมูล Bluetooth เปลี่ยนไป (macOS อาจอัปเดต) อ่านแบตไม่ได้"
            }
        }
    }

    nonisolated static func runProfiler() -> Result<ProfilerResult, ProfilerError> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["SPBluetoothDataType", "-json", "-detailLevel", "basic"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return .failure(.launch(error.localizedDescription)) }

        // กันค้าง: เกิน 15 วิให้ยกเลิก
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: deadline)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        if process.terminationReason == .uncaughtSignal { return .failure(.timeout) }
        return parse(data)
    }

    /// อ่านแบบยืดหยุ่น: ช่องไหนหายก็ข้าม ขอแค่โครงหลักยังอยู่
    nonisolated static func parse(_ data: Data) -> Result<ProfilerResult, ProfilerError> {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let controllers = root["SPBluetoothDataType"] as? [[String: Any]] else { return .failure(.badOutput) }

        var powered = false
        var devices: [ProfilerDevice] = []
        for controller in controllers {
            if let props = controller["controller_properties"] as? [String: Any],
               let state = props["controller_state"] as? String {
                powered = powered || state.lowercased().contains("on")
            } else {
                powered = true   // ไม่รู้สถานะ ถือว่าเปิด
            }
            // device_connected / device_not_connected = [ { "ชื่อ": { รายละเอียด } }, ... ]
            for (listKey, connected) in [("device_connected", true), ("device_not_connected", false)] {
              for entry in controller[listKey] as? [[String: Any]] ?? [] {
                for (name, value) in entry {
                    guard let info = value as? [String: Any] else { continue }
                    let address = info["device_address"] as? String ?? name
                    devices.append(ProfilerDevice(
                        name: name,
                        address: address,
                        connected: connected,
                        vendorID: info["device_vendorID"] as? String,
                        productID: info["device_productID"] as? String,
                        minorType: info["device_minorType"] as? String,
                        left: percent(info["device_batteryLevelLeft"]),
                        right: percent(info["device_batteryLevelRight"]),
                        caseLevel: percent(info["device_batteryLevelCase"]),
                        main: percent(info["device_batteryLevelMain"] ?? info["device_batteryLevel"])))
                }
              }
            }
        }
        return .success(ProfilerResult(powered: powered, devices: devices))
    }

    /// "77%" / 77 → 77 (นอกช่วง 0–100 ถือว่าไม่มีค่า)
    nonisolated private static func percent(_ value: Any?) -> Int? {
        let n: Int?
        if let s = value as? String { n = Int(s.trimmingCharacters(in: CharacterSet(charactersIn: "% "))) }
        else { n = value as? Int }
        guard let n, (0...100).contains(n) else { return nil }
        return n
    }
}

extension BluetoothSource: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        // ได้/ไม่ได้สิทธิ์แล้ว → ทิ้งตัวขอสิทธิ์ (ไม่ต้องค้างไว้) แล้วอ่านใหม่ทันที
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if CBManager.authorization != .notDetermined, let c = self.central {
                    c.delegate = nil
                    self.central = nil
                }
                if self.gate?.isActive ?? false { self.refresh() }
            }
        }
    }
}
