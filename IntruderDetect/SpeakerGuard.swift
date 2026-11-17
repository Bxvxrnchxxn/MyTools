import AppKit
import CoreAudio
import os

private let speakerLog = Logger(subsystem: "local.mytools", category: "sonar")

/// จัดการเสียงลำโพงในตัวให้ Sonar ("ให้ IntruderDetect จัดการเสียงลำโพงในตัว")
/// - ก่อนเริ่ม: บันทึกค่า mute/ระดับเสียงเดิมลง UserDefaults แล้วเปิดเสียงที่ระดับต่ำสุดที่ใช้ได้ (ไม่เปิดสุด)
/// - ผู้ใช้ปรับเสียงเองระหว่างทำงาน: เคารพค่านั้น และถือเป็นค่าเดิมใหม่ (ไม่คืนทับ)
/// - หยุด/ปิด/ออกจากแอป: คืนค่าเดิม — ถ้าแอป crash ครั้งหน้าที่เปิดแอปจะคืนให้ก่อนทำอย่างอื่น (recoverIfNeeded)
@MainActor
final class SpeakerGuard {
    private struct Saved: Codable {
        var muted: Bool?
        var volumeDB: Float?
    }

    private static let savedKey = "intruder.speaker.saved"     // ค่าเดิมของผู้ใช้ (มีค่า = เราแก้ลำโพงอยู่ ต้องคืน)

    /// ค่าที่เราตั้งไปล่าสุด ใช้ดูว่าผู้ใช้ปรับเองหรือเปล่า
    private var applied: (muted: Bool, volumeDB: Float)?
    private var terminateObserver: NSObjectProtocol?

    /// ตอนนี้เราแก้ค่าลำโพงอยู่ (ต้องคืนตอนจบ)
    var holding: Bool { UserDefaults.standard.data(forKey: Self.savedKey) != nil }

    init() {
        terminateObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.release() }
        }
    }

    /// เปิดแอปครั้งถัดไปหลัง crash หรือปิดไม่ปกติ → คืนค่าเดิมก่อนทำอย่างอื่น
    static func recoverIfNeeded() {
        guard let data = UserDefaults.standard.data(forKey: savedKey),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        if let out = BuiltInAudio.output {
            restore(saved, device: out.id)
            speakerLog.notice("recovered speaker settings after abnormal exit")
        }
        UserDefaults.standard.removeObject(forKey: savedKey)
    }

    /// ให้ลำโพงในตัวเปิดเสียงและดังอย่างน้อย minimumDB — คืน nil ถ้าสำเร็จ หรือข้อความปัญหา
    func take(minimumDB: Float) -> String? {
        guard let out = BuiltInAudio.output else { return "ไม่พบลำโพงในตัวเครื่อง" }
        let muted = BuiltInAudio.isMuted(out.id) ?? false
        let current = BuiltInAudio.volumeDB(out.id)
        let range = BuiltInAudio.volumeRangeDB(out.id) ?? -64...0
        let target = min(range.upperBound, max(range.lowerBound, minimumDB))

        // ไม่ต้องแก้อะไร: เปิดเสียงอยู่และดังพอแล้ว
        if !muted, let current, current >= target - 0.5 {
            applied = (false, current)
            return nil
        }
        // บันทึกค่าเดิมก่อนแตะ (ถ้ายังไม่ได้บันทึก)
        if !holding, let data = try? JSONEncoder().encode(Saved(muted: muted, volumeDB: current)) {
            UserDefaults.standard.set(data, forKey: Self.savedKey)
        }
        BuiltInAudio.setVolumeDB(out.id, target)
        if muted { BuiltInAudio.setMuted(out.id, false) }
        let nowMuted = BuiltInAudio.isMuted(out.id) ?? false
        let nowDB = BuiltInAudio.volumeDB(out.id) ?? target
        applied = (nowMuted, nowDB)
        speakerLog.notice("speaker take: muted \(muted) → \(nowMuted), \(current ?? -99, format: .fixed(precision: 1)) → \(nowDB, format: .fixed(precision: 1)) dB")
        return nowMuted ? "เปิดเสียงลำโพงในตัวไม่ได้" : nil
    }

    enum UserChange { case none, adjusted, muted }

    /// ผู้ใช้ปรับเสียงลำโพงเองระหว่างทำงานไหม — ถ้าปรับ: เคารพค่านั้นและถือเป็นค่าเดิมใหม่ (จะไม่คืนทับ)
    func checkUserChange() -> UserChange {
        guard let applied, let out = BuiltInAudio.output else { return .none }
        let muted = BuiltInAudio.isMuted(out.id) ?? false
        let db = BuiltInAudio.volumeDB(out.id) ?? applied.volumeDB
        guard muted != applied.muted || abs(db - applied.volumeDB) > 0.5 else { return .none }
        UserDefaults.standard.removeObject(forKey: Self.savedKey)   // ค่าของผู้ใช้คือค่าเดิมใหม่ ไม่ต้องคืน
        self.applied = (muted, db)
        speakerLog.notice("user changed speaker: muted=\(muted) \(db, format: .fixed(precision: 1)) dB — respecting")
        return muted ? .muted : .adjusted
    }

    /// คืนค่าเดิม (ถ้าเราแก้ไว้)
    func release() {
        applied = nil
        guard let data = UserDefaults.standard.data(forKey: Self.savedKey),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        if let out = BuiltInAudio.output { Self.restore(saved, device: out.id) }
        UserDefaults.standard.removeObject(forKey: Self.savedKey)
        speakerLog.notice("speaker restored: muted=\(saved.muted ?? false) \(saved.volumeDB ?? -99, format: .fixed(precision: 1)) dB")
    }

    private static func restore(_ saved: Saved, device: AudioDeviceID) {
        if let db = saved.volumeDB { BuiltInAudio.setVolumeDB(device, db) }
        if let muted = saved.muted { BuiltInAudio.setMuted(device, muted) }
    }
}
