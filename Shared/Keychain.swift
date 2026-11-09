import Foundation
import Security

/// เก็บความลับสั้น ๆ (เช่น Webhook URL) ใน Keychain ของเครื่องนี้ — ไม่ sync ไป iCloud
enum Keychain {
    private static let service = Bundle.main.bundleIdentifier ?? "local.mytools"

    static func string(_ account: String) -> String? {
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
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
