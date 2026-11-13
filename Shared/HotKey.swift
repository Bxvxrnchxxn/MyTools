import AppKit
import Carbon.HIToolbox

/// ปุ่มลัดหนึ่งชุด: keyCode (ตำแหน่งปุ่ม ไม่ขึ้นกับภาษาแป้นพิมพ์) + modifier แบบ Carbon
struct HotKeySpec: Equatable {
    var keyCode: UInt32
    var modifiers: UInt32

    static let defaultSpec = HotKeySpec(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(controlKey | optionKey))   // ⌃⌥V

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// จากการกดปุ่มจริง (ใช้ตอนบันทึกปุ่มลัดใหม่)
    init(event: NSEvent) {
        let flags = event.modifierFlags
        var mods: UInt32 = 0
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        self.init(keyCode: UInt32(event.keyCode), modifiers: mods)
    }

    /// เก็บใน UserDefaults เป็นเลขสองตัว (keyCode, modifiers)
    init?(defaults: UserDefaults = .standard, key: String) {
        guard let code = defaults.object(forKey: key + "Code") as? Int,
              let mods = defaults.object(forKey: key + "Mods") as? Int else { return nil }
        self.init(keyCode: UInt32(code), modifiers: UInt32(mods))
    }

    func save(defaults: UserDefaults = .standard, key: String) {
        defaults.set(Int(keyCode), forKey: key + "Code")
        defaults.set(Int(modifiers), forKey: key + "Mods")
    }

    /// ต้องมี ⌃ ⌥ หรือ ⌘ อย่างน้อยหนึ่งปุ่ม ไม่งั้นจะไปแย่งการพิมพ์ปกติ
    var hasRequiredModifier: Bool {
        modifiers & UInt32(controlKey | optionKey | cmdKey) != 0
    }

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + (Self.keyNames[Int(keyCode)] ?? "#\(keyCode)")
    }

    /// ชนกับปุ่มลัดของระบบ/แอปทั่วไปที่รู้จักหรือไม่ — คืนคำอธิบาย
    var conflict: String? {
        Self.knownShortcuts[Self.key(Int(keyCode), modifiers)]
    }

    // MARK: - ตาราง

    private static func key(_ code: Int, _ mods: UInt32) -> String { "\(code)/\(mods)" }
    private static let cmd = UInt32(cmdKey), opt = UInt32(optionKey), ctrl = UInt32(controlKey), shift = UInt32(shiftKey)

    private static let knownShortcuts: [String: String] = {
        var t: [String: String] = [:]
        func add(_ code: Int, _ mods: UInt32, _ text: String) { t[key(code, mods)] = text }
        add(kVK_ANSI_V, cmd, "วาง (Paste) ทุกแอป")
        add(kVK_ANSI_V, shift | cmd, "วางเป็นข้อความธรรมดาในหลายแอป (เช่น Chrome)")
        add(kVK_ANSI_V, opt | cmd, "ย้ายไฟล์ใน Finder")
        add(kVK_ANSI_V, opt | shift | cmd, "วางโดยใช้รูปแบบปลายทาง (Paste and Match Style)")
        add(kVK_ANSI_C, cmd, "ก็อป (Copy)")
        add(kVK_ANSI_X, cmd, "ตัด (Cut)")
        add(kVK_ANSI_Z, cmd, "เลิกทำ (Undo)")
        add(kVK_ANSI_A, cmd, "เลือกทั้งหมด")
        add(kVK_ANSI_Q, cmd, "ออกจากแอป")
        add(kVK_ANSI_W, cmd, "ปิดหน้าต่าง")
        add(kVK_ANSI_H, cmd, "ซ่อนแอป")
        add(kVK_ANSI_M, cmd, "ย่อหน้าต่าง")
        add(kVK_ANSI_Comma, cmd, "เปิดการตั้งค่าของแอป")
        add(kVK_ANSI_Grave, cmd, "สลับหน้าต่างในแอปเดียวกัน")
        add(kVK_Tab, cmd, "สลับแอป")
        add(kVK_Space, cmd, "Spotlight")
        add(kVK_Space, opt | cmd, "ค้นหาใน Finder")
        add(kVK_Space, ctrl, "สลับภาษาแป้นพิมพ์")
        add(kVK_Space, ctrl | cmd, "อีโมจิและสัญลักษณ์")
        add(kVK_ANSI_Q, ctrl | cmd, "ล็อคหน้าจอ (IntruderDetect ก็ใช้ปุ่มนี้)")
        add(kVK_ANSI_F, ctrl | cmd, "เต็มจอ")
        add(kVK_Escape, opt | cmd, "บังคับปิดแอป")
        add(kVK_ANSI_3, shift | cmd, "ถ่ายภาพหน้าจอ")
        add(kVK_ANSI_4, shift | cmd, "ถ่ายภาพหน้าจอบางส่วน")
        add(kVK_ANSI_5, shift | cmd, "เครื่องมือถ่ายภาพหน้าจอ")
        add(kVK_UpArrow, ctrl, "Mission Control")
        add(kVK_DownArrow, ctrl, "App Exposé")
        add(kVK_LeftArrow, ctrl, "สลับ Space")
        add(kVK_RightArrow, ctrl, "สลับ Space")
        return t
    }()

    private static let keyNames: [Int: String] = {
        var t: [Int: String] = [
            kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E",
            kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J",
            kVK_ANSI_K: "K", kVK_ANSI_L: "L", kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O",
            kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
            kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X", kVK_ANSI_Y: "Y",
            kVK_ANSI_Z: "Z",
            kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4",
            kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
            kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
            kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'", kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".",
            kVK_ANSI_Slash: "/", kVK_ANSI_Backslash: "\\", kVK_ANSI_Grave: "`",
            kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_Escape: "Esc",
            kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_LeftArrow: "←", kVK_RightArrow: "→",
        ]
        let fKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
        for (i, code) in fKeys.enumerated() { t[code] = "F\(i + 1)" }
        return t
    }()
}

/// ปุ่มลัด global ผ่าน Carbon RegisterEventHotKey — ใช้ได้ทุกแอปโดยไม่ต้องขอสิทธิ์ Accessibility/Input Monitoring
/// ใช้ร่วมกันได้ทุกเครื่องมือ (ClipHistory, LayoutFixer) และกันไม่ให้สองเครื่องมือในแอปใช้ปุ่มเดียวกัน
@MainActor
final class HotKey {
    private static var handler: EventHandlerRef?
    private static var actions: [UInt32: @MainActor () -> Void] = [:]
    private static var registered: [UInt32: (spec: HotKeySpec, owner: String)] = [:]
    private static var nextID: UInt32 = 1

    private let id: UInt32
    private var ref: EventHotKeyRef?

    init() {
        id = Self.nextID
        Self.nextID += 1
    }

    /// เครื่องมืออื่นในแอปที่ใช้ปุ่มนี้อยู่ (ไม่นับตัวเอง)
    func owner(of spec: HotKeySpec) -> String? {
        Self.registered.first { $0.key != id && $0.value.spec == spec }?.value.owner
    }

    /// คืนข้อความผิดพลาด หรือ nil ถ้าสำเร็จ — owner = ชื่อเครื่องมือ (ใช้บอกตอนปุ่มซ้ำ)
    func register(_ spec: HotKeySpec, owner: String = "เครื่องมืออื่น", action: @escaping @MainActor () -> Void) -> String? {
        unregister()
        if let other = self.owner(of: spec) {
            return "ปุ่มลัด \(spec.display) ซ้ำกับ \(other) — เปลี่ยนปุ่มในหน้าตั้งค่า"
        }
        Self.installHandler()
        Self.actions[id] = action
        let hotKeyID = EventHotKeyID(signature: OSType(0x4D59_544C), id: id)   // 'MYTL'
        let status = RegisterEventHotKey(spec.keyCode, spec.modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        switch status {
        case noErr:
            Self.registered[id] = (spec, owner)
            return nil
        case OSStatus(eventHotKeyExistsErr): return "ปุ่มลัด \(spec.display) ถูกแอปอื่นจองไว้แล้ว — เปลี่ยนปุ่มในหน้าตั้งค่า"
        default: return "ลงทะเบียนปุ่มลัด \(spec.display) ไม่ได้ (รหัส \(status))"
        }
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        Self.actions[id] = nil
        Self.registered[id] = nil
    }

    private static func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr else { return status }
            let id = hotKeyID.id
            DispatchQueue.main.async {
                MainActor.assumeIsolated { HotKey.actions[id]?() }
            }
            return noErr
        }, 1, &spec, nil, &handler)
    }
}
