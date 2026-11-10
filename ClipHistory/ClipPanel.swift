import AppKit
import SwiftUI
import ApplicationServices

/// หน้าต่างลอยที่รับการพิมพ์ได้ แต่ไม่ทำให้แอปของเราขึ้นมาเป็นแอปหลัก
/// (.nonactivatingPanel) — แอปที่ใช้อยู่ยังเป็น frontmost พอปิดหน้าต่าง ⌘V จึงไปถึงแอปนั้น
final class ClipPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// สถานะของหน้าต่างประวัติ (คำค้น + รายการที่เลือก)
@MainActor
final class ClipPanelState: ObservableObject {
    @Published var query = ""
    @Published var selectedID: UUID?
    @Published var focusToken = 0     // เปลี่ยนค่าเพื่อสั่งโฟกัสช่องค้นหา
    @Published var notice: String?

    func visible(_ items: [ClipItem]) -> [ClipItem] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return items }
        return items.filter { $0.searchText.contains(q) || ($0.appName?.lowercased().contains(q) ?? false) }
    }
}

@MainActor
final class ClipPanelController: NSObject, NSWindowDelegate {
    static let size = NSSize(width: 380, height: 460)

    private unowned let history: ClipHistory
    let state = ClipPanelState()
    private var panel: ClipPanel?
    private var keyMonitor: Any?

    init(history: ClipHistory) {
        self.history = history
    }

    var isVisible: Bool { panel?.isVisible == true }

    func toggle() {
        isVisible ? close() : show()
    }

    func show() {
        state.query = ""
        state.notice = nil
        state.selectedID = history.ordered.first?.id
        history.refreshPermissions()
        let panel = self.panel ?? makePanel()
        self.panel = panel
        position(panel)
        panel.makeKeyAndOrderFront(nil)
        state.focusToken += 1
        installKeyMonitor()
    }

    func close() {
        removeKeyMonitor()
        panel?.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        close()   // คลิกที่อื่น = ปิด
    }

    // MARK: - คำสั่ง

    func paste(_ item: ClipItem, plain: Bool) {
        guard history.copyToPasteboard(item, plain: plain) else {
            state.notice = history.lastEvent
            return
        }
        let anchor = panel.map { NSPoint(x: $0.frame.midX, y: $0.frame.maxY - 60) } ?? NSEvent.mouseLocation
        close()
        if Accessibility.isTrusted {
            // รอให้โฟกัสกลับไปที่แอปเดิมก่อน แล้วค่อยกด ⌘V
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { Self.postCommandV() }
        } else {
            Toast.show("ก็อปลงคลิปบอร์ดแล้ว — กด ⌘V เพื่อวาง\n(ให้สิทธิ์ Accessibility เพื่อวางอัตโนมัติ)", near: anchor)
        }
    }

    func delete(_ item: ClipItem) {
        let list = state.visible(history.ordered)
        if state.selectedID == item.id, let i = list.firstIndex(where: { $0.id == item.id }) {
            let next = list.indices.contains(i + 1) ? list[i + 1] : (i > 0 ? list[i - 1] : nil)
            state.selectedID = next?.id
        }
        history.delete(item)
    }

    func togglePin(_ item: ClipItem) {
        history.togglePin(item)
    }

    /// จำลองการกด ⌘V (keycode 9 = ตำแหน่งปุ่ม V ใช้ได้แม้แป้นพิมพ์เป็นภาษาไทย)
    private static func postCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let v: CGKeyCode = 9
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: false) else { return }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    // MARK: - ปุ่มในหน้าต่าง

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                guard let self, event.window === self.panel else { return false }
                return self.handleKey(event)
            }
            return handled ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// keycode ของปุ่ม 1–9 แถวบน
    private static let digitKeys: [UInt16: Int] = [18: 0, 19: 1, 20: 2, 21: 3, 23: 4, 22: 5, 26: 6, 28: 7, 25: 8]

    /// คืน true ถ้าจัดการปุ่มเอง (ไม่ส่งต่อให้ช่องค้นหา)
    private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let command = flags.contains(.command)
        let list = state.visible(history.ordered)
        let selected = list.first { $0.id == state.selectedID }

        switch event.keyCode {
        case 53:                                   // Esc
            close()
            return true
        case 125, 126:                             // ↓ ↑
            move(event.keyCode == 125 ? 1 : -1, in: list)
            return true
        case 36, 76:                               // Enter / Enter ตัวเลข
            if let item = selected ?? list.first { paste(item, plain: flags.contains(.shift)) }
            return true
        case 51 where command:                     // ⌘⌫ ลบ
            if let selected { delete(selected) }
            return true
        case 35 where command:                     // ⌘P ปักหมุด
            if let selected { togglePin(selected) }
            return true
        default:
            if command, let n = Self.digitKeys[event.keyCode] {
                if list.indices.contains(n) { paste(list[n], plain: flags.contains(.shift)) }
                return true
            }
            return false
        }
    }

    private func move(_ step: Int, in list: [ClipItem]) {
        guard !list.isEmpty else { return }
        let current = list.firstIndex { $0.id == state.selectedID } ?? -1
        let next = min(max(current + step, 0), list.count - 1)
        state.selectedID = list[next].id
    }

    // MARK: - หน้าต่าง

    private func makePanel() -> ClipPanel {
        let panel = ClipPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                              styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: ClipPanelView(history: history, state: state, controller: self))
        return panel
    }

    /// วางใต้เคอร์เซอร์ข้อความ (ถ้าหาได้) ไม่งั้นวางใต้เมาส์ — และไม่ให้ล้นจอ
    private func position(_ panel: NSPanel) {
        let size = panel.frame.size
        let caret = CaretLocator.caretRect()
        let mouse = NSEvent.mouseLocation
        let below = caret.map { NSPoint(x: $0.minX, y: $0.minY - 4) } ?? NSPoint(x: mouse.x, y: mouse.y - 12)
        let aboveY = caret.map { $0.maxY + 4 } ?? mouse.y + 12

        let screen = NSScreen.screens.first { NSMouseInRect(below, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        var origin = NSPoint(x: below.x, y: below.y - size.height)
        if origin.y < visible.minY { origin.y = aboveY }   // ล่างไม่พอ → ขึ้นไปอยู่เหนือเคอร์เซอร์
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
        origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - 8)
        panel.setFrameOrigin(origin)
    }
}

/// หาตำแหน่งเคอร์เซอร์ข้อความของแอปที่ใช้อยู่ผ่าน Accessibility (บางแอป เช่น Chrome/VS Code ไม่บอก → nil)
enum CaretLocator {
    static func caretRect() -> NSRect? {
        guard Accessibility.isTrusted else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.1)   // แอปค้างก็ไม่ทำให้หน้าต่างเปิดช้า

        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.1)

        var range: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &range) == .success,
              let range else { return nil }
        var bounds: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                         range, &bounds) == .success,
              let bounds, CFGetTypeID(bounds) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(bounds as! AXValue, .cgRect, &rect), rect.width >= 0, rect.height > 0 else { return nil }

        // AX ใช้จุดเริ่มมุมซ้ายบนของจอหลัก → แปลงเป็นพิกัด Cocoa (มุมซ้ายล่าง)
        guard let primary = NSScreen.screens.first else { return nil }
        let flipped = NSRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        return NSScreen.screens.contains { $0.frame.intersects(flipped) } ? flipped : nil
    }
}

/// ข้อความสั้น ๆ ลอยขึ้นมาแล้วหายเอง ไม่แย่งโฟกัส
@MainActor
enum Toast {
    private static var window: NSPanel?
    private static var hideWork: DispatchWorkItem?

    static func show(_ text: String, near point: NSPoint, seconds: Double = 3) {
        let view = Text(text)
            .font(.callout)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .fixedSize()
        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize

        let panel = window ?? {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.level = .floating
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.isReleasedWhenClosed = false
            return p
        }()
        window = panel
        panel.contentView = hosting
        panel.setFrame(NSRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                              width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()

        hideWork?.cancel()
        let work = DispatchWorkItem { panel.orderOut(nil) }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
