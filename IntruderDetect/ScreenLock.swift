import Foundation
import AppKit
import ApplicationServices
import IOKit.pwr_mgt

/// ล็อคจอด้วยปุ่มลัดของระบบ ⌃⌘Q และติดตามว่าจอล็อคอยู่ไหม
enum ScreenLock {
    /// จอล็อคอยู่หรือไม่ (อ่านจาก session ของ WindowServer)
    static var isLocked: Bool {
        guard let info = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return info["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    /// การจำลองกดปุ่มต้องใช้สิทธิ์ Accessibility
    static var hasAccessibility: Bool { AXIsProcessTrusted() }

    static func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    /// กด ⌃⌘Q — คืน false ถ้าไม่มีสิทธิ์ (กดไม่ได้)
    /// ระบบจับปุ่มลัดจากตำแหน่งปุ่ม (keycode) ไม่ใช่ตัวอักษร จึงใช้ได้แม้ตั้งแป้นพิมพ์ภาษาไทยอยู่
    @discardableResult
    static func lock() -> Bool {
        guard hasAccessibility else { return false }
        let source = CGEventSource(stateID: .hidSystemState)
        let q: CGKeyCode = 12   // ปุ่ม Q
        let flags: CGEventFlags = [.maskControl, .maskCommand]
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: q, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: q, keyDown: false) else { return false }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }
}

/// แจ้งเมื่อจอล็อค/ปลดล็อค (รวมพักเครื่อง, screensaver, สลับผู้ใช้) — ใช้หยุดกล้องตอนล็อค
@MainActor
final class LockWatcher {
    var onChange: ((_ locked: Bool) -> Void)?
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []

    init() {
        let distributed = DistributedNotificationCenter.default()
        let workspace = NSWorkspace.shared.notificationCenter
        observe(distributed, "com.apple.screenIsLocked", locked: true)
        observe(distributed, "com.apple.screenIsUnlocked", locked: false)
        observe(distributed, "com.apple.screensaver.didstart", locked: true)
        observe(distributed, "com.apple.screensaver.didstop", locked: nil)
        observe(workspace, NSWorkspace.willSleepNotification.rawValue, locked: true)
        observe(workspace, NSWorkspace.didWakeNotification.rawValue, locked: nil)
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification.rawValue, locked: true)
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification.rawValue, locked: nil)
    }

    /// locked = nil: เหตุการณ์ที่ยังไม่รู้ว่าปลดล็อคหรือยัง (เช่น ตื่นจากพัก) ให้เช็กสถานะจริงอีกที
    private func observe(_ center: NotificationCenter, _ name: String, locked: Bool?) {
        let token = center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let locked {
                    self.onChange?(locked)
                } else {
                    // สถานะ session อาจตามหลังจริงเล็กน้อยหลังตื่น
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        self.onChange?(ScreenLock.isLocked)
                    }
                }
            }
        }
        tokens.append((center, token))
    }
}

/// กันเครื่องหลับระหว่างส่งแจ้งเตือนหลังล็อคจอ (ปล่อยเองเมื่อครบเวลา)
enum StayAwake {
    static func hold(for seconds: TimeInterval, reason: String) {
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 reason as CFString, &id)
        guard result == kIOReturnSuccess else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { IOPMAssertionRelease(id) }
    }
}
