import SwiftUI

/// ข้อมูลของเครื่องมือหนึ่งตัวในแอป
struct ToolEntry: Identifiable {
    let id: String
    let name: String
    let subtitle: String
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
/// 2. ถ้าเครื่องมือต้องทำงานเบื้องหลัง ให้เพิ่มตัวแปรไว้ด้านล่าง (แบบ headTracker)
/// 3. เพิ่ม ToolEntry หนึ่งก้อนในรายการ tools — panel คือหน้าหลัก ส่วนค่าละเอียดแยกเป็น settings หลายหมวด
/// 4. กด ⌘⇧B — build.sh จะคอมไพล์ทุกไฟล์ .swift ให้เอง
@MainActor
final class ToolBox: ObservableObject {
    // ตัวทำงานของแต่ละเครื่องมือ (อยู่ตลอดที่แอปเปิด แม้ปิดเมนูไปแล้ว)
    let headTracker = HeadTracker()

    // บริการกลางที่เครื่องมือไหนก็ใช้ได้
    let notifier = Notifier()   // ส่งแจ้งเตือนเข้ามือถือ: await notifier.send(text:imageData:)
    let trackpad = TrackpadSensor()   // ข้อมูลนิ้วบนแทร็กแพด: trackpad.acquire("ชื่อ") / release("ชื่อ")

    lazy var intruderDetector = IntruderDetector(notifier: notifier)

    let clipHistory = ClipHistory()

    lazy var trackpadScale = TrackpadScale(sensor: trackpad)

    let batteries = BatteryMonitor(sources: BatteryMonitor.defaultSources())   // เริ่มอ่านแบตตั้งแต่เปิดแอป
    lazy var batteryWidgets = DesktopWidgetManager(monitor: batteries)

    let layoutFixer = LayoutFixer()

    let energy = InfoMonitor()   // หน้า "การใช้พลังงาน" — สร้างตอนเปิดแอปเพื่อให้ค่าเฉลี่ยนับจากตอนเริ่ม

    init() {
        // แอปปิดไม่ปกติครั้งก่อนระหว่าง Sonar แก้เสียงลำโพงอยู่ → คืนค่าเดิมก่อนทำอย่างอื่น
        SpeakerGuard.recoverIfNeeded()
        _ = intruderDetector   // เริ่มทำงานตั้งแต่เปิดแอป (ถ้าเปิดใช้ไว้) ไม่ต้องรอเปิดเมนู
        _ = trackpadScale      // เช็กสิทธิ์ Accessibility ตั้งแต่เปิดแอป (ยังไม่อ่านแทร็กแพดจนกว่าจะเปิดหน้าเครื่องชั่ง)
        _ = batteryWidgets     // วาง widget บนเดสก์ท็อปคืนตั้งแต่เปิดแอป
    }

    var tools: [ToolEntry] {
        [
            ToolEntry(
                id: "headmouse",
                name: "HeadMouse",
                subtitle: "คุมเมาส์ด้วยการหันหัว (AirPods) · Beta",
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
                subtitle: "คนอื่นมานั่งหน้าเครื่อง → ล็อคจอ + ถ่ายรูป + แจ้งเตือน",
                icon: "person.badge.shield.checkmark",
                badge: { AnyView(IntruderBadge(d: self.intruderDetector, notifier: self.notifier)) },
                panel: { AnyView(IntruderDetectView(d: self.intruderDetector, notifier: self.notifier)) },
                settings: [
                    SettingsPage(id: "faces", title: "ใบหน้าเจ้าของ", icon: "person.crop.circle.badge.checkmark") {
                        AnyView(IntruderFacesSettings(d: self.intruderDetector))
                    },
                    SettingsPage(id: "test", title: "ทดสอบ", icon: "testtube.2") {
                        AnyView(IntruderTestSettings(d: self.intruderDetector, notifier: self.notifier))
                    },
                    SettingsPage(id: "detect", title: "การตรวจจับ", icon: "viewfinder") {
                        AnyView(IntruderDetectionSettings(d: self.intruderDetector))
                    },
                    SettingsPage(id: "lock", title: "เงื่อนไขการล็อค", icon: "lock") {
                        AnyView(IntruderLockSettings(d: self.intruderDetector))
                    },
                    SettingsPage(id: "notify", title: "การแจ้งเตือน", icon: "bell") {
                        AnyView(IntruderNotifySettings(d: self.intruderDetector, notifier: self.notifier))
                    },
                    SettingsPage(id: "sonar", title: "Sonar", icon: "dot.radiowaves.left.and.right") {
                        AnyView(SonarSettings(d: self.intruderDetector, s: self.intruderDetector.sonar,
                                              c: self.intruderDetector.sonarCalibrator))
                    },
                    SettingsPage(id: "sonardebug", title: "Sonar (ดีบัก)", icon: "waveform") {
                        AnyView(SonarDebugSettings(s: self.intruderDetector.sonar))
                    },
                ]
            ),
            ToolEntry(
                id: "cliphistory",
                name: "ClipHistory",
                subtitle: "ประวัติคลิปบอร์ด (\(clipHistory.hotKey.display)) เก็บในเครื่องเท่านั้น",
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
                subtitle: "ชั่งของชิ้นเล็กบนแทร็กแพด Force Touch",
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
                subtitle: "แบตของ Mac, iPhone, iPad และ AirPods",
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
                subtitle: "แปลงข้อความที่พิมพ์ผิดภาษา (\(layoutFixer.hotKeys[.auto]?.display ?? "ไม่มีปุ่มลัด"))",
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
