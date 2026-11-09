import SwiftUI

/// หน้าตั้งค่าการแจ้งเตือน — ใช้ทั้งตอนตั้งค่าครั้งแรกและแก้ไขภายหลัง
struct NotifierView: View {
    @ObservedObject var notifier: Notifier
    @ObservedObject var imessage: IMessageChannel
    @ObservedObject var discord: DiscordChannel

    @State private var draft = ""
    @State private var countryCode = PhoneFormat.countryCode
    @State private var card: MyCard?
    @State private var cardMessage: String?
    @State private var loadingCard = false
    @State private var test: TestState = .idle

    enum TestState: Equatable {
        case idle, sending, askResult
        case failed(String)
        case works, noImage, noAlert
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                NotifierBadge(notifier: notifier)
                Text(notifier.healthText).font(.caption).foregroundStyle(.secondary)
            }

            // เลือกช่องทาง — ติ๊กได้หลายอัน จะส่งทุกช่องทางที่เลือกพร้อมกัน
            HStack(spacing: 16) {
                Text("ส่งทาง:").font(.caption)
                Toggle("iMessage", isOn: $imessage.isEnabled).toggleStyle(.checkbox)
                Toggle("Discord", isOn: $discord.isEnabled).toggleStyle(.checkbox)
            }
            if !imessage.isEnabled && !discord.isEnabled {
                Text("ยังไม่ได้เลือกช่องทาง — จะไม่มีแจ้งเตือนเข้ามือถือ (รูปยังเก็บในเครื่อง)")
                    .font(.caption).foregroundStyle(.orange)
            }

            if imessage.isEnabled { imessageSection }
            if discord.isEnabled {
                Divider()
                DiscordSettingsView(notifier: notifier, discord: discord)
            }

            if !notifier.queue.isEmpty {
                Divider()
                Text("รอส่ง \(notifier.queue.count) รายการ\(notifier.online ? "" : " · ไม่มีอินเทอร์เน็ต")")
                    .font(.caption)
                HStack {
                    Button("ส่งใหม่ตอนนี้") { notifier.retryPending() }
                        .disabled(!notifier.online)
                    Button("ล้างคิว", role: .destructive) { notifier.clearQueue() }
                }
            }
        }
        .onAppear {
            draft = imessage.recipient
            imessage.checkAutomation()
        }
    }

    private var imessageSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            Text("iMessage").font(.subheadline.weight(.semibold))

            if imessage.automation == .denied {
                warning("MyTools ยังไม่ได้รับอนุญาตให้ควบคุม Messages",
                        button: "เปิด System Settings", action: IMessageChannel.openAutomationSettings)
            }

            // 1. เลือกจาก My Card
            HStack {
                Button(loadingCard ? "กำลังอ่าน…" : "เลือกจาก My Card (Contacts)") { loadCard() }
                    .disabled(loadingCard)
                if MyCard.authorization == .denied {
                    Button("เปิดสิทธิ์") { MyCard.openContactsSettings() }.buttonStyle(.link)
                }
            }
            if let cardMessage {
                Text(cardMessage).font(.caption).foregroundStyle(.orange)
            }
            if let card {
                if card.handles.isEmpty {
                    Text("My Card ไม่มีเบอร์หรืออีเมล").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(card.handles, id: \.self) { handle in
                    Button { choose(handle) } label: {
                        HStack {
                            Image(systemName: handle.contains("@") ? "envelope" : "phone")
                                .frame(width: 16)
                            Text(handle)
                            Spacer()
                            if IMessageChannel.normalize(handle) == IMessageChannel.normalize(imessage.recipient) {
                                Image(systemName: "checkmark").foregroundStyle(.green)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            // 2. หรือพิมพ์เอง
            HStack {
                TextField("เบอร์ (+66…) หรืออีเมล Apple ID", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(save)
                Button("บันทึก", action: save)
                    .disabled(draft == imessage.recipient)
            }
            if !draft.contains("@") {
                HStack(spacing: 4) {
                    Text("รหัสประเทศ +")
                    TextField("66", text: $countryCode)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 48)
                        .onChange(of: countryCode) { _, value in PhoneFormat.countryCode = value }
                    let preview = IMessageChannel.normalize(draft)
                    if !preview.isEmpty && preview != draft {
                        Text("→ \(preview)").foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
            }
            if IMessageChannel.lacksCountryCode(draft) {
                Label("ใส่รหัสประเทศก่อน iMessage ส่งหาเบอร์ที่ไม่มีรหัสประเทศมักไม่ออก",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
            Text("Messages บอกได้แค่ว่ารับคำสั่งแล้ว ถ้ามือถือไม่ได้รับ ให้เปิดแอป Messages บน Mac ดูว่ามี ! สีแดงไหม")
                .font(.caption2).foregroundStyle(.secondary)

            // 3. ทดสอบ
            HStack {
                Button(test == .sending ? "กำลังส่ง…" : "ส่งทดสอบ") { runTest() }
                    .disabled(IMessageChannel.normalize(draft).isEmpty || test == .sending)
                if imessage.verified {
                    Label("ทดสอบผ่านแล้ว", systemImage: "checkmark.seal.fill")
                        .font(.caption).foregroundStyle(.green)
                }
            }
            testResult
        }
    }

    @ViewBuilder private var testResult: some View {
        switch test {
        case .idle, .sending:
            EmptyView()
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(.red)
            if imessage.automation == .denied {
                Button("เปิด System Settings") { IMessageChannel.openAutomationSettings() }.buttonStyle(.link)
            }
        case .askResult:
            Text("ส่งแล้ว — มือถือเด้งแจ้งเตือน และเห็นรูปทดสอบสีน้ำเงินไหม?").font(.caption)
            HStack {
                Button("เด้ง + มีรูป") { imessage.verified = true; test = .works }
                Button("เด้ง แต่ไม่มีรูป") { test = .noImage }
                Button("ไม่เด้ง") { test = .noAlert }
            }
            .controlSize(.small)
        case .works:
            Text("เรียบร้อย ช่องทางนี้พร้อมใช้งาน").font(.caption).foregroundStyle(.green)
        case .noImage:
            Text("Messages อาจแนบไฟล์จากโฟลเดอร์ของแอปไม่ได้ ให้เปิดแอป Messages บน Mac ดูว่ารูปขึ้น ! สีแดงไหม แล้วแจ้งผู้พัฒนา")
                .font(.caption).foregroundStyle(.orange)
        case .noAlert:
            VStack(alignment: .leading, spacing: 4) {
                Text("ถ้า Mac กับ iPhone ใช้ Apple ID เดียวกัน ข้อความหาตัวเองอาจขึ้นในแอปแต่ไม่เด้ง ลองสลับระหว่างเบอร์กับอีเมลแล้วส่งทดสอบใหม่")
                Text("หรือเปิดแอป Messages บน Mac ดูว่าข้อความส่งออกจริงไหม (ถ้าขึ้น ! สีแดง = ส่งไม่ออก)")
            }
            .font(.caption).foregroundStyle(.orange)
            if let other = alternative {
                Button("ลองใช้ \(other) แทน") { choose(other); runTest() }
                    .buttonStyle(.link)
            }
        }
    }

    /// อีกช่องทางจาก My Card (เบอร์ ↔ อีเมล) สำหรับแนะนำตอนไม่เด้ง
    private var alternative: String? {
        guard let card else { return nil }
        let usingEmail = imessage.recipient.contains("@")
        return (usingEmail ? card.phones : card.emails).first
    }

    private func warning(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange)
            Button(button, action: action).buttonStyle(.link)
        }
    }

    private func loadCard() {
        loadingCard = true
        cardMessage = nil
        Task {
            do { card = try await MyCard.load() } catch { cardMessage = error.localizedDescription }
            loadingCard = false
        }
    }

    private func choose(_ handle: String) {
        draft = handle
        save()
    }

    private func save() {
        imessage.recipient = IMessageChannel.normalize(draft)
        draft = imessage.recipient
        test = .idle
    }

    private func runTest() {
        if draft != imessage.recipient { save() }
        test = .sending
        Task {
            do {
                try await notifier.sendTest(via: imessage)
                test = .askResult
            } catch {
                test = .failed(error.localizedDescription)
            }
        }
    }
}

/// จุดสถานะในรายการเครื่องมือ: เทา = ยังไม่ตั้งค่า, เขียว = พร้อม, ส้ม = รอส่ง, แดง ⚠︎ = มีปัญหา
struct NotifierBadge: View {
    @ObservedObject var notifier: Notifier

    var body: some View {
        switch notifier.health {
        case .notConfigured: dot(Color.secondary.opacity(0.3))
        case .ok: dot(.green)
        case .pending: dot(.orange)
        case .error:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.red)
        }
    }

    private func dot(_ color: Color) -> some View {
        Circle().fill(color).frame(width: 8, height: 8)
    }
}
