import AppKit
import os

private let fixerLog = Logger(subsystem: "local.mytools", category: "layoutfixer")

/// LayoutFixer: แปลงข้อความที่พิมพ์ผิดภาษา (ไทย ↔ อังกฤษ) ตามตำแหน่งปุ่ม
/// ทำงานเฉพาะตอนผู้ใช้กดปุ่มลัด ไม่ได้ดักจับการพิมพ์ (ไม่ใช้ keystroke monitoring และไม่ขอสิทธิ์ Input Monitoring)
@MainActor
final class LayoutFixer: ObservableObject {
    enum Health { case off, ready, limited, problem }

    /// ปุ่มลัด 3 ตัว: อัตโนมัติ (ค่าเริ่มต้น ⌃⌥L) + บังคับทิศทาง (ไม่ตั้งเป็นค่าเริ่มต้น)
    enum Shortcut: String, CaseIterable, Identifiable {
        case auto, toThai, toEnglish
        var id: String { rawValue }
        var title: String {
            switch self {
            case .auto: "แปลงอัตโนมัติ"
            case .toThai: "บังคับแปลงเป็นไทย"
            case .toEnglish: "บังคับแปลงเป็นอังกฤษ"
            }
        }
        var direction: ConversionDirection? {
            switch self {
            case .auto: nil
            case .toThai: .toThai
            case .toEnglish: .toEnglish
            }
        }
        var defaultsKey: String { "layoutfixer.hotKey." + rawValue }
    }

    static let defaultHotKey = HotKeySpec(keyCode: 37, modifiers: HotKeySpec.defaultSpec.modifiers)   // ⌃⌥L (37 = ปุ่ม L)

    // MARK: การตั้งค่า (เก็บใน UserDefaults)

    /// ปิด = ปล่อยปุ่มลัดทั้งหมด (แอปอื่นใช้ปุ่มนั้นได้) ช่องทดลองยังใช้ได้
    @Published var enabled: Bool { didSet { store(enabled, "enabled"); applyHotKeys() } }
    @Published var thaiLayout: KeyboardLayouts.Thai { didSet { store(thaiLayout.rawValue, "thaiLayout"); rebuild() } }
    /// ไม่แปลงคำที่เป็นตัวเลขตอนแปลงเป็นไทย
    @Published var keepDigits: Bool { didSet { store(keepDigits, "keepDigits") } }
    /// สลับภาษาคีย์บอร์ดเป็นภาษาปลายทางหลังแปลง
    @Published var switchInputSource: Bool { didSet { store(switchInputSource, "switchInputSource") } }
    /// แสดงป้ายแจ้งผลสั้น ๆ
    @Published var showHUD: Bool { didSet { store(showHUD, "showHUD") } }
    @Published private(set) var hotKeys: [Shortcut: HotKeySpec] = [:]

    // MARK: สถานะ

    @Published private(set) var converter: LayoutConverter
    @Published private(set) var layoutNote = ""
    @Published private(set) var usingFallback = false
    @Published private(set) var hasAccessibility = Accessibility.isTrusted
    @Published private(set) var hotKeyErrors: [Shortcut: String] = [:]
    @Published private(set) var lastEvent: String?

    private var hotKeyRefs: [Shortcut: HotKey] = [:]
    private var suspended = false
    private var busy = false
    private let io = SelectionIO()
    private var permissionTimer: Timer?

    init() {
        let d = UserDefaults.standard
        enabled = d.object(forKey: "layoutfixer.enabled") as? Bool ?? true
        let saved = d.string(forKey: "layoutfixer.thaiLayout").flatMap(KeyboardLayouts.Thai.init(rawValue:))
        // ค่าเริ่มต้น: ผังไทยที่ผู้ใช้เปิดใช้อยู่ (ถ้าเปิดทั้งสองแบบหรือไม่มีเลย ใช้เกษมณี)
        thaiLayout = saved ?? (KeyboardLayouts.enabledThai == [.pattachote] ? .pattachote : .kedmanee)
        keepDigits = d.object(forKey: "layoutfixer.keepDigits") as? Bool ?? true
        switchInputSource = d.object(forKey: "layoutfixer.switchInputSource") as? Bool ?? true
        showHUD = d.object(forKey: "layoutfixer.showHUD") as? Bool ?? true
        converter = LayoutConverter(thai: FallbackLayouts.kedmanee, english: FallbackLayouts.us)

        for shortcut in Shortcut.allCases {
            hotKeyRefs[shortcut] = HotKey()
            if let spec = HotKeySpec(defaults: d, key: shortcut.defaultsKey) {
                hotKeys[shortcut] = spec
            } else if shortcut == .auto, d.object(forKey: shortcut.defaultsKey + "Cleared") == nil {
                hotKeys[shortcut] = Self.defaultHotKey
            }
        }
        rebuild()
        applyHotKeys()

        // build ใหม่แบบ ad-hoc อาจทำให้สิทธิ์หลุด → เช็กซ้ำเป็นระยะ
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPermissions() }
        }
        permissionTimer?.tolerance = 3
    }

    var enabledThaiLayouts: [KeyboardLayouts.Thai] { KeyboardLayouts.enabledThai }

    var health: Health {
        guard enabled else { return .off }
        if hotKeyErrors[.auto] != nil { return .problem }
        if !hasAccessibility || usingFallback || !hotKeyErrors.isEmpty { return .limited }
        return .ready
    }

    var statusText: String {
        guard enabled else { return "ปิดอยู่ · ปุ่มลัดไม่ทำงาน (ช่องทดลองยังใช้ได้)" }
        if let error = hotKeyErrors[.auto] { return error }
        if !hasAccessibility { return "ยังไม่ได้สิทธิ์ Accessibility · ปุ่มลัดยังใช้ไม่ได้ (ช่องทดลองใช้ได้)" }
        if let spec = hotKeys[.auto] { return "พร้อม: เลือกข้อความแล้วกด \(spec.display)" }
        return "ไม่ได้ตั้งปุ่มลัด"
    }

    func convert(_ text: String, direction: ConversionDirection? = nil) -> LayoutConverter.Result? {
        converter.convert(text, direction: direction, keepDigits: keepDigits)
    }

    func refreshPermissions() {
        let trusted = Accessibility.isTrusted
        if trusted != hasAccessibility { hasAccessibility = trusted }
    }

    // MARK: ปุ่มลัด

    func setHotKey(_ spec: HotKeySpec, for shortcut: Shortcut) {
        hotKeys[shortcut] = spec
        spec.save(key: shortcut.defaultsKey)
        UserDefaults.standard.removeObject(forKey: shortcut.defaultsKey + "Cleared")
        applyHotKeys()
    }

    func clearHotKey(_ shortcut: Shortcut) {
        hotKeys[shortcut] = nil
        let d = UserDefaults.standard
        d.removeObject(forKey: shortcut.defaultsKey + "Code")
        d.removeObject(forKey: shortcut.defaultsKey + "Mods")
        if shortcut == .auto { d.set(true, forKey: shortcut.defaultsKey + "Cleared") }
        applyHotKeys()
    }

    /// ระหว่างบันทึกปุ่มลัดใหม่ ปล่อยปุ่มทั้งหมดก่อน
    func suspendHotKeys(_ suspend: Bool) {
        suspended = suspend
        applyHotKeys()
    }

    private func applyHotKeys() {
        var errors: [Shortcut: String] = [:]
        for shortcut in Shortcut.allCases {
            guard let ref = hotKeyRefs[shortcut] else { continue }
            guard enabled, !suspended, let spec = hotKeys[shortcut] else {
                ref.unregister()
                continue
            }
            // ปุ่มลัดของ LayoutFixer เองซ้ำกัน
            let earlier = Shortcut.allCases.prefix(while: { $0 != shortcut })
            if let other = earlier.first(where: { hotKeys[$0] == spec }) {
                ref.unregister()
                errors[shortcut] = "ซ้ำกับ \"\(other.title)\""
                continue
            }
            if let error = ref.register(spec, owner: "LayoutFixer", action: { [weak self] in self?.run(shortcut.direction) }) {
                errors[shortcut] = error
            }
        }
        hotKeyErrors = errors
    }

    // MARK: - ขั้นตอนเมื่อกดปุ่มลัด

    func run(_ direction: ConversionDirection?) {
        guard !busy else { return }
        refreshPermissions()
        guard hasAccessibility else {
            // ไม่มีสิทธิ์ → ไม่จำลองปุ่มหรือแตะคลิปบอร์ด แจ้งอย่างเดียว
            hud("LayoutFixer ต้องได้สิทธิ์ Accessibility ก่อน\nเปิด MyTools → LayoutFixer เพื่อให้สิทธิ์", force: true, seconds: 3)
            return
        }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            guard let selection = await io.readSelection() else {
                hud("เลือกข้อความก่อน", force: true)
                lastEvent = "ไม่มีข้อความที่เลือก (\(Notifier.timeText(Date())))"
                return
            }
            guard let result = convert(selection.text, direction: direction), result.text != selection.text else {
                io.cancel(selection)
                hud("ไม่มีตัวอักษรที่แปลงได้", force: true)
                return
            }
            await io.replace(selection, with: result.text)

            if switchInputSource { selectInputSource(for: result.lastDirection) }
            let message = result.mixed ? "แปลงสลับภาษาแล้ว" : "แปลง\(result.direction.title)แล้ว"
            hud(message)
            lastEvent = "\(message) \(result.text.count) ตัวอักษร ผ่าน\(selection.method == .accessibility ? " Accessibility" : "คลิปบอร์ด") (\(Notifier.timeText(Date())))"
            fixerLog.info("converted \(result.text.count) chars via \(selection.method.rawValue, privacy: .public)")
        }
    }

    /// สลับคีย์บอร์ดเป็นภาษาที่ผู้ใช้จะพิมพ์ต่อ (เฉพาะผังที่เปิดใช้ในเมนูภาษาอยู่แล้ว)
    private func selectInputSource(for direction: ConversionDirection) {
        let candidates: [String]
        switch direction {
        case .toThai: candidates = [thaiLayout.sourceID] + KeyboardLayouts.Thai.allCases.map(\.sourceID)
        case .toEnglish: candidates = KeyboardLayouts.englishIDs
        }
        if let current = KeyboardLayouts.currentSourceID, candidates.contains(current) { return }
        for id in candidates where KeyboardLayouts.select(id) { return }
    }

    /// ป้ายแจ้งผลใกล้เคอร์เซอร์ข้อความ (force = แสดงแม้ปิด HUD ไว้ เพราะเป็นข้อความเตือน)
    private func hud(_ text: String, force: Bool = false, seconds: Double = 1.5) {
        guard showHUD || force else { return }
        let point: NSPoint
        if let caret = CaretLocator.caretRect() {
            point = NSPoint(x: caret.midX, y: caret.maxY + 28)
        } else {
            point = NSEvent.mouseLocation
        }
        Toast.show(text, near: point, seconds: seconds)
    }

    // MARK: - ภายใน

    /// สร้างตารางจากผังที่ติดตั้งในเครื่อง ถ้าอ่านไม่ได้ใช้ตารางสำรอง (เกษมณี + US)
    private func rebuild() {
        let english = KeyboardLayouts.englishIDs.lazy.compactMap { KeyboardLayouts.table($0) }.first
        let thai = KeyboardLayouts.table(thaiLayout.sourceID)
        if let english, let thai {
            converter = LayoutConverter(thai: thai, english: english)
            usingFallback = false
            layoutNote = "ใช้ผัง \(thaiLayout.title) และ ABC จากระบบ"
        } else {
            converter = LayoutConverter(thai: FallbackLayouts.kedmanee, english: FallbackLayouts.us)
            usingFallback = true
            layoutNote = "อ่านผังจากระบบไม่ได้ ใช้ตารางสำรอง (เกษมณี + US)"
        }
    }

    private func store(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: "layoutfixer." + key)
    }
}
