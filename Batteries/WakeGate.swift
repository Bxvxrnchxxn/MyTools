import AppKit
import IOKit.ps

/// บอกว่าตอนนี้ควรทำงานเบื้องหลังไหม: ต้องเครื่องตื่น + จอเปิด + ผู้ใช้อยู่ที่ session นี้ (ไม่ได้ล็อก/สลับผู้ใช้)
///
/// สำคัญกับงาน Bluetooth: ถ้าสแกน BLE ค้างไว้ตอนพับจอ ชิป Bluetooth จะปลุกเครื่อง (DarkWake) ถี่ ๆ จนแบตหมดเร็ว
/// ตอน DarkWake ระบบไม่ส่ง didWake ให้แอป จึงยังถือว่าหลับอยู่จนกว่าจะตื่นเต็ม (เปิดจอ)
@MainActor
final class WakeGate {
    private(set) var isActive = true
    private var systemAsleep = false
    private var screensAsleep = false
    private var sessionInactive = false
    private var observers: [NSObjectProtocol] = []
    private let onChange: @MainActor (Bool) -> Void

    init(onChange: @escaping @MainActor (Bool) -> Void) {
        self.onChange = onChange
        let center = NSWorkspace.shared.notificationCenter
        func watch(_ name: Notification.Name, _ apply: @escaping @MainActor (WakeGate) -> Void) -> NSObjectProtocol {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    apply(self)
                    self.update()
                }
            }
        }
        observers = [
            watch(NSWorkspace.willSleepNotification) { $0.systemAsleep = true },
            watch(NSWorkspace.didWakeNotification) { $0.systemAsleep = false },
            watch(NSWorkspace.screensDidSleepNotification) { $0.screensAsleep = true },
            watch(NSWorkspace.screensDidWakeNotification) { $0.screensAsleep = false },
            watch(NSWorkspace.sessionDidResignActiveNotification) { $0.sessionInactive = true },
            watch(NSWorkspace.sessionDidBecomeActiveNotification) { $0.sessionInactive = false },
        ]
    }

    func invalidate() {
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
    }

    private func update() {
        let active = !systemAsleep && !screensAsleep && !sessionInactive
        guard active != isActive else { return }
        isActive = active
        onChange(active)
    }

    /// กำลังใช้แบต (ไม่ได้เสียบสาย)
    static var onBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (type as String) == kIOPSBatteryPowerValue
    }
}
