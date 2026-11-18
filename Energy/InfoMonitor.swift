import Foundation
import IOKit

/// วัดการใช้พลังงานของ MyTools และของทั้งเครื่อง
///
/// - พลังงานของแอป: ตัวนับ ri_energy_nj ของ macOS (proc_pid_rusage) — พลังงานที่ CPU ใช้รันโค้ดของแอปนี้จริง ๆ
///   ทุกเครื่องมืออยู่ใน process เดียวกัน จึงวัดได้เป็นยอดรวมของทั้งแอป แยกรายเครื่องมือไม่ได้
/// - กำลังไฟทั้งเครื่อง: SystemLoad จาก AppleSmartBattery (มีเฉพาะ MacBook)
/// - ไม่รวมไฟที่ฮาร์ดแวร์ใช้เอง เช่น กล้อง ลำโพง Bluetooth — ดูได้จากกำลังไฟทั้งเครื่องที่เปลี่ยนไปตอนเปิด/ปิดเครื่องมือ
///
/// ตัวนับเป็นยอดสะสมตั้งแต่เปิดแอป ค่าเฉลี่ยจึงไม่ต้องวัดตลอด — timer ทำงานเฉพาะตอนเปิดหน้านี้อยู่
@MainActor
final class InfoMonitor: ObservableObject {
    struct Sample: Identifiable {
        let id = UUID()
        let time: Date
        let appWatts: Double
    }

    @Published private(set) var appWatts: Double?          // ช่วงล่าสุด (วัตต์)
    @Published private(set) var averageWatts: Double?      // เฉลี่ยตั้งแต่เปิดแอป
    @Published private(set) var cpuPercent: Double?        // % ของหนึ่ง core
    @Published private(set) var memoryMB: Double?
    @Published private(set) var systemWatts: Double?       // ทั้งเครื่อง (nil = ไม่มีแบต / อ่านไม่ได้)
    @Published private(set) var batteryWh: Double?         // ความจุแบตตอนนี้
    @Published private(set) var onBattery = false
    @Published private(set) var history: [Sample] = []

    static let interval: TimeInterval = 2
    static let historyLength = 60                          // 2 นาที

    private let launchedAt = Date()
    private var last: (time: Date, energyNJ: UInt64, cpuSeconds: Double)?
    private var timer: Timer?
    private var viewers = 0

    init() {
        refresh()
    }

    /// หน้าที่แสดงค่าเรียกตอนเปิด/ปิด — ไม่มีใครดูก็ไม่วัด
    func acquire() {
        viewers += 1
        guard timer == nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func release() {
        viewers = max(0, viewers - 1)
        guard viewers == 0 else { return }
        timer?.invalidate()
        timer = nil
        last = nil
        history = []
        appWatts = nil
        cpuPercent = nil
    }

    /// แบตลดกี่ % ต่อชั่วโมงถ้าใช้ไฟเท่านี้
    func batteryPercentPerHour(_ watts: Double) -> Double? {
        guard let batteryWh, batteryWh > 0 else { return nil }
        return watts / batteryWh * 100
    }

    private func refresh() {
        let now = Date()
        guard let usage = Self.readUsage() else { return }
        let cpuSeconds = Self.processCPUSeconds()
        let energy = usage.ri_energy_nj

        let uptime = now.timeIntervalSince(launchedAt)
        if uptime > 1 { averageWatts = Double(energy) / 1e9 / uptime }
        memoryMB = Double(usage.ri_phys_footprint) / 1_048_576

        if let last {
            let wall = now.timeIntervalSince(last.time)
            if wall > 0 {
                let watts = Double(energy &- last.energyNJ) / 1e9 / wall
                appWatts = watts
                cpuPercent = (cpuSeconds - last.cpuSeconds) / wall * 100
                history.append(Sample(time: now, appWatts: watts))
                if history.count > Self.historyLength { history.removeFirst(history.count - Self.historyLength) }
            }
        }
        last = (now, energy, cpuSeconds)
        readBattery()
    }

    private func readBattery() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { systemWatts = nil; batteryWh = nil; return }
        defer { IOObjectRelease(service) }

        func property(_ key: String) -> Any? {
            IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }

        onBattery = !((property("ExternalConnected") as? Bool) ?? false)

        // SystemLoad = ไฟที่ทั้งเครื่องใช้ (mW) ไม่ว่าจะเสียบสายหรือไม่
        if let telemetry = property("PowerTelemetryData") as? [String: Any],
           let load = (telemetry["SystemLoad"] as? NSNumber)?.doubleValue, load > 0 {
            systemWatts = load / 1000
        } else if onBattery,
                  let amps = (property("InstantAmperage") as? NSNumber)?.int64Value ?? (property("Amperage") as? NSNumber)?.int64Value,
                  let volts = (property("Voltage") as? NSNumber)?.doubleValue {
            // เครื่องที่ไม่มี SystemLoad: ใช้กระแสที่ไหลออกจากแบต (ค่าลบ = กำลังจ่ายไฟ)
            systemWatts = amps < 0 ? Double(-amps) * volts / 1e6 : nil
        } else {
            systemWatts = nil
        }

        if let mAh = (property("AppleRawMaxCapacity") as? NSNumber)?.doubleValue,
           let mV = (property("Voltage") as? NSNumber)?.doubleValue, mAh > 0, mV > 0 {
            batteryWh = mAh * mV / 1e6
        }
    }

    private static func readUsage() -> rusage_info_v6? {
        var info = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        return result == 0 ? info : nil
    }

    private static func processCPUSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }
}
