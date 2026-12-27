import Foundation
import Security

/// เก็บความลับสั้น ๆ (เช่น Webhook URL) ใน Keychain ของเครื่องนี้ — ไม่ sync ไป iCloud
enum Keychain {
    private static let service = Bundle.main.bundleIdentifier ?? "local.mytools"

    enum ReadResult {
        case value(String)
        case missing
        /// มีของอยู่แต่อ่านไม่ได้ — ส่วนใหญ่คือผู้ใช้กด Deny ในหน้าต่างขอรหัสผ่าน
        /// (แอปเซ็นแบบ ad-hoc พอ build/อัปเดตใหม่ macOS จะขอยืนยันก่อนให้อ่านของที่เก็บไว้)
        case locked
    }

    /// อ่านค่าลับ — อาจทำให้ macOS เด้งหน้าต่างขอรหัสผ่าน จึงเรียกเฉพาะตอนผู้ใช้เปิดใช้ฟีเจอร์นั้นจริง
    static func read(_ account: String) -> ReadResult {
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        switch SecItemCopyMatching(query as CFDictionary, &result) {
        case errSecSuccess:
            guard let data = result as? Data, let text = String(data: data, encoding: .utf8) else { return .missing }
            return .value(text)
        case errSecItemNotFound:
            return .missing
        default:
            return .locked
        }
    }

    static func string(_ account: String) -> String? {
        if case .value(let text) = read(account) { return text }
        return nil
    }

    /// มีค่าเก็บไว้ไหม — ดูแค่ข้อมูลประกอบ ไม่อ่านค่าลับ จึงไม่เด้งหน้าต่างขอรหัสผ่าน
    static func exists(_ account: String) -> Bool {
        var query = base(account)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }

    /// nil หรือสตริงว่าง = ลบ
    @discardableResult
    static func set(_ value: String?, for account: String) -> Bool {
        SecItemDelete(base(account) as CFDictionary)
        guard let value, !value.isEmpty else { return true }
        var item = base(account)
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecAttrLabel as String] = "\(AppFiles.appName) \(account)"
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    private static func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
}
