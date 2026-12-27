import Foundation
import AppKit
import AVFoundation
import Combine
import os

/// ดูได้ด้วย: log stream --predicate 'subsystem == "local.mytools" AND category == "intruder"'
/// บันทึกแค่ตัวเลข (จำนวนหน้า ความสว่าง ฯลฯ) ไม่มีภาพหรือข้อมูลหน้า
private let intruderLog = Logger(subsystem: "local.mytools", category: "intruder")

/// หน้าหนึ่งหน้าในเฟรมล่าสุด พร้อมผลตัดสิน
struct FaceReading: Identifiable {
    enum Kind { case owner, stranger, unknown }
    let id = UUID()
    let box: CGRect          // พิกัด Vision (0...1 มุมซ้ายล่าง)
    let similarity: Float?
    let kind: Kind
    let facing: Bool         // หันมาทางจอ
}

/// ตรวจคนแปลกหน้าหน้าเครื่อง แล้วล็อคจอ (⌃⌘Q) → บันทึกรูป → แจ้งเตือนผ่าน Notifier
/// เหตุที่ล็อค: เจอคนอื่น, กล้องถูกบังขณะมีคนแตะเครื่อง, ไม่เห็นหน้าแต่มีคนแตะเครื่อง
/// ทำงานเฉพาะตอนเครื่องปลดล็อค — พอจอล็อคจะปิดกล้องทันที
@MainActor
final class IntruderDetector: ObservableObject {
    enum Health { case off, running, dryRun, problem }

    /// วิธีใช้กล้องในโหมด "กล้องอย่างเดียว"
    enum Mode: String, CaseIterable {
        case economy = "ประหยัด"      // เปิดกล้องเฉพาะตอนมีคนกลับมาแตะเครื่อง + สุ่มเช็ก
        case continuous = "เฝ้าตลอด"  // เปิดกล้องตลอด
    }

    /// โหมดการตรวจจับ (เลือกบนสุดของหน้า IntruderDetect)
    enum DetectionMode: String, CaseIterable, Identifiable {
        case camera   // กล้องอย่างเดียว (แบบเดิม) — ใช้ Mode ประหยัด/เฝ้าตลอดตามที่เลือก
        case sonar    // Sonar + กล้อง — คลื่นเสียงความถี่สูงจับการเคลื่อนไหว แล้วเปิดกล้องเฉพาะตอนจำเป็น
        var id: String { rawValue }
        var title: String {
            switch self {
            case .camera: "กล้องอย่างเดียว"
            case .sonar: "Sonar + กล้อง"
            }
        }
    }

    enum Reason {
        case stranger(similarity: Float)
        case blocked
        case noFace

        var title: String {
            switch self {
            case .stranger: return "มีคนอื่นใช้เครื่อง"
            case .blocked: return "กล้องถูกบังขณะมีคนใช้เครื่อง"
            case .noFace: return "ไม่เห็นหน้าแต่มีคนใช้เครื่อง"
            }
        }
    }

    /// ท่าที่แนะนำให้ลงทะเบียน (ลงซ้ำเพิ่มได้)
    static let poses = ["มองตรง", "หันซ้ายเล็กน้อย", "หันขวาเล็กน้อย", "เงยหน้า", "ก้มหน้า", "ใส่แว่น", "ไม่ใส่แว่น", "ใส่แมส"]
    static let samplesPerPose = 5
    static let minimumPoses = 3

    // MARK: การตั้งค่า (เก็บใน UserDefaults)

    @Published var enabled: Bool {
        didSet {
            if enabled {
                unlockSecrets()
                // ผู้ใช้กดปฏิเสธ → สวิตช์เด้งกลับเป็นปิด (ตั้งค่าใน didSet ไม่เรียก didSet ซ้ำ)
                // แล้วจำไว้ว่าตั้งใจจะเปิด พออนุญาตแล้วจะเปิดให้เอง
                if keychainLocked { enabled = false; enableAfterUnlock = true }
            }
            store(enabled, "enabled")
            if !enabled { sonar.stop() }
            resetTracking()
            update()
        }
    }
    @Published var mode: Mode { didSet { store(mode.rawValue, "mode"); resetTracking(); update() } }
    /// โหมดที่ผู้ใช้เลือก — เปลี่ยนผ่าน selectDetectionMode() เท่านั้น (Sonar ต้องผ่านการสอบเทียบก่อน)
    @Published private(set) var detectionMode: DetectionMode
    @Published var awaySeconds: Double { didSet { store(awaySeconds, "awaySeconds") } }
    @Published var spotCheckMinutes: Double { didSet { store(spotCheckMinutes, "spotCheckMinutes") } }
    @Published var threshold: Double { didSet { store(threshold, thresholdKey) } }
    @Published var framesRequired: Int { didSet { store(framesRequired, "framesRequired") } }
    @Published var interval: Double { didSet { store(interval, "interval"); applyInterval() } }
    @Published var facingOnly: Bool { didSet { store(facingOnly, "facingOnly") } }
    @Published var lockWhenBoth: Bool { didSet { store(lockWhenBoth, "lockWhenBoth") } }
    @Published var lockWhenBlocked: Bool { didSet { store(lockWhenBlocked, "lockWhenBlocked") } }
    @Published var lockWhenNoFace: Bool { didSet { store(lockWhenNoFace, "lockWhenNoFace") } }
    @Published var noFaceSeconds: Double { didSet { store(noFaceSeconds, "noFaceSeconds") } }
    @Published var lockWhenAbsent: Bool { didSet { store(lockWhenAbsent, "lockWhenAbsent"); lastFaceSeen = Date() } }
    @Published var absentSeconds: Double { didSet { store(absentSeconds, "absentSeconds") } }
    @Published var notifyCooldown: Double { didSet { store(notifyCooldown, "notifyCooldown") } }
    /// แสดงผลสด ไม่ล็อคจริง ไม่ส่งแจ้งเตือน (ไม่บันทึกค่า เปิดแอปใหม่จะปิดเอง)
    @Published var dryRun = false {
        didSet {
            if dryRun { unlockSecrets(); if keychainLocked { dryRun = false } }
            resetTracking()
            update()
        }
    }

    // MARK: สถานะ

    @Published private(set) var readings: [FaceReading] = []
    @Published private(set) var preview: NSImage?
    @Published private(set) var brightness: Double = 1
    @Published private(set) var contrast: Double = 1
    @Published private(set) var cameraBlocked = false
    @Published private(set) var noFaceFor: TimeInterval = 0
    @Published private(set) var idleSeconds: TimeInterval = 0
    @Published private(set) var verifying = false
    @Published private(set) var profile: FaceProfile?
    /// อ่านข้อมูลหน้าจาก Keychain แล้ว (ไม่อ่านตอนเปิดแอปถ้ายังไม่ได้เปิดเฝ้าเครื่อง จะได้ไม่เด้งขอรหัสผ่านโดยไม่จำเป็น)
    @Published private(set) var profileLoaded = false
    /// ผู้ใช้กด Deny ตอน macOS ขอรหัสผ่านเพื่ออ่านข้อมูลหน้า — กด "ลองอีกครั้ง" ให้ถามใหม่
    @Published private(set) var keychainLocked = false
    /// กดเปิดเฝ้าเครื่องแล้วโดนปฏิเสธ Keychain → อนุญาตเมื่อไหร่ค่อยเปิดให้
    private var enableAfterUnlock = false
    @Published private(set) var profileError: String?
    @Published private(set) var cameraAuth = AVCaptureDevice.authorizationStatus(for: .video)
    @Published private(set) var hasAccessibility = ScreenLock.hasAccessibility
    @Published private(set) var hasCamera = IntruderCamera.hasCamera
    @Published private(set) var screenLocked = ScreenLock.isLocked
    @Published private(set) var cameraRunning = false
    @Published private(set) var engineName = ""
    @Published private(set) var engineFallback: String?
    @Published private(set) var lastEvent: String?
    @Published private(set) var lastError: String?
    @Published private(set) var dryRunTriggers = 0
    /// เคยเห็นระบบจำหน้าเจ้าของได้ในโหมดทดสอบ (ขั้นสุดท้ายของ onboarding)
    @Published private(set) var testedOK = UserDefaults.standard.bool(forKey: "intruder.testedOK")
    @Published private(set) var enrolling: (label: String, remaining: Int)?
    @Published private(set) var enrollMessage: String?
    /// ข้อความตอบกลับการเลือกโหมด (เช่น เลือก Sonar ไม่ได้เพราะยังไม่สอบเทียบ)
    @Published private(set) var detectionModeMessage: String?
    /// สอบเทียบ Sonar ผ่านแล้ว
    var sonarCalibrated: Bool { sonar.calibrated }
    /// ผู้ใช้กดเลือก Sonar แต่ยังไม่สอบเทียบ → สอบเทียบผ่านเมื่อไรให้สลับเป็น Sonar เลย
    @Published private(set) var pendingSonarSelection = false

    let notifier: Notifier
    /// Sonar Engine (ยังไม่เชื่อมกับกล้อง — ส่วนที่ 4)
    let sonar = SonarEngine()
    lazy var sonarCalibrator: SonarCalibrator = {
        let c = SonarCalibrator(sonar: sonar)
        c.onPassed = { [weak self] in
            guard let self, self.pendingSonarSelection else { return }
            self.pendingSonarSelection = false
            self.selectDetectionMode(.sonar)
        }
        return c
    }()
    private var sonarChanges: AnyCancellable?
    private let camera = IntruderCamera()
    private let lockWatcher = LockWatcher()
    private var engineModel = ""

    // ตัวนับระหว่างวิเคราะห์
    private var strangerStreak = 0
    private var blockedStreak = 0
    private var ownerStreak = 0
    private var bestStrangerFrame: (image: CGImage, area: CGFloat, similarity: Float)?
    private var noFaceSince: Date?
    private var lastFaceSeen = Date()

    // โหมดประหยัด
    private var away = false
    private var verifyUntil = Date.distantPast
    private var lastVerification = Date()
    /// เวลาที่มีคนกลับมาแตะเครื่อง (เป็นตัวเริ่มการเช็ก) — นับเป็น "มีคนแตะเครื่อง" ด้วย แม้กล้องยังไม่ทันเปิด
    private var returnedAt: Date?
    private let verifyTimeout: TimeInterval = 8     // เช็กไม่ได้ผลภายในนี้ ปิดกล้องก่อน
    private let ownerFramesToConfirm = 2

    private var lastNotified = Date.distantPast
    private var graceUntil = Date.distantPast
    private var pausedAfterLock = false
    private var latestImage: CGImage?
    private var housekeeping: Timer?
    private var ticker: Timer?

    private let facingLimit: Float = 35 * .pi / 180   // หันเกินนี้ถือว่าไม่ได้มองจอ
    // วัดจริงจากกล้อง MacBook: เห็นหน้าปกติ contrast ≈ 0.19–0.20, มือปิดเลนส์ ≈ 0.10–0.12
    // (กล้องเพิ่มแสงเองตอนถูกปิด ภาพจึงไม่มืด แต่เป็นสีผิวเรียบ ๆ) — ใช้เฉพาะตอนไม่เห็นหน้าและมีคนแตะเครื่อง
    private let blockedContrast = 0.15                // ภาพเรียบกว่านี้ = กล้องถูกบัง
    private let blockedBrightness = 0.05              // มืดกว่านี้ = กล้องถูกบัง (หรือห้องมืดสนิท)
    private let blockedFrames = 2
    private let recentInput: TimeInterval = 3         // แตะเครื่องภายในกี่วินาทีถือว่า "มีคนใช้อยู่"
    private let photoKeep: TimeInterval = 30 * 24 * 3600

    static var photosFolder: URL { AppFiles.pictures("Intruders") }

    init(notifier: Notifier) {
        self.notifier = notifier
        let d = UserDefaults.standard
        func value<T>(_ key: String, _ fallback: T) -> T { d.object(forKey: "intruder." + key) as? T ?? fallback }
        enabled = value("enabled", false)
        mode = Mode(rawValue: value("mode", Mode.economy.rawValue)) ?? .economy
        let savedDetection = DetectionMode(rawValue: value("detectionMode", DetectionMode.camera.rawValue)) ?? .camera
        // ค่าที่บันทึกไว้เป็น Sonar แต่ยังไม่ผ่านการสอบเทียบ (เช่น ลบค่าสอบเทียบไป) → กลับเป็นกล้องอย่างเดียว
        detectionMode = savedDetection == .sonar && !d.bool(forKey: "intruder.sonar.calibrated") ? .camera : savedDetection
        awaySeconds = value("awaySeconds", 10)
        spotCheckMinutes = value("spotCheckMinutes", 2)
        threshold = 0.45   // ตั้งจริงตามโมเดลใน loadEngine()
        framesRequired = value("framesRequired", 3)
        interval = value("interval", 1.5)
        facingOnly = value("facingOnly", true)
        lockWhenBoth = value("lockWhenBoth", false)
        lockWhenBlocked = value("lockWhenBlocked", true)
        lockWhenNoFace = value("lockWhenNoFace", true)
        noFaceSeconds = value("noFaceSeconds", 3)
        lockWhenAbsent = value("lockWhenAbsent", false)
        absentSeconds = value("absentSeconds", 60)
        notifyCooldown = value("notifyCooldown", 120)

        // หน้า IntruderDetect ต้องอัปเดตตามสถานะ Sonar ด้วย (สอบเทียบผ่าน, สิทธิ์ไมค์ ฯลฯ)
        sonarChanges = sonar.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }

        camera.onFrame = { [weak self] in self?.handle($0) }
        camera.onStartFailed = { [weak self] in
            self?.lastError = $0
            self?.cameraRunning = false
        }
        lockWatcher.onChange = { [weak self] in self?.screenLockChanged($0) }

        loadEngine()
        askKeychainAtLaunch()
        cleanOldPhotos()
        housekeeping = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshPermissions()
                self?.cleanOldPhotos()
            }
        }
        ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        update()
    }

    // MARK: - สถานะรวม

    /// ปัญหาที่ทำให้ทำงานไม่ได้ — badge จะเป็นสีแดงถ้ามี (ห้ามเงียบแล้วไม่ทำงาน)
    var problems: [String] {
        var list: [String] = []
        if !hasCamera { list.append("ไม่พบกล้อง") }
        else if cameraAuth == .denied || cameraAuth == .restricted { list.append("ไม่ได้รับสิทธิ์กล้อง") }
        else if cameraAuth == .notDetermined { list.append("ยังไม่ได้ขอสิทธิ์กล้อง") }
        if !hasAccessibility { list.append("ไม่ได้รับสิทธิ์ Accessibility (ใช้กด ⌃⌘Q ล็อคจอ)") }
        if keychainLocked { list.append("ยังไม่ได้อนุญาตให้อ่านข้อมูลหน้าใน Keychain") }
        else if let profileError { list.append(profileError) }
        else if !hasEnoughFaces { list.append("ยังลงทะเบียนหน้าไม่ครบ (อย่างน้อย \(Self.minimumPoses) ท่า)") }
        if let lastError { list.append(lastError) }
        return list
    }

    var health: Health {
        if dryRun { return .dryRun }
        guard enabled else { return .off }
        return problems.isEmpty ? .running : .problem
    }

    var statusText: String {
        if screenLocked && (enabled || dryRun) { return "จอล็อคอยู่ — ปิดกล้องไว้ก่อน" }
        switch health {
        case .off: return "ปิดอยู่"
        case .problem: return problems.first ?? "มีปัญหา"
        case .dryRun: return "โหมดทดสอบ: ไม่ล็อคจริง"
        case .running:
            if mode == .continuous {
                return cameraRunning ? "เฝ้าตลอด (ตรวจทุก \(String(format: "%.1f", interval)) วิ)" : "รอกล้อง…"
            }
            if verifying { return "ประหยัด: กำลังเช็กหน้า…" }
            return away ? "ประหยัด: ปิดกล้อง รอมีคนกลับมาใช้เครื่อง" : "ประหยัด: ปิดกล้อง (เจ้าของใช้อยู่)"
        }
    }

    /// ลงทะเบียนครบไหม (ใช้กับหน้าจอ) — ก่อนอ่าน Keychain ดูจากจำนวนท่าที่จำไว้ ซึ่งไม่ใช่ข้อมูลลับ
    var hasEnoughFaces: Bool {
        if profileLoaded { return profileReady }
        if let count = FaceStore.cachedPoseCount { return count >= Self.minimumPoses }
        return FaceStore.exists   // เวอร์ชันก่อนไม่ได้จำจำนวนไว้ — มีไฟล์หน้าก็ถือว่าลงทะเบียนแล้ว
    }

    /// อ่านหน้าที่ลงทะเบียนไว้ได้จริงและครบ — การตัดสินว่าใครเป็นคนอื่นต้องใช้ตัวนี้เท่านั้น
    private var profileReady: Bool {
        guard let profile, profile.modelIdentifier == engineModel else { return false }
        return profile.countsByLabel.count >= Self.minimumPoses
    }

    /// อ่านข้อมูลหน้าจาก Keychain (macOS อาจเด้งหน้าต่างขอรหัสผ่าน "face data key")
    /// เรียกเมื่อผู้ใช้เปิดใช้ฟีเจอร์: เปิดเฝ้าเครื่อง, โหมดทดสอบ, หน้าใบหน้าเจ้าของ/ทดสอบ
    /// Discord Webhook แยกไปขอเฉพาะตอนใช้ Discord (หน้าการแจ้งเตือน) — ไม่เด้งต่อกันสองหน้าต่าง
    func unlockSecrets() {
        if !profileLoaded || keychainLocked { loadProfile() }
    }

    /// ต้องได้รับอนุญาต Keychain ก่อนถึงจะใช้หน้า IntruderDetect ได้
    /// (มีหน้าที่ลงทะเบียนไว้ แต่ยังไม่ได้อ่าน หรือผู้ใช้กดปฏิเสธ) — หน้าจอแสดงการ์ดขออนุญาตแทนทั้งหน้า
    var needsKeychain: Bool { keychainLocked || (!profileLoaded && FaceStore.exists) }

    /// เปิดแอปครั้งแรกหลัง build / ติดตั้ง / อัปเดต: ถามก่อนเลย (ข้อมูลหน้า แล้วค่อย Discord)
    /// ถ้าผู้ใช้ปฏิเสธ จะไม่ถามตอนเปิดแอปอีกจนกว่าจะ build ใหม่ ไปขอผ่านการ์ดในหน้าฟีเจอร์แทน
    /// ยกเว้นเปิดเฝ้าเครื่องค้างไว้ ต้องใช้ทันทีจึงถามทุกครั้งที่เปิดแอป
    private func askKeychainAtLaunch() {
        // MyToolsBuildID ไม่ซ้ำทุกครั้งที่ build (build.sh ใส่ให้) → build ใหม่หรืออัปเดตแล้วจะถามตอนเปิดครั้งแรกเสมอ
        let info = Bundle.main.infoDictionary
        let build = info?["MyToolsBuildID"] as? String ?? info?["CFBundleVersion"] as? String ?? "0"
        let key = "intruder.keychainAskedBuild"
        let firstLaunchOfBuild = UserDefaults.standard.string(forKey: key) != build
        guard enabled || firstLaunchOfBuild else { return }
        UserDefaults.standard.set(build, forKey: key)
        unlockSecrets()
        // ปฏิเสธข้อมูลหน้าแล้ว ไม่ถาม Discord ต่อ (ผู้ใช้กำลังปฏิเสธ ไม่ต้องเด้งซ้อน)
        if !keychainLocked && notifier.discord.isEnabled { notifier.discord.unlock() }
    }

    /// ปุ่ม "อนุญาต" หลังกดปฏิเสธ — ให้ macOS ถามรหัสผ่านใหม่ ไม่ต้องปิดเปิดแอป
    func retryKeychain() {
        unlockSecrets()
        if !keychainLocked && enableAfterUnlock {
            enableAfterUnlock = false
            enabled = true
        }
        resetTracking()
        update()
    }

    // MARK: - โหมดการตรวจจับ

    /// เหตุที่ Sonar ใช้ไม่ได้ตอนนี้ (nil = ใช้ได้) — ระหว่างนั้นทำงานแบบกล้องอย่างเดียวโดยไม่เปลี่ยนโหมดที่ผู้ใช้เลือก
    var sonarUnavailableReason: String? {
        guard detectionMode == .sonar else { return nil }
        return sonar.blockingReason ?? "ยังไม่เชื่อม Sonar กับกล้อง (ส่วนที่ 4)"
    }

    /// โหมดที่กำลังทำงานจริง
    var activeDetectionMode: DetectionMode {
        detectionMode == .sonar && sonarUnavailableReason == nil ? .sonar : .camera
    }

    func selectDetectionMode(_ new: DetectionMode) {
        detectionModeMessage = nil
        guard new != detectionMode else { return }
        if new == .sonar && !sonarCalibrated {
            // ยังไม่ผ่านการสอบเทียบ → คงโหมดกล้องอย่างเดียวไว้ บอกเหตุผล และพาไปสอบเทียบ (ผ่านแล้วสลับให้เอง)
            pendingSonarSelection = true
            detectionModeMessage = "ต้องสอบเทียบ Sonar ให้ผ่านก่อน (ใช้เวลาประมาณ 1 นาที) ระหว่างนี้ยังใช้กล้องอย่างเดียว"
            objectWillChange.send()   // ให้ Picker เด้งกลับไปที่กล้องอย่างเดียว
            return
        }
        pendingSonarSelection = false
        detectionMode = new
        if new == .camera { sonar.stop() }   // หยุด Sonar และคืนเสียงลำโพงเดิม
        store(new.rawValue, "detectionMode")
        resetTracking()
        update()
    }

    // MARK: - คำสั่งจากหน้าตั้งค่า

    func requestCamera() {
        AVCaptureDevice.requestAccess(for: .video) { _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.refreshPermissions() }
            }
        }
    }

    func refreshPermissions() {
        cameraAuth = AVCaptureDevice.authorizationStatus(for: .video)
        hasAccessibility = ScreenLock.hasAccessibility
        hasCamera = IntruderCamera.hasCamera
        update()
    }

    func startEnrollment(_ label: String) {
        unlockSecrets()
        // ยังเปิดข้อมูลหน้าเดิมไม่ได้ → ห้ามบันทึก ไม่งั้นหน้าที่ลงทะเบียนไว้จะถูกเขียนทับ
        guard profileLoaded, !keychainLocked else {
            enrollMessage = "ต้องอนุญาตให้อ่านข้อมูลหน้าใน Keychain ก่อน"
            return
        }
        lastError = nil
        enrollMessage = "มองกล้องค้างไว้ (\(label))…"
        enrolling = (label, Self.samplesPerPose)
        update()
    }

    func cancelEnrollment() {
        enrolling = nil
        enrollMessage = nil
        update()
    }

    func deleteLabel(_ label: String) {
        unlockSecrets()
        guard var p = profile else { return }
        p.samples.removeAll { $0.label == label }
        saveProfile(p)
    }

    func deleteAllFaces() {
        FaceStore.delete()
        profile = nil
        profileError = nil
        profileLoaded = true
        keychainLocked = false
    }

    func openPhotosFolder() {
        NSWorkspace.shared.open(Self.photosFolder)
    }

    func clearError() { lastError = nil }

    /// ส่งแจ้งเตือนทดสอบ พร้อมภาพจากกล้องล่าสุด (ถ้ามี)
    func sendTestAlert() async -> Bool {
        let image = latestImage.flatMap { Notifier.jpeg($0) }
        return await notifier.send(text: "🧪 \(AppFiles.appName) IntruderDetect: ทดสอบแจ้งเตือน (\(Notifier.timeText(Date())))",
                                   imageData: image)
    }

    // MARK: - กล้อง

    private var wantsCamera: Bool {
        guard !screenLocked, !pausedAfterLock, hasCamera, cameraAuth == .authorized else { return false }
        if dryRun || enrolling != nil { return true }
        guard enabled else { return false }
        return mode == .continuous || verifying
    }

    private func update() {
        let want = wantsCamera
        if want && !cameraRunning {
            applyInterval()
            camera.start()
            cameraRunning = true
            resetStreaks()
            lastFaceSeen = Date()
        } else if !want && cameraRunning {
            camera.stop()
            cameraRunning = false
            readings = []
            preview = nil
        }
        if !dryRun && enrolling == nil { preview = nil }
    }

    /// ตอนทดสอบ ลงทะเบียน กำลังเช็ก หรือเริ่มเห็นอะไรน่าสงสัย (ไม่มีหน้า/กล้องถูกบัง/คนอื่น)
    /// วิเคราะห์ถี่ขึ้น ให้ล็อคได้ภายในราว 2 วินาที
    private func applyInterval() {
        let suspicious = noFaceSince != nil || blockedStreak > 0 || strangerStreak > 0
        let fast = dryRun || enrolling != nil || verifying || suspicious
        camera.interval = fast ? min(interval, 0.4) : interval
        camera.minFaceWidth = 0.1
    }

    private func screenLockChanged(_ locked: Bool) {
        screenLocked = locked
        if !locked {
            pausedAfterLock = false
            graceUntil = Date().addingTimeInterval(5)   // เพิ่งปลดล็อค = เจ้าของ ให้เวลาตั้งตัว
            resetTracking()
            refreshPermissions()                         // build ใหม่อาจทำให้สิทธิ์หลุด
        }
        update()
    }

    private func loadEngine() {
        let info = camera.engineInfo()
        engineName = info.name
        engineModel = info.model
        engineFallback = info.fallback
        let fallback = info.model.hasPrefix("arcface") ? 0.45 : 0.85
        threshold = UserDefaults.standard.object(forKey: thresholdKey) as? Double ?? fallback
    }

    private var thresholdKey: String { "intruder.threshold." + (engineModel.isEmpty ? "unknown" : engineModel) }

    // MARK: - การแตะเครื่อง และโหมดประหยัด

    /// วินาทีตั้งแต่แตะคีย์บอร์ด/เมาส์/trackpad จริงครั้งล่าสุด
    /// ใช้ hidSystemState จึงไม่นับ event ที่โปรแกรมสร้าง (เช่น HeadMouse ขยับเมาส์ให้)
    private static var secondsSinceInput: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
    }

    private func tick() {
        let idle = Self.secondsSinceInput
        if dryRun || verifying || cameraRunning { idleSeconds = idle }
        guard enabled, !dryRun, mode == .economy, !screenLocked, !pausedAfterLock, enrolling == nil else { return }

        let now = Date()
        if idle >= awaySeconds { away = true }

        if verifying {
            if now >= verifyUntil { finishVerification() }
        } else if away && idle < 1 {
            // มีคนกลับมาแตะเครื่องหลังจากห่างไป
            away = false
            beginVerification(returnedAt: now.addingTimeInterval(-idle))
        } else if spotCheckMinutes > 0, !away, now.timeIntervalSince(lastVerification) >= spotCheckMinutes * 60 {
            beginVerification(returnedAt: nil)
        }
    }

    private func beginVerification(returnedAt: Date?) {
        resetStreaks()
        verifying = true
        self.returnedAt = returnedAt
        // ต้องนานพอให้กฎ "ไม่เห็นหน้า" ครบเวลาที่ตั้งไว้ + เวลากล้องปรับแสง
        let window = max(verifyTimeout, (lockWhenNoFace ? noFaceSeconds : 0) + 3)
        verifyUntil = Date().addingTimeInterval(window + 1.2)
        lastVerification = Date()
        intruderLog.notice("verify start (\(returnedAt == nil ? "spot" : "returned", privacy: .public)) window=\(window, format: .fixed(precision: 1))s")
        update()
    }

    private func finishVerification(_ why: String = "timeout") {
        guard verifying else { return }
        verifying = false
        returnedAt = nil
        lastVerification = Date()
        intruderLog.notice("verify end: \(why, privacy: .public)")
        update()
    }

    private func resetTracking() {
        resetStreaks()
        away = false
        verifying = false
        returnedAt = nil
        lastVerification = Date()
        lastFaceSeen = Date()
    }

    private func resetStreaks() {
        strangerStreak = 0
        blockedStreak = 0
        ownerStreak = 0
        bestStrangerFrame = nil
        noFaceSince = nil
        noFaceFor = 0
        cameraBlocked = false
    }

    // MARK: - วิเคราะห์เฟรม

    private func handle(_ frame: FrameResult) {
        guard cameraRunning else { return }
        latestImage = frame.image
        let current = classify(frame.faces)
        brightness = frame.brightness
        contrast = frame.contrast
        cameraBlocked = frame.contrast < blockedContrast || frame.brightness < blockedBrightness

        if dryRun && !testedOK && profileReady && current.contains(where: { $0.kind == .owner }) {
            testedOK = true
            store(true, "testedOK")
        }
        if dryRun || enrolling != nil {
            readings = current
            preview = NSImage(cgImage: frame.image, size: NSSize(width: frame.image.width, height: frame.image.height))
        }
        if enrolling != nil {
            enroll(from: frame)
            return
        }
        evaluate(current, frame: frame)
        applyInterval()
    }

    private func classify(_ faces: [AnalyzedFace]) -> [FaceReading] {
        let usable = profile.flatMap { $0.modelIdentifier == engineModel && !$0.samples.isEmpty ? $0 : nil }
        return faces.map { analyzed in
            let facing = analyzed.face.yaw.map { abs($0) <= facingLimit } ?? true
            guard let embedding = analyzed.embedding, let usable else {
                return FaceReading(box: analyzed.face.normalizedBoundingBox, similarity: nil, kind: .unknown, facing: facing)
            }
            let similarity = usable.bestSimilarity(to: embedding)
            return FaceReading(box: analyzed.face.normalizedBoundingBox, similarity: similarity,
                               kind: Double(similarity) >= threshold ? .owner : .stranger, facing: facing)
        }
    }

    private func evaluate(_ faces: [FaceReading], frame: FrameResult) {
        let now = frame.time
        var lastInput = now.addingTimeInterval(-Self.secondsSinceInput)
        // การเช็กที่เริ่มเพราะมีคนกลับมาแตะเครื่อง ถือว่ามีคนใช้เครื่องตลอดช่วงเช็ก
        // (ไม่ต้องให้แตะซ้ำหลังกล้องเปิด — การแตะที่ปลุกเกิดก่อนกล้องพร้อมเสมอ)
        if verifying && returnedAt != nil { lastInput = now }
        // ภาพที่ถูกบังนับเป็น "ไม่มีหน้า" ด้วย ถ้าปิดกฎกล้องถูกบังไว้
        let blocked = cameraBlocked && faces.isEmpty
        let treatAsNoFace = faces.isEmpty && (!blocked || !lockWhenBlocked)

        if !faces.isEmpty { lastFaceSeen = now }
        if treatAsNoFace {
            if noFaceSince == nil { noFaceSince = now }
        } else {
            noFaceSince = nil
        }
        noFaceFor = noFaceSince.map { now.timeIntervalSince($0) } ?? 0
        blockedStreak = blocked ? blockedStreak + 1 : 0
        intruderLog.notice("""
            frame faces=\(faces.count) owner=\(faces.filter { $0.kind == .owner }.count) \
            stranger=\(faces.filter { $0.kind == .stranger }.count) \
            bright=\(frame.brightness, format: .fixed(precision: 3)) contrast=\(frame.contrast, format: .fixed(precision: 3)) \
            detail=\(frame.detail, format: .fixed(precision: 4)) \
            blocked=\(blocked) noFace=\(self.noFaceFor, format: .fixed(precision: 1)) \
            inputAgo=\(now.timeIntervalSince(lastInput), format: .fixed(precision: 1)) verifying=\(self.verifying)
            """)

        guard now >= graceUntil else { return }

        // 1. กล้องถูกบัง + มีคนแตะเครื่อง → ล็อคเร็ว
        if lockWhenBlocked, blockedStreak >= blockedFrames, now.timeIntervalSince(lastInput) <= recentInput {
            trigger(image: frame.image, reason: .blocked)
            return
        }

        // 2. ไม่เห็นหน้าต่อเนื่องครบเวลา + ระหว่างนั้นมีคนแตะเครื่อง
        if lockWhenNoFace, let since = noFaceSince, now.timeIntervalSince(since) >= noFaceSeconds, lastInput > since {
            trigger(image: frame.image, reason: .noFace)
            return
        }

        // 3. ไม่เห็นหน้าใครนานเกินกำหนด (เฉพาะเฝ้าตลอด ปิดเป็นค่าเริ่มต้น)
        if mode == .continuous, lockWhenAbsent, now.timeIntervalSince(lastFaceSeen) >= absentSeconds {
            lastFaceSeen = now
            lockForAbsence()
            return
        }

        // 4. คนอื่น — เจ้าของนับทุกหน้า (หันไปคุยกับคนข้าง ๆ ก็ยังอยู่) แต่คนอื่นนับเฉพาะคนที่มองจอ
        guard profileReady else { return }
        let ownerPresent = faces.contains { $0.kind == .owner }
        let strangers = faces.filter { $0.kind == .stranger && (!facingOnly || $0.facing) }

        if ownerPresent && strangers.isEmpty {
            ownerStreak += 1
            if verifying && ownerStreak >= ownerFramesToConfirm { finishVerification("owner confirmed") }
        } else {
            ownerStreak = 0
        }

        guard !strangers.isEmpty, !ownerPresent || lockWhenBoth else {
            strangerStreak = 0
            bestStrangerFrame = nil
            return
        }
        strangerStreak += 1
        // เก็บเฟรมที่เห็นหน้าคนอื่นใหญ่สุดไว้เป็นรูปหลักฐาน
        if let biggest = strangers.max(by: { $0.box.width * $0.box.height < $1.box.width * $1.box.height }) {
            let area = biggest.box.width * biggest.box.height
            if area >= (bestStrangerFrame?.area ?? 0) {
                bestStrangerFrame = (frame.image, area, biggest.similarity ?? 0)
            }
        }
        if strangerStreak >= framesRequired, let evidence = bestStrangerFrame {
            trigger(image: evidence.image, reason: .stranger(similarity: evidence.similarity))
        }
    }

    // MARK: - ล็อค บันทึก แจ้งเตือน

    private func trigger(image: CGImage, reason: Reason) {
        intruderLog.notice("trigger: \(reason.title, privacy: .public) dryRun=\(self.dryRun)")
        resetStreaks()
        let stamp = Notifier.timeText(Date())
        if dryRun {
            dryRunTriggers += 1
            lastEvent = "ทดสอบ: จะล็อคจอแล้ว — \(reason.title) (\(stamp))"
            return
        }

        // 1. ล็อคก่อนเสมอ ไม่รอบันทึกหรือส่ง
        let posted = ScreenLock.lock()
        pausedAfterLock = true
        verifying = false
        update()

        // 2. บันทึกรูปลงเครื่อง (กล้องถูกบังได้ภาพมืด เก็บไว้เป็นหลักฐานเวลาก็พอ ไม่ส่งไป)
        let photo = savePhoto(image)
        lastEvent = "\(reason.title) \(stamp) — " + (photo != nil ? "บันทึกรูปแล้ว" : "บันทึกรูปไม่ได้")

        // 3. เช็กว่าล็อคจริง แล้วค่อยส่งแจ้งเตือน (ให้ข้อความบอกผลการล็อคได้ถูก)
        StayAwake.hold(for: 120, reason: "\(AppFiles.appName): ส่งแจ้งเตือนผู้บุกรุก")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let locked = ScreenLock.isLocked
                if !locked {
                    self.lastError = posted ? "สั่ง ⌃⌘Q แล้วแต่จอไม่ล็อค" : "ล็อคจอไม่ได้ — ไม่มีสิทธิ์ Accessibility"
                    self.pausedAfterLock = false
                    self.update()
                }
                var attach = true
                if case .blocked = reason { attach = false }
                self.notifyIntruder(reason: reason, stamp: stamp, locked: locked, photo: attach ? photo : nil)
            }
        }
    }

    private func notifyIntruder(reason: Reason, stamp: String, locked: Bool, photo: URL?) {
        guard Date().timeIntervalSince(lastNotified) >= notifyCooldown else {
            lastEvent = (lastEvent ?? "") + " · ข้ามการแจ้งเตือน (rate limit)"
            return
        }
        lastNotified = Date()
        var lines = ["🚨 \(AppFiles.appName): \(reason.title)",
                     "\(locked ? "ล็อคจอแล้ว" : "⚠️ ล็อคจอไม่สำเร็จ") · \(stamp)"]
        if case .stranger(let similarity) = reason {
            lines.append("ความเหมือนกับเจ้าของ \(String(format: "%.2f", similarity))")
        }
        let data = photo.flatMap { try? Data(contentsOf: $0) }
        Task { await notifier.send(text: lines.joined(separator: "\n"), imageData: data) }
    }

    private func lockForAbsence() {
        let stamp = Notifier.timeText(Date())
        if dryRun {
            dryRunTriggers += 1
            lastEvent = "ทดสอบ: ไม่เห็นใครเกิน \(Int(absentSeconds)) วิ จะล็อคจอแล้ว (\(stamp))"
            return
        }
        if ScreenLock.lock() {
            pausedAfterLock = true
            lastEvent = "ไม่เห็นใครเกิน \(Int(absentSeconds)) วิ — ล็อคจอแล้ว (\(stamp))"
            update()
        } else {
            lastError = "ล็อคจอไม่ได้ — ไม่มีสิทธิ์ Accessibility"
        }
    }

    private func savePhoto(_ image: CGImage) -> URL? {
        guard let data = Notifier.jpeg(image, quality: 0.85) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let url = Self.photosFolder.appendingPathComponent("intruder_\(formatter.string(from: Date())).jpg")
        return (try? data.write(to: url, options: .atomic)) != nil ? url : nil
    }

    private func cleanOldPhotos() {
        AppFiles.deleteFiles(in: Self.photosFolder, olderThan: Date().addingTimeInterval(-photoKeep))
    }

    // MARK: - ลงทะเบียนหน้า

    private func enroll(from frame: FrameResult) {
        guard let job = enrolling else { return }
        guard frame.faces.count == 1 else {
            enrollMessage = frame.faces.isEmpty ? "ไม่เห็นหน้า — ขยับเข้าใกล้กล้อง" : "เห็น \(frame.faces.count) หน้า — ให้มีแค่เราคนเดียว"
            return
        }
        guard let embedding = frame.faces[0].embedding else {
            enrollMessage = "อ่านหน้าไม่ชัด — หันเข้าหาแสง"
            return
        }
        var p = profile.flatMap { $0.modelIdentifier == engineModel ? $0 : nil }
            ?? FaceProfile(modelIdentifier: engineModel, samples: [])
        p.samples.append(FaceSample(label: job.label, embedding: embedding, created: Date()))
        let remaining = job.remaining - 1
        if remaining > 0 {
            profile = p
            enrolling = (job.label, remaining)
            enrollMessage = "บันทึกแล้ว \(Self.samplesPerPose - remaining)/\(Self.samplesPerPose) — ขยับหน้าเล็กน้อย"
        } else {
            saveProfile(p)
            enrolling = nil
            enrollMessage = profileError == nil ? "บันทึกท่า \"\(job.label)\" แล้ว" : profileError
            update()
        }
    }

    private func loadProfile() {
        do {
            profile = try FaceStore.load()
            profileLoaded = true
            keychainLocked = false
            profileError = nil
            rememberPoseCount()
            if let p = profile, p.modelIdentifier != engineModel, !p.samples.isEmpty {
                profileError = "โมเดลจดจำหน้าเปลี่ยน (\(engineName)) — ต้องลงทะเบียนหน้าใหม่"
            }
        } catch is FaceStore.KeychainLocked {
            profile = nil
            keychainLocked = true      // ยังไม่ถือว่าโหลดแล้ว จะได้ลองใหม่ได้
        } catch {
            profile = nil
            profileLoaded = true
            keychainLocked = false
            profileError = error.localizedDescription
        }
    }

    private func saveProfile(_ p: FaceProfile) {
        do {
            try FaceStore.save(p)
            profile = p
            profileLoaded = true
            keychainLocked = false
            profileError = nil
            rememberPoseCount()
        } catch is FaceStore.KeychainLocked {
            keychainLocked = true
        } catch {
            profileError = error.localizedDescription
        }
    }

    private func rememberPoseCount() {
        let usable = profile.flatMap { $0.modelIdentifier == engineModel ? $0 : nil }
        FaceStore.cachedPoseCount = usable?.countsByLabel.count ?? 0
    }

    private func store(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key.hasPrefix("intruder.") ? key : "intruder." + key)
    }
}
