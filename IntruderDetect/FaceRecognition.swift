// ส่วนตรวจและจดจำใบหน้า — ดัดแปลงจาก Glance (https://github.com/jonnyoo/glance)
//
// MIT License — Copyright (c) 2026 Jonathan Zhou
// Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
// documentation files (the "Software"), to deal in the Software without restriction, including without limitation
// the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to
// permit persons to whom the Software is furnished to do so, subject to the following conditions:
// The above copyright notice and this permission notice shall be included in all copies or substantial portions of
// the Software.
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
// WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
// COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
// OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
//
// สิ่งที่เปลี่ยนจากต้นฉบับ: ปรับให้คอมไพล์ด้วย build.sh (Swift 5, macOS 14), ตัด liveness/UI ออก,
// โหลดโมเดล ArcFace จาก Glance.app ที่ติดตั้งในเครื่อง (ไม่แจกโมเดลไปกับ repo นี้ เพราะน้ำหนักโมเดลมาจาก
// InsightFace ซึ่งมีเงื่อนไขการใช้งานของตัวเอง) และใช้ Vision feature print แทนเมื่อไม่มี Glance

import Vision
import CoreML
import CoreGraphics
import CoreVideo
import AppKit

/// หน้าที่ตรวจเจอในภาพหนึ่งเฟรม
struct DetectedFace {
    /// กรอบหน้าในพิกัดพิกเซล จุดเริ่มมุมซ้ายบน — ใช้ตัดภาพ
    let boundingBox: CGRect
    /// กรอบหน้าแบบ Vision (0...1 จุดเริ่มมุมซ้ายล่าง)
    let normalizedBoundingBox: CGRect
    /// คุณภาพภาพหน้า 0...1 (ยิ่งสูงยิ่งชัด/หันตรง)
    let quality: Float?
    /// มุมหันซ้ายขวา (เรเดียน)
    let yaw: Float?
    let landmarks: VNFaceLandmarks2D?
    let imageSize: CGSize
}

enum FaceDetector {
    static func detectFaces(in image: CGImage) throws -> [DetectedFace] {
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let rectangles = VNDetectFaceRectanglesRequest()
        try handler.perform([rectangles])
        let observations = rectangles.results ?? []
        guard !observations.isEmpty else { return [] }

        // ผูกกับผลของ rectangles ผลจึงเรียงตรงกันทีละหน้า
        let quality = VNDetectFaceCaptureQualityRequest()
        let landmarks = VNDetectFaceLandmarksRequest()
        quality.inputFaceObservations = observations
        landmarks.inputFaceObservations = observations
        try handler.perform([quality, landmarks])

        let qualityResults = quality.results ?? []
        let landmarkResults = landmarks.results ?? []
        let size = CGSize(width: image.width, height: image.height)

        return observations.enumerated().map { index, observation in
            DetectedFace(
                boundingBox: convertToImageSpace(observation.boundingBox, imageSize: size),
                normalizedBoundingBox: observation.boundingBox,
                quality: qualityResults.indices.contains(index) ? qualityResults[index].faceCaptureQuality : nil,
                yaw: observation.yaw?.floatValue,
                landmarks: landmarkResults.indices.contains(index) ? landmarkResults[index].landmarks : nil,
                imageSize: size)
        }
    }

    static func convertToImageSpace(_ rect: CGRect, imageSize: CGSize) -> CGRect {
        let height = rect.height * imageSize.height
        return CGRect(x: rect.origin.x * imageSize.width,
                      y: (1 - rect.origin.y) * imageSize.height - height,
                      width: rect.width * imageSize.width,
                      height: height)
    }

    static func crop(_ face: DetectedFace, from image: CGImage, paddingFraction: CGFloat = 0.2) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let padded = face.boundingBox
            .insetBy(dx: -face.boundingBox.width * paddingFraction, dy: -face.boundingBox.height * paddingFraction)
            .intersection(bounds)
        guard !padded.isEmpty else { return nil }
        return image.cropping(to: padded)
    }
}

/// ArcFace ต้องการภาพหน้าที่หมุนและย่อให้ตาอยู่ตำแหน่งมาตรฐาน 112×112 — ตัดแบบหลวม ๆ ความแม่นจะตกมาก
enum FaceAligner {
    static let outputSize = 112

    /// ตำแหน่งมาตรฐานของ ArcFace: ตาซ้าย, ตาขวา, จมูก, มุมปากซ้าย, มุมปากขวา (ซ้าย/ขวาตามภาพ)
    private static let referencePoints: [CGPoint] = [
        CGPoint(x: 38.2946, y: 51.6963),
        CGPoint(x: 73.5318, y: 51.5014),
        CGPoint(x: 56.0252, y: 71.7366),
        CGPoint(x: 41.5493, y: 92.3655),
        CGPoint(x: 70.7299, y: 92.2041),
    ]

    /// ใช้ 5 จุดก่อน ไม่ได้ใช้ 2 จุด (ตา) ไม่ได้อีกตัดภาพแบบมีขอบ
    static func align(_ face: DetectedFace, from image: CGImage) -> CGImage? {
        let size = CGSize(width: image.width, height: image.height)
        if let marks = face.landmarks {
            if let points = fivePoints(marks, size), let out = warp(image, from: points, to: referencePoints) {
                return out
            }
            if let eyes = eyePoints(marks, size), let out = warp(image, from: eyes, to: Array(referencePoints[0...1])) {
                return out
            }
        }
        guard let cropped = FaceDetector.crop(face, from: image) else { return nil }
        return resize(cropped, to: outputSize)
    }

    private static func fivePoints(_ marks: VNFaceLandmarks2D, _ size: CGSize) -> [CGPoint]? {
        guard let eyes = eyePoints(marks, size),
              let nose = marks.nose, let noseCenter = FaceGeometry.centroid(of: nose, imageSize: size),
              let lips = marks.outerLips else { return nil }
        let lipPoints = FaceGeometry.imagePoints(of: lips, imageSize: size)
        guard let left = lipPoints.min(by: { $0.x < $1.x }),
              let right = lipPoints.max(by: { $0.x < $1.x }) else { return nil }
        return eyes + [noseCenter, left, right]
    }

    /// leftEye/rightEye ของ Vision เป็นซ้ายขวาของคนในภาพ ไม่ใช่ของจอ จึงเรียงตาม x เอง
    private static func eyePoints(_ marks: VNFaceLandmarks2D, _ size: CGSize) -> [CGPoint]? {
        guard let a = FaceGeometry.eyeCenter(pupil: marks.leftPupil, eye: marks.leftEye, imageSize: size),
              let b = FaceGeometry.eyeCenter(pupil: marks.rightPupil, eye: marks.rightEye, imageSize: size)
        else { return nil }
        return a.x <= b.x ? [a, b] : [b, a]
    }

    /// จุดอยู่ในพิกัดบนลงล่าง แต่ CGContext เป็นล่างขึ้นบน จึงพลิกก่อนคำนวณ
    private static func warp(_ image: CGImage, from source: [CGPoint], to destination: [CGPoint]) -> CGImage? {
        let height = CGFloat(image.height)
        let src = source.map { CGPoint(x: $0.x, y: height - $0.y) }
        let dst = destination.map { CGPoint(x: $0.x, y: CGFloat(outputSize) - $0.y) }
        guard let transform = FaceGeometry.similarityTransform(from: src, to: dst),
              let context = makeContext(size: outputSize, colorSpace: image.colorSpace) else { return nil }
        context.interpolationQuality = .high
        context.concatenate(transform)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    private static func resize(_ image: CGImage, to size: Int) -> CGImage? {
        guard let context = makeContext(size: size, colorSpace: image.colorSpace) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        return context.makeImage()
    }

    private static func makeContext(size: Int, colorSpace: CGColorSpace?) -> CGContext? {
        CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                  space: colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
}

enum FaceGeometry {
    static func imagePoints(of region: VNFaceLandmarkRegion2D, imageSize: CGSize) -> [CGPoint] {
        region.pointsInImage(imageSize: imageSize).map { CGPoint(x: $0.x, y: imageSize.height - $0.y) }
    }

    static func centroid(of region: VNFaceLandmarkRegion2D, imageSize: CGSize) -> CGPoint? {
        let points = imagePoints(of: region, imageSize: imageSize)
        guard !points.isEmpty else { return nil }
        let sum = points.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: sum.x / CGFloat(points.count), y: sum.y / CGFloat(points.count))
    }

    static func eyeCenter(pupil: VNFaceLandmarkRegion2D?, eye: VNFaceLandmarkRegion2D?, imageSize: CGSize) -> CGPoint? {
        if let pupil, let center = centroid(of: pupil, imageSize: imageSize) { return center }
        if let eye { return centroid(of: eye, imageSize: imageSize) }
        return nil
    }

    /// หา transform แบบ similarity (หมุน + ย่อขยาย + เลื่อน) ที่พาจุดต้นทางไปใกล้จุดปลายทางที่สุด
    static func similarityTransform(from source: [CGPoint], to destination: [CGPoint]) -> CGAffineTransform? {
        guard source.count == destination.count, source.count >= 2 else { return nil }
        let n = CGFloat(source.count)
        let srcSum = source.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        let dstSum = destination.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        let srcMean = CGPoint(x: srcSum.x / n, y: srcSum.y / n)
        let dstMean = CGPoint(x: dstSum.x / n, y: dstSum.y / n)

        var real: CGFloat = 0, imag: CGFloat = 0, denominator: CGFloat = 0
        for i in 0..<source.count {
            let p = CGPoint(x: source[i].x - srcMean.x, y: source[i].y - srcMean.y)
            let q = CGPoint(x: destination[i].x - dstMean.x, y: destination[i].y - dstMean.y)
            real += q.x * p.x + q.y * p.y
            imag += q.y * p.x - q.x * p.y
            denominator += p.x * p.x + p.y * p.y
        }
        guard denominator > 0 else { return nil }
        let a = real / denominator, b = imag / denominator, c = -b, d = a
        return CGAffineTransform(a: a, b: b, c: c, d: d,
                                 tx: dstMean.x - (a * srcMean.x + c * srcMean.y),
                                 ty: dstMean.y - (b * srcMean.x + d * srcMean.y))
    }
}

// MARK: - แปลงหน้าเป็นตัวเลข (embedding)

protocol FaceEmbedder {
    var name: String { get }
    /// เก็บคู่กับหน้าที่ลงทะเบียน — ตัวเลขจากคนละโมเดลเอามาเทียบกันไม่ได้
    var modelIdentifier: String { get }
    var requiresAlignment: Bool { get }
    func embedding(for face: CGImage) throws -> [Float]
}

/// โมเดล ArcFace (w600k_mbf) — ยืมไฟล์ที่คอมไพล์แล้วจาก Glance.app ในเครื่อง
final class ArcFaceEmbedder: FaceEmbedder {
    let name = "ArcFace (จาก Glance)"
    let modelIdentifier = "arcface-w600k_mbf-v1"
    let requiresAlignment = true

    static let glanceBundleID = "com.jonathan.glance"

    private let model: MLModel
    private let inputName: String
    private let outputName: String
    private let pool: CVPixelBufferPool

    /// ที่อยู่ของโมเดลใน Glance.app ถ้าติดตั้งไว้
    static func glanceModelURL() -> URL? {
        let apps = [NSWorkspace.shared.urlForApplication(withBundleIdentifier: glanceBundleID),
                    URL(fileURLWithPath: "/Applications/Glance.app")].compactMap { $0 }
        for app in apps {
            for name in ["ArcFace", "w600k_mbf"] {
                let url = app.appendingPathComponent("Contents/Resources/\(name).mlmodelc")
                if FileManager.default.fileExists(atPath: url.path) { return url }
            }
        }
        return nil
    }

    init(modelURL: URL) throws {
        let config = MLModelConfiguration()
        config.computeUnits = .all
        model = try MLModel(contentsOf: modelURL, configuration: config)

        // อ่านชื่อ input/output จากตัวโมเดล เผื่อ Glance เปลี่ยนชื่อในเวอร์ชันหน้า
        let inputs = model.modelDescription.inputDescriptionsByName
        let outputs = model.modelDescription.outputDescriptionsByName
        guard let input = inputs.first(where: { $0.value.type == .image }),
              input.value.imageConstraint?.pixelsWide == FaceAligner.outputSize,
              let output = outputs.first(where: { $0.value.type == .multiArray }) else {
            throw NotifyError("โมเดลใน Glance มีรูปแบบไม่ตรงกับที่รองรับ")
        }
        inputName = input.key
        outputName = output.key

        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: FaceAligner.outputSize,
            kCVPixelBufferHeightKey as String: FaceAligner.outputSize,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
        var created: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &created)
        guard let created else { throw NotifyError("เตรียมหน่วยความจำภาพไม่ได้") }
        pool = created
    }

    func embedding(for face: CGImage) throws -> [Float] {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer) == kCVReturnSuccess,
              let buffer else { throw NotifyError("เตรียมภาพหน้าไม่ได้") }

        CVPixelBufferLockBaseAddress(buffer, [])
        let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        context?.draw(face, in: CGRect(x: 0, y: 0, width: FaceAligner.outputSize, height: FaceAligner.outputSize))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard context != nil else { throw NotifyError("เตรียมภาพหน้าไม่ได้") }

        let input = try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(pixelBuffer: buffer)])
        guard let array = try model.prediction(from: input).featureValue(for: outputName)?.multiArrayValue
        else { throw NotifyError("โมเดลไม่ได้ให้ผลลัพธ์") }
        // MLMultiArray อาจไม่ได้เรียงต่อกันในหน่วยความจำ จึงอ่านทีละตัว
        return FaceMath.normalized((0..<array.count).map { array[$0].floatValue })
    }
}

/// ตัวสำรองเมื่อไม่มี Glance — Vision ไม่ได้ออกแบบมาแยกหน้าคน ความต่างระหว่างคนจึงน้อย ต้องปรับ threshold เอง
struct VisionFeaturePrintEmbedder: FaceEmbedder {
    let name = "Vision (สำรอง)"
    let modelIdentifier = "vision-feature-print-v1"
    let requiresAlignment = false

    func embedding(for face: CGImage) throws -> [Float] {
        let request = VNGenerateImageFeaturePrintRequest()
        try VNImageRequestHandler(cgImage: face, options: [:]).perform([request])
        guard let print = request.results?.first as? VNFeaturePrintObservation else {
            throw NotifyError("Vision อ่านหน้าไม่ได้")
        }
        let count = print.elementCount
        var result = [Float](repeating: 0, count: count)
        print.data.withUnsafeBytes { raw in
            switch print.elementType {
            case .float:
                let buffer = raw.bindMemory(to: Float.self)
                for i in 0..<count { result[i] = buffer[i] }
            case .double:
                let buffer = raw.bindMemory(to: Double.self)
                for i in 0..<count { result[i] = Float(buffer[i]) }
            default:
                break
            }
        }
        return FaceMath.normalized(result)
    }
}

enum FaceMath {
    static func normalized(_ v: [Float]) -> [Float] {
        let norm = sqrt(v.reduce(0) { $0 + $1 * $1 })
        return norm > 0 ? v.map { $0 / norm } : v
    }

    /// ความเหมือนแบบ cosine (-1...1) — ArcFace คนเดียวกันมักได้ราว 0.5 ขึ้นไป คนละคนมักต่ำกว่า 0.3
    static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in 0..<a.count {
            dot += a[i] * b[i]
            na += a[i] * a[i]
            nb += b[i] * b[i]
        }
        return na > 0 && nb > 0 ? dot / (na.squareRoot() * nb.squareRoot()) : 0
    }
}

/// รวมทุกขั้น: หาหน้า → จัดหน้าให้ตรง → แปลงเป็นตัวเลข
final class FaceEngine {
    let embedder: FaceEmbedder
    /// เหตุผลที่ใช้ตัวสำรอง (nil = ใช้ ArcFace)
    let fallbackReason: String?

    init() {
        guard let url = ArcFaceEmbedder.glanceModelURL() else {
            embedder = VisionFeaturePrintEmbedder()
            fallbackReason = "ไม่พบ Glance.app — ติดตั้ง Glance เพื่อใช้ ArcFace ที่แม่นกว่า"
            return
        }
        do {
            embedder = try ArcFaceEmbedder(modelURL: url)
            fallbackReason = nil
        } catch {
            embedder = VisionFeaturePrintEmbedder()
            fallbackReason = "โหลดโมเดลจาก Glance ไม่ได้: \(error.localizedDescription)"
        }
    }

    /// หาหน้าทั้งหมดในภาพ แล้วคำนวณ embedding ให้หน้าที่ใหญ่พอ (เล็กกว่า minWidth ถือว่าอยู่ไกล ไม่นับ)
    func analyze(_ image: CGImage, minWidth: CGFloat) -> [AnalyzedFace] {
        let faces = (try? FaceDetector.detectFaces(in: image)) ?? []
        return faces
            .filter { $0.normalizedBoundingBox.width >= minWidth }
            .map { face in
                let input = embedder.requiresAlignment
                    ? FaceAligner.align(face, from: image)
                    : FaceDetector.crop(face, from: image)
                let embedding = input.flatMap { try? embedder.embedding(for: $0) }
                return AnalyzedFace(face: face, embedding: embedding)
            }
    }
}

struct AnalyzedFace {
    let face: DetectedFace
    let embedding: [Float]?
}
