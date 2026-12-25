import Foundation
import ServiceManagement

/// เปิด MyTools อัตโนมัติตอนเข้าเครื่อง (System Settings → General → Login Items)
/// ค่าเริ่มต้นเปิด: แอปอยู่บน menu bar ไม่มีไอคอนใน Dock ถ้ารีสตาร์ทแล้วไม่เปิดเอง ผู้ใช้อาจไม่รู้ว่าแอปปิดอยู่
/// (IntruderDetect จะไม่ได้เฝ้าเครื่อง)
@MainActor
final class LaunchAtLogin: ObservableObject {
    @Published private(set) var status: SMAppService.Status = SMAppService.mainApp.status
    @Published private(set) var error: String?

    private static let initializedKey = "app.launchAtLoginInitialized"

    init() {
        // ติดตั้งครั้งแรก: เปิดให้เลย ครั้งต่อไปเคารพค่าที่ผู้ใช้เลือก (macOS จำไว้เอง)
        if !UserDefaults.standard.bool(forKey: Self.initializedKey) {
            UserDefaults.standard.set(true, forKey: Self.initializedKey)
            set(true)
        }
        refresh()
    }

    /// เปิดอยู่ หรือรอผู้ใช้อนุมัติใน System Settings
    var isOn: Bool { status == .enabled || status == .requiresApproval }

    var needsApproval: Bool { status == .requiresApproval }

    func set(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            error = nil
        } catch {
            self.error = "ตั้งค่าไม่สำเร็จ: \(error.localizedDescription)"
        }
        refresh()
    }

    func refresh() {
        status = SMAppService.mainApp.status
    }

    func openSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
