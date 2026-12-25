import AppKit
import SwiftUI

/// การตั้งค่าของ widget หนึ่งอัน (เก็บใน UserDefaults ทั้งหมด จึงอยู่ครบแม้ปิดเปิดแอปหรือรีสตาร์ทเครื่อง)
struct DesktopWidgetConfig: Codable, Identifiable, Equatable {
    enum Style: String, Codable, CaseIterable, Identifiable {
        case list, rings, grid, compact
        var id: String { rawValue }
        var title: String {
            switch self {
            case .list: "รายการ"
            case .rings: "วงแหวน"
            case .grid: "การ์ด"
            case .compact: "แถวเล็ก"
            }
        }
    }

    enum Size: String, Codable, CaseIterable, Identifiable {
        case small, medium, large
        var id: String { rawValue }
        var title: String {
            switch self {
            case .small: "เล็ก"
            case .medium: "กลาง"
            case .large: "ใหญ่"
            }
        }
    }

    enum Theme: String, Codable, CaseIterable, Identifiable {
        case system, light, dark
        var id: String { rawValue }
        var title: String {
            switch self {
            case .system: "ตามระบบ"
            case .light: "สว่าง"
            case .dark: "มืด"
            }
        }
        var appearance: NSAppearance? {
            switch self {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    }

    var id = UUID()
    var style: Style
    var size: Size = .small
    var theme: Theme = .system
    /// deviceKey ของเครื่องที่แสดง (nil = ทุกเครื่อง)
    var devices: [String]?
    /// มุมซ้ายล่างของ widget (พิกัดจอรวม)
    var x: Double?
    var y: Double?

    var pixelSize: CGSize {
        switch (style, size) {
        case (.compact, .small): CGSize(width: 280, height: 44)
        case (.compact, .medium): CGSize(width: 400, height: 52)
        case (.compact, .large): CGSize(width: 500, height: 60)
        case (_, .small): CGSize(width: 170, height: 170)
        case (_, .medium): CGSize(width: 340, height: 170)
        case (_, .large): CGSize(width: 340, height: 350)
        }
    }
}

/// ดูแล widget ทั้งหมด: เปิดคืนตอนเปิดแอป, เพิ่ม/แก้/ลบ, จำตำแหน่ง, ย้ายกลับจอหลักเมื่อจอถูกถอด
@MainActor
final class DesktopWidgetManager: ObservableObject {
    @Published private(set) var configs: [DesktopWidgetConfig] = []
    /// ล็อกตำแหน่ง: ลาก widget ไม่ได้ (กันมือโดนแล้วเลื่อน) ใช้กับทุก widget
    @Published var locked: Bool {
        didSet {
            UserDefaults.standard.set(locked, forKey: "batteries.widgetsLocked")
            for panel in panels.values { panel.isMovable = !locked }
        }
    }

    let monitor: BatteryMonitor
    private var panels: [UUID: DesktopWidgetPanel] = [:]
    private var screenObserver: NSObjectProtocol?
    private static let defaultsKey = "batteries.widgets"

    init(monitor: BatteryMonitor) {
        self.monitor = monitor
        locked = UserDefaults.standard.bool(forKey: "batteries.widgetsLocked")
        configs = Self.load()
        for config in configs { open(config) }
        ensureOnScreen()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.ensureOnScreen() }
        }
    }

    func config(_ id: UUID) -> DesktopWidgetConfig? { configs.first { $0.id == id } }

    /// ปิดเครื่องมือ Batteries: เก็บ widget ออกจากเดสก์ท็อป แต่จำตำแหน่งและการตั้งค่าไว้
    func hideAll() {
        panels.values.forEach { $0.close() }
        panels = [:]
    }

    /// เปิดเครื่องมือกลับมา: วาง widget เดิมคืน
    func showAll() {
        for config in configs where panels[config.id] == nil { open(config) }
        ensureOnScreen()
    }

    func add(_ style: DesktopWidgetConfig.Style) {
        var config = DesktopWidgetConfig(style: style)
        let origin = Self.defaultOrigin(for: config.pixelSize, index: configs.count)
        config.x = origin.x
        config.y = origin.y
        configs.append(config)
        open(config)
        save()
    }

    func update(_ config: DesktopWidgetConfig) {
        guard let i = configs.firstIndex(where: { $0.id == config.id }) else { return }
        configs[i] = config
        panels[config.id]?.apply(config)
        save()
    }

    func remove(_ id: UUID) {
        // ปิดหลังเมนูคลิกขวาปิดแล้ว (กันปิดหน้าต่างระหว่างที่เมนูของมันยังเปิดอยู่)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.panels[id]?.close()
                self.panels[id] = nil
                self.configs.removeAll { $0.id == id }
                self.save()
            }
        }
    }

    /// widget ถูกลากย้าย
    func moved(_ id: UUID, to origin: CGPoint) {
        guard let i = configs.firstIndex(where: { $0.id == id }) else { return }
        configs[i].x = origin.x
        configs[i].y = origin.y
        save()
    }

    // MARK: - ภายใน

    private func open(_ config: DesktopWidgetConfig) {
        let panel = DesktopWidgetPanel(config: config, manager: self)
        panel.isMovable = !locked
        panels[config.id] = panel
        panel.orderFront(nil)
    }

    /// widget ที่ไม่อยู่บนจอไหนเลย (เช่น ถอดจอนอกออก) → ย้ายกลับจอหลัก
    private func ensureOnScreen() {
        for (index, config) in configs.enumerated() {
            guard let panel = panels[config.id] else { continue }
            let visible = NSScreen.screens.contains { $0.visibleFrame.intersects(panel.frame.insetBy(dx: 20, dy: 20)) }
            if !visible {
                let origin = Self.defaultOrigin(for: panel.frame.size, index: index)
                panel.setFrameOrigin(origin)
                moved(config.id, to: origin)
            }
        }
    }

    /// มุมขวาบนของจอหลัก เลื่อนลงทีละนิดตามจำนวน widget
    private static func defaultOrigin(for size: CGSize, index: Int) -> CGPoint {
        let frame = (NSScreen.screens.first ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let offset = CGFloat(index % 8) * 28
        return CGPoint(x: frame.maxX - size.width - 24 - offset,
                       y: max(frame.minY, frame.maxY - size.height - 24 - offset))
    }

    private func save() {
        if let data = try? JSONEncoder().encode(configs) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }

    private static func load() -> [DesktopWidgetConfig] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return [] }
        return (try? JSONDecoder().decode([DesktopWidgetConfig].self, from: data)) ?? []
    }
}

/// หน้าต่างของ widget: ระดับเดสก์ท็อป (หลังหน้าต่างอื่น), ทุก Space, ไม่ขึ้นใน Dock/⌘Tab, ลากย้ายได้
final class DesktopWidgetPanel: NSPanel, NSWindowDelegate {
    private let widgetID: UUID
    private weak var manager: DesktopWidgetManager?
    private let effect = NSVisualEffectView()
    private static let cornerRadius: CGFloat = 22

    init(config: DesktopWidgetConfig, manager: DesktopWidgetManager) {
        widgetID = config.id
        self.manager = manager
        let origin = CGPoint(x: config.x ?? 100, y: config.y ?? 100)
        super.init(contentRect: CGRect(origin: origin, size: config.pixelSize),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        delegate = self

        // พื้นหลังโปร่งแสงแบบ widget ของ macOS + ขอบมน
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = Self.roundedMask(radius: Self.cornerRadius)
        effect.frame = CGRect(origin: .zero, size: config.pixelSize)
        let host = DraggableHostingView(rootView: DesktopWidgetHost(id: config.id, manager: manager, monitor: manager.monitor))
        host.frame = effect.bounds
        host.autoresizingMask = [.width, .height]
        effect.addSubview(host)
        contentView = effect
        appearance = config.theme.appearance
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// ใช้การตั้งค่าใหม่: ธีม + ขนาด (ยึดมุมซ้ายบนไว้)
    func apply(_ config: DesktopWidgetConfig) {
        appearance = config.theme.appearance
        let size = config.pixelSize
        if size != frame.size {
            let newFrame = CGRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height)
            setFrame(newFrame, display: true)
            invalidateShadow()
        }
    }

    func windowDidMove(_ notification: Notification) {
        manager?.moved(widgetID, to: frame.origin)
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: CGSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// ให้ลากหน้าต่างจากตรงไหนของ widget ก็ได้ และคลิกได้ทันทีโดยไม่ต้องกดให้แอปขึ้นมาก่อน
private final class DraggableHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { window?.isMovable ?? true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// เนื้อหาของ widget บนเดสก์ท็อป + เมนูคลิกขวา
struct DesktopWidgetHost: View {
    let id: UUID
    @ObservedObject var manager: DesktopWidgetManager
    @ObservedObject var monitor: BatteryMonitor

    var body: some View {
        if let config = manager.config(id) {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                BatteryWidgetContent(config: config, items: WidgetItem.items(
                    monitor: monitor, devices: config.devices, now: context.date, alwaysShowCase: config.style == .list))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .contextMenu { WidgetEditMenu(config: config, manager: manager, monitor: monitor) }
        }
    }
}

/// เมนูคลิกขวา: แก้ไข / เปลี่ยนแบบ / ลบ
struct WidgetEditMenu: View {
    let config: DesktopWidgetConfig
    let manager: DesktopWidgetManager
    let monitor: BatteryMonitor

    var body: some View {
        Menu("แก้ไข") {
            Picker("ขนาด", selection: binding(\.size)) {
                ForEach(DesktopWidgetConfig.Size.allCases) { Text($0.title).tag($0) }
            }
            Picker("ธีม", selection: binding(\.theme)) {
                ForEach(DesktopWidgetConfig.Theme.allCases) { Text($0.title).tag($0) }
            }
            Menu("เครื่องที่แสดง") {
                Toggle("ทุกเครื่อง", isOn: Binding(
                    get: { config.devices == nil },
                    set: { all in var c = config; c.devices = all ? nil : monitor.devices.map(\.deviceKey); manager.update(c) }))
                Divider()
                ForEach(monitor.devices) { device in
                    Toggle(device.name, isOn: deviceBinding(device.deviceKey))
                }
            }
        }
        Picker("เปลี่ยนแบบ", selection: binding(\.style)) {
            ForEach(DesktopWidgetConfig.Style.allCases) { Text($0.title).tag($0) }
        }
        Toggle("ล็อกตำแหน่ง (ลากไม่ได้)", isOn: Binding(get: { manager.locked }, set: { manager.locked = $0 }))
        Divider()
        Button("ลบ widget", role: .destructive) { manager.remove(config.id) }
    }

    private func binding<T>(_ path: WritableKeyPath<DesktopWidgetConfig, T>) -> Binding<T> {
        Binding(get: { config[keyPath: path] },
                set: { var c = config; c[keyPath: path] = $0; manager.update(c) })
    }

    private func deviceBinding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { config.devices?.contains(key) ?? true },
            set: { on in
                var c = config
                var list = c.devices ?? monitor.devices.map(\.deviceKey)
                if on { if !list.contains(key) { list.append(key) } } else { list.removeAll { $0 == key } }
                c.devices = Set(list) == Set(monitor.devices.map(\.deviceKey)) ? nil : list
                manager.update(c)
            })
    }
}
