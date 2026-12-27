import SwiftUI
import AVFoundation

/// หน้าหลักของ IntruderDetect — สถานะ, เริ่มต้นใช้งาน, เปิด/ปิด, โหมดกล้อง (ค่าละเอียดอยู่ในหมวดตั้งค่า ⚙️)
struct IntruderDetectView: View {
    @ObservedObject var d: IntruderDetector
    @ObservedObject var notifier: Notifier
    @Environment(\.openSettingsPage) private var openSettingsPage

    var body: some View {
        IntruderKeychainGate(d: d) { content }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            ToolPowerCard(icon: "person.badge.shield.checkmark",
                          title: powerTitle,
                          status: d.statusText,
                          statusColor: statusColor,
                          isOn: $d.enabled,
                          disabled: !d.hasEnoughFaces && !d.enabled)
            if !d.hasEnoughFaces && !d.enabled {
                Label("ลงทะเบียนหน้าให้ครบก่อนจึงจะเปิดได้", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            DiscordLockedRow(d: d, discord: notifier.discord)
            if d.health == .running && notifier.health == .error {
                Label("ล็อคได้ แต่ส่งแจ้งเตือนมีปัญหา: \(notifier.healthText)", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }

            if !setupDone { onboarding }

            // วิธีตรวจจับ
            VStack(alignment: .leading, spacing: 6) {
                Text("วิธีตรวจจับ").font(.subheadline.weight(.semibold))
                DetectionModePicker(d: d)
            }

            // ประหยัด/เฝ้าตลอด ใช้กับโหมดกล้องอย่างเดียว (รวมตอนที่ Sonar ใช้ไม่ได้ชั่วคราว)
            if d.activeDetectionMode == .camera {
                VStack(alignment: .leading, spacing: 6) {
                    Text("การใช้กล้อง").font(.subheadline.weight(.semibold))
                    Picker("", selection: $d.mode) {
                        ForEach(IntruderDetector.Mode.allCases, id: \.self) { mode in
                            Label(mode.rawValue, systemImage: mode == .economy ? "leaf" : "eye").tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(d.mode == .economy
                         ? "เปิดกล้องเฉพาะตอนมีคนกลับมาแตะเครื่อง และสุ่มเช็กเป็นระยะ ไฟกล้องติดแค่ไม่กี่วินาที"
                         : "เปิดกล้องตลอด จับคนแอบดูจอได้ แต่ไฟกล้องติดค้างและใช้แบตมากกว่า")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if d.lastEvent != nil || d.lastError != nil {
                VStack(alignment: .leading, spacing: 4) {
                    if let event = d.lastEvent {
                        Label(event, systemImage: "clock").font(.caption).foregroundStyle(.secondary)
                    }
                    if let error = d.lastError {
                        HStack {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption).foregroundStyle(.red)
                            Button("ล้าง") { d.clearError() }.buttonStyle(.link).font(.caption)
                        }
                    }
                }
            }

            Button {
                d.openPhotosFolder()
            } label: {
                Label("เปิดโฟลเดอร์รูปผู้บุกรุก", systemImage: "photo.on.rectangle")
            }
            .buttonStyle(.link)
        }
        .onAppear { d.refreshPermissions() }
    }

    private var powerTitle: String {
        switch d.health {
        case .off: "ปิดอยู่"
        case .running: "กำลังเฝ้าเครื่อง"
        case .dryRun: "โหมดทดสอบ (ไม่ล็อคจริง)"
        case .problem: "มีปัญหา"
        }
    }

    private var statusColor: Color {
        switch d.health {
        case .off: .secondary.opacity(0.4)
        case .running: notifier.health == .error ? .orange : .green
        case .dryRun: .blue
        case .problem: .red
        }
    }

    // MARK: - เริ่มต้นใช้งาน

    private var setupDone: Bool {
        d.cameraAuth == .authorized && d.hasAccessibility && notifier.health != .notConfigured
            && d.hasEnoughFaces && d.testedOK
    }

    private var stepsDone: Int {
        [d.cameraAuth == .authorized, d.hasAccessibility, notifier.health != .notConfigured,
         d.hasEnoughFaces, d.testedOK].filter { $0 }.count
    }

    private var onboarding: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("เริ่มต้นใช้งาน").font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(stepsDone)/5").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            ProgressView(value: Double(stepsDone), total: 5)
            step(1, "สิทธิ์กล้อง", done: d.cameraAuth == .authorized) {
                if !d.hasCamera {
                    Text("ไม่พบกล้อง — ต่อกล้องก่อน").font(.caption).foregroundStyle(.orange)
                } else if d.cameraAuth == .notDetermined {
                    Button("ขอสิทธิ์") { d.requestCamera() }
                } else {
                    Button("เปิด System Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
                    }
                }
            }
            step(2, "สิทธิ์ Accessibility (กด ⌃⌘Q)", done: d.hasAccessibility) {
                HStack {
                    Button("ขอสิทธิ์") { ScreenLock.requestAccessibility() }
                    Button("เปิด Settings") { ScreenLock.openAccessibilitySettings() }
                }
            }
            step(3, "ช่องทางแจ้งเตือน", done: notifier.health != .notConfigured) {
                Button("ตั้งค่าการแจ้งเตือน") { openSettingsPage("notify") }
            }
            step(4, "ลงทะเบียนหน้า (อย่างน้อย \(IntruderDetector.minimumPoses) ท่า)", done: d.hasEnoughFaces) {
                Button("ลงทะเบียนหน้า") { openSettingsPage("faces") }
            }
            step(5, "ทดสอบ: เปิดโหมดทดสอบให้ระบบจำหน้าเราได้", done: d.testedOK) {
                Button("ไปหน้าทดสอบ") { openSettingsPage("test") }
            }
        }
    }

    private func step<Content: View>(_ n: Int, _ title: String, done: Bool,
                                     @ViewBuilder action: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label("\(n). \(title)", systemImage: done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(done ? .green : .primary)
                .font(.caption)
            if !done { action().padding(.leading, 22).controlSize(.small) }
        }
    }
}

// MARK: - โหมดการตรวจจับ

/// Sonar ยังไม่เสถียร: ต้องใช้เสียงลำโพงค่อนข้างดังถึงจะจับได้ดี
struct SonarBetaNotice: View {
    var body: some View {
        BetaNotice(
            title: "Sonar ยังเป็นฟีเจอร์ทดลอง (Beta)",
            message: "ตอนนี้ต้องเปิดเสียงลำโพงในตัวค่อนข้างดังถึงจะจับการเคลื่อนไหวได้ดี ถ้าเสียงเบาอาจจับไม่ได้หรือจับช้า "
                + "และบางคน (โดยเฉพาะเด็ก) หรือสัตว์เลี้ยงอาจได้ยินเสียงแหลม ถ้าต้องการความแน่นอนให้ใช้โหมดกล้องอย่างเดียว")
    }
}

/// ตัวเลือกโหมด (บนสุดของหน้า) + โหมดที่ทำงานจริง (กรณีสลับไปกล้องชั่วคราว พร้อมเหตุผล)
struct DetectionModePicker: View {
    @ObservedObject var d: IntruderDetector
    @Environment(\.openSettingsPage) private var openSettingsPage

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("โหมดการตรวจจับ", selection: Binding(get: { d.detectionMode }, set: { d.selectDetectionMode($0) })) {
                ForEach(IntruderDetector.DetectionMode.allCases) { Text($0 == .sonar ? "\($0.title) β" : $0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if let message = d.detectionModeMessage {
                Label(message, systemImage: "info.circle.fill")
                    .font(.caption).foregroundStyle(.orange)
                if d.pendingSonarSelection {
                    Button("สอบเทียบเลย") { openSettingsPage("sonar") }.controlSize(.small)
                }
            }
            if d.detectionMode == .sonar, let reason = d.sonarUnavailableReason {
                Label("ทำงานแบบกล้องอย่างเดียวชั่วคราว: \(reason)", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
            Text(d.detectionMode == .camera
                 ? "ใช้กล้องตรวจหน้าอย่างเดียว เสถียรที่สุด"
                 : "ใช้ลำโพงและไมค์จับการเคลื่อนไหวด้วยเสียงความถี่สูง แล้วเปิดกล้องเฉพาะตอนมีคนเข้าใกล้")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if d.detectionMode == .sonar {
                SonarBetaNotice()
            }
        }
    }
}

// MARK: - Keychain

/// กดปฏิเสธตอน macOS ขอรหัสผ่านเพื่ออ่านข้อมูลหน้า → ทั้งหน้าเหลือแค่การ์ดขออนุญาต ใช้ส่วนอื่นไม่ได้จนกว่าจะอนุญาต
/// ครอบหน้าหลักและทุกหมวดตั้งค่าของ IntruderDetect
struct IntruderKeychainGate<Content: View>: View {
    @ObservedObject var d: IntruderDetector
    @ViewBuilder let content: () -> Content

    var body: some View {
        // ห้ามสั่งถามรหัสผ่านเองตอนหน้าโผล่ (onAppear) — หน้าต่างของ macOS ทำให้เมนูปิดแล้วเปิดใหม่ จะถามวนไม่จบ
        // ถามเฉพาะตอนผู้ใช้กด "อนุญาต" หรือเปิดสวิตช์เอง
        if d.needsKeychain {
            card
        } else {
            content()
        }
    }

    private var card: some View {
            KeychainPermissionCard(
                title: "อนุญาตให้ IntruderDetect อ่านข้อมูลหน้า",
                message: "IntruderDetect ต้องใช้หน้าที่ลงทะเบียนไว้ เพื่อแยกว่าใครเป็นเจ้าของเครื่อง ข้อมูลหน้ายังอยู่ครบ ไม่ได้หายไปไหน",
                impacts: ["เฝ้าเครื่องและล็อคจอ", "โหมดทดสอบ", "ลงทะเบียนหรือแก้ไขหน้า"],
                onAllow: d.retryKeychain)
    }
}

/// เปิดเฝ้าเครื่องอยู่ แต่ Discord Webhook ยังไม่ได้อนุญาตให้อ่าน → แจ้งเตือนเข้า Discord จะไม่ถูกส่ง
/// แยกจากข้อมูลหน้า: กดปุ่มนี้ถึงจะเด้งหน้าต่างของ Discord
struct DiscordLockedRow: View {
    @ObservedObject var d: IntruderDetector
    @ObservedObject var discord: DiscordChannel

    var body: some View {
        if d.enabled && discord.isEnabled && discord.hasWebhook && !discord.unlocked {
            HStack(spacing: 8) {
                Image(systemName: "bell.slash.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text("แจ้งเตือน Discord ยังใช้ไม่ได้").font(.caption.weight(.semibold))
                    Text("ต้องอนุญาตให้อ่าน Webhook ใน Keychain ก่อน").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Button("อนุญาต") { discord.unlock() }.controlSize(.small)
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.1)))
        }
    }
}

// MARK: - หมวด: ใบหน้าเจ้าของ

struct IntruderFacesSettings: View {
    @ObservedObject var d: IntruderDetector
    @State private var pose = IntruderDetector.poses[0]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let counts = d.profile?.countsByLabel, !counts.isEmpty {
                ForEach(counts, id: \.label) { item in
                    HStack {
                        Image(systemName: "person.crop.circle.badge.checkmark").foregroundStyle(.green)
                        Text("\(item.label) (\(item.count))").font(.caption)
                        Spacer()
                        Button { d.deleteLabel(item.label) } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.borderless)
                            .disabled(d.enrolling != nil)
                    }
                }
            } else {
                Text("ยังไม่ได้ลงทะเบียน — เก็บเป็นตัวเลขเข้ารหัสในเครื่องนี้เท่านั้น ไม่เก็บรูป")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("ลงทะเบียนอย่างน้อย \(IntruderDetector.minimumPoses) ท่า").font(.caption2).foregroundStyle(.secondary)

            if let job = d.enrolling {
                IntruderPreview(d: d)
                Text(d.enrollMessage ?? "").font(.caption)
                Button("ยกเลิก") { d.cancelEnrollment() }
                    .help("เหลืออีก \(job.remaining) ภาพ")
            } else {
                HStack {
                    Picker("", selection: $pose) {
                        ForEach(IntruderDetector.poses, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    Button("บันทึกท่านี้") { d.startEnrollment(pose) }
                        .disabled(d.cameraAuth != .authorized || !d.hasCamera)
                }
                if let message = d.enrollMessage {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
                if d.profile != nil {
                    Button("ลบหน้าทั้งหมด", role: .destructive) { d.deleteAllFaces() }
                        .buttonStyle(.link).font(.caption)
                }
            }
        }
    }
}

// MARK: - หมวด: ทดสอบ

struct IntruderTestSettings: View {
    @ObservedObject var d: IntruderDetector
    @ObservedObject var notifier: Notifier
    @State private var testResult: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("โหมดทดสอบ (แสดงผลสด ไม่ล็อคจริง)", isOn: $d.dryRun)
                .disabled(d.cameraAuth != .authorized || !d.hasCamera)
            if d.dryRun {
                IntruderPreview(d: d)
                if d.readings.isEmpty {
                    Text("ไม่มีหน้า").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(d.readings) { r in
                    HStack {
                        Circle().fill(r.kind.color).frame(width: 8, height: 8)
                        Text(r.kind.title).font(.caption.weight(.medium))
                        Text(r.similarity.map { String(format: "ความเหมือน %.2f", $0) } ?? "—")
                            .font(.caption.monospacedDigit())
                        Text(r.facing ? "มองจอ" : "หันไปทางอื่น").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Text("เกณฑ์เจ้าของ ≥ \(String(format: "%.2f", d.threshold)) · จะล็อคแล้ว \(d.dryRunTriggers) ครั้ง")
                    .font(.caption2).foregroundStyle(.secondary)
                Text(String(format: "ความสว่าง %.2f · ความต่างแสง %.2f", d.brightness, d.contrast)
                     + (d.cameraBlocked ? " · กล้องถูกบัง/มืดเกิน" : ""))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(d.cameraBlocked ? .orange : .secondary)
                Text(String(format: "ไม่เห็นหน้ามา %.0f วิ · แตะเครื่องล่าสุด %.0f วิที่แล้ว", d.noFaceFor, d.idleSeconds))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            HStack {
                Button("ส่งแจ้งเตือนทดสอบ") {
                    testResult = "กำลังส่ง…"
                    Task { testResult = await d.sendTestAlert() ? "ส่งแล้ว" : (notifier.lastError ?? "ส่งไม่สำเร็จ — เข้าคิวรอส่งใหม่") }
                }
                .disabled(notifier.health == .notConfigured)
                if let testResult { Text(testResult).font(.caption).foregroundStyle(.secondary) }
            }

            Divider()
            Text("โมเดล: \(d.engineName)").font(.caption2).foregroundStyle(.secondary)
            if let reason = d.engineFallback {
                Text(reason).font(.caption2).foregroundStyle(.orange)
            }
        }
    }
}

// MARK: - หมวด: การตรวจจับ

struct IntruderDetectionSettings: View {
    @ObservedObject var d: IntruderDetector

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("โหมดการตรวจจับ").font(.caption.weight(.semibold))
            DetectionModePicker(d: d)
            Divider()
            VStack(alignment: .leading) {
                Text("เกณฑ์ความเหมือนของเจ้าของ: \(d.threshold, specifier: "%.2f")")
                Slider(value: $d.threshold, in: 0.2...0.95)
                Text("สูง = เข้มงวด (เราอาจโดนล็อคเอง) · ต่ำ = หลวม (คนอื่นอาจผ่าน) ดูค่าจริงในหมวดทดสอบ")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Stepper("เจอคนอื่นติดกัน \(d.framesRequired) เฟรมจึงล็อค", value: $d.framesRequired, in: 1...10)
            if d.mode == .economy {
                VStack(alignment: .leading) {
                    Text("ไม่มีใครแตะเครื่อง \(Int(d.awaySeconds)) วิ = ถือว่าห่างไป (กลับมาแตะเมื่อไรจะเช็กหน้า)")
                    Slider(value: $d.awaySeconds, in: 5...60, step: 5)
                }
                VStack(alignment: .leading) {
                    Text(d.spotCheckMinutes < 1 ? "ไม่สุ่มเช็กระหว่างใช้งาน" : "สุ่มเช็กหน้าทุก \(Int(d.spotCheckMinutes)) นาทีระหว่างใช้งาน")
                    Slider(value: $d.spotCheckMinutes, in: 0...10, step: 1)
                }
            } else {
                VStack(alignment: .leading) {
                    Text("ตรวจทุก \(d.interval, specifier: "%.1f") วินาที")
                    Slider(value: $d.interval, in: 0.5...3, step: 0.5)
                }
            }
            Toggle("นับเฉพาะคนที่มองจอ", isOn: $d.facingOnly)
        }
        .font(.caption)
    }
}

// MARK: - หมวด: เงื่อนไขการล็อค

struct IntruderLockSettings: View {
    @ObservedObject var d: IntruderDetector

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("เจอทั้งเจ้าของและคนอื่นพร้อมกันก็ล็อค", isOn: $d.lockWhenBoth)
            Toggle("กล้องถูกบัง (มือปิด/เทปแปะ) + มีคนแตะเครื่อง → ล็อคทันที", isOn: $d.lockWhenBlocked)
            Toggle("ไม่เห็นหน้า + มีคนแตะเครื่อง → ล็อค", isOn: $d.lockWhenNoFace)
            if d.lockWhenNoFace {
                Text("ไม่เห็นหน้าต่อเนื่อง \(Int(d.noFaceSeconds)) วินาที (น้อย = เราอาจโดนล็อคตอนก้มหน้า)")
                Slider(value: $d.noFaceSeconds, in: 1...15, step: 1)
            }
            if d.mode == .continuous {
                Toggle("ไม่เห็นหน้าใครนานเกินกำหนดก็ล็อค (แม้ไม่มีใครแตะ)", isOn: $d.lockWhenAbsent)
                if d.lockWhenAbsent {
                    Text("ไม่เห็นใคร \(Int(d.absentSeconds)) วินาที")
                    Slider(value: $d.absentSeconds, in: 10...600, step: 10)
                }
            }
        }
        .font(.caption)
    }
}

// MARK: - หมวด: การแจ้งเตือน

struct IntruderNotifySettings: View {
    @ObservedObject var d: IntruderDetector
    @ObservedObject var notifier: Notifier

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NotifierView(notifier: notifier, imessage: notifier.imessage, discord: notifier.discord)
            Divider()
            VStack(alignment: .leading) {
                Text(d.notifyCooldown < 1 ? "แจ้งเตือนทุกครั้ง" : "แจ้งเตือนไม่เกิน 1 ครั้ง / \(Int(d.notifyCooldown / 60)) นาที")
                Slider(value: $d.notifyCooldown, in: 0...1800, step: 60)
            }
            .font(.caption)
        }
    }
}

// MARK: - ส่วนที่ใช้ร่วมกัน

/// ภาพจากกล้องพร้อมกรอบหน้า (เขียว = เจ้าของ, แดง = คนอื่น, เทา = ยังไม่รู้)
struct IntruderPreview: View {
    @ObservedObject var d: IntruderDetector

    var body: some View {
        if let image = d.preview {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .overlay {
                    GeometryReader { geo in
                        ForEach(d.readings) { r in
                            Rectangle()
                                .stroke(r.kind.color, lineWidth: 2)
                                .frame(width: r.box.width * geo.size.width, height: r.box.height * geo.size.height)
                                .position(x: r.box.midX * geo.size.width, y: (1 - r.box.midY) * geo.size.height)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.15))
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay { ProgressView().controlSize(.small) }
        }
    }
}

private extension FaceReading.Kind {
    var color: Color {
        switch self { case .owner: .green; case .stranger: .red; case .unknown: .gray }
    }

    var title: String {
        switch self { case .owner: "เจ้าของ"; case .stranger: "คนอื่น"; case .unknown: "ยังไม่รู้" }
    }
}

/// เทา = ปิด, เขียว = เฝ้าดูอยู่, ฟ้า = โหมดทดสอบ, แดง ⚠︎ = มีปัญหา (สิทธิ์หาย/ยังไม่ลงทะเบียน/ล็อคไม่สำเร็จ)
/// ส้ม ⚠︎ = ล็อคได้แต่ส่งแจ้งเตือนมีปัญหา
struct IntruderBadge: View {
    @ObservedObject var d: IntruderDetector
    @ObservedObject var notifier: Notifier

    var body: some View {
        switch d.health {
        case .off: Circle().fill(Color.secondary.opacity(0.3)).frame(width: 8, height: 8)
        case .running where notifier.health == .error:
            Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
        case .running: Circle().fill(Color.green).frame(width: 8, height: 8)
        case .dryRun: Circle().fill(Color.blue).frame(width: 8, height: 8)
        case .problem:
            Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
        }
    }
}
