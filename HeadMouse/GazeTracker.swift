import Foundation
import AppKit
import AVFoundation
import Vision

// MARK: - แปลงตำแหน่งตาเป็นจุดบนจอ

/// สูตรเส้นตรงจากค่าที่อ่านได้จากใบหน้าไปเป็นจุดบนจอ หาค่าสัมประสิทธิ์จากการคาลิเบรต
struct GazeModel {
    let xCoefficients: [Double]
    let yCoefficients: [Double]

    func predict(_ features: [Double]) -> CGPoint {
        CGPoint(x: Self.dot(xCoefficients, features), y: Self.dot(yCoefficients, features))
    }

    static func fit(features: [[Double]], targets: [CGPoint]) -> GazeModel? {
        guard let count = features.first?.count, features.count > count,
              features.count == targets.count else { return nil }
        guard let x = solve(features, targets.map { Double($0.x) }),
              let y = solve(features, targets.map { Double($0.y) }) else { return nil }
        return GazeModel(xCoefficients: x, yCoefficients: y)
    }

    private static func dot(_ a: [Double], _ b: [Double]) -> Double {
        zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
    }

    /// หาค่าที่คลาดเคลื่อนน้อยสุดด้วย normal equations แล้วแก้ด้วย Gaussian elimination
    private static func solve(_ rows: [[Double]], _ values: [Double]) -> [Double]? {
        let n = rows[0].count
        var m = Array(repeating: Array(repeating: 0.0, count: n + 1), count: n)
        for (row, value) in zip(rows, values) {
            for i in 0..<n {
                for j in 0..<n { m[i][j] += row[i] * row[j] }
                m[i][n] += row[i] * value
            }
        }
        // เพิ่มค่าเล็กน้อยที่แนวทแยง กันสมการแก้ไม่ได้เมื่อข้อมูลบางแกนแทบไม่เปลี่ยน
        for i in 0..<n { m[i][i] += 1e-6 }

        for col in 0..<n {
            let pivot = (col..<n).max { abs(m[$0][col]) < abs(m[$1][col]) }!
            guard abs(m[pivot][col]) > 1e-12 else { return nil }
            m.swapAt(col, pivot)
            for row in 0..<n where row != col {
                let factor = m[row][col] / m[col][col]
                for k in col...n { m[row][k] -= factor * m[col][k] }
            }
        }
        return (0..<n).map { m[$0][n] / m[$0][$0] }
    }
}

// MARK: - จับจังหวะเริ่มขยับหัว

/// ดูจากมุมที่ออกจากจุดนิ่ง ไม่ใช้ความเร็วระหว่างข้อมูลแต่ละชุด
/// เพราะข้อมูลอาจมาถึงติดกันเป็นชุด ทำให้ความเร็วที่คำนวณได้พุ่งสูงทั้งที่หัวไม่ได้ขยับ
struct HeadGesture {
    private let stillAngle = 1.0                // องศาจากจุดนิ่งที่ยังถือว่านิ่ง
    private let startAngle = 3.0                // องศาที่นับว่าตั้งใจขยับ
    private let stillTime: TimeInterval = 0.4   // ต้องนิ่งนานเท่านี้ก่อนถึงจะพร้อมนับใหม่
    private let startTime: TimeInterval = 0.3   // ต้องขยับถึง startAngle ภายในเวลานี้ ไม่นับการไหลช้าๆ

    private var anchor: (yaw: Double, pitch: Double, time: Date)?
    private var armed = false
    private var leftStillAt: Date?
    private(set) var lastMotion = Date.distantPast

    mutating func reset() {
        anchor = nil
        armed = false
        leftStillAt = nil
    }

    /// คืนมุมที่ขยับไป (องศา) เฉพาะตอนเริ่มขยับ
    mutating func update(yaw: Double, pitch: Double, at time: Date) -> (dYaw: Double, dPitch: Double)? {
        guard let start = anchor else {
            anchor = (yaw, pitch, time)
            return nil
        }
        let dYaw = atan2(sin(yaw - start.yaw), cos(yaw - start.yaw)) * 180 / .pi
        let dPitch = (pitch - start.pitch) * 180 / .pi
        let moved = hypot(dYaw, dPitch)

        if moved < stillAngle {
            leftStillAt = nil
            if time.timeIntervalSince(start.time) >= stillTime { armed = true }
            return nil
        }
        lastMotion = time

        if armed {
            let left = leftStillAt ?? time
            leftStillAt = left
            if moved >= startAngle {
                armed = false
                leftStillAt = nil
                anchor = (yaw, pitch, time)
                return (dYaw, dPitch)
            }
            if time.timeIntervalSince(left) <= startTime { return nil }
        }
        armed = false
        leftStillAt = nil
        anchor = (yaw, pitch, time)
        return nil
    }
}

// MARK: - จับการกะพริบตา

/// ความเปิดของตาแต่ละคนไม่เท่ากัน จึงเทียบกับค่าปกติของคนนั้นที่เรียนรู้ระหว่างใช้
struct BlinkDetector {
    enum Event { case doubleBlink, longClose }

    private let closeRatio = 0.65          // ต่ำกว่าสัดส่วนนี้ของค่าปกติ = ตาปิด
    private let openRatio = 0.8            // ต้องกลับมาเกินค่านี้ถึงนับว่าลืมตา กันค่าแกว่งรอบจุดเดียว
    private let maxBlink: TimeInterval = 1       // ปิดนานกว่านี้ไม่นับเป็นการกะพริบ
    private let doubleWindow: TimeInterval = 0.7 // เวลาลืมตาสูงสุดระหว่างการกะพริบสองครั้ง
    private let holdTime: TimeInterval = 2       // หลับตาค้างนานเท่านี้ = คลิกขวา ต้องมากกว่า maxBlink
    private let maxGap: TimeInterval = 0.4       // ขาดข้อมูลนานกว่านี้ เช่น กล้องไม่เห็นหน้า ให้เริ่มนับใหม่

    private(set) var baseline: Double?
    var isClosed: Bool { closedAt != nil }
    /// ความเปิดตาที่ต่ำกว่านี้จึงนับว่าตาปิด
    var closeThreshold: Double? { baseline.map { $0 * closeRatio } }
    private var lastSample: Date?
    private var closedAt: Date?
    private var held = false
    private var lastBlink: Date?

    mutating func reset() {
        lastSample = nil
        closedAt = nil
        held = false
        lastBlink = nil
    }

    mutating func update(openness: Double, at time: Date) -> Event? {
        if let lastSample, time.timeIntervalSince(lastSample) > maxGap { reset() }
        lastSample = time
        guard let normal = baseline else {
            baseline = openness
            return nil
        }

        if let closedAt {
            if openness >= normal * openRatio {
                let wasHeld = held
                self.closedAt = nil
                held = false
                if wasHeld { return nil }
                guard time.timeIntervalSince(closedAt) <= maxBlink else {
                    lastBlink = nil
                    return nil
                }
                // นับจากลืมตาครั้งแรกถึงเริ่มปิดตาครั้งที่สอง ความยาวของการปิดตาจึงไม่กินเวลาส่วนนี้
                if let lastBlink, closedAt.timeIntervalSince(lastBlink) <= doubleWindow {
                    self.lastBlink = nil
                    return .doubleBlink
                }
                lastBlink = time
                return nil
            }
            if !held && time.timeIntervalSince(closedAt) >= holdTime {
                held = true
                lastBlink = nil
                return .longClose
            }
            return nil
        }

        if openness < normal * closeRatio {
            closedAt = time
            return nil
        }
        // ปรับขึ้นเร็ว ลงช้า เพื่อไม่ให้การหรี่ตาชั่วครู่ดึงค่าปกติลง
        baseline = normal + (openness - normal) * (openness > normal ? 0.2 : 0.02)
        return nil
    }
}

// MARK: - อ่านตำแหน่งตาจากกล้อง

/// อ่านภาพจากกล้องบนคิวของตัวเอง แล้วส่งค่าที่อ่านได้กลับ main thread
final class GazeCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "local.mytools.gaze")
    private var configured = false
    private var lastFrame = Date.distantPast
    private let frameInterval: TimeInterval = 0.066 // ประมาณ 15 ภาพต่อวินาที พอจับการกะพริบได้โดยไม่กิน CPU เกินจำเป็น

    /// features: [1, ตาแนวนอน, ตาแนวตั้ง] เป็น nil เมื่ออ่านตาดำไม่ได้ เช่น ตาปิด
    /// ไม่ใส่มุมใบหน้า เพราะตอนคาลิเบรตหัวแทบไม่ขยับ สูตรจะขยายค่านี้จนจุดมองกระโดด
    /// openness: ความสูงต่อความกว้างตา
    var onFrame: (@MainActor (_ features: [Double]?, _ openness: Double?) -> Void)?

    func start() {
        queue.async { [self] in
            if !configured { configured = configure() }
            if configured && !session.isRunning { session.startRunning() }
        }
    }

    func stop() {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }

    private func configure() -> Bool {
        let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
            ?? AVCaptureDevice.default(for: .video)
        guard let device, let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return false }

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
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
        guard now.timeIntervalSince(lastFrame) >= frameInterval,
              let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastFrame = now

        let request = VNDetectFaceLandmarksRequest()
        try? VNImageRequestHandler(cvPixelBuffer: pixels, options: [:]).perform([request])
        guard let face = request.results?.first else { return }
        let features = Self.features(from: face)
        let openness = Self.openness(from: face)

        DispatchQueue.main.async { [onFrame] in
            MainActor.assumeIsolated { onFrame?(features, openness) }
        }
    }

    private static func openness(from face: VNFaceObservation) -> Double? {
        guard let left = eyeOpenness(face.landmarks?.leftEye),
              let right = eyeOpenness(face.landmarks?.rightEye) else { return nil }
        return (left + right) / 2
    }

    private static func eyeOpenness(_ eye: VNFaceLandmarkRegion2D?) -> Double? {
        guard let points = eye?.normalizedPoints, !points.isEmpty else { return nil }
        let xs = points.map { Double($0.x) }
        let ys = points.map { Double($0.y) }
        let width = xs.max()! - xs.min()!
        return width > 0 ? (ys.max()! - ys.min()!) / width : nil
    }

    private static func features(from face: VNFaceObservation) -> [Double]? {
        guard let marks = face.landmarks,
              let left = eyeOffset(eye: marks.leftEye, pupil: marks.leftPupil),
              let right = eyeOffset(eye: marks.rightEye, pupil: marks.rightPupil) else { return nil }
        return [1, (left.x + right.x) / 2, (left.y + right.y) / 2]
    }

    /// ตำแหน่งตาดำเทียบกับกลางตา หารด้วยความกว้างตา เพื่อไม่ให้ขึ้นกับระยะห่างจากกล้อง
    private static func eyeOffset(eye: VNFaceLandmarkRegion2D?,
                                  pupil: VNFaceLandmarkRegion2D?) -> (x: Double, y: Double)? {
        guard let points = eye?.normalizedPoints, !points.isEmpty,
              let center = pupil?.normalizedPoints.first else { return nil }
        let xs = points.map { Double($0.x) }
        let ys = points.map { Double($0.y) }
        let width = xs.max()! - xs.min()!
        let height = ys.max()! - ys.min()!
        // ตาปิดหรือกะพริบ อ่านตาดำไม่ได้
        guard width > 0, height / width > 0.12 else { return nil }
        return ((Double(center.x) - xs.reduce(0, +) / Double(xs.count)) / width,
                (Double(center.y) - ys.reduce(0, +) / Double(ys.count)) / width)
    }
}

// MARK: - หน้าคาลิเบรต

private final class CalibrationWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

/// แสดงจุดทีละจุดเต็มจอ แล้วเก็บค่าตาตอนมองแต่ละจุด
@MainActor
final class GazeCalibrator {
    private let stepTime: TimeInterval = 1.6
    private let settleTime: TimeInterval = 0.6      // รอให้สายตาไปถึงจุดก่อนเริ่มเก็บ
    private let dotSize: CGFloat = 28

    private let onFinish: (GazeModel?) -> Void
    private var window: NSWindow?
    private var dot: NSView?
    private var targets: [CGPoint] = []
    private var index = -1
    private var stepStart = Date()
    private var timer: Timer?
    private var keyMonitor: Any?
    private var samples: [Int: [[Double]]] = [:]
    private let minSamplesPerPoint = 3

    init(onFinish: @escaping (GazeModel?) -> Void) {
        self.onFinish = onFinish
    }

    func start() {
        guard let screen = NSScreen.screens.first else { onFinish(nil); return }
        let size = screen.frame.size
        for fy in [0.1, 0.5, 0.9] {
            for fx in [0.1, 0.5, 0.9] {
                targets.append(CGPoint(x: size.width * fx, y: size.height * fy))
            }
        }

        let window = CalibrationWindow(contentRect: screen.frame, styleMask: .borderless,
                                       backing: .buffered, defer: false)
        window.level = .screenSaver
        window.backgroundColor = NSColor(white: 0.08, alpha: 1)
        window.isReleasedWhenClosed = false

        let hint = NSTextField(labelWithString: "มองจุดสีแดง โดยพยายามไม่ขยับหัว — กด Esc เพื่อยกเลิก")
        hint.textColor = .white
        hint.font = .systemFont(ofSize: 18)
        hint.sizeToFit()
        hint.frame.origin = CGPoint(x: (size.width - hint.frame.width) / 2, y: size.height * 0.3)
        window.contentView?.addSubview(hint)

        let dot = NSView(frame: NSRect(x: 0, y: 0, width: dotSize, height: dotSize))
        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.systemRed.cgColor
        dot.layer?.cornerRadius = dotSize / 2
        window.contentView?.addSubview(dot)
        self.dot = dot
        self.window = window

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }   // 53 = Esc
            MainActor.assumeIsolated { self?.finish(nil) }
            return nil
        }
        nextPoint()
        timer = Timer.scheduledTimer(withTimeInterval: stepTime, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.nextPoint() }
        }
    }

    func receive(_ values: [Double]) {
        guard index >= 0, index < targets.count,
              Date().timeIntervalSince(stepStart) >= settleTime else { return }
        samples[index, default: []].append(values)
    }

    /// ใช้ค่ากลางของแต่ละจุด ตัดภาพที่อ่านตาผิดพลาดออก แล้วหาสูตร
    private func fitModel() -> GazeModel? {
        let height = window?.frame.height ?? 0
        var features: [[Double]] = []
        var points: [CGPoint] = []
        for (i, values) in samples where values.count >= minSamplesPerPoint {
            features.append(values[0].indices.map { column in
                values.map { $0[column] }.sorted()[values.count / 2]
            })
            // จุดบนจอใช้พิกัดเดียวกับเมาส์ คือนับ y จากบนลงล่าง
            points.append(CGPoint(x: targets[i].x, y: height - targets[i].y))
        }
        // ถ้าจับหน้าไม่ได้หลายจุด ผลจะเอียงไปทางจุดที่เหลือ จึงไม่ใช้
        guard points.count >= targets.count - 2 else { return nil }
        return GazeModel.fit(features: features, targets: points)
    }

    private func nextPoint() {
        index += 1
        guard index < targets.count else {
            finish(fitModel())
            return
        }
        stepStart = Date()
        let target = targets[index]
        dot?.frame.origin = CGPoint(x: target.x - dotSize / 2, y: target.y - dotSize / 2)
    }

    private func finish(_ model: GazeModel?) {
        timer?.invalidate()
        timer = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        window?.orderOut(nil)
        window = nil
        onFinish(model)
    }
}
