import AppKit
import ApplicationServices
import os

private let ioLog = Logger(subsystem: "local.mytools", category: "layoutfixer")

/// อ่าน/แทนที่ข้อความที่ผู้ใช้เลือกไว้ในแอปที่กำลังใช้อยู่ (ต้องมีสิทธิ์ Accessibility)
/// 1) ลอง Accessibility API (kAXSelectedTextAttribute) ก่อน
/// 2) แอปที่ไม่รองรับ (เช่น Terminal, แอป Electron) → จำลอง ⌘C / ⌘V ผ่านคลิปบอร์ด แล้วคืนคลิปบอร์ดเดิม
/// บันทึก log แค่วิธีที่ใช้และความยาว ไม่มีเนื้อหาข้อความ
@MainActor
final class SelectionIO {
    enum Method: String { case accessibility, clipboard }

    struct Selection {
        let text: String
        let method: Method
        let element: AXUIElement?
        /// มีค่า = เรายืมคลิปบอร์ดไปแล้ว ต้องคืนตอนจบ
        let snapshot: ClipboardGuard.Snapshot?
    }

    private let pasteboard = NSPasteboard.general

    // MARK: อ่าน

    /// nil = ไม่มีข้อความที่เลือก (ถ้ายืมคลิปบอร์ดไประหว่างทาง คืนให้แล้ว)
    func readSelection() async -> Selection? {
        if let element = focusedElement() {
            switch selectedText(element) {
            case .text(let text) where !text.isEmpty:
                ioLog.info("read via AX (\(text.count) chars)")
                return Selection(text: text, method: .accessibility, element: element, snapshot: nil)
            case .text:
                // แอปบอกชัดว่าไม่มีข้อความที่เลือก → ไม่ลอง ⌘C
                // (กันกรณีแอปอย่าง VS Code ที่ ⌘C ตอนไม่ได้เลือกจะก็อปทั้งบรรทัด)
                ioLog.info("AX says nothing selected")
                return nil
            case .unsupported:
                break
            }
        }
        return await readViaCopy()
    }

    private func readViaCopy() async -> Selection? {
        let snapshot = ClipboardGuard.Snapshot(pasteboard)
        let before = pasteboard.changeCount
        ClipboardGuard.markBusy(for: 3)
        await waitForModifiersReleased()
        Self.postKey(8, flags: .maskCommand)   // ⌘C (keycode 8 = ตำแหน่งปุ่ม C)

        // รอให้แอปเขียนลงคลิปบอร์ด (สูงสุด ~0.6 วิ)
        for _ in 0..<30 {
            try? await Task.sleep(nanoseconds: 20_000_000)
            if pasteboard.changeCount != before { break }
        }
        guard pasteboard.changeCount != before else {
            ioLog.info("copy: clipboard unchanged → nothing selected")
            return nil   // คลิปบอร์ดไม่เปลี่ยน = ไม่มีอะไรให้คืน
        }
        let text = pasteboard.string(forType: .string) ?? ""
        guard !text.isEmpty else {
            snapshot.restore(to: pasteboard)
            return nil
        }
        ioLog.info("read via copy (\(text.count) chars)")
        return Selection(text: text, method: .clipboard, element: nil, snapshot: snapshot)
    }

    // MARK: แทนที่

    /// แทนที่ข้อความที่เลือกด้วยข้อความใหม่ แล้วคืนคลิปบอร์ดเดิม (ถ้ายืมไป)
    func replace(_ selection: Selection, with text: String) async {
        if selection.method == .accessibility, let element = selection.element, setSelectedText(element, text) {
            ioLog.info("replaced via AX")
            return
        }
        // วางผ่านคลิปบอร์ด
        let snapshot = selection.snapshot ?? ClipboardGuard.Snapshot(pasteboard)
        ClipboardGuard.markBusy(for: 3)
        ClipboardGuard.writeTransient(text, to: pasteboard)
        await waitForModifiersReleased()
        Self.postKey(9, flags: .maskCommand)   // ⌘V
        // รอให้แอปปลายทางวางเสร็จก่อนคืนคลิปบอร์ด (แอปส่วนใหญ่อ่านทันที แต่ Electron บางตัวช้ากว่า)
        try? await Task.sleep(nanoseconds: 700_000_000)
        snapshot.restore(to: pasteboard)
        ioLog.info("replaced via paste")
    }

    /// คืนคลิปบอร์ดเดิมโดยไม่แทนที่อะไร (เช่น ข้อความที่เลือกไม่มีอะไรให้แปลง)
    func cancel(_ selection: Selection) {
        selection.snapshot?.restore(to: pasteboard)
    }

    // MARK: - Accessibility

    private enum AXRead { case text(String), unsupported }

    private func focusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.5)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.5)
        return element
    }

    private func selectedText(_ element: AXUIElement) -> AXRead {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value) == .success,
              let text = value as? String else { return .unsupported }
        return .text(text)
    }

    /// ตั้งข้อความที่เลือกผ่าน AX — บางแอปตอบว่าสำเร็จแต่ไม่ได้เปลี่ยนจริง จึงเช็กค่าทั้งช่องก่อน/หลัง
    private func setSelectedText(_ element: AXUIElement, _ text: String) -> Bool {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue else { return false }
        let before = value(element)
        guard AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success else {
            return false
        }
        if let before, let after = value(element), before == after {
            ioLog.info("AX set reported success but value unchanged → fallback to paste")
            return false
        }
        return true
    }

    private func value(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    // MARK: - จำลองการกดปุ่ม

    /// ผู้ใช้ยังกด ⌃⌥ ของปุ่มลัดค้างอยู่ → รอให้ปล่อยก่อน ไม่งั้นแอปจะเห็นเป็น ⌃⌥⌘C (สูงสุด 1 วิ)
    private func waitForModifiersReleased() async {
        let mask: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
        for _ in 0..<50 {
            if CGEventSource.flagsState(.combinedSessionState).intersection(mask).isEmpty { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private static func postKey(_ key: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .combinedSessionState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}
