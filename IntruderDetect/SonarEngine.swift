import AppKit
import AVFoundation
import AudioToolbox
import Foundation
import os

private let sonarLog = Logger(subsystem: "local.mytools", category: "sonar")

/// ตัวสร้างคลื่น sine สำหรับเธรดเสียง (realtime) — ค่า target ตั้งจาก main, ค่าอื่นแตะเฉพาะในเธรดเสียง
final class SineGenerator: @unchecked Sendable {
    var frequency: Double
    var targetAmplitude: Float = 0      // ค่อย ๆ ไล่ไปหาค่านี้ (fade) กันเสียงคลิก
    private(set) var amplitude: Float = 0
    private var phase: Double = 0
    private let sampleRate: Double
    private let rampPerSample: Float

    init(frequency: Double, sampleRate: Double) {
        self.frequency = frequency
        self.sampleRate = sampleRate
        rampPerSample = Float(1 / (0.08 * sampleRate))   // fade ~80 ms จาก 0 → 1
    }

    func render(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int) {
        let step = 2 * Double.pi * frequency / sampleRate
        let target = targetAmplitude
        for i in 0..<frames {
            if amplitude < target { amplitude = min(target, amplitude + rampPerSample) }
            else if amplitude > target { amplitude = max(target, amplitude - rampPerSample) }
            let sample = Float(sin(phase)) * amplitude
            phase += step
            if phase > 2 * Double.pi { phase -= 2 * Double.pi }
            for buffer in buffers {
                buffer.mData?.assumingMemoryBound(to: Float.self)[i] = sample
            }
        }
    }
}

/// Sonar: ส่งคลื่นเสียงความถี่สูงทางลำโพงในตัว แล้วฟังเสียงสะท้อนจากไมค์ในตัว เพื่อจับการเคลื่อนไหว (Doppler)
/// - เสียงออกทางลำโพงในตัวเสมอ ไม่ว่าเสียงระบบจะออกทางไหน (เพลงยังออก AirPods ได้ตามปกติ)
/// - ไมค์รับแบบดิบ ไม่เปิด voice processing / echo cancellation / noise suppression
/// - ไม่บันทึกเสียง: ประมวลผลในหน่วยความจำแล้วทิ้งทันที
@MainActor
final class SonarEngine: ObservableObject {
    struct LogEntry: Identifiable {
        let id = UUID()
        let time: Date
        let event: SonarEvent
    }

    // MARK: ค่าที่ปรับได้ (ส่วนสอบเทียบจะตั้งค่าพวกนี้ให้)

    @Published var frequency: Double {
        didSet {
            store(frequency, "frequency")
            if let dsp {
                actualFrequency = Self.snap(frequency, sampleRate: dsp.sampleRate)
                generator?.frequency = actualFrequency
                dsp.frequency = actualFrequency
            }
            detector.reset()
        }
    }
    /// ความดังจริงของเสียง Sonar (dB เทียบลำโพงดังสุด) = ความแรงสัญญาณ + ระดับเสียงลำโพง
    /// ใช้ค่านี้แทนการตั้งระดับเสียงตรง ๆ เพื่อให้ความดังคงที่ไม่ว่าผู้ใช้ตั้งลำโพงไว้เท่าไร
    @Published var toneDB: Double { didSet { store(toneDB, "toneDB"); if running { applyLevel() } } }
    /// ให้ IntruderDetect จัดการเสียงลำโพงในตัว (เปิดเสียงที่ระดับต่ำสุดที่ใช้ได้ แล้วคืนค่าเดิมตอนหยุด)
    @Published var manageSpeaker: Bool { didSet { store(manageSpeaker, "manageSpeaker"); if !manageSpeaker { speaker.release() } } }
    /// สอบเทียบผ่านแล้ว
    @Published private(set) var calibrated: Bool
    @Published private(set) var calibratedFrequency: Double?
    @Published var thresholdDB: Double { didSet { store(thresholdDB, "thresholdDB"); detector.thresholdDB = Float(thresholdDB) } }
    @Published var framesRequired: Int { didSet { store(framesRequired, "framesRequired"); detector.framesRequired = framesRequired } }

    // MARK: สถานะ

    @Published private(set) var running = false
    @Published private(set) var micAuth = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published private(set) var error: String?
    @Published private(set) var outputName: String?
    @Published private(set) var inputName: String?
    @Published private(set) var sampleRate: Double = 0
    /// ความถี่ที่ส่งจริง (ปัดให้ตรงช่อง FFT พอดี กันเสียงตรงรั่วไปทับช่วงที่ใช้ตรวจ)
    @Published private(set) var actualFrequency: Double = 0
    @Published private(set) var speakerMuted: Bool?
    @Published private(set) var speakerVolume: Float?
    @Published private(set) var frame: SonarFrame?
    @Published private(set) var upRise: Float = 0
    @Published private(set) var downRise: Float = 0
    @Published private(set) var noiseRejected = false
    /// ค่าสูงสุดใน 5 วินาทีล่าสุด (ดูว่าการเคลื่อนไหวจริงขึ้นถึงกี่ dB ใช้ตั้งความไว)
    @Published private(set) var upPeak: Float = 0
    @Published private(set) var downPeak: Float = 0
    private var recentRises: [(time: Date, up: Float, down: Float)] = []
    @Published private(set) var state: SonarEvent = .still
    @Published private(set) var log: [LogEntry] = []
    @Published private(set) var cpuPercent: Double?
    /// ความแรงสัญญาณที่ส่งจริง (0–1) หลังคิดระดับเสียงลำโพงแล้ว
    @Published private(set) var signalAmplitude: Float = 0

    /// เหตุการณ์สำหรับส่วนอื่น (ส่วนที่ 4 จะใช้เชื่อมกับกล้อง)
    var onEvent: ((SonarEvent) -> Void)?

    private var outputEngine: AVAudioEngine?
    private var inputEngine: AVAudioEngine?
    private var generator: SineGenerator?
    private var dsp: SonarDSP?
    private var detector = SonarDetector()
    private var lastPublish = Date.distantPast
    private var cpuTimer: Timer?
    private var lastCPU: (wall: Date, cpu: Double)?
    let speaker = SpeakerGuard()
    /// ระหว่างสอบเทียบ: เก็บค่าทุกเฟรมไว้คำนวณ
    private var collected: [(up: Float, down: Float, snr: Float)]?

    init() {
        let d = UserDefaults.standard
        func value<T>(_ key: String, _ fallback: T) -> T { d.object(forKey: "intruder.sonar." + key) as? T ?? fallback }
        frequency = value("frequency", 19_000.0)
        toneDB = value("toneDB", -34.0)     // วัดจากเครื่องจริง: คลื่น 50% + ลำโพง −28 dB ใช้ได้ดี
        manageSpeaker = value("manageSpeaker", true)
        calibrated = value("calibrated", false)
        calibratedFrequency = d.object(forKey: "intruder.sonar.calibratedFrequency") as? Double
        thresholdDB = value("thresholdDB", 6.0)
        framesRequired = value("framesRequired", 3)
        detector.thresholdDB = Float(thresholdDB)
        detector.framesRequired = framesRequired
        refreshDevices()
    }

    // MARK: - คำสั่ง

    func refreshDevices() {
        micAuth = AVCaptureDevice.authorizationStatus(for: .audio)
        let out = BuiltInAudio.output
        outputName = out?.name
        inputName = BuiltInAudio.input?.name
        speakerMuted = out.flatMap { BuiltInAudio.isMuted($0.id) }
        speakerVolume = out.flatMap { BuiltInAudio.volume($0.id) }
    }

    /// ขอสิทธิ์ไมค์ (ถ้ายังไม่เคยถาม) แล้วเริ่ม
    func start() {
        error = nil
        refreshDevices()
        switch micAuth {
        case .authorized:
            startEngines()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self.refreshDevices()
                        if self.micAuth == .authorized { self.startEngines() } else { self.error = "ไม่ได้รับสิทธิ์ไมโครโฟน" }
                    }
                }
            }
        default:
            error = "ไม่ได้รับสิทธิ์ไมโครโฟน — เปิดที่ System Settings → Privacy & Security → Microphone"
        }
    }

    /// หยุดแบบค่อย ๆ ลดเสียง (กันเสียงคลิก)
    func stop() {
        guard running else { return }
        generator?.targetAmplitude = 0
        running = false
        cpuTimer?.invalidate()
        cpuTimer = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            MainActor.assumeIsolated { self?.teardown() }
        }
        sonarLog.notice("stop")
    }

    func clearLog() { log = [] }

    /// เหตุที่ Sonar เริ่มไม่ได้ตอนนี้ (nil = พร้อม) — ใช้แสดงใน panel/badge
    var blockingReason: String? {
        guard BuiltInAudio.output != nil, BuiltInAudio.input != nil else {
            return "ไม่มีลำโพงหรือไมค์ในตัว หรือพับฝาต่อจอนอกอยู่"
        }
        if micAuth == .denied || micAuth == .restricted { return "ไม่ได้รับสิทธิ์ไมโครโฟน" }
        if !manageSpeaker, speakerMuted == true { return "ลำโพงในตัวปิดเสียงอยู่ และปิดตัวเลือกให้ IntruderDetect จัดการเสียงไว้" }
        return nil
    }

    /// เริ่มแล้วรอจนทำงาน (สูงสุด 5 วิ) — ใช้ตอนสอบเทียบ
    func startAndWait() async -> Bool {
        start()
        for _ in 0..<50 where !running && error == nil {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return running
    }

    /// เก็บค่าทุกเฟรมช่วงหนึ่ง (รอให้นิ่งก่อน settle วินาที) — ใช้ตอนสอบเทียบ
    func collect(seconds: Double, settle: Double = 0.4) async -> [(up: Float, down: Float, snr: Float)] {
        try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
        collected = []
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        defer { collected = nil }
        return collected ?? []
    }

    /// บันทึกผลการสอบเทียบ
    func saveCalibration(frequency: Double, toneDB: Double, thresholdDB: Double) {
        self.frequency = frequency
        self.toneDB = toneDB
        self.thresholdDB = thresholdDB
        calibrated = true
        calibratedFrequency = frequency
        store(true, "calibrated")
        store(frequency, "calibratedFrequency")
        detector.reset()
    }

    /// ความแรงสัญญาณที่ต้องใช้ให้ได้ความดังจริงเท่า toneDB ตามระดับเสียงลำโพงตอนนี้
    private func amplitudeForLevel() -> Float {
        guard let out = BuiltInAudio.output else { return 0 }
        let volumeDB = BuiltInAudio.volumeDB(out.id) ?? 0
        return min(1, max(0, pow(10, Float(toneDB - Double(volumeDB)) / 20)))
    }

    /// ตั้งลำโพง (ถ้าให้จัดการ) แล้วคำนวณความแรงสัญญาณ
    private func applyLevel() {
        if manageSpeaker {
            // ลำโพงต้องดังพอให้สัญญาณ ~50% ได้ความดังตามต้องการ (เหลือที่ไว้ปรับขึ้นลง)
            if let problem = speaker.take(minimumDB: Float(toneDB) + 6) { error = problem }
        }
        signalAmplitude = amplitudeForLevel()
        generator?.targetAmplitude = signalAmplitude
    }

    /// เช็กทุก 2 วิระหว่างทำงาน: ผู้ใช้ปรับเสียงลำโพงเองไหม
    private func watchSpeaker() {
        if manageSpeaker {
            switch speaker.checkUserChange() {
            case .none: break
            case .adjusted:
                // เคารพระดับเสียงใหม่ แค่ปรับความแรงสัญญาณให้ความดังจริงเท่าเดิม
                signalAmplitude = amplitudeForLevel()
                generator?.targetAmplitude = signalAmplitude
            case .muted:
                error = "คุณปิดเสียงลำโพงในตัวเอง — Sonar หยุดทำงาน"
                stop()
            }
        } else if speakerMuted == true {
            error = "ลำโพงในตัวถูกปิดเสียง — Sonar หยุดทำงาน"
            stop()
        } else {
            signalAmplitude = amplitudeForLevel()
            generator?.targetAmplitude = signalAmplitude
        }
    }

    static func openMicrophoneSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
    }

    // MARK: - เครื่องเสียง

    private func startEngines() {
        guard !running else { return }
        guard let out = BuiltInAudio.output else { error = "ไม่พบลำโพงในตัวเครื่อง (หรือพับฝาต่อจอนอกอยู่)"; return }
        guard let inp = BuiltInAudio.input else { error = "ไม่พบไมค์ในตัวเครื่อง (หรือพับฝาต่อจอนอกอยู่)"; return }
        if !manageSpeaker, BuiltInAudio.isMuted(out.id) == true {
            error = "ลำโพงในตัวปิดเสียงอยู่ — เปิดเสียงเอง หรือเปิดตัวเลือกให้ IntruderDetect จัดการเสียงลำโพง"
            return
        }

        do {
            // เสียงออก: engine แยก ผูกกับลำโพงในตัว
            let outEngine = AVAudioEngine()
            try Self.setDevice(out.id, on: outEngine.outputNode)
            let rate = outEngine.outputNode.outputFormat(forBus: 0).sampleRate > 0
                ? outEngine.outputNode.outputFormat(forBus: 0).sampleRate : out.sampleRate
            guard frequency < rate / 2 - 500 else { throw SonarError("ลำโพงทำงานที่ \(Int(rate)) Hz ส่ง \(Int(frequency)) Hz ไม่ได้") }
            let tone = Self.snap(frequency, sampleRate: inp.sampleRate)
            let gen = SineGenerator(frequency: tone, sampleRate: rate)
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
            let source = AVAudioSourceNode(format: format) { _, _, frameCount, bufferList -> OSStatus in
                gen.render(UnsafeMutableAudioBufferListPointer(bufferList), frames: Int(frameCount))
                return noErr
            }
            outEngine.attach(source)
            outEngine.connect(source, to: outEngine.mainMixerNode, format: format)
            outEngine.prepare()
            try outEngine.start()

            // เสียงเข้า: engine แยก ผูกกับไมค์ในตัว (ไม่เปิด voice processing)
            let inEngine = AVAudioEngine()
            try Self.setDevice(inp.id, on: inEngine.inputNode)
            let inFormat = inEngine.inputNode.outputFormat(forBus: 0)
            guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else { throw SonarError("อ่านรูปแบบเสียงจากไมค์ไม่ได้") }
            guard frequency < inFormat.sampleRate / 2 - 500 else { throw SonarError("ไมค์ทำงานที่ \(Int(inFormat.sampleRate)) Hz รับ \(Int(frequency)) Hz ไม่ได้") }
            guard let dsp = SonarDSP(sampleRate: inFormat.sampleRate, frequency: Self.snap(frequency, sampleRate: inFormat.sampleRate)) else {
                throw SonarError("สร้าง FFT ไม่ได้")
            }
            gen.frequency = dsp.frequency
            inEngine.inputNode.installTap(onBus: 0, bufferSize: AVAudioFrameCount(SonarDSP.hop), format: inFormat) { [weak self] buffer, _ in
                let frames = dsp.process(buffer)          // เธรดเสียง: FFT แล้วทิ้งเสียงดิบ
                guard !frames.isEmpty else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.receive(frames) }
                }
            }
            inEngine.prepare()
            try inEngine.start()

            outputEngine = outEngine
            inputEngine = inEngine
            generator = gen
            self.dsp = dsp
            sampleRate = inFormat.sampleRate
            actualFrequency = dsp.frequency
            detector.reset()
            state = .still
            running = true
            applyLevel()
            startCPUMonitor()
            sonarLog.notice("start f=\(Int(self.frequency)) tone=\(self.toneDB, format: .fixed(precision: 1))dB amp=\(self.signalAmplitude, format: .fixed(precision: 3)) out=\(out.name, privacy: .public) in=\(inp.name, privacy: .public) rate=\(Int(inFormat.sampleRate))")
        } catch {
            teardown()
            self.error = (error as? SonarError)?.message ?? "เริ่ม Sonar ไม่ได้: \(error.localizedDescription)"
            sonarLog.error("start failed: \(self.error ?? "", privacy: .public)")
        }
    }

    private func teardown() {
        inputEngine?.inputNode.removeTap(onBus: 0)
        inputEngine?.stop()
        outputEngine?.stop()
        inputEngine = nil
        outputEngine = nil
        generator = nil
        dsp = nil
        frame = nil
        running = false
        collected = nil
        speaker.release()   // คืนเสียงลำโพงเดิม
    }

    /// ปัดความถี่ให้ตรงกลางช่อง FFT พอดี: ถ้าไม่ตรง Hann window จะทำให้เสียงตรงรั่วไปหลายช่อง จนกลบเสียงสะท้อนที่เบากว่ามาก
    static func snap(_ frequency: Double, sampleRate: Double) -> Double {
        let bin = sampleRate / Double(SonarDSP.size)
        return (frequency / bin).rounded() * bin
    }

    private static func setDevice(_ id: AudioDeviceID, on node: AVAudioIONode) throws {
        guard let unit = node.audioUnit else { throw SonarError("เข้าถึง audio unit ไม่ได้") }
        var device = id
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                          &device, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard status == noErr else { throw SonarError("เลือกอุปกรณ์เสียงในตัวไม่ได้ (รหัส \(status))") }
    }

    // MARK: - ผลวิเคราะห์

    private func receive(_ frames: [SonarFrame]) {
        guard running else { return }
        let now = Date()
        for f in frames {
            let event = detector.feed(f)
            recentRises.append((now, detector.upRise, detector.downRise))
            collected?.append((detector.upRise, detector.downRise, f.carrierDB - f.floorDB))
            // ตัวเลขล้วน (ไม่มีเสียง) ไว้ดูค่าจริงตอนทดสอบ: log show --debug --predicate 'category == "sonar"'
            sonarLog.debug("frame up=\(self.detector.upRise, format: .fixed(precision: 1)) down=\(self.detector.downRise, format: .fixed(precision: 1)) ref=\(self.detector.refRise, format: .fixed(precision: 1)) carrier=\(f.carrierDB, format: .fixed(precision: 1)) floor=\(f.floorDB, format: .fixed(precision: 1)) noise=\(self.detector.noiseRejected)")
            if let event {
                state = event
                log.insert(LogEntry(time: Date(), event: event), at: 0)
                if log.count > 30 { log.removeLast() }
                onEvent?(event)
                sonarLog.info("event \(event.rawValue, privacy: .public) up=\(self.detector.upRise, format: .fixed(precision: 1)) down=\(self.detector.downRise, format: .fixed(precision: 1))")
            }
        }
        // อัปเดตหน้าจอไม่เกิน ~10 ครั้ง/วิ
        guard now.timeIntervalSince(lastPublish) >= 0.1, let last = frames.last else { return }
        lastPublish = now
        frame = last
        upRise = detector.upRise
        downRise = detector.downRise
        noiseRejected = detector.noiseRejected
        recentRises.removeAll { now.timeIntervalSince($0.time) > 5 }
        upPeak = recentRises.map(\.up).max() ?? 0
        downPeak = recentRises.map(\.down).max() ?? 0
    }

    /// CPU ของทั้งแอป (% ของหนึ่ง core) วัดทุก 2 วิ
    private func startCPUMonitor() {
        lastCPU = (Date(), Self.processCPUSeconds())
        cpuTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let last = self.lastCPU else { return }
                let now = (Date(), Self.processCPUSeconds())
                let wall = now.0.timeIntervalSince(last.wall)
                if wall > 0 { self.cpuPercent = (now.1 - last.cpu) / wall * 100 }
                self.lastCPU = now
                self.refreshDevices()
                self.watchSpeaker()
            }
        }
    }

    private static func processCPUSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    private func store(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: "intruder.sonar." + key)
    }
}

private struct SonarError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}
