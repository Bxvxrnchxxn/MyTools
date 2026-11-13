import Foundation

/// ปุ่มหนึ่งปุ่มบนคีย์บอร์ด: keyCode (ตำแหน่งปุ่ม ไม่ขึ้นกับภาษา) + กด Shift หรือไม่
struct KeyStroke: Hashable {
    let code: UInt16
    let shift: Bool
}

/// ทิศทางการแปลง
enum ConversionDirection: String, CaseIterable {
    case toThai, toEnglish

    var title: String {
        switch self {
        case .toThai: "เป็นไทย"
        case .toEnglish: "เป็นอังกฤษ"
        }
    }
}

/// แปลงข้อความที่พิมพ์ผิดภาษา (ไทย ↔ อังกฤษ) ตามตำแหน่งปุ่ม เช่น "l;ylfu" → "สวัสดี"
///
/// ทำงานทีละ Unicode scalar (ไม่ใช่ Character) เพราะสระและวรรณยุกต์ไทยเป็นตัวประกอบที่รวมกับพยัญชนะ
/// แต่บนคีย์บอร์ดเป็นคนละปุ่ม ตัวที่ไม่มีในตาราง (เว้นวรรค ขึ้นบรรทัดใหม่ emoji ฯลฯ) คงไว้ตามเดิม
/// ไฟล์นี้ใช้แค่ Foundation (ไม่พึ่ง AppKit/Carbon) จึงแยกไปใช้หรือทดสอบได้ง่าย
struct LayoutConverter {
    private let toThaiMap: [Unicode.Scalar: Unicode.Scalar]
    private let toEnglishMap: [Unicode.Scalar: Unicode.Scalar]

    /// สร้างจากตารางของสองผัง: ปุ่มเดียวกัน → ตัวอักษรของแต่ละผัง
    init(thai: [KeyStroke: Unicode.Scalar], english: [KeyStroke: Unicode.Scalar]) {
        // ตัวเดียวกันอยู่หลายปุ่ม → ใช้ปุ่มที่ไม่กด Shift ก่อน แล้วเรียงตาม keyCode ให้ผลคงที่
        let order: (KeyStroke, KeyStroke) -> Bool = { ($0.shift ? 1 : 0, $0.code) < ($1.shift ? 1 : 0, $1.code) }
        var toThai: [Unicode.Scalar: Unicode.Scalar] = [:]
        for key in english.keys.sorted(by: order) {
            guard let e = english[key], let t = thai[key], toThai[e] == nil else { continue }
            toThai[e] = t
        }
        var toEnglish: [Unicode.Scalar: Unicode.Scalar] = [:]
        for key in thai.keys.sorted(by: order) {
            guard let t = thai[key], let e = english[key], toEnglish[t] == nil else { continue }
            toEnglish[t] = e
        }
        toThaiMap = toThai
        toEnglishMap = toEnglish
    }

    static func isThai(_ s: Unicode.Scalar) -> Bool { (0x0E00...0x0E7F).contains(s.value) }
    static func isArabicDigit(_ s: Unicode.Scalar) -> Bool { (0x30...0x39).contains(s.value) }

    /// ดูจากสัดส่วนตัวอักษร: ไทยมากกว่า → แปลงเป็นอังกฤษ, ตัวจากผังอังกฤษมากกว่า → แปลงเป็นไทย
    /// ตัวเลข 0–9 ไม่นับ (ไม่มีตัวที่แปลงได้เลย = nil)
    func detectDirection(_ text: String) -> ConversionDirection? {
        var thai = 0, english = 0
        for s in text.unicodeScalars where !Self.isArabicDigit(s) {
            if Self.isThai(s) { thai += 1 }
            else if toThaiMap[s] != nil { english += 1 }
        }
        if thai == 0 && english == 0 { return nil }
        return thai > english ? .toEnglish : .toThai
    }

    /// เครื่องหมายที่อยู่ในตัวเลขได้ เช่น 12.5, 1,000, 10:30, 13/11, 2026-11-13, +66, 50%, (2)
    private static let numberPunctuation = Set(".,:/-+%()".unicodeScalars)

    /// คำนี้เป็นตัวเลข (มีเลข 0–9 อย่างน้อยหนึ่งตัว และที่เหลือเป็นเครื่องหมายของตัวเลขเท่านั้น)
    static func isNumberToken(_ token: String.UnicodeScalarView) -> Bool {
        token.contains(where: isArabicDigit) && token.allSatisfy { isArabicDigit($0) || numberPunctuation.contains($0) }
    }

    struct Result {
        let text: String
        /// ทิศทางหลักของทั้งข้อความ
        let direction: ConversionDirection
        /// ทิศทางของคำสุดท้ายที่แปลง (ภาษาที่ผู้ใช้จะพิมพ์ต่อ)
        let lastDirection: ConversionDirection
        /// มีคำที่แปลงคนละทิศทางปนกัน
        let mixed: Bool
    }

    /// แปลงข้อความ
    /// - direction = nil (อัตโนมัติ): ตัดสินทีละคำ คำที่เป็นตัวอังกฤษ → ไทย, คำที่เป็นตัวไทย → อังกฤษ
    ///   เช่น "4k8giupomuj ๅ" → "ภาคเรียนที่ 1" คำที่ตัดสินไม่ได้ (เช่น มีแต่เครื่องหมาย) ใช้ทิศทางหลักของทั้งข้อความ
    /// - direction กำหนดมา: แปลงทั้งข้อความไปทางนั้น
    /// keepDigits: ตอนแปลงเป็นไทย คงคำที่เป็นตัวเลขไว้ (เช่น 123, 12.5) เพราะแถวตัวเลขในผังไทยเป็นตัวอักษร
    ///   ตัวเลขที่อยู่ในคำเดียวกับตัวอักษรยังแปลง เช่น 8iy[ → ครับ (ค อยู่บนปุ่ม 8)
    /// คืน nil ถ้าข้อความไม่มีอะไรให้แปลง (เช่น ข้อความว่าง หรือมีแต่ตัวเลข/เว้นวรรค)
    func convert(_ text: String, direction: ConversionDirection? = nil, keepDigits: Bool = true) -> Result? {
        guard let main = direction ?? detectDirection(text) else { return nil }
        var used: Set<ConversionDirection> = []
        var last = main

        var out = String.UnicodeScalarView()
        var token = String.UnicodeScalarView()
        func flush() {
            defer { token.removeAll() }
            guard !token.isEmpty else { return }
            let dir = direction ?? detectDirection(String(token)) ?? main
            if dir == .toThai && keepDigits && Self.isNumberToken(token) {
                out.append(contentsOf: token)
                return
            }
            let map = dir == .toThai ? toThaiMap : toEnglishMap
            let converted = token.map { map[$0] ?? $0 }
            if converted != Array(token) {
                used.insert(dir)
                last = dir
            }
            out.append(contentsOf: converted)
        }
        // แบ่งเป็นคำด้วยช่องว่าง/ขึ้นบรรทัด แล้วตัดสินทีละคำ
        for s in text.unicodeScalars {
            if s.properties.isWhitespace {
                flush()
                out.append(s)
            } else {
                token.append(s)
            }
        }
        flush()
        return Result(text: String(out), direction: main, lastDirection: last, mixed: used.count > 1)
    }
}

/// ตารางสำรอง (ใช้เมื่ออ่านผังจากระบบไม่ได้): Kedmanee + US ตาม keyCode จริงของ Mac (ANSI)
enum FallbackLayouts {
    private static let keyCodes: [[UInt16]] = [
        [50, 18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24],    // ` 1 2 3 4 5 6 7 8 9 0 - =
        [12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30, 42],    // q w e r t y u i o p [ ] \
        [0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39],                  // a s d f g h j k l ; '
        [6, 7, 8, 9, 11, 45, 46, 43, 47, 44],                    // z x c v b n m , . /
    ]

    /// แต่ละแถว: (ไม่กด Shift, กด Shift)
    private static let usRows: [(String, String)] = [
        ("`1234567890-=", "~!@#$%^&*()_+"),
        ("qwertyuiop[]\\", "QWERTYUIOP{}|"),
        ("asdfghjkl;'", "ASDFGHJKL:\""),
        ("zxcvbnm,./", "ZXCVBNM<>?"),
    ]

    private static let kedmaneeRows: [(String, String)] = [
        ("-ๅ/_ภถุึคตจขช", "%+๑๒๓๔ู฿๕๖๗๘๙"),     // ผังไทยของ Mac: ` = "-" และ 3 = "_" (สลับกับของ Windows)
        ("ๆไำพะัีรนยบลฃ", "๐\"ฎฑธํ๊ณฯญฐ,ฅ"),
        ("ฟหกดเ้่าสวง", "ฤฆฏโฌ็๋ษศซ."),
        ("ผปแอิืทมใฝ", "()ฉฮฺ์?ฒฬฦ"),
    ]

    static var us: [KeyStroke: Unicode.Scalar] { table(usRows) }
    static var kedmanee: [KeyStroke: Unicode.Scalar] { table(kedmaneeRows) }

    private static func table(_ rows: [(String, String)]) -> [KeyStroke: Unicode.Scalar] {
        var out: [KeyStroke: Unicode.Scalar] = [:]
        for (row, (plain, shifted)) in rows.enumerated() {
            let codes = keyCodes[row]
            for (i, s) in plain.unicodeScalars.enumerated() where i < codes.count {
                out[KeyStroke(code: codes[i], shift: false)] = s
            }
            for (i, s) in shifted.unicodeScalars.enumerated() where i < codes.count {
                out[KeyStroke(code: codes[i], shift: true)] = s
            }
        }
        return out
    }
}
