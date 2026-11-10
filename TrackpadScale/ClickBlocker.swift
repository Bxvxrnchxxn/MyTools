import AppKit
import CoreGraphics

/// บล็อกคลิก การขยับเคอร์เซอร์ การเลื่อน และ gesture ชั่วคราว (CGEventTap — ต้องใช้สิทธิ์ Accessibility)
/// ปุ่มคีย์บอร์ดยังใช้ได้ทั้งหมด ยกเว้น Esc ที่ถูกใช้เป็นทางออก (เรียก onEscape)
/// ทาง tap ผูกกับ process นี้ — ถ้าแอปปิดหรือ crash ระบบจะเลิกบล็อกเอง
@MainActor
final class ClickBlocker {
    var onEscape: (() -> Void)?
    private(set) var isActive = false
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    private static func bit(_ type: UInt32) -> CGEventMask { CGEventMask(1) << CGEventMask(type) }

    /// เมาส์/แทร็กแพดทั้งหมด + keyDown (ไว้ดัก Esc)
    private static let baseMask: CGEventMask = [
        CGEventType.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
        .otherMouseDown, .otherMouseUp, .mouseMoved, .leftMouseDragged, .rightMouseDragged,
        .otherMouseDragged, .scrollWheel, .keyDown,
    ].reduce(0) { $0 | bit($1.rawValue) }

    /// gesture ของแทร็กแพด (rotate 18, begin/end 19–20, gesture 29, magnify 30, swipe 31, smart magnify 32, pressure 34)
    private static let gestureMask: CGEventMask = [18, 19, 20, 29, 30, 31, 32, 34].reduce(0) { $0 | bit($1) }

    /// คืน false ถ้าเปิดไม่ได้ (ส่วนใหญ่เพราะไม่มีสิทธิ์ Accessibility)
    @discardableResult
    func enable() -> Bool {
        guard !isActive else { return true }
        let info = Unmanaged.passUnretained(self).toOpaque()
        let created = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: Self.baseMask | Self.gestureMask,
                                        callback: clickBlockerCallback, userInfo: info)
            ?? CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                 eventsOfInterest: Self.baseMask,
                                 callback: clickBlockerCallback, userInfo: info)
        guard let created else { return false }
        tap = created
        source = CFMachPortCreateRunLoopSource(nil, created, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: created, enable: true)
        isActive = true
        return true
    }

    func disable() {
        guard isActive else { return }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        isActive = false
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // ระบบปิด tap ให้ถ้าตอบช้า — เปิดกลับ (ถ้ายังต้องบล็อกอยู่)
            if isActive, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        case .keyDown:
            if event.getIntegerValueField(.keyboardEventKeycode) == 53 {   // Esc
                let handler = onEscape
                DispatchQueue.main.async { handler?() }
                return nil
            }
            return Unmanaged.passUnretained(event)
        default:
            return nil   // บล็อก
        }
    }
}

/// tap รันบน main run loop จึงเรียกเข้า main actor ได้ตรง ๆ
private let clickBlockerCallback: CGEventTapCallBack = { _, type, event, info in
    guard let info else { return Unmanaged.passUnretained(event) }
    let blocker = Unmanaged<ClickBlocker>.fromOpaque(info).takeUnretainedValue()
    return MainActor.assumeIsolated { blocker.handle(type, event) }
}
