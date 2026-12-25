import AppKit
import CoreBluetooth
import os

private let nearbyLog = Logger(subsystem: "local.mytools", category: "batteries")

/// แบตของอุปกรณ์ Apple ที่อยู่ใกล้ Mac ผ่าน Bluetooth Low Energy (ไม่ต้องต่อกับ Mac)
///
/// 1) iPhone / iPad: เชื่อมต่อสั้น ๆ แล้วอ่าน Battery Service (0x180F) และรุ่นเครื่องจาก Device Information (0x180A)
///    ซึ่งเป็นบริการมาตรฐานของ BLE จากนั้นตัดการเชื่อมต่อทันที
///    เชื่อมต่อเฉพาะ "เครื่องของเรา" = ชื่อตรงกับอุปกรณ์ที่จับคู่ Bluetooth กับ Mac ไว้ หรือที่ผู้ใช้กดเพิ่มเอง
///    ไม่ไปเชื่อมต่อเครื่องของคนอื่น
/// 2) AirPods ที่ไม่ได้ต่อกับ Mac แต่เปิดฝาเคสอยู่ใกล้ ๆ: อ่านจากสัญญาณที่หูฟังกระจายออกมา (ละเอียดทีละ 10%)
///    รูปแบบสัญญาณนี้ Apple ไม่ได้เปิดเป็น API ทางการ อาจเปลี่ยนได้ ถ้าอ่านไม่ออกจะข้ามไปเฉย ๆ
///
/// สแกน 8 วิ ทุก 60 วิ (ใช้แบต: ทุก 5 นาที) และหยุด Bluetooth ทั้งหมดตอนเครื่องหลับ / จอดับ / ล็อก
/// เพื่อไม่ให้ชิป Bluetooth ปลุกเครื่องตอนพับจอ (ดู WakeGate)
@MainActor
final class NearbySource: NSObject, ObservableObject, BatterySource {
    let kind = BatterySourceKind.bluetooth
    let title = "Bluetooth ใกล้ตัว (iPhone, iPad, AirPods เปิดฝาเคส)"
    let replacesMissing = false
    private(set) var status = BatterySourceStatus.idle
    private(set) var readings: [BatteryReading] = []
    var onChange: (@MainActor () -> Void)?

    // MARK: ใช้ในหน้าตั้งค่า

    /// เครื่องที่ผู้ใช้กดเพิ่มเอง (เก็บใน UserDefaults)
    @Published private(set) var manualNames: [String]
    /// ชื่ออุปกรณ์ที่จับคู่ไว้กับ Mac (เชื่อถือได้อัตโนมัติ)
    @Published private(set) var pairedNames: Set<String> = []
    /// อุปกรณ์ Apple มีชื่อที่อยู่ใกล้มาก แต่ยังไม่ได้เพิ่ม (ให้ผู้ใช้เลือกเพิ่ม)
    @Published private(set) var discovered: [String] = []

    func addManual(_ name: String) {
        guard !manualNames.contains(name) else { return }
        manualNames.append(name)
        saveManual()
        discovered.removeAll { $0 == name }
        startCycle()
    }

    func removeManual(_ name: String) {
        manualNames.removeAll { $0 == name }
        saveManual()
    }

    // MARK: - ภายใน

    private struct PairedAirPods { let name: String; let address: String; let productID: UInt16; let connected: Bool }

    private static let batteryService = CBUUID(string: "180F")
    private static let batteryLevel = CBUUID(string: "2A19")
    private static let infoService = CBUUID(string: "180A")
    private static let modelNumber = CBUUID(string: "2A24")
    private static let scanSeconds: TimeInterval = 8
    private static let cycleSeconds: TimeInterval = 60           // เสียบสาย
    private static let batteryCycleSeconds: TimeInterval = 300   // ใช้แบต: สแกนห่างขึ้น
    private static let nearRSSI = -65          // ใกล้พอจะเป็นของเรา (ใช้กับ AirPods และรายการแนะนำ)

    private var central: CBCentralManager?
    private var running = false
    private var timer: Timer?
    private var scanning = false
    private var gate: WakeGate?
    private var lastCycle: Date?

    /// ทำงานได้เฉพาะตอนเครื่องตื่น จอเปิด และไม่ได้ล็อก — กันไม่ให้สแกน/เชื่อมต่อตอนพับจอ
    private var canWork: Bool { running && (gate?.isActive ?? false) }

    private var pairedAirPods: [PairedAirPods] = []
    private var candidates: [UUID: CBPeripheral] = [:]
    private var queue: [CBPeripheral] = []
    private var current: CBPeripheral?
    private var currentLevel: Int?
    private var connectTimeout: DispatchWorkItem?
    private var models: [String: String]          // ชื่อเครื่อง → รุ่น (เช่น iPhone14,2) จำไว้ไม่ต้องอ่านซ้ำ
    private var nearbyDiscovered: [String: Date] = [:]
    private var lastAirPodsPublish: [String: (BatteryReading.Parts, Date)] = [:]
    private var lastError: String?

    override init() {
        let d = UserDefaults.standard
        manualNames = d.stringArray(forKey: "batteries.nearbyManual") ?? []
        models = d.dictionary(forKey: "batteries.nearbyModels") as? [String: String] ?? [:]
        super.init()
    }

    private var trustedNames: Set<String> { pairedNames.union(manualNames) }

    private func saveManual() { UserDefaults.standard.set(manualNames, forKey: "batteries.nearbyManual") }

    func start() {
        guard !running else { return }
        running = true
        gate = WakeGate { [weak self] active in
            if active { self?.resume() } else { self?.pause() }
        }
        resume()
    }

    func stop() {
        running = false
        pause()
        gate?.invalidate()
        gate = nil
        setStatus(.idle)
    }

    /// หยุดทุกอย่างที่เกี่ยวกับ Bluetooth และทิ้ง CBCentralManager ไปเลย ไม่ให้มีอะไรค้างในชิปตอนเครื่องหลับ
    private func pause() {
        timer?.invalidate()
        timer = nil
        stopScan()
        connectTimeout?.cancel()
        connectTimeout = nil
        if let current { central?.cancelPeripheralConnection(current) }
        current = nil
        currentLevel = nil
        queue = []
        candidates = [:]
        central?.delegate = nil
        central = nil
        nearbyLog.info("nearby: paused (sleep / screen off / locked)")
    }

    private func resume() {
        guard canWork, timer == nil else { return }
        if central == nil {
            // พอพร้อมแล้ว centralManagerDidUpdateState จะเรียก startCycle ให้เอง
            central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
        timer = Timer.scheduledTimer(withTimeInterval: Self.cycleSeconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 10
        startCycle()
    }

    /// เปิดหน้า Batteries ดู: ถ้าค่าเก่ากว่า 30 วิ สแกนใหม่ทันที (ไม่สแกนถี่ขึ้นต่อเนื่อง เพื่อไม่ให้กินแบต)
    func setViewing(_ viewing: Bool) {
        guard viewing else { return }
        if let lastCycle, Date().timeIntervalSince(lastCycle) < 30 { return }
        startCycle()
    }

    /// ทุก 60 วิ: เสียบสายสแกนทุกรอบ ใช้แบตสแกนทุก 5 นาที
    private func tick() {
        let every = WakeGate.onBattery ? Self.batteryCycleSeconds : Self.cycleSeconds
        if let lastCycle, Date().timeIntervalSince(lastCycle) < every - 15 { return }
        startCycle()
    }

    private func setStatus(_ s: BatterySourceStatus) {
        guard s != status else { return }
        status = s
        onChange?()
    }

    // MARK: รอบการทำงาน: อ่านรายชื่อเครื่องที่จับคู่ → สแกน → เชื่อมต่ออ่านแบตทีละเครื่อง

    private func startCycle() {
        guard canWork, !scanning, current == nil, let central else { return }
        switch CBManager.authorization {
        case .denied, .restricted:
            setStatus(.problem("ไม่ได้รับสิทธิ์ Bluetooth: เปิดที่ System Settings → Privacy & Security → Bluetooth"))
            return
        default: break
        }
        guard central.state == .poweredOn else {
            if central.state == .poweredOff { setStatus(.notApplicable("Bluetooth ปิดอยู่")) }
            else if central.state == .unsupported { setStatus(.notApplicable("เครื่องนี้ไม่รองรับ Bluetooth LE")) }
            return
        }
        DispatchQueue.global(qos: .utility).async {
            let result = BluetoothSource.runProfiler()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.beginScan(result) }
            }
        }
    }

    private func beginScan(_ profiler: Result<BluetoothSource.ProfilerResult, BluetoothSource.ProfilerError>) {
        guard canWork, !scanning, let central, central.state == .poweredOn else { return }
        if case .success(let r) = profiler {
            pairedNames = Set(r.devices.map(\.name))
            pairedAirPods = r.devices.compactMap { d in
                guard d.vendorID?.lowercased() == "0x004c", d.minorType?.contains("Head") ?? false,
                      let pid = d.productID.flatMap({ UInt16($0.lowercased().replacingOccurrences(of: "0x", with: ""), radix: 16) })
                else { return nil }
                return PairedAirPods(name: d.name, address: d.address, productID: pid, connected: d.connected)
            }
        }
        candidates = [:]
        scanning = true
        lastCycle = Date()
        // ไม่รับสัญญาณซ้ำ: แต่ละเครื่องส่งเข้ามาครั้งเดียวต่อรอบ พอสำหรับอ่านแบต และลดงานของชิป Bluetooth มาก
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.scanSeconds) { [weak self] in
            MainActor.assumeIsolated { self?.finishScan() }
        }
    }

    private func stopScan() {
        if scanning { central?.stopScan() }
        scanning = false
    }

    private func finishScan() {
        guard scanning else { return }
        stopScan()
        // รายการแนะนำ: เห็นภายใน 5 นาทีล่าสุด
        let cutoff = Date().addingTimeInterval(-300)
        nearbyDiscovered = nearbyDiscovered.filter { $0.value > cutoff && !trustedNames.contains($0.key) }
        discovered = nearbyDiscovered.keys.sorted()

        queue = Array(candidates.values)
        nearbyLog.info("nearby: scan done paired=\(self.pairedNames.count) airpods=\(self.pairedAirPods.count) candidates=\(self.queue.count) suggested=\(self.discovered.count)")
        if queue.isEmpty {
            setStatus(lastError.map { .problem($0) } ?? .ok)
        }
        connectNext()
    }

    // MARK: เชื่อมต่อทีละเครื่อง

    private func connectNext() {
        guard canWork, current == nil, let central, central.state == .poweredOn else { return }
        guard !queue.isEmpty else { return }
        let p = queue.removeFirst()
        current = p
        currentLevel = nil
        p.delegate = self
        central.connect(p)
        let timeout = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.current === p else { return }
                nearbyLog.info("nearby: timeout \(p.name ?? "?", privacy: .public)")
                self.central?.cancelPeripheralConnection(p)
                self.finishCurrent()
            }
        }
        connectTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: timeout)
    }

    private func finishCurrent() {
        connectTimeout?.cancel()
        connectTimeout = nil
        current = nil
        currentLevel = nil
        if queue.isEmpty { setStatus(lastError.map { .problem($0) } ?? .ok) }
        connectNext()
    }

    /// ได้ % แล้ว (และรู้รุ่นแล้ว หรือเครื่องไม่บอกรุ่น) → บันทึกแล้วตัดการเชื่อมต่อ
    private func completeIfReady(_ p: CBPeripheral, hasInfoService: Bool) {
        guard current === p, let level = currentLevel, let name = p.name else { return }
        let model = models[name]
        if hasInfoService && model == nil { return }   // รออ่านรุ่นก่อน
        var reading = BatteryReading(
            deviceID: "ble:" + name,
            name: name,
            kind: Self.kind(forModel: model),
            level: level,
            updatedAt: Date(),
            source: .bluetooth)
        reading.charging = estimateCharging(reading)
        reading.chargingEstimated = reading.charging != nil ? true : nil
        upsert(reading)
        lastError = nil
        central?.cancelPeripheralConnection(p)
        finishCurrent()
    }

    /// แนวโน้มของ % ต่อเครื่อง (เก็บใน UserDefaults จึงไม่หายตอนเปิดแอปใหม่)
    private struct Trend: Codable {
        var level: Int
        var changedAt: Date      // % เปลี่ยนครั้งล่าสุดเมื่อไหร่
        var seenAt: Date         // อ่านค่าได้ครั้งล่าสุดเมื่อไหร่
        var charging: Bool?
    }

    private lazy var trends: [String: Trend] = {
        guard let data = UserDefaults.standard.data(forKey: "batteries.nearbyTrends") else { return [:] }
        return (try? JSONDecoder().decode([String: Trend].self, from: data)) ?? [:]
    }()

    /// iPhone / iPad ไม่ส่งสถานะชาร์จผ่าน Bluetooth → ประมาณจากแนวโน้มของ %
    /// - เพิ่มขึ้น = ชาร์จอยู่, ลดลง = ไม่ได้ชาร์จ, เท่าเดิม = ใช้สถานะเดิม
    /// - ชาร์จอยู่แต่ % ไม่ขยับเกิน 45 นาที (และยังไม่เต็ม) = น่าจะถอดสายแล้ว
    /// - หายไปนานเกิน 60 นาที = เริ่มนับใหม่ (ระหว่างนั้นอาจเสียบหรือถอดไปแล้ว)
    /// ข้อจำกัด: เพิ่งเสียบสายจะรู้หลัง % ขึ้นอย่างน้อย 1% และที่ 100% แยกไม่ออกว่ายังเสียบอยู่ไหม
    private func estimateCharging(_ new: BatteryReading) -> Bool? {
        guard let level = new.level else { return nil }
        let now = new.updatedAt
        var trend = trends[new.deviceID] ?? Trend(level: level, changedAt: now, seenAt: now, charging: nil)
        if now.timeIntervalSince(trend.seenAt) > 60 * 60 {
            trend = Trend(level: level, changedAt: now, seenAt: now, charging: nil)
        }
        if level > trend.level {
            trend.charging = true
            trend.changedAt = now
        } else if level < trend.level {
            trend.charging = false
            trend.changedAt = now
        } else if trend.charging == true, level < 100, now.timeIntervalSince(trend.changedAt) > 45 * 60 {
            trend.charging = false
        }
        trend.level = level
        trend.seenAt = now
        trends[new.deviceID] = trend
        if let data = try? JSONEncoder().encode(trends) {
            UserDefaults.standard.set(data, forKey: "batteries.nearbyTrends")
        }
        return trend.charging
    }

    private func upsert(_ reading: BatteryReading) {
        readings.removeAll { $0.id == reading.id }
        readings.append(reading)
        status = .ok
        onChange?()
    }

    static func kind(forModel model: String?) -> BatteryDeviceKind {
        guard let model else { return .other }
        if model.hasPrefix("iPhone") { return .iphone }
        if model.hasPrefix("iPad") { return .ipad }
        if model.hasPrefix("Watch") { return .watch }
        if model.hasPrefix("AirPods") { return .airpods }
        if model.hasPrefix("Mac") { return .mac }
        return .other
    }

    // MARK: สัญญาณโฆษณาของ Apple (manufacturer data, company ID 0x004C)

    /// แยกเป็นข้อความย่อย [ชนิด: ข้อมูล] — ข้อมูลไม่ครบก็หยุดอ่านเฉย ๆ
    nonisolated static func appleMessages(_ data: Data) -> [UInt8: Data] {
        let bytes = [UInt8](data)
        guard bytes.count >= 4, bytes[0] == 0x4C, bytes[1] == 0x00 else { return [:] }
        var out: [UInt8: Data] = [:]
        var i = 2
        while i + 1 < bytes.count {
            let type = bytes[i], length = Int(bytes[i + 1])
            let start = i + 2
            guard start + length <= bytes.count else { break }
            out[type] = Data(bytes[start..<start + length])
            i = start + length
        }
        return out
    }

    /// AirPods (ชนิด 0x07): รุ่น + แบตซ้าย/ขวา/เคส ทีละ 10% (0xF = ไม่ทราบ)
    nonisolated static func airPodsInfo(_ p: Data) -> (productID: UInt16, parts: BatteryReading.Parts)? {
        let b = [UInt8](p)
        guard b.count >= 6, b[0] == 0x01 else { return nil }
        let productID = UInt16(b[1]) | UInt16(b[2]) << 8
        let status = b[3], battery = b[4], charge = b[5]
        let flipped = status & 0x20 == 0
        func level(_ nibble: UInt8) -> Int? { nibble <= 10 ? Int(nibble) * 10 : nil }
        let high = battery >> 4, low = battery & 0x0F
        // 4 บิตบนของ charge: บิต 0/1 = หูฟังกำลังชาร์จ (สลับซ้ายขวาตาม flipped), บิต 2 = เคสกำลังชาร์จ
        let flags = charge >> 4
        let parts = BatteryReading.Parts(
            left: level(flipped ? high : low),
            right: level(flipped ? low : high),
            caseLevel: level(charge & 0x0F),
            leftCharging: flags & (flipped ? 0b0010 : 0b0001) != 0,
            rightCharging: flags & (flipped ? 0b0001 : 0b0010) != 0,
            caseCharging: flags & 0b0100 != 0)
        guard parts.left != nil || parts.right != nil || parts.caseLevel != nil else { return nil }
        return (productID, parts)
    }

    private func handleAirPods(_ payload: Data, rssi: Int) {
        guard rssi >= Self.nearRSSI, let info = Self.airPodsInfo(payload) else { return }
        // จับคู่กับ AirPods ของเราที่รุ่นตรงกันเพียงคู่เดียว
        let matches = pairedAirPods.filter { $0.productID == info.productID }
        guard matches.count == 1, let mine = matches.first else { return }

        let now = Date()
        // เก็บไว้ให้ BluetoothSource เติมสถานะชาร์จ (macOS ไม่บอกสถานะชาร์จของ AirPods ที่ต่ออยู่)
        AirPodsAdvertisements.latest[mine.address] = (info.parts, now)
        // ต่อกับ Mac อยู่ → BluetoothSource อ่าน % ละเอียดกว่า ไม่ต้องเขียนทับ
        guard !mine.connected else { return }
        if let (last, date) = lastAirPodsPublish[mine.address], last == info.parts, now.timeIntervalSince(date) < 30 { return }
        lastAirPodsPublish[mine.address] = (info.parts, now)
        upsert(BatteryReading(
            deviceID: mine.address,          // ตรงกับ BluetoothSource → แถวเดียวกัน
            name: mine.name,
            kind: .airpods,
            parts: info.parts,
            updatedAt: now,
            source: .bluetooth))
    }
}

// MARK: - CoreBluetooth (เรียกบน main queue)

extension NearbySource: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            guard central === self.central else { return }   // ตัวเก่าที่ทิ้งไปตอนหลับ
            if central.state == .poweredOn { startCycle() }
            else {
                stopScan()
                current = nil
                queue = []
                switch central.state {
                case .poweredOff: setStatus(.notApplicable("Bluetooth ปิดอยู่"))
                case .unauthorized: setStatus(.problem("ไม่ได้รับสิทธิ์ Bluetooth: เปิดที่ System Settings → Privacy & Security → Bluetooth"))
                case .unsupported: setStatus(.notApplicable("เครื่องนี้ไม่รองรับ Bluetooth LE"))
                default: break
                }
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data else { return }
        let messages = Self.appleMessages(data)
        guard !messages.isEmpty else { return }
        let rssi = RSSI.intValue
        let name = peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let connectable = advertisementData[CBAdvertisementDataIsConnectable] as? Bool ?? false
        MainActor.assumeIsolated {
            guard scanning else { return }
            if let airpods = messages[0x07] {
                handleAirPods(airpods, rssi: rssi)
                return
            }
            // iPhone / iPad กระจายสัญญาณ Nearby Info (0x10) และเชื่อมต่อได้
            guard messages[0x10] != nil, connectable, let name, rssi != 127 else { return }
            if trustedNames.contains(name) {
                candidates[peripheral.identifier] = peripheral
            } else if rssi >= Self.nearRSSI {
                nearbyDiscovered[name] = Date()
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            peripheral.discoverServices([Self.batteryService, Self.infoService])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            nearbyLog.info("nearby: connect failed \(peripheral.name ?? "?", privacy: .public) \(error?.localizedDescription ?? "", privacy: .public)")
            if current === peripheral { finishCurrent() }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            if current === peripheral { finishCurrent() }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            let services = peripheral.services ?? []
            guard services.contains(where: { $0.uuid == Self.batteryService }) else {
                // เครื่องนี้ไม่บอกแบตผ่าน BLE
                nearbyLog.info("nearby: no battery service on \(peripheral.name ?? "?", privacy: .public)")
                central?.cancelPeripheralConnection(peripheral)
                finishCurrent()
                return
            }
            for service in services {
                if service.uuid == Self.batteryService {
                    peripheral.discoverCharacteristics([Self.batteryLevel], for: service)
                } else if service.uuid == Self.infoService, models[peripheral.name ?? ""] == nil {
                    peripheral.discoverCharacteristics([Self.modelNumber], for: service)
                }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            for ch in service.characteristics ?? [] where ch.uuid == Self.batteryLevel || ch.uuid == Self.modelNumber {
                peripheral.readValue(for: ch)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            let hasInfo = peripheral.services?.contains { $0.uuid == Self.infoService } ?? false
            guard error == nil, let value = characteristic.value else {
                if characteristic.uuid == Self.modelNumber, let name = peripheral.name {
                    models[name] = "?"   // อ่านรุ่นไม่ได้ ไม่ต้องรออีก
                }
                completeIfReady(peripheral, hasInfoService: hasInfo)
                return
            }
            if characteristic.uuid == Self.batteryLevel, let byte = value.first, byte <= 100 {
                currentLevel = Int(byte)
            } else if characteristic.uuid == Self.modelNumber, let name = peripheral.name {
                models[name] = String(data: value, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters) ?? "?"
                UserDefaults.standard.set(models, forKey: "batteries.nearbyModels")
            }
            completeIfReady(peripheral, hasInfoService: hasInfo)
        }
    }
}
