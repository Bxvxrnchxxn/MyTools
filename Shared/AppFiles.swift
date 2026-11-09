import Foundation

/// ที่เก็บไฟล์ข้อมูลของผู้ใช้ — อยู่นอกโฟลเดอร์โปรเจกต์เสมอ จึงไม่หลุดเข้า git
/// ~/Library/Application Support/<ชื่อแอป>/...  (ข้อมูลภายใน)
/// ~/Pictures/<ชื่อแอป>/...                     (รูปที่ผู้ใช้เปิดดูเอง และไฟล์ที่ Messages ต้องอ่านได้)
enum AppFiles {
    static let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "MyTools"

    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(appName, isDirectory: true)
    }

    /// คืนโฟลเดอร์ย่อยใน Application Support (สร้างให้ถ้ายังไม่มี) เช่น folder("Notifier", "Outbox")
    static func folder(_ parts: String...) -> URL {
        make(parts.reduce(root) { $0.appendingPathComponent($1, isDirectory: true) })
    }

    /// คืนโฟลเดอร์ย่อยใน ~/Pictures/<ชื่อแอป>/ (สร้างให้ถ้ายังไม่มี)
    static func pictures(_ parts: String...) -> URL {
        let base = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(appName, isDirectory: true)
        return make(parts.reduce(base) { $0.appendingPathComponent($1, isDirectory: true) })
    }

    /// ลบเฉพาะไฟล์ (ไม่แตะโฟลเดอร์ย่อย) ที่สร้างก่อน cutoff — คืนจำนวนที่ลบ
    @discardableResult
    static func deleteFiles(in folder: URL, olderThan cutoff: Date) -> Int {
        let keys: [URLResourceKey] = [.creationDateKey, .isRegularFileKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        var removed = 0
        for file in files {
            guard let values = try? file.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  (values.creationDate ?? .distantPast) < cutoff else { continue }
            if (try? FileManager.default.removeItem(at: file)) != nil { removed += 1 }
        }
        return removed
    }

    private static func make(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
