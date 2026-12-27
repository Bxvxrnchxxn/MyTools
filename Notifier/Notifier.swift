import Foundation
import AppKit
import Combine
import Network

/// ช่องทางส่งแจ้งเตือนหนึ่งช่องทาง — เพิ่มช่องทางใหม่ (LINE, Telegram, อีเมล ฯลฯ) ได้โดยทำตาม protocol นี้
/// แล้วใส่ไว้ใน Notifier.channels
@MainActor
protocol NotificationChannel: AnyObject {
    /// คีย์คงที่ ใช้จับคู่กับรายการในคิว
    var id: String { get }
    var name: String { get }
    /// ตั้งค่าครบพอจะส่งได้หรือยัง
    var isConfigured: Bool { get }
    /// ผู้ใช้ติ๊กเลือกให้ส่งทางนี้ไหม
    var isEnabled: Bool { get set }
    /// ส่งข้อความ พร้อมรูป (ไฟล์อยู่ในโฟลเดอร์ของแอป) — ส่งไม่ได้ให้ throw
    func send(text: String, image: URL?) async throws
}

struct NotifyError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// รายการที่ส่งไม่สำเร็จ รอส่งใหม่
struct PendingNotification: Codable, Identifiable {
    let id: UUID
    let channelID: String
    let text: String
    let imagePath: String?
    let created: Date
    var attempts: Int
    var lastError: String?
}

/// บริการแจ้งเตือนกลาง — เครื่องมือไหนก็เรียก `box.notifier.send(text:imageData:)` ได้
/// ส่งไม่ได้ (ไม่มีเน็ต, Messages ไม่ได้ล็อกอิน ฯลฯ) จะเก็บเข้าคิวแล้วส่งใหม่ภายหลังเอง
@MainActor
final class Notifier: ObservableObject {
    enum Health { case notConfigured, ok, pending, error }

    let imessage = IMessageChannel()
    let discord = DiscordChannel()
    var channels: [NotificationChannel] { [imessage, discord] }
    /// ช่องทางที่ติ๊กเลือกและตั้งค่าครบ — ส่งไปทุกช่องทางนี้พร้อมกัน
    var activeChannels: [NotificationChannel] { channels.filter { $0.isEnabled && $0.isConfigured } }

    @Published private(set) var queue: [PendingNotification] = []
    @Published private(set) var lastError: String?
    @Published private(set) var lastSent: Date?
    @Published private(set) var online = true

    private let retryInterval: TimeInterval = 120
    private let maxAge: TimeInterval = 7 * 24 * 3600   // รายการค้างนานกว่านี้ทิ้ง
    private let maxQueue = 50
    private let outboxKeep: TimeInterval = 3600        // เก็บรูปที่ส่งแล้วไว้ 1 ชม. ให้ Messages อัปโหลดทัน
    private var isRetrying = false
    private var retryTimer: Timer?
    private let pathMonitor = NWPathMonitor()
    private var bag: Set<AnyCancellable> = []

    private var queueFile: URL { AppFiles.folder("Notifier").appendingPathComponent("queue.json") }
    private var outbox: URL { AppFiles.folder("Notifier", "Outbox") }

    init() {
        loadQueue()
        // หน้าตั้งค่าและ badge ดูแค่ Notifier ก็พอ — ส่งต่อการเปลี่ยนแปลงของช่องทางขึ้นมา
        imessage.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &bag)
        discord.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &bag)

        pathMonitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                let cameBack = up && !self.online
                self.online = up
                if cameBack { self.retryPending() }
            }
        }
        pathMonitor.start(queue: .global(qos: .utility))

        retryTimer = Timer.scheduledTimer(withTimeInterval: retryInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.retryPending() }
        }
        imessage.checkAutomation()
        Task { retryPending() }   // รายการที่ค้างจากรอบก่อน
    }

    var health: Health {
        if activeChannels.isEmpty { return .notConfigured }
        if imessage.isEnabled && imessage.isConfigured && imessage.automation == .denied { return .error }
        if !queue.isEmpty { return lastError == nil ? .pending : .error }
        return .ok
    }

    /// ข้อความสถานะสั้น ๆ สำหรับหน้าตั้งค่า
    var healthText: String {
        switch health {
        case .notConfigured: return "ยังไม่ได้เลือก/ตั้งค่าช่องทางแจ้งเตือน"
        case .ok:
            let names = activeChannels.map(\.name).joined(separator: " + ")
            return lastSent.map { "พร้อม (\(names)) · ส่งล่าสุด \(Self.timeText($0))" } ?? "พร้อม (\(names))"
        case .pending: return "มี \(queue.count) รายการรอส่ง"
        case .error:
            if imessage.isEnabled && imessage.automation == .denied { return "ไม่ได้รับอนุญาตให้ควบคุม Messages" }
            return "ส่งไม่สำเร็จ \(queue.count) รายการ: \(lastError ?? "")"
        }
    }

    // MARK: - ส่ง

    /// ส่งข้อความ (และรูป JPEG ถ้ามี) ไปทุกช่องทางที่ติ๊กเลือกไว้พร้อมกัน
    /// คืน true เมื่อส่งได้ทุกช่องทาง — ที่ส่งไม่ได้จะอยู่ในคิวและส่งใหม่เอง
    @discardableResult
    func send(text: String, imageData: Data? = nil) async -> Bool {
        let targets = activeChannels
        guard !targets.isEmpty else {
            lastError = "ยังไม่ได้เลือกช่องทางแจ้งเตือน"
            return false
        }
        // Messages แนบไฟล์จากบางโฟลเดอร์ (เช่น /tmp) ไม่ได้ จึงเก็บไว้ในโฟลเดอร์ของแอปก่อน
        let imageURL = imageData.flatMap(saveToOutbox)
        // ส่งทุกช่องทางพร้อมกัน — ช่องทางที่ช้า (iMessage) ไม่ถ่วงช่องทางที่เร็ว (Discord)
        let items = targets.map { channel in
            (channel, PendingNotification(id: UUID(), channelID: channel.id, text: text,
                                          imagePath: imageURL?.path, created: Date(),
                                          attempts: 0, lastError: nil))
        }
        let errors = await withTaskGroup(of: (Int, String?).self) { group in
            for (index, pair) in items.enumerated() {
                group.addTask { @MainActor in (index, await self.attempt(pair.1, via: pair.0)) }
            }
            var results = [String?](repeating: nil, count: items.count)
            for await (index, error) in group { results[index] = error }
            return results
        }
        for (index, error) in errors.enumerated() {
            guard let error else { continue }
            var failed = items[index].1
            failed.attempts = 1
            failed.lastError = error
            enqueue(failed)
        }
        cleanOutbox()
        return errors.allSatisfy { $0 == nil }
    }

    /// ส่งทดสอบตรงไปที่ช่องทางเดียว ไม่เข้าคิว — ให้หน้าตั้งค่าเห็นข้อผิดพลาดทันที
    func sendTest(via channel: NotificationChannel) async throws {
        (channel as? DiscordChannel)?.unlock()   // ผู้ใช้กดส่งทดสอบเอง → ขอรหัสผ่าน Keychain ได้ (ถ้ายังไม่ได้ปลดล็อก)
        let stamp = Self.timeText(Date())
        let imageURL = Self.testImage(stamp: stamp).flatMap(saveToOutbox)
        defer { cleanOutbox() }
        do {
            try await channel.send(text: "✅ \(AppFiles.appName): ทดสอบการแจ้งเตือนทาง \(channel.name) (\(stamp))", image: imageURL)
            lastSent = Date()
            lastError = nil
        } catch {
            lastError = "\(channel.name): \(error.localizedDescription)"
            throw error
        }
    }

    /// ส่งรายการในคิวใหม่ — เรียกเองเมื่อเน็ตกลับมา, ทุก 2 นาที และตอนเปิดแอป
    func retryPending() {
        guard !isRetrying, !queue.isEmpty, online else { return }
        isRetrying = true
        Task {
            defer { isRetrying = false; cleanOutbox() }
            let cutoff = Date().addingTimeInterval(-maxAge)
            queue.removeAll { $0.created < cutoff }
            for item in queue {
                // ช่องทางที่ถูกยกเลิกการติ๊ก: เก็บไว้ก่อน (หมดอายุเองใน 7 วัน) ไม่ส่ง
                guard let channel = channels.first(where: { $0.id == item.channelID }),
                      channel.isConfigured, channel.isEnabled else { continue }
                let error = await attempt(item, via: channel)
                guard let index = queue.firstIndex(where: { $0.id == item.id }) else { continue }
                if let error {
                    queue[index].attempts += 1
                    queue[index].lastError = error
                } else {
                    queue.remove(at: index)
                }
            }
            saveQueue()
        }
    }

    func clearQueue() {
        queue.removeAll()
        lastError = nil
        saveQueue()
        cleanOutbox()
    }

    /// คืนข้อความผิดพลาด หรือ nil เมื่อส่งสำเร็จ
    private func attempt(_ item: PendingNotification, via channel: NotificationChannel) async -> String? {
        guard online else {
            lastError = "ไม่มีอินเทอร์เน็ต"
            return lastError
        }
        let image = item.imagePath.map { URL(fileURLWithPath: $0) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        do {
            try await channel.send(text: item.text, image: image)
            lastSent = Date()
            lastError = nil
            return nil
        } catch {
            lastError = "\(channel.name): \(error.localizedDescription)"
            return lastError
        }
    }

    // MARK: - คิวและไฟล์

    private func enqueue(_ item: PendingNotification) {
        queue.append(item)
        if queue.count > maxQueue { queue.removeFirst(queue.count - maxQueue) }
        saveQueue()
    }

    private func loadQueue() {
        guard let data = try? Data(contentsOf: queueFile),
              let items = try? JSONDecoder().decode([PendingNotification].self, from: data) else { return }
        queue = items
    }

    private func saveQueue() {
        guard let data = try? JSONEncoder().encode(queue) else { return }
        try? data.write(to: queueFile, options: .atomic)
    }

    private func saveToOutbox(_ data: Data) -> URL? {
        let url = outbox.appendingPathComponent("\(UUID().uuidString).jpg")
        do { try data.write(to: url, options: .atomic); return url } catch { return nil }
    }

    /// ลบรูปใน Outbox ที่ไม่มีรายการในคิวใช้แล้ว
    /// Messages อัปโหลดไฟล์ต่อหลังคำสั่ง send จบไปแล้ว จึงต้องเก็บไฟล์ไว้สักพักก่อนลบ
    private func cleanOutbox() {
        let inUse = Set(queue.compactMap(\.imagePath))
        let cutoff = Date().addingTimeInterval(-outboxKeep)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: outbox, includingPropertiesForKeys: [.creationDateKey])) ?? []
        for file in files where !inUse.contains(file.path) {
            let created = (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            if created < cutoff { try? FileManager.default.removeItem(at: file) }
        }
    }

    // MARK: - ตัวช่วย

    /// แปลงภาพจากกล้องเป็น JPEG สำหรับส่ง
    static func jpeg(_ image: CGImage, quality: Double = 0.8) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: quality])
    }

    static func timeText(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .standard)
    }

    /// รูปทดสอบ — ใช้เช็กว่าแนบรูปได้จริง
    private static func testImage(stamp: String) -> Data? {
        let size = NSSize(width: 640, height: 360)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.systemBlue.setFill()
            rect.fill()
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: 38),
                .foregroundColor: NSColor.white,
                .paragraphStyle: style,
            ]
            "\(AppFiles.appName)\nรูปทดสอบการแจ้งเตือน\n\(stamp)"
                .draw(in: rect.insetBy(dx: 20, dy: 70), withAttributes: attrs)
            return true
        }
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }
}
