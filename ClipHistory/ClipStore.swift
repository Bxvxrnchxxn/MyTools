import Foundation
import AppKit
import CryptoKit
import ImageIO

/// รายการหนึ่งในประวัติคลิปบอร์ด — ตัวข้อมูลจริงอยู่ในไฟล์ items/<id>/ ส่วนนี้เก็บแค่ข้อมูลสำหรับแสดงและค้นหา
struct ClipItem: Identifiable, Codable, Equatable {
    enum Kind: String, Codable { case text, richText, image, files, url }

    /// ข้อมูลหนึ่งชนิดบนคลิปบอร์ด (เช่น public.utf8-plain-text) → ชื่อไฟล์ในโฟลเดอร์ของรายการ
    struct Representation: Codable, Equatable {
        let type: String
        let file: String
    }

    let id: UUID
    var kind: Kind
    var date: Date
    var appName: String?
    var appBundleID: String?
    var pinned = false
    var preview: String          // ข้อความสั้นสำหรับแสดงในรายการ
    var searchText: String       // ตัวพิมพ์เล็ก สำหรับค้นหา
    var hash: String             // ใช้ตรวจรายการซ้ำ
    var representations: [Representation]
    var byteSize: Int
    var hasThumbnail: Bool
}

/// ข้อมูลที่อ่านจากคลิปบอร์ดแล้ว (บน main) รอเอาไปประมวลผลเบื้องหลัง
struct ClipSnapshot {
    var fileURLs: [URL] = []
    var data: [(type: String, data: Data)] = []
}

/// ผลจากการประมวลผล — ยังไม่ได้เขียนลงดิสก์ (รอเช็กซ้ำก่อน)
struct PreparedClip {
    var item: ClipItem
    var payload: [(type: String, data: Data)]
    var thumbnailPNG: Data?
}

enum ClipSkip: Error {
    case empty
    case tooLarge(bytes: Int)
}

/// ไฟล์ของ ClipHistory — อยู่ใน ~/Library/Application Support/<ชื่อแอป>/ClipHistory/ เท่านั้น
/// history.json = รายการทั้งหมด, items/<id>/ = ข้อมูลจริงของแต่ละรายการ + thumb.png
/// เรียกจากคิวเบื้องหลังของ ClipHistory เท่านั้น (ไม่ใช่ main)
enum ClipStore {
    static let pathsType = "local.mytools.file-paths"   // รายการไฟล์ เก็บเป็น path คั่นบรรทัด
    static let thumbnailFile = "thumb.png"

    static var folder: URL {
        let url = AppFiles.folder("ClipHistory")
        // ให้เจ้าของเครื่องอ่านได้คนเดียว
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }
    static var indexURL: URL { folder.appendingPathComponent("history.json") }
    static var itemsFolder: URL { AppFiles.folder("ClipHistory", "items") }

    static func itemFolder(_ id: UUID) -> URL {
        itemsFolder.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    // MARK: - ดัชนี

    static func load() -> [ClipItem] {
        guard let data = try? Data(contentsOf: indexURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ClipItem].self, from: data)) ?? []
    }

    static func save(_ items: [ClipItem]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(items) else { return }
        try? data.write(to: indexURL, options: [.atomic])
    }

    // MARK: - ข้อมูลของรายการ

    static func write(_ clip: PreparedClip) {
        let dir = itemFolder(clip.item.id)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (rep, entry) in zip(clip.item.representations, clip.payload) {
            try? entry.data.write(to: dir.appendingPathComponent(rep.file), options: [.atomic])
        }
        if let thumb = clip.thumbnailPNG {
            try? thumb.write(to: dir.appendingPathComponent(thumbnailFile), options: [.atomic])
        }
    }

    static func read(_ item: ClipItem) -> [(type: String, data: Data)] {
        let dir = itemFolder(item.id)
        return item.representations.compactMap { rep in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(rep.file)) else { return nil }
            return (rep.type, data)
        }
    }

    static func thumbnail(_ id: UUID) -> Data? {
        try? Data(contentsOf: itemFolder(id).appendingPathComponent(thumbnailFile))
    }

    static func delete(_ ids: [UUID]) {
        for id in ids { try? FileManager.default.removeItem(at: itemFolder(id)) }
    }

    static func deleteAll() {
        try? FileManager.default.removeItem(at: itemsFolder)
        save([])
    }

    /// ลบโฟลเดอร์ที่ไม่มีในดัชนีแล้ว (เช่น แอปปิดก่อนบันทึกดัชนี)
    static func removeOrphans(keeping ids: Set<UUID>) {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: itemsFolder, includingPropertiesForKeys: nil)) ?? []
        for dir in dirs where UUID(uuidString: dir.lastPathComponent).map({ !ids.contains($0) }) ?? true {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    // MARK: - ประมวลผลข้อมูลจากคลิปบอร์ด

    static func prepare(_ snapshot: ClipSnapshot, limit: Int, appName: String?, bundleID: String?) -> Result<PreparedClip, ClipSkip> {
        var payload: [(type: String, data: Data)]
        let kind: ClipItem.Kind
        var preview: String
        var search: String
        var thumbnailPNG: Data?

        if !snapshot.fileURLs.isEmpty {
            let paths = snapshot.fileURLs.map(\.path)
            payload = [(pathsType, Data(paths.joined(separator: "\n").utf8))]
            kind = .files
            let names = snapshot.fileURLs.map(\.lastPathComponent)
            preview = names.count == 1 ? names[0] : "\(names.count) ไฟล์: " + names.prefix(5).joined(separator: ", ")
            search = paths.joined(separator: "\n")
        } else {
            payload = snapshot.data
            // รูป: เก็บเป็น PNG อย่างเดียว (TIFF จากระบบมักใหญ่กว่าหลายเท่า)
            if let tiff = value(payload, .tiff) {
                if value(payload, .png) == nil, let png = pngData(tiff) { payload.append((NSPasteboard.PasteboardType.png.rawValue, png)) }
                if value(payload, .png) != nil { payload.removeAll { $0.type == NSPasteboard.PasteboardType.tiff.rawValue } }
            }
            let image = value(payload, .png)
            var string = value(payload, .string).flatMap { String(data: $0, encoding: .utf8) }
            let urlString = value(payload, .URL).flatMap { String(data: $0, encoding: .utf8) }
            let hasRich = [.rtf, .html, NSPasteboard.PasteboardType("com.apple.flat-rtfd")].contains { value(payload, $0) != nil }
            if string == nil, hasRich, let rtf = value(payload, .rtf) {
                string = NSAttributedString(rtf: rtf, documentAttributes: nil)?.string
            }

            if let image, string == nil {
                kind = .image
                let thumb = thumbnail(image)
                thumbnailPNG = thumb.png
                preview = thumb.size.map { "รูปภาพ \(Int($0.width))×\(Int($0.height))" } ?? "รูปภาพ"
                search = "รูปภาพ image"
            } else if let text = string ?? urlString, !text.isEmpty {
                if urlString != nil || singleURL(text) != nil { kind = .url }
                else if hasRich { kind = .richText }
                else { kind = .text }
                preview = String(text.prefix(300))
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespaces)
                if preview.isEmpty { preview = "(ช่องว่าง)" }
                search = String(text.prefix(10_000))
            } else {
                return .failure(.empty)
            }
        }

        let bytes = payload.reduce(0) { $0 + $1.data.count }
        guard bytes > 0 else { return .failure(.empty) }
        guard bytes <= limit else { return .failure(.tooLarge(bytes: bytes)) }

        var hasher = SHA256()
        for entry in payload {
            hasher.update(data: Data(entry.type.utf8))
            hasher.update(data: entry.data)
        }
        let hash = hasher.finalize().map { String(format: "%02x", $0) }.joined()

        let item = ClipItem(
            id: UUID(), kind: kind, date: Date(), appName: appName, appBundleID: bundleID,
            preview: preview, searchText: search.lowercased(), hash: hash,
            representations: payload.indices.map { .init(type: payload[$0].type, file: "\($0).dat") },
            byteSize: bytes, hasThumbnail: thumbnailPNG != nil)
        return .success(PreparedClip(item: item, payload: payload, thumbnailPNG: thumbnailPNG))
    }

    private static func value(_ payload: [(type: String, data: Data)], _ type: NSPasteboard.PasteboardType) -> Data? {
        payload.first { $0.type == type.rawValue }?.data
    }

    static func pngData(_ data: Data) -> Data? {
        NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
    }

    /// thumbnail ด้านยาวไม่เกิน 240px + ขนาดจริงของรูป
    static func thumbnail(_ data: Data) -> (png: Data?, size: CGSize?) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return (nil, nil) }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let size = (props?[kCGImagePropertyPixelWidth] as? Int).flatMap { w in
            (props?[kCGImagePropertyPixelHeight] as? Int).map { CGSize(width: w, height: $0) }
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 240,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return (nil, size) }
        return (NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]), size)
    }

    /// ข้อความทั้งก้อนเป็น URL เดียว (http/https)
    static func singleURL(_ text: String) -> URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains(where: \.isWhitespace),
              let url = URL(string: t), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil else { return nil }
        return url
    }
}
