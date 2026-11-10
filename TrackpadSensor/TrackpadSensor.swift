import Foundation
import os

/// ดูได้ด้วย: log stream --predicate 'subsystem == "local.mytools" AND category == "trackpad"'
private let trackpadLog = Logger(subsystem: "local.mytools", category: "trackpad")

/// นิ้วหนึ่งนิ้วในเฟรมล่าสุด
struct TrackpadTouch: Identifiable, Equatable {
    /// สถานะการสัมผัสตามที่ MultitouchSupport รายงาน
    enum Phase: Int32 {
        case notTouching = 0, starting, hovering, making, touching, breaking, lingering, leaving

        var title: String {
            switch self {
            case .notTouching: "ไม่แตะ"
            case .starting: "เริ่ม"
            case .hovering: "ลอยเหนือ"
            case .making: "กำลังแตะ"
            case .touching: "แตะอยู่"
            case .breaking: "กำลังยก"
            case .lingering: "ค้าง"
            case .leaving: "ออก"
            }
        }
    }

    var id: String { "\(device)-\(identifier)" }
    let device: Int          // ลำดับใน TrackpadSensor.devices
    let identifier: Int32
    let phaseRaw: Int32
    let x: Float             // 0...1 ซ้าย → ขวา
    let y: Float             // 0...1 ล่าง → บน
    let pressure: Float      // แรงกดดิบ (ยังไม่ calibrate)
    let capacitance: Float   // ขนาดพื้นที่สัมผัส (zTotal) — 0 = ไม่เจอนิ้ว
    let density: Float

    var phase: TrackpadTouch.Phase? { Phase(rawValue: phaseRaw) }
    /// แตะอยู่จริง (อ่านแรงกดได้)
    var isTouching: Bool { phase == .making || phase == .touching }
}

struct TrackpadDevice: Identifiable {
    let id: Int
    let builtIn: Bool
    let supportsForce: Bool?   // nil = ระบบไม่บอก
    let familyID: Int32

    var title: String { builtIn ? "แทร็กแพดในตัว" : "แทร็กแพดภายนอก" }
}

/// บริการกลาง: อ่านข้อมูลนิ้วจากแทร็กแพด (ตำแหน่ง, แรงกด, สถานะ) ผ่าน framework ภายใน MultitouchSupport
/// เครื่องมือที่ต้องใช้เรียก acquire("ชื่อ") แล้ว release("ชื่อ") เมื่อเลิกใช้ — เปิดอ่านเฉพาะตอนมีคนใช้อย่างน้อยหนึ่งราย
/// ถ้าเรียก framework ไม่ได้ (เช่น macOS เปลี่ยน API) จะรายงานใน health/problem ไม่ crash
@MainActor
final class TrackpadSensor: ObservableObject {
    enum Health { case idle, running, limited, unavailable }

    @Published private(set) var devices: [TrackpadDevice] = []
    @Published private(set) var touches: [TrackpadTouch] = []
    @Published private(set) var framesPerSecond = 0
    @Published private(set) var isRunning = false
    @Published private(set) var problem: String?
    @Published private(set) var clients: Set<String> = []

    private var deviceList: CFArray?          // ต้องถือไว้ตลอดที่อ่าน (device อยู่ในนี้)
    private var running: [MTDeviceRef] = []
    private var publisher: Timer?
    private var frameCounter = 0
    private var lastRateUpdate = Date()

    init() {
        refreshDevices()
    }

    var health: Health {
        if MultitouchAPI.shared == nil || devices.isEmpty { return .unavailable }
        if !hasForceTouch { return .limited }
        return isRunning ? .running : .idle
    }

    var statusText: String {
        if let problem { return problem }
        switch health {
        case .unavailable: return "อ่านแทร็กแพดไม่ได้"
        case .limited: return "ไม่พบแทร็กแพด Force Touch — อ่านแรงกดไม่ได้"
        case .running: return "กำลังอ่าน (\(framesPerSecond) เฟรม/วิ)"
        case .idle: return "พร้อม (ยังไม่ได้อ่าน)"
        }
    }

    var hasForceTouch: Bool { devices.contains { $0.supportsForce != false } }

    // MARK: - ผู้ใช้บริการ

    func acquire(_ client: String) {
        clients.insert(client)
        if !isRunning { start() }
    }

    func release(_ client: String) {
        clients.remove(client)
        if clients.isEmpty { stop() }
    }

    // MARK: - เริ่ม/หยุด

    private func refreshDevices() {
        guard let api = MultitouchAPI.shared else {
            problem = MultitouchAPI.loadError ?? "เรียก MultitouchSupport ไม่ได้"
            devices = []
            return
        }
        deviceList = api.createList?().map { $0.takeRetainedValue() }
        let refs = deviceRefs()
        devices = refs.enumerated().map { index, ref in
            var family: Int32 = 0
            _ = api.familyID?(ref, &family)
            return TrackpadDevice(id: index, builtIn: api.isBuiltIn?(ref) ?? false,
                                  supportsForce: api.supportsForce?(ref), familyID: family)
        }
        problem = devices.isEmpty ? "ไม่พบแทร็กแพด" : nil
    }

    private func deviceRefs() -> [MTDeviceRef] {
        guard let deviceList else { return [] }
        return (0..<CFArrayGetCount(deviceList)).compactMap {
            CFArrayGetValueAtIndex(deviceList, $0).map { UnsafeMutableRawPointer(mutating: $0) }
        }
    }

    private func start() {
        refreshDevices()   // เผื่อเพิ่งต่อ Magic Trackpad
        guard let api = MultitouchAPI.shared, !devices.isEmpty else { return }
        let refs = deviceRefs()
        TouchInbox.shared.reset(devices: refs)
        for ref in refs {
            api.register(ref, contactCallback)
            api.start(ref, 0)
        }
        running = refs
        isRunning = true
        frameCounter = 0
        lastRateUpdate = Date()
        // ข้อมูลมาราว 90–120 ครั้ง/วิ จากเธรดของระบบ → ส่งให้หน้าจอ 30 ครั้ง/วิ พอ
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.publish() }
        }
        RunLoop.main.add(timer, forMode: .common)
        publisher = timer
        trackpadLog.notice("start: \(refs.count) device(s) clients=\(self.clients.joined(separator: ","), privacy: .public)")
    }

    private func stop() {
        guard isRunning, let api = MultitouchAPI.shared else { return }
        for ref in running {
            api.unregister(ref, contactCallback)
            api.stop(ref)
        }
        running = []
        publisher?.invalidate()
        publisher = nil
        TouchInbox.shared.reset(devices: [])
        isRunning = false
        touches = []
        framesPerSecond = 0
        trackpadLog.notice("stop")
    }

    private func publish() {
        let (latest, frames) = TouchInbox.shared.drain()
        if latest != touches { touches = latest }
        frameCounter += frames
        let elapsed = Date().timeIntervalSince(lastRateUpdate)
        if elapsed >= 1 {
            framesPerSecond = Int(Double(frameCounter) / elapsed)
            frameCounter = 0
            lastRateUpdate = Date()
        }
    }
}

// MARK: - MultitouchSupport (framework ภายในของ Apple — เรียกผ่าน dlopen/dlsym ไม่ต้องลิงก์ตอน build)
//
// ไม่มีเอกสารจาก Apple: ชื่อฟังก์ชันและ layout ของข้อมูลนิ้วอาจเปลี่ยนได้หลังอัปเดต macOS
// ถ้าเรียกไม่ได้จะรายงานผ่าน health/problem แทนการ crash

typealias MTDeviceRef = UnsafeMutableRawPointer
private typealias MTContactCallback = @convention(c) (MTDeviceRef?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32

/// ฟังก์ชันที่ใช้จาก MultitouchSupport — ตัวที่จำเป็นต้องมีครบ ไม่งั้นถือว่าใช้ไม่ได้
private struct MultitouchAPI: @unchecked Sendable {
    typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    typealias Register = @convention(c) (MTDeviceRef, MTContactCallback) -> Void
    typealias Start = @convention(c) (MTDeviceRef, Int32) -> Void
    typealias Stop = @convention(c) (MTDeviceRef) -> Void
    typealias BoolQuery = @convention(c) (MTDeviceRef) -> Bool
    typealias FamilyID = @convention(c) (MTDeviceRef, UnsafeMutablePointer<Int32>) -> Int32

    let createList: CreateList?
    let register: Register
    let unregister: Register
    let start: Start
    let stop: Stop
    let isBuiltIn: BoolQuery?
    let supportsForce: BoolQuery?
    let familyID: FamilyID?

    static let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
    nonisolated(unsafe) static var loadError: String?
    static let shared: MultitouchAPI? = load()

    private static func load() -> MultitouchAPI? {
        guard let handle = dlopen(path, RTLD_NOW) else {
            loadError = "เปิด MultitouchSupport ไม่ได้ (macOS อาจเปลี่ยน API)"
            trackpadLog.error("dlopen failed: \(String(cString: dlerror()), privacy: .public)")
            return nil
        }
        func symbol<T>(_ name: String, _ type: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: type) }
        }
        guard let register = symbol("MTRegisterContactFrameCallback", Register.self),
              let unregister = symbol("MTUnregisterContactFrameCallback", Register.self),
              let start = symbol("MTDeviceStart", Start.self),
              let stop = symbol("MTDeviceStop", Stop.self),
              let createList = symbol("MTDeviceCreateList", CreateList.self) else {
            loadError = "MultitouchSupport ไม่มีฟังก์ชันที่ต้องใช้ (macOS อาจเปลี่ยน API)"
            trackpadLog.error("missing symbols")
            return nil
        }
        return MultitouchAPI(createList: createList, register: register, unregister: unregister,
                             start: start, stop: stop,
                             isBuiltIn: symbol("MTDeviceIsBuiltIn", BoolQuery.self),
                             supportsForce: symbol("MTDeviceSupportsForce", BoolQuery.self),
                             familyID: symbol("MTDeviceGetFamilyID", FamilyID.self))
    }
}

/// เรียกจากเธรดของ MultitouchSupport ทุกเฟรม — ต้องเร็วและไม่แตะ main
private let contactCallback: MTContactCallback = { device, data, count, _, _ in
    TouchInbox.shared.ingest(device: device, data: data, count: Int(count))
    return 0
}

/// ที่พักข้อมูลระหว่างเธรดของระบบกับ main (ล็อคไว้)
private final class TouchInbox: @unchecked Sendable {
    static let shared = TouchInbox()

    // โครงสร้างนิ้วหนึ่งนิ้ว (C struct ขนาด 96 ไบต์) — อ่านตาม offset แทนการประกาศ struct
    // เพราะ Swift ไม่รับประกัน layout ให้ตรงกับ C
    private static let stride = 96
    private static let maxFingers = 20     // กันอ่านเลยขอบถ้าค่า count แปลก

    private let lock = NSLock()
    private var indexByDevice: [Int: Int] = [:]
    private var latest: [Int: [TrackpadTouch]] = [:]
    private var frames = 0

    func reset(devices: [MTDeviceRef]) {
        lock.lock(); defer { lock.unlock() }
        indexByDevice = Dictionary(uniqueKeysWithValues: devices.enumerated().map { (Int(bitPattern: $0.element), $0.offset) })
        latest = [:]
        frames = 0
    }

    func ingest(device: MTDeviceRef?, data: UnsafeMutableRawPointer?, count: Int) {
        let key = Int(bitPattern: device)
        var list: [TrackpadTouch] = []
        lock.lock()
        let index = indexByDevice[key]
        lock.unlock()
        guard let index else { return }

        if let data, count > 0, count <= Self.maxFingers {
            list.reserveCapacity(count)
            for i in 0..<count {
                let p = data + i * Self.stride
                list.append(TrackpadTouch(
                    device: index,
                    identifier: p.load(fromByteOffset: 16, as: Int32.self),
                    phaseRaw: p.load(fromByteOffset: 20, as: Int32.self),
                    x: p.load(fromByteOffset: 32, as: Float.self),
                    y: p.load(fromByteOffset: 36, as: Float.self),
                    pressure: p.load(fromByteOffset: 52, as: Float.self),
                    capacitance: p.load(fromByteOffset: 48, as: Float.self),
                    density: p.load(fromByteOffset: 92, as: Float.self)))
            }
        }

        lock.lock()
        latest[index] = list
        frames += 1
        lock.unlock()
    }

    /// นิ้วล่าสุดของทุกอุปกรณ์ + จำนวนเฟรมที่เข้ามาตั้งแต่ครั้งก่อน
    func drain() -> ([TrackpadTouch], Int) {
        lock.lock(); defer { lock.unlock() }
        let all = latest.keys.sorted().flatMap { latest[$0] ?? [] }
        let count = frames
        frames = 0
        return (all, count)
    }
}
