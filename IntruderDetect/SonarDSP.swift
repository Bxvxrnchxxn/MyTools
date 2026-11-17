import Accelerate
import AVFoundation
import Foundation

/// ผลวิเคราะห์หนึ่งเฟรม (หน้าต่าง 4096 sample)
struct SonarFrame {
    var carrierDB: Float          // ความแรงของเสียง Sonar ที่ไมค์รับได้ (dB เทียบ full scale)
    var floorDB: Float            // พื้นเสียงรบกวนแถว ๆ นั้น
    var upDB: Float               // พลังงานฝั่งความถี่สูงกว่า (เข้าใกล้) เทียบกับเสียง Sonar
    var downDB: Float             // พลังงานฝั่งความถี่ต่ำกว่า (ออกห่าง) เทียบกับเสียง Sonar
    var refDB: Float              // พลังงานนอกช่วง Sonar (ใช้จับเสียงรบกวนแบบกว้าง เช่น ฉาบในเพลง)
    var spectrum: [Float]         // dB ของ bin รอบความถี่ Sonar (สำหรับกราฟดีบัก)
    var centerIndex: Int          // ตำแหน่งความถี่ Sonar ใน spectrum
    var binHz: Double
}

/// แปลงเสียงจากไมค์เป็น SonarFrame ด้วย FFT (vDSP) — เรียกจากเธรดของ audio tap เท่านั้น
/// ประมวลผลในหน่วยความจำแล้วทิ้ง ไม่เก็บเสียงลงดิสก์
final class SonarDSP: @unchecked Sendable {
    static let size = 4096
    static let hop = 2048                 // ซ้อนกัน 50% → ~23 เฟรม/วินาทีที่ 48 kHz
    static let bandHz = 200.0             // ดูช่วงความถี่ส่ง ±200 Hz
    static let centerSkip = 2             // ตัดช่องกลาง ±2 bin (เสียงตรง + เสียงสะท้อนจากของนิ่ง)
    static let spectrumBins = 30          // กราฟดีบัก: ±30 bin

    let sampleRate: Double
    /// ความถี่ที่ส่งอยู่ (ตั้งจาก main thread — อ่านค่าเดียว ไม่ต้องล็อค)
    var frequency: Double

    private var pending: [Float] = []
    private let window: [Float]
    private let setup: vDSP_DFT_Setup
    private var real = [Float](repeating: 0, count: SonarDSP.size / 2)
    private var imag = [Float](repeating: 0, count: SonarDSP.size / 2)
    private var outReal = [Float](repeating: 0, count: SonarDSP.size / 2)
    private var outImag = [Float](repeating: 0, count: SonarDSP.size / 2)
    private var power = [Float](repeating: 0, count: SonarDSP.size / 2)

    init?(sampleRate: Double, frequency: Double) {
        guard let setup = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(Self.size), .FORWARD) else { return nil }
        self.setup = setup
        self.sampleRate = sampleRate
        self.frequency = frequency
        var w = [Float](repeating: 0, count: Self.size)
        vDSP_hann_window(&w, vDSP_Length(Self.size), Int32(vDSP_HANN_NORM))
        window = w
        pending.reserveCapacity(Self.size * 2)
    }

    deinit { vDSP_DFT_DestroySetup(setup) }

    /// รับเสียงช่องแรกจาก buffer แล้วคืนเฟรมที่ครบ (อาจมี 0–2 เฟรม)
    func process(_ buffer: AVAudioPCMBuffer) -> [SonarFrame] {
        guard let channel = buffer.floatChannelData?[0] else { return [] }
        pending.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        var frames: [SonarFrame] = []
        while pending.count >= Self.size {
            frames.append(analyze(Array(pending[0..<Self.size])))
            pending.removeFirst(Self.hop)
        }
        return frames
    }

    private func analyze(_ samples: [Float]) -> SonarFrame {
        var windowed = [Float](repeating: 0, count: Self.size)
        vDSP_vmul(samples, 1, window, 1, &windowed, 1, vDSP_Length(Self.size))

        // FFT แบบ real: จัดเป็นคู่ (even, odd) แล้วใช้ DFT zrop
        real.withUnsafeMutableBufferPointer { r in
            imag.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                windowed.withUnsafeBufferPointer { w in
                    w.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: Self.size / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(Self.size / 2))
                    }
                }
            }
        }
        vDSP_DFT_Execute(setup, real, imag, &outReal, &outImag)
        outReal.withUnsafeMutableBufferPointer { r in
            outImag.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(Self.size / 2))
            }
        }

        let binHz = sampleRate / Double(Self.size)
        let half = Self.size / 2
        let center = min(half - 1, max(0, Int((frequency / binHz).rounded())))
        let band = Int((Self.bandHz / binHz).rounded())                      // ±17 bin ที่ 48 kHz
        let refInner = band + 8, refOuter = band + 60                         // นอกช่วง Sonar สำหรับจับเสียงรบกวน

        func sum(_ lo: Int, _ hi: Int) -> Float {
            let a = max(1, lo), b = min(half - 1, hi)
            guard a <= b else { return 0 }
            var s: Float = 0
            vDSP_sve(Array(power[a...b]), 1, &s, vDSP_Length(b - a + 1))
            return s
        }
        let carrier = sum(center - 1, center + 1)
        let up = sum(center + Self.centerSkip + 1, center + band)
        let down = sum(center - band, center - Self.centerSkip - 1)
        let ref = (sum(center + refInner, center + refOuter) + sum(center - refOuter, center - refInner)) / 2
        // พื้นเสียงต่อ bin (เฉลี่ยช่วง ref) ใช้บอกว่าไมค์ได้ยินเสียง Sonar ชัดแค่ไหน
        let floorPerBin = ref / Float(max(1, refOuter - refInner + 1))

        let scale: Float = 1 / Float(Self.size * Self.size)                  // ทำให้เป็นสเกลประมาณ full scale
        func db(_ x: Float) -> Float { 10 * log10(max(x, 1e-20)) }
        let carrierScaled = carrier * scale

        var spectrum: [Float] = []
        spectrum.reserveCapacity(Self.spectrumBins * 2 + 1)
        for k in (center - Self.spectrumBins)...(center + Self.spectrumBins) {
            spectrum.append(k > 0 && k < half ? db(power[k] * scale) : -140)
        }

        return SonarFrame(
            carrierDB: db(carrierScaled),
            floorDB: db(floorPerBin * 3 * scale),
            upDB: db(up) - db(carrier),
            downDB: db(down) - db(carrier),
            refDB: db(ref) - db(carrier),
            spectrum: spectrum,
            centerIndex: Self.spectrumBins,
            binHz: binHz)
    }
}

/// เหตุการณ์จาก Sonar
enum SonarEvent: String {
    case approaching, receding, motion, still

    var title: String {
        switch self {
        case .approaching: "เข้าใกล้"
        case .receding: "ออกห่าง"
        case .motion: "เคลื่อนไหว"
        case .still: "นิ่ง"
        }
    }
}

/// ตัดสินการเคลื่อนไหวจาก SonarFrame (ไม่มี UI ทดสอบแยกได้)
struct SonarDetector {
    /// เกินพื้นหลังกี่ dB ถึงนับว่าเคลื่อนไหว (ยิ่งน้อยยิ่งไว)
    var thresholdDB: Float = 6
    /// ต้องเกินติดกันกี่เฟรม (กันสัญญาณหลอก)
    var framesRequired = 3
    /// ไม่มีการเคลื่อนไหวนานเท่านี้ = นิ่ง
    var stillAfter: TimeInterval = 1.5

    private(set) var baseUp: Float?
    private(set) var baseDown: Float?
    private(set) var baseRef: Float?
    private(set) var upRise: Float = 0
    private(set) var downRise: Float = 0
    private(set) var noiseRejected = false
    private(set) var state: SonarEvent = .still
    private(set) var refRise: Float = 0
    private var streak = 0
    private var lastMotion = Date.distantPast
    private var wasExceeding = false
    private var lastApproach = Date.distantPast
    private var lastRecede = Date.distantPast
    /// เข้าใกล้และออกห่างสลับกันภายในช่วงนี้ = เคลื่อนไหวไปมา (เช่น โบกมือ) ไม่ใช่เดินเข้าหรือเดินออก
    private let alternateWindow: TimeInterval = 1.0

    /// ค่าเฉลี่ยเคลื่อนที่ (กำลังจริง ไม่ใช่ dB) ลดการแกว่งตอนนิ่ง → ตั้งเกณฑ์ต่ำลงได้ = จับได้ไกลขึ้น
    private var smoothUp: Float?
    private var smoothDown: Float?
    private var smoothRef: Float?
    /// น้ำหนักของเฟรมใหม่ (0.5 ≈ เฉลี่ย 3 เฟรม ช้าลงราว 0.1 วิ)
    var smoothing: Float = 0.5

    /// คืนเหตุการณ์ถ้าสถานะเปลี่ยน
    mutating func feed(_ f: SonarFrame, now: Date = Date()) -> SonarEvent? {
        func linear(_ db: Float) -> Float { pow(10, db / 10) }
        func db(_ x: Float) -> Float { 10 * log10(max(x, 1e-20)) }
        func blend(_ old: Float?, _ newDB: Float) -> Float {
            guard let old else { return linear(newDB) }
            return old + (linear(newDB) - old) * smoothing
        }
        smoothUp = blend(smoothUp, f.upDB)
        smoothDown = blend(smoothDown, f.downDB)
        smoothRef = blend(smoothRef, f.refDB)
        let up = db(smoothUp!), down = db(smoothDown!), ref = db(smoothRef!)

        guard let bu = baseUp, let bd = baseDown, let br = baseRef else {
            baseUp = up; baseDown = down; baseRef = ref
            return nil
        }
        upRise = up - bu
        downRise = down - bd
        refRise = ref - br

        let exceeding = max(upRise, downRise) > thresholdDB
        // เสียงรบกวนแบบกว้าง: นอกช่วง Sonar ก็ดังขึ้นด้วย หรือสองฝั่งขึ้นพร้อมกันแบบสมมาตรในทันที (เช่น ฉาบในเพลง)
        let broadband = refRise > thresholdDB * 0.7
        let symmetricSpike = exceeding && !wasExceeding && upRise > thresholdDB && downRise > thresholdDB && abs(upRise - downRise) < 1.5
        noiseRejected = exceeding && (broadband || symmetricSpike)
        wasExceeding = exceeding

        if exceeding && !noiseRejected {
            streak += 1
        } else {
            streak = 0
        }

        // พื้นหลังปรับตัวช้า ๆ ตามสภาพห้อง (ไม่ปรับระหว่างที่กำลังเคลื่อนไหว)
        if !exceeding {
            let alpha: Float = 0.02
            baseUp = bu + (up - bu) * alpha
            baseDown = bd + (down - bd) * alpha
            baseRef = br + (ref - br) * alpha
        }

        var next = state
        if streak >= framesRequired {
            lastMotion = now
            if upRise - downRise > 3 { lastApproach = now }
            else if downRise - upRise > 3 { lastRecede = now }
            let alternating = abs(lastApproach.timeIntervalSince(lastRecede)) < alternateWindow
            if alternating || abs(upRise - downRise) <= 3 { next = .motion }
            else if lastApproach == now { next = .approaching }
            else { next = .receding }
        } else if now.timeIntervalSince(lastMotion) >= stillAfter {
            next = .still
        }
        guard next != state else { return nil }
        state = next
        return next
    }

    mutating func reset() {
        var fresh = SonarDetector(thresholdDB: thresholdDB, framesRequired: framesRequired, stillAfter: stillAfter)
        fresh.smoothing = smoothing
        self = fresh
    }
}
