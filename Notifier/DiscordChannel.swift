import Foundation

/// ส่งแจ้งเตือนเข้าช่อง Discord ผ่าน Webhook (ไม่ต้องมี bot)
/// Webhook URL เป็นความลับ (ใครได้ไปโพสต์เข้าช่องได้) จึงเก็บใน Keychain
@MainActor
final class DiscordChannel: ObservableObject, NotificationChannel {
    let id = "discord"
    let name = "Discord"

    private static let keychainAccount = "notifier.discord.webhook"
    private static let enabledKey = "notifier.discord.enabled"
    private static let attachKey = "notifier.discord.attachImage"

    /// ว่างไว้จนกว่าจะ unlock() — ไม่อ่าน Keychain ตอนเปิดแอป จะได้ไม่เด้งหน้าต่างขอรหัสผ่านทั้งที่ยังไม่ได้ใช้
    @Published private(set) var webhookURL = ""
    /// มี Webhook เก็บไว้ใน Keychain (เช็กโดยไม่อ่านค่าลับ)
    @Published private(set) var hasWebhook: Bool
    /// อ่าน Webhook จาก Keychain ได้แล้ว
    @Published private(set) var unlocked = false
    /// ผู้ใช้กด Deny ตอน macOS ขอรหัสผ่าน — กด "ลองอีกครั้ง" เพื่อให้ถามใหม่
    @Published private(set) var locked = false
    @Published var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey) }
    }
    /// แนบรูปไปกับแจ้งเตือน (ปิดได้ถ้าไม่อยากให้รูปขึ้นเซิร์ฟเวอร์ Discord — รูปยังเก็บในเครื่อง)
    @Published var attachImage: Bool {
        didSet { UserDefaults.standard.set(attachImage, forKey: Self.attachKey) }
    }

    init() {
        hasWebhook = Keychain.exists(Self.keychainAccount)
        isEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        attachImage = UserDefaults.standard.object(forKey: Self.attachKey) as? Bool ?? true
    }

    /// อ่าน Webhook จาก Keychain (macOS อาจขอรหัสผ่านเครื่อง) — เรียกตอนเปิดเฝ้าเครื่องหรือกดส่งทดสอบ
    /// ห้ามเรียกตอนจับผู้บุกรุกได้ เพราะคนหน้าเครื่องตอนนั้นกด Deny ได้
    func unlock() {
        guard hasWebhook, !unlocked else { return }
        switch Keychain.read(Self.keychainAccount) {
        case .value(let url):
            webhookURL = url
            unlocked = true
            locked = false
        case .missing:
            hasWebhook = false
            locked = false
        case .locked:
            locked = true
        }
    }

    /// ตั้งไว้แล้ว (ก่อนปลดล็อกดูจากว่ามีของใน Keychain ไหม)
    var isConfigured: Bool { unlocked ? Self.isValid(webhookURL) : hasWebhook }

    /// แสดงแค่ท้าย URL ในหน้าตั้งค่า ไม่โชว์ทั้งหมด
    var maskedURL: String {
        guard isConfigured else { return "" }
        guard unlocked else { return "(เก็บไว้ใน Keychain)" }
        return "…/webhooks/…\(webhookURL.suffix(6))"
    }

    /// คืนข้อความผิดพลาด หรือ nil ถ้าบันทึกได้
    func saveWebhook(_ raw: String) -> String? {
        let url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if url.isEmpty {
            Keychain.set(nil, for: Self.keychainAccount)
            webhookURL = ""
            hasWebhook = false
            unlocked = false
            locked = false
            return nil
        }
        guard Self.isValid(url) else {
            return "ไม่ใช่ Webhook URL ของ Discord (ต้องขึ้นต้นด้วย https://discord.com/api/webhooks/)"
        }
        guard Keychain.set(url, for: Self.keychainAccount) else { return "บันทึกลง Keychain ไม่ได้" }
        webhookURL = url
        hasWebhook = true
        unlocked = true
        locked = false
        return nil
    }

    static func isValid(_ url: String) -> Bool {
        guard let components = URLComponents(string: url), components.scheme == "https",
              let host = components.host else { return false }
        let hosts = ["discord.com", "discordapp.com", "canary.discord.com", "ptb.discord.com"]
        return hosts.contains(host) && components.path.hasPrefix("/api/webhooks/")
    }

    func send(text: String, image: URL?) async throws {
        if hasWebhook && !unlocked {
            throw NotifyError("ยังไม่ได้อนุญาตให้อ่าน Discord Webhook ใน Keychain — เปิดหน้า IntruderDetect แล้วกด \"ลองอีกครั้ง\"")
        }
        guard let url = URL(string: webhookURL), isConfigured else {
            throw NotifyError("ยังไม่ได้ใส่ Discord Webhook URL")
        }
        let content = String(text.prefix(2000))   // Discord รับข้อความไม่เกิน 2000 ตัวอักษร
        let imageData = attachImage ? image.flatMap { try? Data(contentsOf: $0) } : nil

        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        let payload: [String: Any] = ["content": content, "username": AppFiles.appName]
        let json = try JSONSerialization.data(withJSONObject: payload)

        if let imageData {
            let boundary = "MyTools-\(UUID().uuidString)"
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            var body = Data()
            func part(_ header: String, _ data: Data) {
                body.append(Data("--\(boundary)\r\n\(header)\r\n\r\n".utf8))
                body.append(data)
                body.append(Data("\r\n".utf8))
            }
            part("Content-Disposition: form-data; name=\"payload_json\"\r\nContent-Type: application/json", json)
            part("Content-Disposition: form-data; name=\"files[0]\"; filename=\"\(image?.lastPathComponent ?? "photo.jpg")\"\r\nContent-Type: image/jpeg",
                 imageData)
            body.append(Data("--\(boundary)--\r\n".utf8))
            request.httpBody = body
        } else {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = json
        }

        let response: URLResponse
        do {
            (_, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw NotifyError("ส่งเข้า Discord ไม่ได้: \(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else { throw NotifyError("Discord ไม่ตอบกลับ") }
        switch http.statusCode {
        case 200..<300: return
        case 401, 403, 404: throw NotifyError("Webhook ใช้ไม่ได้แล้ว (ถูกลบหรือ URL ผิด) — สร้างใหม่แล้ววางอีกครั้ง")
        case 413: throw NotifyError("รูปใหญ่เกินที่ Discord รับ")
        case 429: throw NotifyError("ส่งถี่เกินไป Discord ให้รอสักครู่")
        default: throw NotifyError("Discord ตอบกลับรหัส \(http.statusCode)")
        }
    }
}
