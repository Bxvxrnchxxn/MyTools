import Foundation
import AppKit
import Combine
import os

private let scaleLog = Logger(subsystem: "local.mytools", category: "trackpadscale")

/// เครื่องชั่งบนแทร็กแพด — ใช้ข้อมูลจาก TrackpadSensor
/// แทร็กแพดส่งค่าแรงกดเฉพาะตอนเจอนิ้ว (สัมผัสแบบ capacitive) จึงต้องแตะนิ้วค้างไว้:
///   แตะนิ้ว → นิ่ง 1 วิ → ตั้งศูนย์เอง → วางของ → ขึ้นน้ำหนัก
@MainActor
final class TrackpadScale: ObservableObject {
    enum Phase { case off, noFinger, settling, ready }
    enum Health { case idle, running, limited, unavailable }

    enum Unit: String, CaseIterable {
        case grams = "g"
        case ounces = "oz"
    }

    static let gramsPerOunce = 28.349523125

    // MARK: การตั้งค่า (เก็บใน UserDefaults)

    @Published var unit: Unit { didSet { store(unit.rawValue, "unit") } }
    @Published var maxGrams: Double { didSet { store(maxGrams, "maxGrams") } }
    /// ตัวคูณแก้ค่า (น้ำหนักจริง ÷ ค่าดิบ) — 1 = ยังไม่ได้ calibrate
    @Published private(set) var calibration: Double { didSet { store(calibration, "calibration") } }
    @Published var blockClicks: Bool { didSet { store(blockClicks, "blockClicks"); if !blockClicks { unlock(suppress: false) } } }

    // MARK: สถานะ

    @Published private(set) var phase: Phase = .off
    @Published private(set) var grams: Double?        // น้ำหนักสุทธิ (calibrate แล้ว) — nil = อ่านไม่ได้
    @Published private(set) var rawNet: Double?       // ค่าดิบสุทธิ (ยังไม่คูณ calibration) ใช้ตอน calibrate
    @Published private(set) var stable = false
    @Published private(set) var held: Double?
    @Published private(set) var locked = false
    @Published private(set) var hasAccessibility = Accessibility.isTrusted
    @Published private(set) var lastEvent: String?

    let sensor: TrackpadSensor
    private let blocker = ClickBlocker()
    private var views: Set<String> = []
    private var subscription: AnyCancellable?
    private var samples: [(time: Date, value: Double)] = []
    private var tare: Double?
    private var stableSince: Date?
    private var anchor: (id: Int32, x: Float, y: Float)?
    private var lockSuppressed = false      // ขยับนิ้ว/กด Esc แล้ว — ไม่ล็อคซ้ำจนกว่าจะยกนิ้วแล้วแตะใหม่
    private var lockedAt: Date?
    private var overloadWarned = false
    private var housekeeping: Timer?

    // ค่าคงที่ของการวัด
    private let settleTime: TimeInterval = 1.0       // นิ่งเท่านี้จึงตั้งศูนย์
    private let averageWindow: TimeInterval = 0.5    // moving average
    private let stableWindow: TimeInterval = 0.8
    private let stableTolerance = 1.5                // กรัม: แกว่งไม่เกินนี้ถือว่านิ่ง
    private let zeroBand = 2.0                       // กรัม: ใกล้ 0 และนิ่งนาน → ปรับศูนย์ตามแรงนิ้วที่เปลี่ยน
    private let zeroTrackTime: TimeInterval = 2.0
    private let moveLimit: Float = 0.05              // นิ้วขยับเกินนี้ (สัดส่วนของแทร็กแพด) = ตั้งใจใช้เมาส์ → ปลดล็อค
    private let maxLockTime: TimeInterval = 300

    init(sensor: TrackpadSensor) {
        self.sensor = sensor
        let d = UserDefaults.standard
        func value<T>(_ key: String, _ fallback: T) -> T { d.object(forKey: "trackpadscale." + key) as? T ?? fallback }
        unit = Unit(rawValue: value("unit", Unit.grams.rawValue)) ?? .grams
        maxGrams = value("maxGrams", 1000)
        calibration = value("calibration", 1.0)
        blockClicks = value("blockClicks", true)
        blocker.onEscape = { [weak self] in
            self?.unlock(suppress: true)
            self?.lastEvent = "กด Esc แล้ว — ปลดล็อคเมาส์ (ยกนิ้วแล้วแตะใหม่เพื่อล็อคอีกครั้ง)"
        }
        housekeeping = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPermissions() }
        }
    }

    // MARK: - สถานะรวม

    var health: Health {
        switch sensor.health {
        case .unavailable: return .unavailable
        case .limited: return .limited
        default: break
        }
        if blockClicks && !hasAccessibility { return .limited }
        return phase == .off ? .idle : .running
    }

    var statusText: String {
        switch sensor.health {
        case .unavailable, .limited: return sensor.statusText
        default: break
        }
        if blockClicks && !hasAccessibility { return "ไม่ได้สิทธิ์ Accessibility — บล็อกคลิกไม่ได้" }
        switch phase {
        case .off: return "พร้อม"
        case .noFinger: return "แตะนิ้วเบา ๆ ค้างไว้ที่มุมแทร็กแพด"
        case .settling: return "กำลังตั้งศูนย์… วางนิ้วนิ่ง ๆ"
        case .ready: return locked ? "กำลังชั่ง · บล็อกคลิกอยู่ (ขยับนิ้วหรือกด Esc เพื่อปลด)" : "กำลังชั่ง"
        }
    }

    var isCalibrated: Bool { abs(calibration - 1) > 0.0001 }
    var isOverloaded: Bool { (grams ?? 0) > maxGrams }

    /// ค่าที่แสดง (ค้างไว้ถ้ากด Hold)
    var displayGrams: Double? { held ?? grams }

    func format(_ grams: Double?) -> String {
        guard let grams else { return "—" }
        switch unit {
        case .grams:
            let v = abs(grams) < 0.3 ? 0 : grams
            return String(format: "%.1f", v)
        case .ounces:
            let v = grams / Self.gramsPerOunce
            return String(format: "%.2f", abs(v) < 0.01 ? 0 : v)
        }
    }

    // MARK: - เปิด/ปิด (ตามหน้าที่เปิดอยู่)

    /// หน้าที่ต้องใช้ค่าชั่งเรียกตอนเปิด — หน้าแรกที่เปิดจะเริ่มอ่านแทร็กแพด
    func activate(_ view: String) {
        views.insert(view)
        guard subscription == nil else { return }
        refreshPermissions()
        sensor.acquire("trackpadscale")
        phase = .noFinger
        subscription = sensor.$touches.sink { [weak self] touches in
            MainActor.assumeIsolated { self?.process(touches) }
        }
        scaleLog.notice("activate")
    }

    /// หน้าสุดท้ายปิด = หยุดอ่าน + ปลดล็อคเมาส์
    func deactivate(_ view: String) {
        views.remove(view)
        guard views.isEmpty, subscription != nil else { return }
        subscription = nil
        unlock(suppress: false)
        sensor.release("trackpadscale")
        resetMeasurement()
        phase = .off
        held = nil
        scaleLog.notice("deactivate")
    }

    func refreshPermissions() {
        hasAccessibility = Accessibility.isTrusted
    }

    // MARK: - คำสั่ง

    /// ตั้งศูนย์ใหม่ (เช่น หักน้ำหนักภาชนะ) — รอให้แรงจากการคลิกปุ่มหายก่อน
    func tareNow() {
        lastEvent = "กำลังตั้งศูนย์…"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, self.phase == .ready, let avg = self.average() else {
                self?.lastEvent = "ตั้งศูนย์ไม่ได้ — ต้องแตะนิ้วไว้"
                return
            }
            self.tare = avg
            self.held = nil
            self.lastEvent = "ตั้งศูนย์แล้ว"
        }
    }

    func toggleHold() {
        held = held == nil ? grams : nil
    }

    func copyValue() {
        guard let value = displayGrams else { return }
        let text = "\(format(value)) \(unit.rawValue)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        lastEvent = "ก็อป \(text) แล้ว"
    }

    /// actualGrams = น้ำหนักจริงของของที่วางอยู่ — ใช้ค่าดิบสุทธิตอนนี้คำนวณตัวคูณ
    func calibrate(actualGrams: Double) -> String? {
        guard let raw = rawNet else { return "ยังอ่านค่าไม่ได้ — แตะนิ้วไว้ รอตั้งศูนย์ แล้ววางของ" }
        guard raw > 5 else { return "ค่าที่อ่านได้น้อยเกินไป — ใช้ของที่หนักกว่านี้ (แนะนำ 50–500 กรัม)" }
        guard actualGrams > 0 else { return "ใส่น้ำหนักจริงมากกว่า 0" }
        let factor = actualGrams / raw
        guard (0.2...5).contains(factor) else {
            return String(format: "ตัวคูณ %.2f ผิดปกติ — ตรวจว่าแตะนิ้วไว้และวางของนิ่งแล้ว", factor)
        }
        calibration = factor
        lastEvent = String(format: "Calibrate แล้ว (ตัวคูณ %.3f)", factor)
        return nil
    }

    func resetCalibration() {
        calibration = 1
        lastEvent = "รีเซ็ต calibration แล้ว"
    }

    // MARK: - ประมวลผล

    private func process(_ touches: [TrackpadTouch]) {
        let touching = touches.filter(\.isTouching)
        let now = Date()

        guard !touching.isEmpty else {
            if phase != .noFinger {
                resetMeasurement()
                phase = .noFinger
            }
            lockSuppressed = false     // ยกนิ้วแล้ว — แตะใหม่ล็อคได้อีก
            unlock(suppress: false)
            return
        }

        let total = Double(touching.reduce(0) { $0 + $1.pressure })
        samples.append((now, total))
        samples.removeAll { now.timeIntervalSince($0.time) > max(stableWindow, averageWindow) + 0.2 }

        let window = samples.filter { now.timeIntervalSince($0.time) <= stableWindow }
        let range = (window.map(\.value).max() ?? 0) - (window.map(\.value).min() ?? 0)
        let covered = window.first.map { now.timeIntervalSince($0.time) } ?? 0
        stable = covered >= stableWindow * 0.75 && range * calibration <= stableTolerance
        stableSince = stable ? (stableSince ?? now) : nil
        let stableFor = stableSince.map { now.timeIntervalSince($0) } ?? 0

        switch phase {
        case .off:
            return
        case .noFinger:
            phase = .settling
            anchor = touching.first.map { ($0.identifier, $0.x, $0.y) }
        case .settling:
            if stableFor >= settleTime, let avg = average() {
                tare = avg
                phase = .ready
                anchor = touching.first.map { ($0.identifier, $0.x, $0.y) }
                lastEvent = nil
                lockIfNeeded()
            }
        case .ready:
            break
        }

        guard phase == .ready, let tare, let avg = average() else {
            grams = nil
            rawNet = nil
            return
        }

        // นิ้วหลักขยับ = ผู้ใช้จะใช้เมาส์ → ปลดล็อค และตั้งศูนย์ใหม่เมื่อนิ่ง
        if let anchor {
            let finger = touching.first { $0.identifier == anchor.id }
            let moved = finger.map { hypot($0.x - anchor.x, $0.y - anchor.y) > moveLimit } ?? true
            if moved {
                if locked { lastEvent = "ขยับนิ้ว — ปลดล็อคเมาส์แล้ว" }
                unlock(suppress: true)
                resetMeasurement()
                phase = .settling
                self.anchor = touching.first.map { ($0.identifier, $0.x, $0.y) }
                return
            }
        }

        var net = avg - tare
        // แรงนิ้วค่อย ๆ เปลี่ยน → ถ้าไม่มีของ (ใกล้ 0) และนิ่งนานพอ ให้ขยับศูนย์ตาม
        if abs(net * calibration) < zeroBand && stableFor >= zeroTrackTime {
            self.tare = avg
            net = 0
        }
        rawNet = net
        grams = net * calibration

        if isOverloaded {
            if !overloadWarned { NSSound.beep(); overloadWarned = true }
        } else {
            overloadWarned = false
        }

        if locked, let lockedAt, now.timeIntervalSince(lockedAt) > maxLockTime {
            unlock(suppress: true)
            lastEvent = "ล็อคนานเกิน 5 นาที — ปลดล็อคเมาส์ให้แล้ว"
        }
    }

    private func average() -> Double? {
        let now = Date()
        let recent = samples.filter { now.timeIntervalSince($0.time) <= averageWindow }
        guard !recent.isEmpty else { return nil }
        return recent.reduce(0) { $0 + $1.value } / Double(recent.count)
    }

    private func resetMeasurement() {
        samples = []
        tare = nil
        stableSince = nil
        stable = false
        grams = nil
        rawNet = nil
        anchor = nil
    }

    // MARK: - ล็อคเมาส์

    private func lockIfNeeded() {
        guard blockClicks, !lockSuppressed, !locked else { return }
        refreshPermissions()
        guard hasAccessibility else { return }
        if blocker.enable() {
            locked = true
            lockedAt = Date()
            scaleLog.notice("lock")
        } else {
            lastEvent = "บล็อกคลิกไม่ได้ (เปิด event tap ไม่สำเร็จ)"
        }
    }

    private func unlock(suppress: Bool) {
        if suppress { lockSuppressed = true }
        guard locked else { return }
        blocker.disable()
        locked = false
        lockedAt = nil
        scaleLog.notice("unlock")
    }

    private func store(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: "trackpadscale." + key)
    }
}
