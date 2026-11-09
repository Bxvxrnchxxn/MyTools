import Foundation
import AVFoundation
import CoreImage

/// ผลวิเคราะห์หนึ่งเฟรม
struct FrameResult {
    let image: CGImage
    let faces: [AnalyzedFace]
    let time: Date
    /// ความสว่างเฉลี่ย 0...1
    let brightness: Double
    /// ความต่างของแสงในภาพ (ส่วนเบี่ยงเบนมาตรฐาน) 0...1 — มือปิดเลนส์/เทปแปะ ภาพจะเรียบ ค่านี้ต่ำ
    let contrast: Double
    /// ความคมของภาพ (ความต่างเฉลี่ยระหว่างจุดข้างเคียง) — มือแนบเลนส์จะเบลอ ค่านี้ต่ำ
    let detail: Double
}

/// เปิดกล้องแล้ววิเคราะห์หน้าเป็นระยะ ๆ (ไม่ทุกเฟรม เพื่อประหยัด CPU)
/// งานหนักทั้งหมดทำในคิวของกล้อง ส่งผลกลับ main
final class IntruderCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "local.mytools.intruder.camera", qos: .utility)
    private let ciContext = CIContext()
    private var configured = false
    private var lastAnalysis = Date.distantPast
    private var startedAt = Date.distantPast
    /// กล้องเพิ่งเปิดจะมืดระหว่างปรับแสง — ข้ามช่วงนี้ ไม่อย่างนั้นจะดูเหมือนกล้องถูกบัง
    private let warmUp: TimeInterval = 1.2

    // ตั้งจาก main อ่านจากคิวกล้อง — ค่าเดี่ยว ๆ อ่านพลาดไปหนึ่งรอบไม่เป็นไร
    private let lock = NSLock()
    private var _interval: TimeInterval = 1.5
    private var _minFaceWidth: CGFloat = 0.1
    var interval: TimeInterval {
        get { lock.lock(); defer { lock.unlock() }; return _interval }
        set { lock.lock(); _interval = newValue; lock.unlock() }
    }
    var minFaceWidth: CGFloat {
        get { lock.lock(); defer { lock.unlock() }; return _minFaceWidth }
        set { lock.lock(); _minFaceWidth = newValue; lock.unlock() }
    }

    /// สร้างครั้งแรกตอนเปิดกล้อง (โหลดโมเดลใช้เวลาเล็กน้อย)
    private(set) lazy var engine = FaceEngine()

    var onFrame: (@MainActor (FrameResult) -> Void)?
    var onStartFailed: (@MainActor (String) -> Void)?

    static var hasCamera: Bool { AVCaptureDevice.default(for: .video) != nil }

    func start() {
        queue.async { [self] in
            _ = engine
            if !configured { configured = configure() }
            guard configured else {
                report { $0.onStartFailed?("เปิดกล้องไม่ได้") }
                return
            }
            lastAnalysis = .distantPast
            if !session.isRunning {
                session.startRunning()
                startedAt = Date()
            }
        }
    }

    func stop() {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }

    /// เรียกจาก main แบบรอผล — ใช้ตอนแสดงว่ากำลังใช้โมเดลไหน
    func engineInfo() -> (name: String, model: String, fallback: String?) {
        queue.sync { (engine.embedder.name, engine.embedder.modelIdentifier, engine.fallbackReason) }
    }

    private func configure() -> Bool {
        let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
            ?? AVCaptureDevice.default(for: .video)
        guard let device, let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return false }
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else { return false }
        session.beginConfiguration()
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        return true
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let now = Date()
        guard now.timeIntervalSince(startedAt) >= warmUp,
              now.timeIntervalSince(lastAnalysis) >= interval,
              let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastAnalysis = now
        let ci = CIImage(cvPixelBuffer: pixels)
        guard let image = ciContext.createCGImage(ci, from: ci.extent) else { return }
        let faces = engine.analyze(image, minWidth: minFaceWidth)
        let stats = Self.lightStats(image)
        let result = FrameResult(image: image, faces: faces, time: now,
                                 brightness: stats.mean, contrast: stats.deviation, detail: stats.detail)
        report { $0.onFrame?(result) }
    }

    /// ย่อภาพเหลือ 64×36 แบบขาวดำ แล้วหาค่าเฉลี่ย ส่วนเบี่ยงเบน และความคมของความสว่าง
    private static func lightStats(_ image: CGImage) -> (mean: Double, deviation: Double, detail: Double) {
        let w = 64, h = 36
        var pixels = [UInt8](repeating: 0, count: w * h)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return (1, 1, 1) }   // วัดไม่ได้ ถือว่าปกติ (ไม่ล็อคมั่ว)
        let values = pixels.map { Double($0) / 255 }
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
        var edges = 0.0
        for y in 0..<(h - 1) {
            for x in 0..<(w - 1) {
                let v = values[y * w + x]
                edges += abs(v - values[y * w + x + 1]) + abs(v - values[(y + 1) * w + x])
            }
        }
        return (mean, variance.squareRoot(), edges / Double(2 * (w - 1) * (h - 1)))
    }

    private func report(_ body: @escaping @MainActor (IntruderCamera) -> Void) {
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated { body(self) }
        }
    }
}
