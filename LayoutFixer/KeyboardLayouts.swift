import Carbon

/// อ่านผังคีย์บอร์ดจากระบบ (Text Input Sources + UCKeyTranslate) ว่าแต่ละปุ่มให้ตัวอักษรอะไร
enum KeyboardLayouts {
    /// ผังไทยที่รองรับ
    enum Thai: String, CaseIterable, Identifiable {
        case kedmanee, pattachote
        var id: String { rawValue }
        var title: String {
            switch self {
            case .kedmanee: "เกษมณี (Thai)"
            case .pattachote: "ปัตตะโชติ (Thai - Pattachote)"
            }
        }
        var sourceID: String {
            switch self {
            case .kedmanee: "com.apple.keylayout.Thai"
            case .pattachote: "com.apple.keylayout.Thai-PattaChote"
            }
        }
    }

    /// ผังอังกฤษ: ใช้ตัวแรกที่มี
    static let englishIDs = ["com.apple.keylayout.ABC", "com.apple.keylayout.US"]

    /// ปุ่มที่เป็นตัวอักษร/สัญลักษณ์ (ANSI + ปุ่ม ISO ข้าง Shift ซ้าย) ไม่รวม Return/Tab/Space/Delete และแป้นตัวเลข
    private static let characterKeyCodes: [UInt16] = Array(0...50).map(UInt16.init).filter { ![36, 48, 49].contains($0) }

    /// ผู้ใช้เปิดใช้ผังนี้ไว้ในเมนูภาษาหรือไม่
    static func isEnabled(_ sourceID: String) -> Bool {
        !sources(sourceID, includeAllInstalled: false).isEmpty
    }

    /// ผังไทยที่ผู้ใช้เปิดใช้อยู่ (ใช้เลือกค่าเริ่มต้น)
    static var enabledThai: [Thai] { Thai.allCases.filter { isEnabled($0.sourceID) } }

    /// ตารางของผังนี้ หรือ nil ถ้าอ่านไม่ได้
    static func table(_ sourceID: String) -> [KeyStroke: Unicode.Scalar]? {
        guard let source = sources(sourceID, includeAllInstalled: true).first,
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        let keyboardType = UInt32(LMGetKbdType())
        let shiftState = UInt32((shiftKey >> 8) & 0xFF)

        var out: [KeyStroke: Unicode.Scalar] = [:]
        data.withUnsafeBytes { raw in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            for code in characterKeyCodes {
                for shift in [false, true] {
                    var deadKeys: UInt32 = 0
                    var length = 0
                    var chars = [UniChar](repeating: 0, count: 4)
                    let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), shift ? shiftState : 0, keyboardType,
                                                OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars)
                    guard status == noErr, length > 0 else { continue }
                    let scalars = String(utf16CodeUnits: chars, count: length).unicodeScalars
                    // เอาเฉพาะปุ่มที่ให้ตัวเดียวและพิมพ์ได้
                    guard scalars.count == 1, let s = scalars.first, s.value >= 0x20, s.value != 0x7F else { continue }
                    out[KeyStroke(code: code, shift: shift)] = s
                }
            }
        }
        return out.count >= 20 ? out : nil
    }

    /// สลับภาษาคีย์บอร์ด (ต้องเป็นผังที่ผู้ใช้เปิดใช้ในเมนูภาษา) — คืน true ถ้าสำเร็จ
    @discardableResult
    static func select(_ sourceID: String) -> Bool {
        guard let source = sources(sourceID, includeAllInstalled: false).first else { return false }
        return TISSelectInputSource(source) == noErr
    }

    /// ผังที่ใช้อยู่ตอนนี้
    static var currentSourceID: String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }

    static func source(_ sourceID: String) -> TISInputSource? {
        sources(sourceID, includeAllInstalled: true).first
    }

    private static func sources(_ sourceID: String, includeAllInstalled: Bool) -> [TISInputSource] {
        let filter = [kTISPropertyInputSourceID as String: sourceID] as CFDictionary
        return TISCreateInputSourceList(filter, includeAllInstalled)?.takeRetainedValue() as? [TISInputSource] ?? []
    }
}
