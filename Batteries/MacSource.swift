import Foundation
import IOKit.ps
import SystemConfiguration

/// แบตของ Mac เครื่องนี้ ผ่าน IOKit (IOPSCopyPowerSourcesInfo)
/// อัปเดตทันทีเมื่อระบบแจ้งว่าแบตเปลี่ยน + เช็กซ้ำทุก 60 วิเผื่อพลาด
/// Mac ที่ไม่มีแบต (Mac mini, iMac) คืนรายการว่าง แถว Mac จึงไม่แสดง
@MainActor
final class MacSource: BatterySource {
    let kind = BatterySourceKind.internalBattery
    let title = "แบต Mac เครื่องนี้"
    let replacesMissing = true
    private(set) var status = BatterySourceStatus.idle
    private(set) var readings: [BatteryReading] = []
    var onChange: (@MainActor () -> Void)?

    private var runLoopSource: CFRunLoopSource?
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let me = Unmanaged<MacSource>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { me.refresh() }   // ใส่ไว้ใน main run loop จึงอยู่บน main แน่นอน
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = source
        }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer?.tolerance = 10
        refresh()
    }

    func stop() {
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        runLoopSource = nil
        timer?.invalidate()
        timer = nil
        status = .idle
    }

    func refresh() {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            publish([], .problem("อ่านข้อมูลพลังงานจากระบบไม่ได้"))
            return
        }
        let battery = list
            .compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] }
            .first { ($0[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType && ($0[kIOPSIsPresentKey] as? Bool ?? true) }

        guard let battery else {
            publish([], .notApplicable("เครื่องนี้ไม่มีแบตเตอรี่ (เช่น Mac mini, iMac) จึงไม่แสดงแถว Mac"))
            return
        }

        let current = battery[kIOPSCurrentCapacityKey] as? Int ?? 0
        let max = battery[kIOPSMaxCapacityKey] as? Int ?? 100
        let level = max > 0 ? Int((Double(current) / Double(max) * 100).rounded()) : current
        let charging = battery[kIOPSIsChargingKey] as? Bool ?? false
        let onAC = (battery[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue

        let reading = BatteryReading(
            deviceID: "this-mac",
            name: Self.computerName,
            kind: .mac,
            level: min(100, Swift.max(0, level)),
            charging: charging,
            pluggedIn: onAC && !charging,
            updatedAt: Date(),
            source: .internalBattery)
        publish([reading], .ok)
    }

    private func publish(_ new: [BatteryReading], _ newStatus: BatterySourceStatus) {
        readings = new
        status = newStatus
        onChange?()
    }

    /// ชื่อเครื่องตามที่ตั้งใน System Settings → General → Sharing
    private static var computerName: String {
        let name = (SCDynamicStoreCopyComputerName(nil, nil) as String?)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return name?.isEmpty == false ? name! : "Mac"
    }
}
