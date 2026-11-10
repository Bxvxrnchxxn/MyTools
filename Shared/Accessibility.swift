import AppKit
import ApplicationServices

/// สิทธิ์ Accessibility — ใช้ร่วมกันได้ทุกเครื่องมือที่ต้องจำลองการกดปุ่มหรืออ่านตำแหน่งเคอร์เซอร์
/// build ใหม่แบบ ad-hoc อาจทำให้สิทธิ์หลุด จึงควรเช็กซ้ำเป็นระยะ ไม่ใช่เช็กครั้งเดียว
enum Accessibility {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func request() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}
