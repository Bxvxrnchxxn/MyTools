import Foundation
import os

private let calibrationLog = Logger(subsystem: "local.mytools", category: "sonar")

/// สอบเทียบ Sonar (ทำเมื่อเลือกโหมด Sonar + กล้องครั้งแรก และกดทำใหม่ได้)
/// 1. ไล่ความถี่ 17–21 kHz เลือกความถี่ที่ไมค์รับได้ชัด (เลือกตัวที่สูงสุดในกลุ่มที่ชัด = หูคนได้ยินยากที่สุด)
/// 2. หาความดังต่ำสุดที่ยังรับได้ชัด
/// 3. ถามว่าได้ยินเสียงไหม → ได้ยิน: ขยับความถี่ขึ้น หรือลดความดัง
/// 4. นั่งนิ่ง / โบกมือ / เดินออกแล้วกลับ → ตั้งเกณฑ์ความไว
/// 5. บันทึกลง UserDefaults
@MainActor
final class SonarCalibrator: ObservableObject {
    enum Step: Equatable {
        case idle
        case running(String)          // กำลังทำ (ข้อความบอกว่าทำอะไร)
        case askAudible               // รอผู้ใช้ตอบว่าได้ยินไหม
        case instruction(String, Int) // ให้ผู้ใช้ทำท่า + นับถอยหลัง
        case passed(String)
        case failed(String)
    }

    @Published private(set) var step: Step = .idle
    @Published private(set) var progress: Double = 0

    /// สอบเทียบผ่าน (IntruderDetector ใช้สลับเป็นโหมด Sonar ถ้าผู้ใช้เลือกไว้)
    var onPassed: (() -> Void)?

    private let s: SonarEngine
    private var task: Task<Void, Never>?
    private var audibleAnswer: CheckedContinuation<Bool, Never>?

    /// ความชัดที่ต้องการ (เสียง Sonar สูงกว่าพื้นเสียงกี่ dB) — วัดจากเครื่องจริงที่ใช้ได้ดีราว 70 dB
    private let goodSNR: Float = 62
    private let minimumSNR: Float = 40
    private let maxToneDB: Double = -16       // ไม่ดังเกินนี้แม้จะรับไม่ชัด
    private let minToneDB: Double = -60

    init(sonar: SonarEngine) { s = sonar }

    var isBusy: Bool {
        switch step {
        case .running, .askAudible, .instruction: true
        default: false
        }
    }

    func begin() {
        guard !isBusy else { return }
        task = Task { await run() }
    }

    func cancel() {
        task?.cancel()
        audibleAnswer?.resume(returning: false)
        audibleAnswer = nil
        s.stop()
        step = .idle
    }

    func answerAudible(_ heard: Bool) {
        audibleAnswer?.resume(returning: heard)
        audibleAnswer = nil
    }

    // MARK: - ขั้นตอน

    private func run() async {
        progress = 0
        let savedFrequency = s.frequency, savedTone = s.toneDB, savedThreshold = s.thresholdDB
        func fail(_ message: String) {
            // คืนค่าเดิม (การสอบเทียบที่ไม่ผ่านไม่เปลี่ยนอะไร)
            s.frequency = savedFrequency
            s.toneDB = savedTone
            s.thresholdDB = savedThreshold
            s.stop()
            step = .failed(message)
            calibrationLog.notice("calibration failed: \(message, privacy: .public)")
        }

        step = .running("เริ่ม Sonar…")
        if let reason = s.blockingReason { return fail(reason) }
        s.toneDB = -34
        guard await s.startAndWait() else { return fail(s.error ?? "เริ่ม Sonar ไม่ได้") }

        // 1. ไล่ความถี่
        let candidates = Array(stride(from: 17_000.0, through: 21_000.0, by: 500))
        var results: [(f: Double, snr: Float)] = []
        for (i, f) in candidates.enumerated() {
            if Task.isCancelled { return }
            step = .running("ไล่หาความถี่ที่ไมค์รับได้ชัด: \(Int(f)) Hz")
            s.frequency = f
            let snr = Self.median(await s.collect(seconds: 0.6, settle: 0.4).map(\.snr))
            results.append((f, snr))
            progress = 0.3 * Double(i + 1) / Double(candidates.count)
        }
        calibrationLog.notice("sweep: \(results.map { "\(Int($0.f)):\(Int($0.snr))" }.joined(separator: " "), privacy: .public)")
        guard let best = results.map(\.snr).max(), best >= minimumSNR else {
            return fail("ไมค์รับเสียง Sonar ได้ไม่ชัดในทุกความถี่ — ลำโพงหรือไมค์เครื่องนี้อาจไม่ผ่านความถี่สูง")
        }
        // ความถี่สูงสุดที่ยังชัดพอ (สูง = ได้ยินยาก)
        var frequency = results.filter { $0.snr >= best - 6 }.map(\.f).max() ?? 19_000
        s.frequency = frequency

        // 2. ความดังต่ำสุดที่ยังรับได้ชัด
        var tone = -28.0
        var chosen = tone
        while tone >= minToneDB {
            if Task.isCancelled { return }
            step = .running(String(format: "หาความดังต่ำสุดที่ใช้ได้: %.0f dB", tone))
            s.toneDB = tone
            let snr = Self.median(await s.collect(seconds: 0.5, settle: 0.4).map(\.snr))
            if snr < goodSNR { break }
            chosen = tone
            tone -= 3
            progress = min(0.5, progress + 0.03)
        }
        s.toneDB = chosen
        progress = 0.5

        // 3. ได้ยินไหม
        for _ in 0..<6 {
            if Task.isCancelled { return }
            step = .askAudible
            let heard = await withCheckedContinuation { audibleAnswer = $0 }
            if Task.isCancelled { return }
            guard heard else { break }
            if frequency + 500 <= 21_000 {
                frequency += 500
                s.frequency = frequency
            } else if s.toneDB - 3 >= minToneDB {
                s.toneDB -= 3
            } else {
                return fail("ยังได้ยินเสียงแม้ใช้ความถี่สูงสุดและเบาสุดแล้ว — ไม่แนะนำให้ใช้ Sonar กับคนที่หูไวต่อเสียงสูง")
            }
            step = .running("ปรับแล้ว ลองฟังอีกครั้ง…")
            try? await Task.sleep(nanoseconds: 800_000_000)
        }
        // เช็กว่ายังชัดพอหลังปรับ
        let finalSNR = Self.median(await s.collect(seconds: 0.6).map(\.snr))
        guard finalSNR >= minimumSNR else {
            return fail("หลังปรับให้ไม่ได้ยินแล้ว ไมค์รับเสียง Sonar ไม่ชัดพอ (\(Int(finalSNR)) dB)")
        }
        progress = 0.6

        // 4. ตั้งเกณฑ์ความไว
        s.thresholdDB = 30   // ระหว่างวัดไม่ให้นับเป็นเหตุการณ์
        let idle = await instruct("นั่งนิ่ง ๆ หน้าจอ (หายใจปกติได้)", seconds: 6).map { max($0.up, $0.down) }
        progress = 0.7
        let wave = await instruct("โบกมือไปมาหน้าจอ", seconds: 5).map { max($0.up, $0.down) }
        progress = 0.8
        let walk = await instruct("ลุกเดินออกไปประมาณ 2 เมตร แล้วเดินกลับมานั่ง", seconds: 12).map { max($0.up, $0.down) }
        if Task.isCancelled { return }
        progress = 0.95

        let idleLevel = Self.percentile(idle, 0.95)
        let wavePeak = wave.max() ?? 0
        let walkPeak = walk.max() ?? 0
        calibrationLog.notice("motion: idle95=\(idleLevel, format: .fixed(precision: 1)) wave=\(wavePeak, format: .fixed(precision: 1)) walk=\(walkPeak, format: .fixed(precision: 1))")
        guard wavePeak >= idleLevel + 4 else {
            return fail(String(format: "จับการโบกมือไม่ได้ (โบกมือ %.0f dB ใกล้กับตอนนิ่ง %.0f dB) — ลองเพิ่มระดับเสียงลำโพง หรือย้ายที่นั่งให้อยู่หน้าเครื่อง", wavePeak, idleLevel))
        }
        // เกณฑ์: สูงกว่าตอนนิ่งพอให้ไม่จับผิด แต่ต่ำพอจะจับการเดินได้
        let threshold = Double(min(max(min(idleLevel + 3, walkPeak * 0.8), idleLevel + 1.5, 3), 15))
        s.saveCalibration(frequency: frequency, toneDB: s.toneDB, thresholdDB: threshold)
        s.stop()
        progress = 1

        var summary = String(format: "ความถี่ %.0f Hz · ความดัง %.0f dB · ความไว %.1f dB", frequency, s.toneDB, threshold)
        if walkPeak < Float(threshold) {
            summary += "\nจับการเดินได้ไม่ดี (ระยะจะสั้น) — ปรับความไวได้ในหน้านี้"
        }
        step = .passed(summary)
        calibrationLog.notice("calibration passed: \(summary, privacy: .public)")
        onPassed?()
    }

    /// ให้ผู้ใช้ทำท่าตามที่บอก พร้อมนับถอยหลัง แล้วคืนค่าที่เก็บได้
    private func instruct(_ text: String, seconds: Int) async -> [(up: Float, down: Float, snr: Float)] {
        for n in stride(from: 3, through: 1, by: -1) {
            if Task.isCancelled { return [] }
            step = .instruction("เตรียม: \(text)", n)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        step = .instruction(text, seconds)
        let countdown = Task { @MainActor in
            for n in stride(from: seconds - 1, through: 0, by: -1) {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                if case .instruction = step { step = .instruction(text, n) }
            }
        }
        let samples = await s.collect(seconds: Double(seconds), settle: 0)
        countdown.cancel()
        return samples
    }

    private static func median(_ values: [Float]) -> Float { percentile(values, 0.5) }

    private static func percentile(_ values: [Float], _ p: Double) -> Float {
        guard !values.isEmpty else { return -.infinity }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))]
    }
}
