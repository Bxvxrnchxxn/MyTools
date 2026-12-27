import Foundation
import AppKit
import Carbon   // AEDeterminePermissionToAutomateTarget

/// ส่งแจ้งเตือนผ่าน iMessage โดยสั่งแอป Messages ด้วย AppleScript
/// ผู้รับเก็บใน UserDefaults ของเครื่อง (ไม่อยู่ในโค้ด)
@MainActor
final class IMessageChannel: ObservableObject, NotificationChannel {
    enum Automation { case unknown, allowed, denied, notAsked, messagesNotRunning }

    let id = "imessage"
    let name = "iMessage"

    private static let recipientKey = "notifier.imessage.recipient"
    private static let verifiedKey = "notifier.imessage.verified"
    private static let messagesID = "com.apple.MobileSMS"

    /// เบอร์โทรหรืออีเมลที่ใช้ iMessage
    @Published var recipient: String {
        didSet {
            guard recipient != oldValue else { return }
            UserDefaults.standard.set(recipient, forKey: Self.recipientKey)
            verified = false   // เปลี่ยนผู้รับแล้วต้องทดสอบใหม่
        }
    }
    /// ผู้ใช้ยืนยันแล้วว่ามือถือเด้งแจ้งเตือน
    @Published var verified: Bool {
        didSet { UserDefaults.standard.set(verified, forKey: Self.verifiedKey) }
    }
    @Published private(set) var automation: Automation = .unknown
    @Published var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey) }
    }
    private static let enabledKey = "notifier.imessage.enabled"

    init() {
        recipient = Self.normalize(UserDefaults.standard.string(forKey: Self.recipientKey) ?? "")
        verified = UserDefaults.standard.bool(forKey: Self.verifiedKey)
        isEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    var isConfigured: Bool { !Self.normalize(recipient).isEmpty }

    func send(text: String, image: URL?) async throws {
        let to = Self.normalize(recipient)
        guard !to.isEmpty else { throw NotifyError("ยังไม่ได้ใส่ผู้รับ iMessage") }
        var args = [to, text]
        if let image { args.append(try Self.stage(image).path) }
        do {
            try await Self.runScript(Self.script, args: args, timeout: 60)
            automation = .allowed
        } catch let error as NotifyError {
            if error.message == Self.deniedMessage { automation = .denied }
            throw error
        }
    }

    /// เช็กสิทธิ์ Automation → Messages โดยไม่ถามผู้ใช้ (เรียกตอนเปิดแอปและตอนเปิดหน้าตั้งค่า)
    func checkAutomation() {
        var target = AEAddressDesc()
        let bundleID = Self.messagesID
        let created = bundleID.withCString {
            AECreateDesc(DescType(typeApplicationBundleID), $0, bundleID.utf8.count, &target)
        }
        guard created == noErr else { automation = .unknown; return }
        defer { AEDisposeDesc(&target) }
        let status = AEDeterminePermissionToAutomateTarget(&target, AEEventClass(typeWildCard),
                                                           AEEventID(typeWildCard), false)
        switch Int(status) {
        case Int(noErr): automation = .allowed
        case Int(errAEEventNotPermitted): automation = .denied
        case Int(errAEEventWouldRequireUserConsent): automation = .notAsked
        case Int(procNotFound): automation = automation == .allowed ? .allowed : .messagesNotRunning
        default: automation = .unknown
        }
    }

    static func openAutomationSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
    }

    // MARK: - ไฟล์แนบ

    /// imagent (ตัวส่งไฟล์ของ Messages) ถูก sandbox — เปิดไฟล์ใน Application Support ของแอปอื่นไม่ได้
    /// ("Operation not permitted") จึงคัดลอกรูปไปไว้ที่ ~/Pictures/<ชื่อแอป>/Outbox/ ชั่วคราวตอนส่ง
    /// Messages อัปโหลดต่อหลังคำสั่ง send จบ จึงเก็บไว้ 1 ชม. ก่อนลบ
    private static let stagingKeep: TimeInterval = 3600

    private static var stagingFolder: URL { AppFiles.pictures("Outbox") }

    private static func stage(_ image: URL) throws -> URL {
        let folder = stagingFolder
        let cutoff = Date().addingTimeInterval(-stagingKeep)
        AppFiles.deleteFiles(in: folder, olderThan: cutoff)
        let copy = folder.appendingPathComponent(image.lastPathComponent)
        do {
            if !FileManager.default.fileExists(atPath: copy.path) {
                try FileManager.default.copyItem(at: image, to: copy)
            }
        } catch {
            throw NotifyError("เตรียมรูปสำหรับ Messages ไม่ได้: \(error.localizedDescription)")
        }
        return copy
    }

    /// เบอร์โทร → แบบสากล เช่น 0xx-xxx-xxxx → +66xxxxxxxxx (อีเมลคงไว้ตามเดิม)
    static func normalize(_ handle: String) -> String {
        let trimmed = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("@") { return trimmed }
        return PhoneFormat.international(trimmed)
    }

    /// ยังแปลงเป็นแบบสากลไม่ได้ (ไม่รู้รหัสประเทศ) — iMessage มักส่งไม่ออก
    static func lacksCountryCode(_ handle: String) -> Bool {
        let h = normalize(handle)
        return !h.isEmpty && !h.contains("@") && !h.hasPrefix("+")
    }

    // MARK: - AppleScript

    /// ส่งค่าเข้าไปทาง argv แทนการต่อสตริง จึงไม่มีปัญหาเครื่องหมายคำพูดในข้อความ
    private nonisolated static let script = """
    on run argv
        set toHandle to item 1 of argv
        set msg to item 2 of argv
        set att to missing value
        if (count of argv) > 2 then set att to POSIX file (item 3 of argv)
        tell application "Messages"
            set svc to first account whose service type = iMessage and enabled is true
            set p to participant toHandle of svc
            if msg is not "" then send msg to p
            if att is not missing value then send att to p
        end tell
    end run
    """

    private nonisolated static let deniedMessage =
        "ไม่ได้รับอนุญาตให้ควบคุม Messages — เปิดที่ System Settings → Privacy & Security → Automation → MyTools → Messages"

    /// รัน osascript นอก main thread แล้วแปลงข้อผิดพลาดเป็นภาษาคน
    private nonisolated static func runScript(_ source: String, args: [String], timeout: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", source] + args
            let errPipe = Pipe()
            process.standardError = errPipe
            process.standardOutput = Pipe()

            let timedOut = TimedOutFlag()
            process.terminationHandler = { p in
                let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                if timedOut.value {
                    cont.resume(throwing: NotifyError("Messages ไม่ตอบสนองภายใน \(Int(timeout)) วินาที"))
                } else if p.terminationStatus == 0 {
                    cont.resume()
                } else {
                    cont.resume(throwing: NotifyError(describe(stderr)))
                }
            }
            do {
                try process.run()
            } catch {
                cont.resume(throwing: NotifyError("เรียก osascript ไม่ได้: \(error.localizedDescription)"))
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if process.isRunning {
                    timedOut.value = true
                    process.terminate()
                }
            }
        }
    }

    private nonisolated static func describe(_ stderr: String) -> String {
        if stderr.contains("-1743") { return deniedMessage }
        if stderr.contains("-1728") || stderr.contains("-1719") {
            return "Messages ยังไม่ได้ล็อกอิน iMessage หรือหาผู้รับไม่เจอ (ลองใส่รหัสประเทศ เช่น +66)"
        }
        if stderr.contains("-600") || stderr.contains("-609") { return "เปิดแอป Messages ไม่ได้" }
        let line = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return line.isEmpty ? "ส่งไม่สำเร็จ (ไม่ทราบสาเหตุ)" : "ส่งไม่สำเร็จ: \(line)"
    }
}

/// ธงที่ตั้งจากคิวหนึ่งแล้วอ่านจากอีกคิว
private final class TimedOutFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}
