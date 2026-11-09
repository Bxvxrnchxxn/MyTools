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

    @Published private(set) var webhookURL: String
    @Published var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey) }
    }
    /// แนบรูปไปกับแจ้งเตือน (ปิดได้ถ้าไม่อยากให้รูปขึ้นเซิร์ฟเวอร์ Discord — รูปยังเก็บในเครื่อง)
    @Published var attachImage: Bool {
        didSet { UserDefaults.standard.set(attachImage, forKey: Self.attachKey) }
    }

    init() {
        webhookURL = Keychain.string(Self.keychainAccount) ?? ""
        isEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        attachImage = UserDefaults.standard.object(forKey: Self.attachKey) as? Bool ?? true
    }

    var isConfigured: Bool { Self.isValid(webhookURL) }

    /// แสดงแค่ท้าย URL ในหน้าตั้งค่า ไม่โชว์ทั้งหมด
    var maskedURL: String {
        guard isConfigured else { return "" }
        return "…/webhooks/…\(webhookURL.suffix(6))"
    }

    /// คืนข้อความผิดพลาด หรือ nil ถ้าบันทึกได้
    func saveWebhook(_ raw: String) -> String? {
        let url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if url.isEmpty {
            Keychain.set(nil, for: Self.keychainAccount)
            webhookURL = ""
            return nil
        }
        guard Self.isValid(url) else {
            return "ไม่ใช่ Webhook URL ของ Discord (ต้องขึ้นต้นด้วย https://discord.com/api/webhooks/)"
        }
        guard Keychain.set(url, for: Self.keychainAccount) else { return "บันทึกลง Keychain ไม่ได้" }
        webhookURL = url
        return nil
    }

    static func isValid(_ url: String) -> Bool {
        guard let components = URLComponents(string: url), components.scheme == "https",
              let host = components.host else { return false }
        let hosts = ["discord.com", "discordapp.com", "canary.discord.com", "ptb.discord.com"]
        return hosts.contains(host) && components.path.hasPrefix("/api/webhooks/")
    }

    func send(text: String, image: URL?) async throws {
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
