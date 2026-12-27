import Foundation
import CryptoKit
import Security

/// หน้าหนึ่งตัวอย่างที่ลงทะเบียนไว้ (เก็บแค่ตัวเลข ไม่เก็บรูป)
struct FaceSample: Codable {
    let label: String      // ท่า/แบบ เช่น "มองตรง", "ใส่แว่น"
    let embedding: [Float]
    let created: Date
}

struct FaceProfile: Codable {
    var modelIdentifier: String
    var samples: [FaceSample]

    /// ความเหมือนสูงสุดเทียบกับทุกตัวอย่าง — ใช้ค่าสูงสุดเพราะแต่ละท่า (ใส่แว่น/ไม่ใส่) ต่างกันมาก เฉลี่ยรวมจะเบลอ
    func bestSimilarity(to embedding: [Float]) -> Float {
        samples.map { FaceMath.cosine(embedding, $0.embedding) }.max() ?? -1
    }

    var countsByLabel: [(label: String, count: Int)] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for s in samples {
            if counts[s.label] == nil { order.append(s.label) }
            counts[s.label, default: 0] += 1
        }
        return order.map { ($0, counts[$0]!) }
    }
}

/// เก็บหน้าที่ลงทะเบียนแบบเข้ารหัส AES-GCM ใน ~/Library/Application Support/<แอป>/IntruderDetect/faces.bin
/// กุญแจ 256 บิตอยู่ใน Keychain ของเครื่องนี้เท่านั้น (ไม่ sync ไป iCloud)
enum FaceStore {
    private static var file: URL { AppFiles.folder("IntruderDetect").appendingPathComponent("faces.bin") }
    private static let service = (Bundle.main.bundleIdentifier ?? "local.mytools") + ".intruderdetect"
    private static let account = "face-store-key"

    /// ผู้ใช้กด Deny ตอน macOS ขอรหัสผ่านเพื่อเปิด Keychain (ข้อมูลหน้ายังอยู่ อนุญาตทีหลังก็อ่านได้)
    struct KeychainLocked: LocalizedError {
        var errorDescription: String? { "ยังไม่ได้อนุญาตให้อ่านข้อมูลหน้าใน Keychain" }
    }

    /// มีข้อมูลหน้าที่ลงทะเบียนไว้ไหม (ไม่ต้องเปิด Keychain)
    static var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

    /// จำนวนท่าที่ลงทะเบียนไว้ (ไม่ใช่ข้อมูลลับ) — ให้หน้าจอรู้ว่าลงทะเบียนครบหรือยังโดยไม่ต้องเปิด Keychain
    static var cachedPoseCount: Int? {
        get { UserDefaults.standard.object(forKey: "intruder.facePoseCount") as? Int }
        set { UserDefaults.standard.set(newValue, forKey: "intruder.facePoseCount") }
    }

    static func load() throws -> FaceProfile? {
        guard let sealed = try? Data(contentsOf: file) else { return nil }
        guard let key = try readKey() else {
            throw NotifyError("ไม่พบกุญแจถอดรหัสใน Keychain — ต้องลงทะเบียนหน้าใหม่")
        }
        do {
            let box = try AES.GCM.SealedBox(combined: sealed)
            let data = try AES.GCM.open(box, using: key)
            return try JSONDecoder().decode(FaceProfile.self, from: data)
        } catch {
            throw NotifyError("อ่านข้อมูลหน้าไม่ได้ — ต้องลงทะเบียนหน้าใหม่")
        }
    }

    static func save(_ profile: FaceProfile) throws {
        let key = try readKey() ?? createKey()
        let data = try JSONEncoder().encode(profile)
        guard let sealed = try AES.GCM.seal(data, using: key).combined else {
            throw NotifyError("เข้ารหัสข้อมูลหน้าไม่ได้")
        }
        try sealed.write(to: file, options: .atomic)
    }

    /// ลบทั้งข้อมูลหน้าและกุญแจ
    static func delete() {
        cachedPoseCount = nil
        try? FileManager.default.removeItem(at: file)
        SecItemDelete(baseQuery as CFDictionary)
    }

    // MARK: - Keychain

    private static var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func readKey() throws -> SymmetricKey? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw KeychainLocked()
        }
        return SymmetricKey(data: data)
    }

    private static func createKey() throws -> SymmetricKey {
        let key = SymmetricKey(size: .bits256)
        var item = baseQuery
        item[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecAttrLabel as String] = "\(AppFiles.appName) IntruderDetect face data key"
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw NotifyError("บันทึกกุญแจลง Keychain ไม่ได้ (รหัส \(status))") }
        return key
    }
}
