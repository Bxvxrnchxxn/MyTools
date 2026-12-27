import SwiftUI

/// ข้อมูลของเครื่องมือหนึ่งตัวในแอป
struct ToolEntry: Identifiable {
    let id: String
    let name: String
    /// คำอธิบายในหน้า "จัดการเครื่องมือ" (ข้อความคงที่ ไม่แตะตัวเครื่องมือ จึงแสดงได้แม้เครื่องมือปิดอยู่)
    let about: String
    /// เปิดเป็นค่าเริ่มต้นตอนติดตั้งครั้งแรก (ผู้ใช้เปิด/ปิดเองได้ในหน้า "จัดการเครื่องมือ")
    var defaultOn = true
    let subtitle: @MainActor () -> String  // คำอธิบายใต้ชื่อในรายการ (เรียกเฉพาะตอนเครื่องมือเปิดอยู่)
    let icon: String                       // ชื่อ SF Symbol
    let badge: @MainActor () -> AnyView    // จุดสถานะในรายการ
    let panel: @MainActor () -> AnyView    // หน้าหลักของเครื่องมือ (ปุ่มเปิด/ปิด, สถานะ)
    var settings: [SettingsPage] = []      // หมวดการตั้งค่า — มีอย่างน้อย 1 หมวดจะขึ้นปุ่มฟันเฟือง
}

/// หมวดหนึ่งในหน้าตั้งค่าของเครื่องมือ (กดฟันเฟือง → เลือกหมวด → เข้าหน้านี้)
struct SettingsPage: Identifiable {
    let id: String
    let title: String
    let icon: String                       // ชื่อ SF Symbol
    let content: @MainActor () -> AnyView
}

/// ให้หน้าของเครื่องมือสั่งเปิดหมวดตั้งค่าได้เอง เช่น ปุ่มในขั้นตอนเริ่มต้นใช้งาน
/// ใช้: @Environment(\.openSettingsPage) var openSettingsPage; openSettingsPage("faces")
private struct OpenSettingsPageKey: EnvironmentKey {
    static let defaultValue: @MainActor (String) -> Void = { _ in }
}

extension EnvironmentValues {
    var openSettingsPage: @MainActor (String) -> Void {
        get { self[OpenSettingsPageKey.self] }
        set { self[OpenSettingsPageKey.self] = newValue }
    }
}

/// ที่รวมเครื่องมือทั้งหมด
///
/// ── วิธีเพิ่มเครื่องมือใหม่ ──
/// 1. สร้างโฟลเดอร์ของเครื่องมือในโฟลเดอร์นี้ แล้วใส่ไฟล์ .swift ไว้ข้างใน (ดู HeadMouse/ เป็นตัวอย่าง)
/// 2. ถ้าเครื่องมือต้องทำงานเบื้องหลัง ให้เพิ่มตัวแปรไว้ด้านล่าง (แบบ headTracker) — สร้างเมื่อใช้ครั้งแรกเท่านั้น
/// 3. เพิ่ม ToolEntry หนึ่งก้อนในรายการ allTools — panel คือหน้าหลัก ส่วนค่าละเอียดแยกเป็น settings หลายหมวด
///    ตั้ง defaultOn ว่าเปิดเป็นค่าเริ่มต้นไหม และเพิ่มการเริ่ม/หยุดใน activate / deactivate ถ้ามีงานเบื้องหลัง
/// 4. กด ⌘⇧B — build.sh จะคอมไพล์ทุกไฟล์ .swift ให้เอง
@MainActor
final class ToolBox: ObservableObject {
    // บริการกลางที่เครื่องมือไหนก็ใช้ได้
    let notifier = Notifier()   // ส่งแจ้งเตือนเข้ามือถือ: await notifier.send(text:imageData:)
    let trackpad = TrackpadSensor()   // ข้อมูลนิ้วบนแทร็กแพด: trackpad.acquire("ชื่อ") / release("ชื่อ")

    let energy = InfoMonitor()   // หน้า "การใช้พลังงาน" — สร้างตอนเปิดแอปเพื่อให้ค่าเฉลี่ยนับจากตอนเริ่ม
    let launchAtLogin = LaunchAtLogin()   // เปิดแอปเองตอนเข้าเครื่อง (ค่าเริ่มต้นเปิด)

    // ตัวทำงานของแต่ละเครื่องมือ: สร้างเมื่อเครื่องมือเปิดอยู่และถูกใช้ครั้งแรกเท่านั้น
    // เครื่องมือที่ปิดอยู่จึงไม่ถูกสร้างเลย (ไม่ทำงานเบื้องหลัง ไม่ขอสิทธิ์ ไม่กินแบต)
    private var _headTracker: HeadTracker?
    private var _intruderDetector: IntruderDetector?
    private var _clipHistory: ClipHistory?
    private var _trackpadScale: TrackpadScale?
    private var _batteries: BatteryMonitor?
    private var _batteryWidgets: DesktopWidgetManager?
    private var _layoutFixer: LayoutFixer?

    var headTracker: HeadTracker { make(&_headTracker) { HeadTracker() } }
    var intruderDetector: IntruderDetector { make(&_intruderDetector) { IntruderDetector(notifier: notifier) } }
    var clipHistory: ClipHistory { make(&_clipHistory) { ClipHistory() } }
    var trackpadScale: TrackpadScale { make(&_trackpadScale) { TrackpadScale(sensor: trackpad) } }
    var batteries: BatteryMonitor { make(&_batteries) { BatteryMonitor(sources: BatteryMonitor.defaultSources()) } }
    var batteryWidgets: DesktopWidgetManager { make(&_batteryWidgets) { DesktopWidgetManager(monitor: batteries) } }
    var layoutFixer: LayoutFixer { make(&_layoutFixer) { LayoutFixer() } }

    private func make<T>(_ slot: inout T?, _ create: () -> T) -> T {
        if let existing = slot { return existing }
        let created = create()
        slot = created
        return created
    }

    // MARK: - เปิด/ปิดเครื่องมือ

    /// id ของเครื่องมือที่เปิดอยู่ (เก็บใน UserDefaults: tools.enabled.<id>)
    @Published private(set) var enabledIDs: Set<String> = []

    init() {
        // แอปปิดไม่ปกติครั้งก่อนระหว่าง Sonar แก้เสียงลำโพงอยู่ → คืนค่าเดิมก่อนทำอย่างอื่น
        SpeakerGuard.recoverIfNeeded()
        let d = UserDefaults.standard
        enabledIDs = Set(allTools.filter { d.object(forKey: Self.key($0.id)) as? Bool ?? $0.defaultOn }.map(\.id))
        for id in enabledIDs { activate(id) }
    }

    /// เครื่องมือที่เปิดอยู่ (แสดงในรายการ)
    var tools: [ToolEntry] { allTools.filter { enabledIDs.contains($0.id) } }

    func isOn(_ id: String) -> Bool { enabledIDs.contains(id) }

    func setTool(_ id: String, on: Bool) {
        guard on != isOn(id) else { return }
        UserDefaults.standard.set(on, forKey: Self.key(id))
        if on {
            enabledIDs.insert(id)
            activate(id)
        } else {
            enabledIDs.remove(id)
            deactivate(id)
        }
    }

    private static func key(_ id: String) -> String { "tools.enabled." + id }

    /// เครื่องมือถูกเปิด (ตอนเปิดแอปหรือในหน้าจัดการ): เริ่มงานเบื้องหลังที่ต้องทำตั้งแต่ยังไม่เปิดเมนู
    private func activate(_ id: String) {
        switch id {
        case "intruderdetect":
            _ = intruderDetector   // เริ่มเฝ้าเครื่องทันที (ถ้าสวิตช์ในหน้าของมันเปิดไว้)
            restoreSwitch(id) { self.intruderDetector.enabled = true }
        case "cliphistory":
            _ = clipHistory
            restoreSwitch(id) { self.clipHistory.enabled = true }
        case "trackpadscale":
            _ = trackpadScale      // เช็กสิทธิ์ Accessibility (ยังไม่อ่านแทร็กแพดจนกว่าจะเปิดหน้าเครื่องชั่ง)
        case "batteries":
            if let monitor = _batteries {
                monitor.start()
                batteryWidgets.showAll()
            } else {
                _ = batteryWidgets // เริ่มอ่านแบต + วาง widget บนเดสก์ท็อปคืน
            }
        case "layoutfixer":
            _ = layoutFixer
            restoreSwitch(id) { self.layoutFixer.enabled = true }
        default:
            break                  // HeadMouse: ไม่ทำอะไรจนกว่าผู้ใช้จะเปิดสวิตช์ในหน้าของมัน
        }
    }

    /// เครื่องมือถูกปิดในหน้าจัดการ: หยุดทันที
    private func deactivate(_ id: String) {
        switch id {
        case "headmouse":
            if _headTracker?.isRunning == true { _headTracker?.stop() }
        case "intruderdetect":
            if _intruderDetector?.enabled == true { rememberSwitch(id); _intruderDetector?.enabled = false }
        case "cliphistory":
            if _clipHistory?.enabled == true { rememberSwitch(id); _clipHistory?.enabled = false }
        case "batteries":
            _batteries?.stop()
            _batteryWidgets?.hideAll()
        case "layoutfixer":
            if _layoutFixer?.enabled == true { rememberSwitch(id); _layoutFixer?.enabled = false }
        default:
            break                  // TrackpadScale: ทำงานเฉพาะตอนเปิดหน้าเครื่องชั่ง
        }
    }

    /// ปิดเครื่องมือที่สวิตช์ในหน้าของมันเปิดอยู่ → จำไว้ เปิดเครื่องมือคืนแล้วจะเปิดสวิตช์ให้เหมือนเดิม
    private func rememberSwitch(_ id: String) {
        UserDefaults.standard.set(true, forKey: "tools.restoreSwitch." + id)
    }

    private func restoreSwitch(_ id: String, _ turnOn: () -> Void) {
        let key = "tools.restoreSwitch." + id
        guard UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.removeObject(forKey: key)
        turnOn()
    }

    /// เครื่องมือทั้งหมด ทั้งที่เปิดและปิดอยู่ (หน้า "จัดการเครื่องมือ")
    /// สร้าง closure อย่างเดียว ไม่ได้สร้างตัวเครื่องมือ
    var allTools: [ToolEntry] {
        [
            ToolEntry(
                id: "headmouse",
                name: "HeadMouse",
                about: "คุมเมาส์ด้วยการหันหัวผ่าน AirPods (Beta)",
                defaultOn: false,
                subtitle: { "คุมเมาส์ด้วยการหันหัว (AirPods) · Beta" },
                icon: "airpodspro",
                badge: { AnyView(RunningBadge(source: self.headTracker) { $0.isRunning }) },
                panel: { AnyView(HeadMouseView().environmentObject(self.headTracker)) },
                settings: [
                    SettingsPage(id: "control", title: "การควบคุม", icon: "cursorarrow.motionlines") {
                        AnyView(HeadMouseControlSettings().environmentObject(self.headTracker))
                    },
                    SettingsPage(id: "click", title: "คลิกและเลื่อนหน้าจอ", icon: "cursorarrow.click") {
                        AnyView(HeadMouseClickSettings().environmentObject(self.headTracker))
                    },
                    SettingsPage(id: "eye", title: "Eye tracking", icon: "eye") {
                        AnyView(HeadMouseEyeSettings().environmentObject(self.headTracker))
                    },
                ]
            ),
            // Notifier ไม่มีหน้าของตัวเองในรายการ — เครื่องมือที่ใช้แจ้งเตือนฝัง NotifierView ไว้ในหน้าของตัวเอง
            ToolEntry(
                id: "intruderdetect",
                name: "IntruderDetect",
                about: "ล็อคจอ ถ่ายรูป และแจ้งเตือนเมื่อมีคนอื่นมาใช้เครื่อง",
                subtitle: { "ล็อคจอเมื่อมีคนอื่นมาใช้เครื่อง" },
                icon: "person.badge.shield.checkmark",
                badge: { AnyView(IntruderBadge(d: self.intruderDetector, notifier: self.notifier)) },
                panel: { AnyView(IntruderDetectView(d: self.intruderDetector, notifier: self.notifier)) },
                settings: [
                    SettingsPage(id: "faces", title: "ใบหน้าเจ้าของ", icon: "person.crop.circle.badge.checkmark") {
                        AnyView(IntruderKeychainGate(d: self.intruderDetector) { IntruderFacesSettings(d: self.intruderDetector) })
                    },
                    SettingsPage(id: "test", title: "ทดสอบ", icon: "testtube.2") {
                        AnyView(IntruderKeychainGate(d: self.intruderDetector) { IntruderTestSettings(d: self.intruderDetector, notifier: self.notifier) })
                    },
                    SettingsPage(id: "detect", title: "การตรวจจับ", icon: "viewfinder") {
                        AnyView(IntruderKeychainGate(d: self.intruderDetector) { IntruderDetectionSettings(d: self.intruderDetector) })
                    },
                    SettingsPage(id: "lock", title: "เงื่อนไขการล็อค", icon: "lock") {
                        AnyView(IntruderKeychainGate(d: self.intruderDetector) { IntruderLockSettings(d: self.intruderDetector) })
                    },
                    SettingsPage(id: "notify", title: "การแจ้งเตือน", icon: "bell") {
                        AnyView(IntruderKeychainGate(d: self.intruderDetector) { IntruderNotifySettings(d: self.intruderDetector, notifier: self.notifier) })
                    },
                    SettingsPage(id: "sonar", title: "Sonar (Beta)", icon: "dot.radiowaves.left.and.right") {
                        AnyView(IntruderKeychainGate(d: self.intruderDetector) {
                            SonarSettings(d: self.intruderDetector, s: self.intruderDetector.sonar,
                                          c: self.intruderDetector.sonarCalibrator)
                        })
                    },
                    SettingsPage(id: "sonardebug", title: "Sonar (ดีบัก)", icon: "waveform") {
                        AnyView(IntruderKeychainGate(d: self.intruderDetector) { SonarDebugSettings(s: self.intruderDetector.sonar) })
                    },
                ]
            ),
            ToolEntry(
                id: "cliphistory",
                name: "ClipHistory",
                about: "ประวัติคลิปบอร์ด ดูและวางสิ่งที่เคยก็อปย้อนหลัง",
                subtitle: { "ดูสิ่งที่เคยก็อปย้อนหลัง · \(self.clipHistory.hotKey.display)" },
                icon: "doc.on.clipboard",
                badge: { AnyView(ClipBadge(h: self.clipHistory)) },
                panel: { AnyView(ClipHistoryView(h: self.clipHistory)) },
                settings: [
                    SettingsPage(id: "storage", title: "การเก็บประวัติ", icon: "clock.arrow.circlepath") {
                        AnyView(ClipStorageSettings(h: self.clipHistory))
                    },
                    SettingsPage(id: "hotkey", title: "ปุ่มลัดและการวาง", icon: "keyboard") {
                        AnyView(ClipHotKeySettings(h: self.clipHistory))
                    },
                ]
            ),
            ToolEntry(
                id: "trackpadscale",
                name: "TrackpadScale",
                about: "ใช้แทร็กแพด Force Touch ชั่งของชิ้นเล็กแบบคร่าว ๆ",
                defaultOn: false,
                subtitle: { "ชั่งของชิ้นเล็กบนแทร็กแพด Force Touch" },
                icon: "scalemass",
                badge: { AnyView(TrackpadScaleBadge(scale: self.trackpadScale, sensor: self.trackpad)) },
                panel: { AnyView(TrackpadScaleView(scale: self.trackpadScale, sensor: self.trackpad)) },
                settings: [
                    SettingsPage(id: "scale", title: "การชั่ง", icon: "scalemass") {
                        AnyView(TrackpadScaleSettings(scale: self.trackpadScale))
                    },
                    SettingsPage(id: "calibration", title: "Calibration", icon: "dial.medium") {
                        AnyView(TrackpadCalibrationSettings(scale: self.trackpadScale))
                    },
                    SettingsPage(id: "raw", title: "ค่าดิบ (ตรวจสอบเซนเซอร์)", icon: "waveform.path.ecg") {
                        AnyView(TrackpadRawView(sensor: self.trackpad))
                    },
                ]
            ),
            ToolEntry(
                id: "batteries",
                name: "Batteries",
                about: "ดูแบต Mac, iPhone, iPad และ AirPods ในที่เดียว พร้อม widget",
                subtitle: { "แสดงแบตเตอร์รี่" },
                icon: "battery.75percent",
                badge: { AnyView(BatteriesBadge(m: self.batteries)) },
                panel: { AnyView(BatteriesView(m: self.batteries, widgets: self.batteryWidgets)) },
                settings: [
                    SettingsPage(id: "widgets", title: "Widget บนเดสก์ท็อป", icon: "square.grid.2x2") {
                        AnyView(BatteryWidgetSettings(manager: self.batteryWidgets, monitor: self.batteries))
                    },
                    SettingsPage(id: "sources", title: "แหล่งข้อมูล", icon: "antenna.radiowaves.left.and.right") {
                        AnyView(BatterySourcesSettings(m: self.batteries))
                    },
                    SettingsPage(id: "display", title: "การแสดงผล", icon: "eye") {
                        AnyView(BatteryDisplaySettings(m: self.batteries))
                    },
                ]
            ),
            ToolEntry(
                id: "layoutfixer",
                name: "LayoutFixer",
                about: "แก้ข้อความที่พิมพ์ผิดภาษา ไทย ↔ อังกฤษ ด้วยปุ่มลัด",
                subtitle: { "แก้ข้อความที่พิมพ์ผิดภาษา · \(self.layoutFixer.hotKeys[.auto]?.display ?? "ไม่มีปุ่มลัด")" },
                icon: "character.bubble",
                badge: { AnyView(LayoutFixerBadge(f: self.layoutFixer)) },
                panel: { AnyView(LayoutFixerView(f: self.layoutFixer)) },
                settings: [
                    SettingsPage(id: "hotkey", title: "ปุ่มลัด", icon: "keyboard") {
                        AnyView(LayoutFixerHotKeySettings(f: self.layoutFixer))
                    },
                    SettingsPage(id: "conversion", title: "การแปลง", icon: "arrow.left.arrow.right") {
                        AnyView(LayoutFixerConversionSettings(f: self.layoutFixer))
                    },
                    SettingsPage(id: "after", title: "หลังแปลง", icon: "checkmark.bubble") {
                        AnyView(LayoutFixerAfterSettings(f: self.layoutFixer))
                    },
                ]
            ),
            // เพิ่มเครื่องมือใหม่ตรงนี้ ↓
        ]
    }
}
