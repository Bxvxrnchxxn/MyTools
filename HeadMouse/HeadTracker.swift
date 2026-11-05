import Foundation
import CoreMotion
import AppKit
import ApplicationServices
import MediaPlayer
import CoreAudio
import AudioToolbox
import AVFoundation
import os

/// ตราประทับบน event ที่แอปเราสร้างเอง เพื่อแยกออกจากการขยับ trackpad จริง
private let headMouseMarker: Int64 = 0x4845_414D
private let blinkLog = Logger(subsystem: "local.mytools", category: "blink")

/// หาตำแหน่งเคอร์เซอร์ที่อยู่ในจอ เมื่อชนขอบจะเลื่อนจุดอ้างอิงตาม
/// พอหันกลับเคอร์เซอร์จึงออกจากขอบทันที ไม่ต้องหันกลับมาเท่ามุมที่เกินไปก่อน
func fitCursor(base: CGPoint, offset: CGSize, in bounds: CGRect) -> (point: CGPoint, base: CGPoint) {
    let point = CGPoint(
        x: min(max(base.x + offset.width, bounds.minX), bounds.maxX - 1),
        y: min(max(base.y + offset.height, bounds.minY), bounds.maxY - 1)
    )
    return (point, CGPoint(x: point.x - offset.width, y: point.y - offset.height))
}

/// วิธีแปลงการหมุนของหูฟังเป็นการขยับเมาส์
enum ControlMode: String, CaseIterable {
    case joystick = "จอย"   // มุมที่ขยับ = ระยะที่เคอร์เซอร์ขยับ หยุดขยับ = หยุด
    case head = "หัว"       // มุมหัว = ตำแหน่งบนจอ
}

/// อ่านการหมุนศีรษะจาก AirPods แล้วแปลงเป็นตำแหน่งเมาส์
@MainActor
final class HeadTracker: NSObject, ObservableObject {
    private let manager = CMHeadphoneMotionManager()

    // สถานะ
    @Published var isRunning = false
    @Published var connected = false
    @Published var status = "ยังไม่เริ่ม"

    // การตั้งค่า
    @Published var mode: ControlMode = .joystick {
        didSet {
            // เริ่มโหมดใหม่จากตำแหน่งเคอร์เซอร์ตอนนี้ ไม่กระโดด
            recenter()
            basePoint = currentCursor()
            updateGazeCamera()
        }
    }
    @Published var eyeTrackingEnabled = false { // โหมดหัว: มองแล้วเคอร์เซอร์กระโดดไปใกล้จุดนั้น
        didSet { updateGazeCamera() }
    }
    @Published var blinkClickEnabled = true    // กะพริบ 2 ครั้ง = คลิกซ้าย, หลับตาค้าง = คลิกขวา
    @Published var blinkReading = ""           // ค่าตาตอนนี้ ใช้ดูว่าระบบเห็นการปิดตาหรือไม่
    @Published var gazeStatus = "ยังไม่ได้คาลิเบรต"
    @Published var isCalibrating = false
    @Published var rightBudOnly = false        // โหมดจอย: ไม่รับข้อมูลจากหูฟังซ้าย
    @Published var range: Double = 20          // หันหัวกี่องศาถึงครึ่งจอ
    @Published var smoothing: Double = 0.6     // 0 = ไวสุด, 0.95 = นุ่มสุด
    @Published var invertX = false
    @Published var invertY = false
    @Published var dwellEnabled = false
    @Published var dwellTime: Double = 1.0     // วินาที
    @Published var yieldToTrackpad = true      // ใช้ trackpad แล้วหัวหยุดคุมชั่วคราว
    @Published var yieldDelay: Double = 0.6    // วินาทีหลังปล่อย trackpad
    @Published var pressClickEnabled = true {  // กดหูฟังเพื่อคลิก
        didSet {
            guard isRunning else { return }
            if pressClickEnabled { startWatchingPresses() } else { stopWatchingPresses() }
        }
    }
    @Published var lastPress = "ยังไม่ได้รับการกดจากหูฟัง"
    @Published var swipeScrollEnabled = true { // ปัดก้านหูฟังเพื่อเลื่อนหน้าจอ
        didSet {
            guard isRunning else { return }
            if swipeScrollEnabled { startWatchingSwipes() } else { stopWatchingSwipes() }
        }
    }
    @Published var scrollAmount: Double = 5    // เลื่อนกี่บรรทัดต่อการปัด 1 ครั้ง

    private var refYaw: Double?
    private var refPitch: Double?
    private var sx: Double = 0
    private var sy: Double = 0

    /// จุดอ้างอิงของเคอร์เซอร์ (nil = กลางจอ) — ย้ายตามตำแหน่งที่ใช้ trackpad ล่าสุด
    private var basePoint: CGPoint?
    /// ตำแหน่งละเอียดกว่าจุดของจอ ระหว่างเคอร์เซอร์ขยับในโหมดจอย
    private var joystickPoint: CGPoint?
    /// ระยะที่ยังไม่ได้ขยับจริง ค่อยๆ ปล่อยออกตาม smoothing
    private var pendingX: Double = 0
    private var pendingY: Double = 0
    /// หูฟังข้างที่ระบบกำลังส่งข้อมูลมา
    private var activeSensor: CMDeviceMotion.SensorLocation?

    private let gazeCamera = GazeCamera()
    private var gazeCameraOn = false
    private var calibrator: GazeCalibrator?
    private var gazeModel: GazeModel?
    private var gazeSamples: [(time: Date, point: CGPoint)] = []
    private var blinkDetector = BlinkDetector()
    private let blinkHeadStill: TimeInterval = 0.2  // ก้มหัวทำให้ตาดูปิดได้ จึงไม่นับตอนหัวเพิ่งขยับ
    private var headGesture = HeadGesture()
    private var lastGazeJump = Date.distantPast
    private let gazeMaxAge: TimeInterval = 0.6      // ใช้เฉพาะจุดมองล่าสุดในช่วงนี้
    private let gazeMinSamples = 5
    private let gazeMaxSpread: CGFloat = 200        // จุดมองแกว่งเกินนี้ถือว่าเชื่อไม่ได้ ไม่กระโดด
    private let gazeMinJump: CGFloat = 250          // ใกล้กว่านี้ให้หัวเล็งเอง ไม่ต้องกระโดด
    private let gazeCooldown: TimeInterval = 1.5    // ห้ามกระโดดซ้ำระหว่างกำลังเล็ง
    private let joystickNoise = 0.01           // องศาต่อรอบที่เล็กกว่านี้ถือเป็นสัญญาณรบกวน
    private var pausedUntil = Date.distantPast
    private var needsReanchor = false
    private var userMonitor: Any?
    private var pressTargets: [(MPRemoteCommand, Any)] = []
    private let silenceEngine = AVAudioEngine()
    private let silencePlayer = AVAudioPlayerNode()
    private var nowPlayingTimer: Timer?
    private let nowPlayingStart = Date()
    private var motionWatchdog: Timer?
    private var lastMotionTime = Date()
    private let motionTimeout: TimeInterval = 3   // ไม่มีข้อมูลนานเท่านี้ถือว่าหลุด

    private var volumeDevice: AudioDeviceID?
    private var baselineVolume: Float32 = 0
    private var originalVolume: Float32 = 0
    private var volumeListener: AudioObjectPropertyListenerBlock?
    private var outputListener: AudioObjectPropertyListenerBlock?
    private var volumeAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)
    private var outputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)

    /// ตำแหน่งเคอร์เซอร์ย้อนหลัง ใช้หาจุดที่ชี้อยู่ตอนกดหูฟังจริง
    private var recentPoints: [(time: Date, point: CGPoint)] = []
    private let pressLatency: TimeInterval = 0.3   // ระบบรอดูว่าจะกดซ้ำไหมก่อนส่งคำสั่งมา
    private let clickHold: TimeInterval = 0.05     // เวลาระหว่างกดลงกับปล่อยปุ่มเมาส์

    private var dwellAnchor: CGPoint?
    private var dwellStart = Date()
    private var dwellFired = false
    private let dwellRadius: CGFloat = 18

    // MARK: - เริ่ม / หยุด

    func start() {
        guard requestAccessibility() else { return }

        guard manager.isDeviceMotionAvailable else {
            status = "เครื่องนี้ไม่รองรับ head tracking (ต้อง macOS 14+)"
            return
        }

        let motionAuth = CMHeadphoneMotionManager.authorizationStatus()
        guard motionAuth != .denied, motionAuth != .restricted else {
            status = "กรุณาอนุญาต Motion ใน Privacy & Security แล้วเปิดแอปใหม่"
            return
        }

        manager.delegate = self
        refYaw = nil
        basePoint = nil
        activeSensor = nil
        startMotionUpdates()
        motionWatchdog = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkMotion() }
        }
        isRunning = true
        updateGazeCamera()
        startWatchingTrackpad()
        if pressClickEnabled { startWatchingPresses() }
        if swipeScrollEnabled { startWatchingSwipes() }
        status = "กำลังรอข้อมูลจาก AirPods…"
    }

    func stop() {
        isRunning = false
        motionWatchdog?.invalidate()
        motionWatchdog = nil
        manager.stopDeviceMotionUpdates()
        updateGazeCamera()
        stopWatchingTrackpad()
        stopWatchingPresses()
        stopWatchingSwipes()
        status = "หยุดแล้ว"
    }

    private func startMotionUpdates() {
        lastMotionTime = Date()
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, error in
            let yaw = motion?.attitude.yaw
            let pitch = motion?.attitude.pitch
            let sensor = motion?.sensorLocation
            let message = error?.localizedDescription
            MainActor.assumeIsolated {
                guard let self else { return }
                if let message { self.status = "ผิดพลาด: \(message)"; return }
                self.lastMotionTime = Date()
                if let yaw, let pitch, let sensor, self.acceptSensor(sensor) {
                    self.handle(yaw: yaw, pitch: pitch)
                }
            }
        }
    }

    /// ระบบอาจหยุดส่งข้อมูลเองโดยไม่แจ้ง จึงต้องเริ่มรับใหม่ให้เอง
    private func checkMotion() {
        guard isRunning, Date().timeIntervalSince(lastMotionTime) > motionTimeout else { return }
        status = "ไม่ได้รับข้อมูลจาก AirPods — กำลังเชื่อมต่อใหม่…"
        manager.stopDeviceMotionUpdates()
        activeSensor = nil
        recenter()
        basePoint = currentCursor()
        startMotionUpdates()
    }

    /// ตั้งตำแหน่งหัวปัจจุบันให้ตรงกับกลางจอ
    func recenter() {
        refYaw = nil
        refPitch = nil
        basePoint = nil
        joystickPoint = nil
        pendingX = 0
        pendingY = 0
        recentPoints = []
    }

    // MARK: - ตรวจจับการใช้ trackpad / เมาส์จริง

    private func startWatchingTrackpad() {
        guard userMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged,
            .leftMouseDown, .rightMouseDown, .scrollWheel
        ]
        userMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            // ข้าม event ที่แอปเราสร้างเอง
            let isOurs = event.cgEvent?.getIntegerValueField(.eventSourceUserData) == headMouseMarker
            if isOurs { return }
            MainActor.assumeIsolated { self?.userUsedTrackpad() }
        }
    }

    private func stopWatchingTrackpad() {
        if let userMonitor { NSEvent.removeMonitor(userMonitor) }
        userMonitor = nil
    }

    private func userUsedTrackpad() {
        guard yieldToTrackpad, isRunning else { return }
        pausedUntil = Date().addingTimeInterval(yieldDelay)
        needsReanchor = true
        dwellAnchor = nil
        recentPoints = []
        status = "ใช้ trackpad อยู่ — หัวหยุดคุมชั่วคราว"
    }

    // MARK: - กดหูฟังเพื่อคลิก

    /// ระบบส่งการกดหูฟังเป็นคำสั่งเล่นเพลง และไม่บอกว่ามาจากข้างไหน
    /// กด 1 ครั้ง = play/pause → คลิกซ้าย, กด 2 ครั้ง = เพลงถัดไป → คลิกขวา
    private func startWatchingPresses() {
        guard pressTargets.isEmpty else { return }
        let center = MPRemoteCommandCenter.shared()
        for command in [center.togglePlayPauseCommand, center.playCommand, center.pauseCommand] {
            addPressTarget(command, button: .left)
        }
        addPressTarget(center.nextTrackCommand, button: .right)

        // ต้องเป็นแอป Now Playing ถึงจะได้รับคำสั่งเหล่านี้
        // แอปอื่นที่เล่นเสียงอยู่ เช่น YouTube จะแย่งไป จึงต้องประกาศซ้ำเรื่อยๆ
        claimNowPlaying()
        nowPlayingTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.claimNowPlaying() }
        }
    }

    private func stopWatchingPresses() {
        nowPlayingTimer?.invalidate()
        nowPlayingTimer = nil
        silencePlayer.stop()
        silenceEngine.stop()
        for (command, target) in pressTargets { command.removeTarget(target) }
        pressTargets = []
        let nowPlaying = MPNowPlayingInfoCenter.default()
        nowPlaying.nowPlayingInfo = nil
        nowPlaying.playbackState = .stopped
    }

    private func claimNowPlaying() {
        playSilence()
        let nowPlaying = MPNowPlayingInfoCenter.default()
        // ห้ามสลับเป็น paused เพราะทุกครั้งที่สลับ ระบบจะขอเส้นทางเสียงกับ AirPods ใหม่
        // ระบบข้ามข้อมูลที่ซ้ำเดิม จึงอัปเดตเวลาที่เล่นไปแล้วแทน
        nowPlaying.nowPlayingInfo = [
            MPMediaItemPropertyTitle: "HeadMouse",
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Date().timeIntervalSince(nowPlayingStart),
            MPNowPlayingInfoPropertyPlaybackRate: 1.0
        ]
        nowPlaying.playbackState = .playing
    }

    /// ระบบให้ความสำคัญกับแอปที่เล่นเสียงอยู่จริง จึงเล่นเสียงเงียบไว้
    /// เครื่องเสียงอาจหยุดเองเมื่อเปลี่ยนอุปกรณ์ จึงเช็กใหม่ทุกครั้ง
    private func playSilence() {
        guard !silenceEngine.isRunning || !silencePlayer.isPlaying else { return }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100),
              let samples = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = buffer.frameCapacity
        samples.update(repeating: 0, count: Int(buffer.frameLength))

        if silencePlayer.engine == nil {
            silenceEngine.attach(silencePlayer)
            silenceEngine.connect(silencePlayer, to: silenceEngine.mainMixerNode, format: format)
        }
        guard (try? silenceEngine.start()) != nil else { return }
        silencePlayer.scheduleBuffer(buffer, at: nil, options: .loops)
        silencePlayer.play()
    }

    private func addPressTarget(_ command: MPRemoteCommand, button: CGMouseButton) {
        let target = command.addTarget { @Sendable [weak self] _ in
            Task { @MainActor in self?.handlePress(button: button) }
            return .success
        }
        pressTargets.append((command, target))
    }

    private func handlePress(button: CGMouseButton) {
        guard isRunning, pressClickEnabled else { return }
        let cutoff = Date().addingTimeInterval(-pressLatency)
        guard let p = recentPoints.last(where: { $0.time <= cutoff })?.point ?? currentCursor() else { return }
        click(at: p, button: button)
        if mode == .joystick {
            // ทิ้งระยะที่ค้างอยู่ เพื่อให้เคอร์เซอร์อยู่ตรงจุดที่คลิก
            joystickPoint = p
            pendingX = 0
            pendingY = 0
        } else {
            // ให้เคอร์เซอร์อยู่ตรงจุดที่คลิก แล้วขยับต่อจากมุมหัวตอนนี้ ไม่กระโดดกลับ
            basePoint = p
            refYaw = nil
        }
        recentPoints = []
        lastPress = button == .left ? "ล่าสุด: กด 1 ครั้ง → คลิกซ้าย" : "ล่าสุด: กด 2 ครั้ง → คลิกขวา"
    }

    // MARK: - ปัดหูฟังเพื่อเลื่อนหน้าจอ

    /// ระบบไม่ส่งการปัดก้านมาให้แอป แต่การปัดจะเปลี่ยนระดับเสียง
    /// จึงดูจากระดับเสียงที่เปลี่ยน แล้วคืนค่าเดิมทันที
    private func startWatchingSwipes() {
        guard outputListener == nil else { return }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.bindVolumeDevice() }
        }
        outputListener = listener
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                            &outputAddress, .main, listener)
        bindVolumeDevice()
    }

    private func stopWatchingSwipes() {
        if let outputListener {
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                                   &outputAddress, .main, outputListener)
        }
        outputListener = nil
        unbindVolumeDevice()
    }

    /// ผูกกับอุปกรณ์เสียงปัจจุบัน เฉพาะ Bluetooth เพื่อไม่ล็อกเสียงลำโพงเครื่อง
    private func bindVolumeDevice() {
        unbindVolumeDevice()
        // คำสั่งที่ค้างคิวอยู่อาจมาถึงหลังกดหยุด จึงต้องไม่ผูกซ้ำ
        guard isRunning, swipeScrollEnabled,
              let device = defaultOutputDevice(), isBluetooth(device),
              let volume = readVolume(device) else { return }

        // ถ้าเสียงสุดขอบจะปัดต่อไปทางนั้นไม่ได้ จึงต้องเว้นระยะไว้
        originalVolume = volume
        baselineVolume = min(max(volume, 0.1), 0.9)
        if baselineVolume != volume { writeVolume(baselineVolume, device) }

        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.volumeChanged() }
        }
        volumeListener = listener
        volumeDevice = device
        AudioObjectAddPropertyListenerBlock(device, &volumeAddress, .main, listener)
    }

    private func unbindVolumeDevice() {
        guard let device = volumeDevice, let listener = volumeListener else { return }
        AudioObjectRemovePropertyListenerBlock(device, &volumeAddress, .main, listener)
        writeVolume(originalVolume, device)
        volumeDevice = nil
        volumeListener = nil
    }

    private func volumeChanged() {
        guard isRunning, swipeScrollEnabled,
              let device = volumeDevice, let volume = readVolume(device) else { return }
        let change = volume - baselineVolume
        // การคืนค่าของเราเองจะกลับมาที่ baseline จึงไม่นับเป็นการปัด
        guard abs(change) > 0.005 else { return }
        writeVolume(baselineVolume, device)
        scroll(up: change > 0)
        lastPress = change > 0 ? "ล่าสุด: ปัดขึ้น → เลื่อนขึ้น" : "ล่าสุด: ปัดลง → เลื่อนลง"
    }

    private func defaultOutputDevice() -> AudioDeviceID? {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let result = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                                &outputAddress, 0, nil, &size, &device)
        return result == noErr ? device : nil
    }

    private func isBluetooth(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var transport = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport) == noErr else {
            return false
        }
        return transport == kAudioDeviceTransportTypeBluetooth
            || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    private func readVolume(_ device: AudioDeviceID) -> Float32? {
        var volume = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        let result = AudioObjectGetPropertyData(device, &volumeAddress, 0, nil, &size, &volume)
        return result == noErr ? volume : nil
    }

    private func writeVolume(_ volume: Float32, _ device: AudioDeviceID) {
        var volume = volume
        AudioObjectSetPropertyData(device, &volumeAddress, 0, nil,
                                   UInt32(MemoryLayout<Float32>.size), &volume)
    }

    // MARK: - เลือกข้างหูฟัง

    /// ระบบเลือกเองว่าจะส่งข้อมูลจากหูฟังข้างไหน แอปสั่งไม่ได้ จึงทำได้แค่กรองข้อมูลที่รับ
    /// ค่าเริ่มต้นใช้ข้างที่ระบบส่งมา เพราะการรับเฉพาะข้างขวาทำให้เคอร์เซอร์ค้างเมื่อระบบส่งข้างซ้าย
    private func acceptSensor(_ sensor: CMDeviceMotion.SensorLocation) -> Bool {
        if sensor != activeSensor {
            // มุมของแต่ละข้างไม่ตรงกัน ต้องตั้งจุดอ้างอิงใหม่ ไม่งั้นเคอร์เซอร์จะกระโดด
            activeSensor = sensor
            recenter()
            basePoint = currentCursor()
        }
        guard isRunning, mode == .joystick, rightBudOnly, sensor == .headphoneLeft else { return true }
        setStatus("ระบบกำลังส่งข้อมูลจากหูฟังซ้าย — เคอร์เซอร์จะหยุดจนกว่าระบบจะสลับกลับ")
        return false
    }

    /// ข้อมูลมาถี่มาก การตั้งค่า @Published ซ้ำจะทำให้หน้าจอวาดใหม่โดยเปล่าประโยชน์
    private func setStatus(_ text: String) {
        if status != text { status = text }
    }

    private var workingStatus: String {
        switch activeSensor {
        case .headphoneLeft: return "กำลังทำงาน (ข้อมูลจากหูฟังซ้าย)"
        case .headphoneRight: return "กำลังทำงาน (ข้อมูลจากหูฟังขวา)"
        default: return "กำลังทำงาน"
        }
    }

    // MARK: - ใช้สายตาพาเคอร์เซอร์ไปใกล้เป้า (เฉพาะโหมดหัว)

    func calibrateGaze() {
        guard isRunning, mode == .head, eyeTrackingEnabled, gazeCameraOn, !isCalibrating else { return }
        isCalibrating = true
        gazeStatus = "กำลังคาลิเบรต…"
        let calibrator = GazeCalibrator { [weak self] model in
            guard let self else { return }
            self.isCalibrating = false
            self.calibrator = nil
            self.recenter()
            self.basePoint = self.currentCursor()
            self.blinkDetector.reset()
            self.headGesture.reset()
            if let model {
                self.gazeModel = model
                self.gazeSamples = []
                self.gazeStatus = "พร้อมใช้ — มองเป้าแล้วขยับหัว"
            } else {
                self.gazeStatus = self.gazeModel == nil
                    ? "คาลิเบรตไม่สำเร็จ — ลองใหม่โดยให้กล้องเห็นหน้าชัดๆ"
                    : "คาลิเบรตไม่สำเร็จ — ยังใช้ค่าเดิมอยู่"
            }
        }
        self.calibrator = calibrator
        calibrator.start()
    }

    /// เปิดกล้องเฉพาะตอนที่ใช้จริง
    private func updateGazeCamera() {
        guard isRunning, mode == .head, eyeTrackingEnabled else {
            if gazeCameraOn { gazeCamera.stop() }
            gazeCameraOn = false
            gazeSamples = []
            blinkDetector.reset()
            return
        }
        guard !gazeCameraOn else { return }

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            gazeCameraOn = true
            gazeCamera.onFrame = { [weak self] features, openness in
                if let features { self?.receiveGaze(features) }
                if let openness { self?.receiveEyeOpenness(openness) }
            }
            gazeCamera.start()
            if gazeModel == nil { gazeStatus = "กล้องเปิดแล้ว — กดคาลิเบรตก่อนใช้" }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { @Sendable [weak self] _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.updateGazeCamera() }
                }
            }
        default:
            gazeStatus = "กรุณาอนุญาตกล้องใน Privacy & Security แล้วเปิดแอปใหม่"
        }
    }

    private func receiveGaze(_ features: [Double]) {
        if isCalibrating { calibrator?.receive(features) }
        guard !isCalibrating, let gazeModel else { return }
        let now = Date()
        gazeSamples.append((now, gazeModel.predict(features)))
        gazeSamples.removeAll { now.timeIntervalSince($0.time) > gazeMaxAge }
    }

    private func receiveEyeOpenness(_ openness: Double) {
        guard blinkClickEnabled, !isCalibrating else { return }
        let now = Date()
        let event = blinkDetector.update(openness: openness, at: now)
        let threshold = blinkDetector.closeThreshold ?? 0
        let state = blinkDetector.isClosed ? "ปิด" : "เปิด"
        blinkReading = String(format: "ตา%@: %.2f (ปิดเมื่อต่ำกว่า %.2f)", state, openness, threshold)
        blinkLog.notice("open=\(openness, format: .fixed(precision: 3), privacy: .public) limit=\(threshold, format: .fixed(precision: 3), privacy: .public) closed=\(self.blinkDetector.isClosed, privacy: .public)")

        guard let event else { return }
        let name = event == .doubleBlink ? "double" : "long"
        guard now.timeIntervalSince(headGesture.lastMotion) >= blinkHeadStill else {
            blinkLog.notice("event=\(name, privacy: .public) ignored=head-moving")
            gazeStatus = "จับการกะพริบได้ แต่ไม่นับเพราะหัวเพิ่งขยับ"
            return
        }
        guard now >= pausedUntil else {
            blinkLog.notice("event=\(name, privacy: .public) ignored=paused")
            gazeStatus = "จับการกะพริบได้ แต่ไม่นับเพราะเพิ่งใช้ trackpad"
            return
        }
        guard let p = currentCursor() else { return }
        blinkLog.notice("event=\(name, privacy: .public) clicked")

        click(at: p, button: event == .doubleBlink ? .left : .right)
        // ให้เคอร์เซอร์อยู่ตรงจุดที่คลิก แล้วขยับต่อจากมุมหัวตอนนี้ ไม่กระโดดกลับ
        basePoint = p
        refYaw = nil
        recentPoints = []
        gazeStatus = event == .doubleBlink
            ? "ล่าสุด: กะพริบ 2 ครั้ง → คลิกซ้าย"
            : "ล่าสุด: หลับตาค้าง → คลิกขวา"
    }

    /// จุดกึ่งกลางของจุดมองล่าสุด ค่าจากกล้องแกว่งมาก ใช้ค่ากลางเพื่อตัดค่าที่กระโดดผิดปกติ
    private func currentGazePoint() -> CGPoint? {
        let now = Date()
        let recent = gazeSamples.filter { now.timeIntervalSince($0.time) <= gazeMaxAge }
        guard recent.count >= gazeMinSamples else { return nil }
        let bounds = CGDisplayBounds(CGMainDisplayID())
        let xs = recent.map(\.point.x).sorted()
        let ys = recent.map(\.point.y).sorted()
        // ช่วงกลาง 50% ของจุดมอง ถ้ากว้างเกินไปแปลว่าตากำลังกวาด หรือกล้องอ่านไม่นิ่ง
        let spreadX = xs[xs.count * 3 / 4] - xs[xs.count / 4]
        let spreadY = ys[ys.count * 3 / 4] - ys[ys.count / 4]
        guard hypot(spreadX, spreadY) <= gazeMaxSpread else { return nil }
        let x = xs[xs.count / 2]
        let y = ys[ys.count / 2]
        return CGPoint(x: min(max(x, bounds.minX), bounds.maxX - 1),
                       y: min(max(y, bounds.minY), bounds.maxY - 1))
    }

    /// กระโดดตอนเริ่มขยับหัวเท่านั้น เคอร์เซอร์จึงไม่วิ่งตามเวลาแค่กวาดตาอ่านจอ
    private func jumpToGazeIfNeeded(yaw: Double, pitch: Double) {
        guard eyeTrackingEnabled else { return }
        let now = Date()
        guard let moved = headGesture.update(yaw: yaw, pitch: pitch, at: now),
              now.timeIntervalSince(lastGazeJump) >= gazeCooldown,
              let gaze = currentGazePoint(), let cursor = currentCursor(),
              hypot(gaze.x - cursor.x, gaze.y - cursor.y) >= gazeMinJump else { return }

        // ต้องหันไปทางเดียวกับจุดที่มอง ถ้าสวนทางแปลว่าจุดมองน่าจะผิด หรือตั้งใจเล็งเอง
        let headX = (invertX ? moved.dYaw : -moved.dYaw)
        let headY = (invertY ? moved.dPitch : -moved.dPitch)
        guard headX * Double(gaze.x - cursor.x) + headY * Double(gaze.y - cursor.y) > 0 else { return }

        // เริ่มเล็งต่อจากจุดที่มอง ด้วยมุมหัวตอนนี้
        lastGazeJump = now
        basePoint = gaze
        refYaw = yaw
        refPitch = pitch
        sx = 0; sy = 0
        recentPoints = []
    }

    // MARK: - แปลงมุมหัวเป็นตำแหน่งเมาส์

    private func handle(yaw: Double, pitch: Double) {
        guard isRunning, !isCalibrating else { return }

        // ระหว่างใช้ trackpad ไม่ยุ่งกับเคอร์เซอร์
        if Date() < pausedUntil { return }

        if mode == .joystick {
            handleJoystick(yaw: yaw, pitch: pitch)
            return
        }

        // เพิ่งปล่อย trackpad → ใช้ตำแหน่งเคอร์เซอร์ตอนนี้ + มุมหัวตอนนี้เป็นจุดอ้างอิงใหม่
        if needsReanchor {
            needsReanchor = false
            refYaw = yaw
            refPitch = pitch
            basePoint = currentCursor()
            sx = 0; sy = 0
        }

        jumpToGazeIfNeeded(yaw: yaw, pitch: pitch)

        if refYaw == nil {
            refYaw = yaw
            refPitch = pitch
            sx = 0; sy = 0
        }
        setStatus(workingStatus)
        updateDeflection(yaw: yaw, pitch: pitch)

        let bounds = CGDisplayBounds(CGMainDisplayID())
        let base = basePoint ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let offset = CGSize(width: CGFloat(sx) * bounds.width / 2,
                            height: CGFloat(sy) * bounds.height / 2)
        let fit = fitCursor(base: base, offset: offset, in: bounds)
        let p = fit.point
        basePoint = fit.base
        moveMouse(to: p)
        let now = Date()
        recentPoints.append((now, p))
        recentPoints.removeAll { now.timeIntervalSince($0.time) > 1 }
        if dwellEnabled { checkDwell(at: p) }
    }

    /// แปลงมุมที่ต่างจากจุดอ้างอิงเป็นจำนวนครึ่งจอ เก็บไว้ใน sx, sy
    /// ไม่จำกัดที่ 1 เพราะจุดอ้างอิงอาจอยู่ไกลจากกลางจอ ทำให้ไปไม่ถึงขอบอีกด้าน
    private func updateDeflection(yaw: Double, pitch: Double) {
        let dYaw = angleDiff(yaw, refYaw!) * 180 / .pi
        let dPitch = (pitch - refPitch!) * 180 / .pi

        // หันซ้าย = yaw เป็นบวก → เคอร์เซอร์ไปซ้าย
        var nx = -dYaw / range
        // แกนตั้งใช้ช่วงแคบกว่า เพราะก้ม-เงยได้น้อยกว่าหันข้าง
        var ny = -dPitch / (range * 0.6)
        if invertX { nx = -nx }
        if invertY { ny = -ny }

        // smoothing แบบ low-pass
        let a = 1 - min(smoothing, 0.95)
        sx += (nx - sx) * a
        sy += (ny - sy) * a
    }

    // MARK: - โหมดจอย

    private func handleJoystick(yaw: Double, pitch: Double) {
        // เพิ่งปล่อย trackpad → ไม่นับมุมที่หมุนไประหว่างนั้น ขยับต่อจากเคอร์เซอร์ตอนนี้
        if needsReanchor {
            needsReanchor = false
            refYaw = nil
            joystickPoint = nil
        }

        setStatus(workingStatus)
        guard let lastYaw = refYaw, let lastPitch = refPitch else {
            refYaw = yaw
            refPitch = pitch
            pendingX = 0
            pendingY = 0
            return
        }
        refYaw = yaw
        refPitch = pitch

        let dYaw = angleDiff(yaw, lastYaw) * 180 / .pi
        let dPitch = (pitch - lastPitch) * 180 / .pi
        let bounds = CGDisplayBounds(CGMainDisplayID())

        // อัตราขยับเท่าโหมดหัว แต่ไม่จำกัดช่วงองศา และไม่มีจุดกลางให้ต้องคอยเล็งกลับ
        if abs(dYaw) >= joystickNoise {
            pendingX += (invertX ? dYaw : -dYaw) / range * Double(bounds.width) / 2
        }
        if abs(dPitch) >= joystickNoise {
            pendingY += (invertY ? dPitch : -dPitch) / (range * 0.6) * Double(bounds.height) / 2
        }

        // smoothing แบบเดียวกับโหมดหัว
        let a = 1 - min(smoothing, 0.95)
        let stepX = pendingX * a
        let stepY = pendingY * a

        let p: CGPoint
        if hypot(stepX, stepY) < 0.05 {
            // แทบไม่ขยับ: ไม่ส่ง event เพื่อไม่กวนการใช้เมาส์อื่น
            joystickPoint = nil
            guard let cursor = currentCursor() else { return }
            p = cursor
        } else {
            guard let start = joystickPoint ?? currentCursor() else { return }
            pendingX -= stepX
            pendingY -= stepY
            p = CGPoint(
                x: min(max(start.x + CGFloat(stepX), bounds.minX), bounds.maxX - 1),
                y: min(max(start.y + CGFloat(stepY), bounds.minY), bounds.maxY - 1)
            )
            joystickPoint = p
            moveMouse(to: p)
        }
        let now = Date()
        recentPoints.append((now, p))
        recentPoints.removeAll { now.timeIntervalSince($0.time) > 1 }
        if dwellEnabled { checkDwell(at: p) }
    }

    // MARK: - คลิกแบบจ้องค้าง

    private func checkDwell(at p: CGPoint) {
        guard let anchor = dwellAnchor, hypot(p.x - anchor.x, p.y - anchor.y) < dwellRadius else {
            dwellAnchor = p
            dwellStart = Date()
            dwellFired = false
            return
        }
        if !dwellFired && Date().timeIntervalSince(dwellStart) >= dwellTime {
            click(at: p)
            dwellFired = true
        }
    }

    // MARK: - สั่งเมาส์

    private func post(_ type: CGEventType, at p: CGPoint, button: CGMouseButton = .left) {
        guard let e = CGEvent(mouseEventSource: nil, mouseType: type,
                              mouseCursorPosition: p, mouseButton: button) else { return }
        e.setIntegerValueField(.eventSourceUserData, value: headMouseMarker)
        if type != .mouseMoved { e.setIntegerValueField(.mouseEventClickState, value: 1) }
        e.post(tap: .cghidEventTap)
    }

    private func moveMouse(to p: CGPoint) {
        post(.mouseMoved, at: p)
    }

    private func click(at p: CGPoint, button: CGMouseButton = .left) {
        // หยุดขยับเคอร์เซอร์ระหว่างคลิก เพื่อไม่ให้ปุ่มกดลงกับปล่อยคนละจุด
        pausedUntil = max(pausedUntil, Date().addingTimeInterval(clickHold * 2))
        post(button == .left ? .leftMouseDown : .rightMouseDown, at: p, button: button)
        Task { @MainActor [clickHold] in
            try? await Task.sleep(for: .seconds(clickHold))
            self.post(button == .left ? .leftMouseUp : .rightMouseUp, at: p, button: button)
        }
    }

    private func scroll(up: Bool) {
        let lines = Int32(scrollAmount) * (up ? 1 : -1)
        guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                              wheel1: lines, wheel2: 0, wheel3: 0) else { return }
        e.setIntegerValueField(.eventSourceUserData, value: headMouseMarker)
        e.post(tap: .cghidEventTap)
    }

    private func currentCursor() -> CGPoint? {
        CGEvent(source: nil)?.location
    }

    private func requestAccessibility() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let trusted = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        if !trusted {
            status = "กรุณาอนุญาต Accessibility แล้วกดเริ่มอีกครั้ง"
        }
        return trusted
    }

    // MARK: - ตัวช่วย

    private func angleDiff(_ a: Double, _ b: Double) -> Double {
        var d = a - b
        while d > .pi { d -= 2 * .pi }
        while d < -.pi { d += 2 * .pi }
        return d
    }
}

// MARK: - แจ้งเตือนเมื่อ AirPods เชื่อม / หลุด

extension HeadTracker: CMHeadphoneMotionManagerDelegate {
    nonisolated func headphoneMotionManagerDidConnect(_ manager: CMHeadphoneMotionManager) {
        Task { @MainActor in
            self.connected = true
            self.recenter()
        }
    }

    nonisolated func headphoneMotionManagerDidDisconnect(_ manager: CMHeadphoneMotionManager) {
        Task { @MainActor in
            self.connected = false
            self.status = "AirPods หลุดการเชื่อมต่อ"
        }
    }
}
