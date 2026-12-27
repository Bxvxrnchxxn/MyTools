import SwiftUI

/// ตั้งค่า Discord Webhook: วาง URL → บันทึก (เก็บใน Keychain) → ส่งทดสอบ
struct DiscordSettingsView: View {
    @ObservedObject var notifier: Notifier
    @ObservedObject var discord: DiscordChannel

    @State private var draft = ""
    @State private var editing = false
    @State private var message: String?
    @State private var messageIsError = false
    @State private var sending = false
    @State private var showHelp = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Discord").font(.subheadline.weight(.semibold))
            if discord.hasWebhook && !discord.unlocked {
                // ยังไม่ได้อนุญาต (หรือกดปฏิเสธ) → ใช้ส่วน Discord ไม่ได้จนกว่าจะกดอนุญาต (iMessage ยังใช้ได้ตามปกติ)
                KeychainPermissionCard(
                    title: "อนุญาตให้อ่าน Discord Webhook",
                    message: "Webhook URL เก็บไว้ใน Keychain ของเครื่องนี้ ต้องอนุญาตก่อนถึงจะใช้ Discord ได้",
                    impacts: ["ส่งแจ้งเตือนเข้า Discord", "ส่งทดสอบ", "เปลี่ยนหรือลบ Webhook"],
                    onAllow: { discord.unlock() })
            } else {
                controls
            }
        }
    }

    @ViewBuilder
    private var controls: some View {
            if discord.isConfigured && !editing {
                HStack {
                    Label("Webhook \(discord.maskedURL)", systemImage: "checkmark.circle.fill")
                        .font(.caption).foregroundStyle(.green)
                    Spacer()
                    Button("เปลี่ยน") { draft = ""; editing = true; message = nil }
                        .buttonStyle(.link).font(.caption)
                    Button("ลบ", role: .destructive) {
                        _ = discord.saveWebhook("")
                        message = nil
                    }
                    .buttonStyle(.link).font(.caption)
                }
            } else {
                HStack {
                    SecureField("วาง Webhook URL", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(save)
                    Button("บันทึก", action: save)
                        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    if editing {
                        Button("ยกเลิก") { editing = false; message = nil }
                    }
                }
                Text("URL นี้เป็นความลับ (ใครได้ไปโพสต์เข้าช่องได้) — เก็บใน Keychain ของเครื่องนี้เท่านั้น")
                    .font(.caption2).foregroundStyle(.secondary)
            }

            Toggle("แนบรูปไปกับแจ้งเตือน", isOn: $discord.attachImage)
                .font(.caption)
            if !discord.attachImage {
                Text("ส่งแค่ข้อความ — รูปยังเก็บใน ~/Pictures/\(AppFiles.appName)/Intruders")
                    .font(.caption2).foregroundStyle(.secondary)
            }

            HStack {
                Button(sending ? "กำลังส่ง…" : "ส่งทดสอบ") { test() }
                    .disabled(!discord.isConfigured || sending)
                if let message {
                    Text(message).font(.caption).foregroundStyle(messageIsError ? .red : .green)
                }
            }

            DisclosureGroup("วิธีสร้าง Webhook", isExpanded: $showHelp) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("1. ใน Discord กด + → Create My Own → ตั้งเซิร์ฟเวอร์ส่วนตัว (มีแค่เรา)")
                    Text("2. ที่ช่องที่จะรับแจ้งเตือน กด ⚙️ Edit Channel")
                    Text("3. Integrations → Webhooks → New Webhook → Copy Webhook URL")
                    Text("4. วางในช่องด้านบน แล้วกดส่งทดสอบ")
                    Text("5. ในแอป Discord บนมือถือ กดค้างที่ช่อง → Notifications → All Messages ไม่อย่างนั้นอาจไม่เด้ง")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            }
            .font(.caption)
    }

    private func save() {
        if let error = discord.saveWebhook(draft) {
            message = error
            messageIsError = true
        } else {
            draft = ""
            editing = false
            message = "บันทึกแล้ว — ลองกดส่งทดสอบ"
            messageIsError = false
        }
    }

    private func test() {
        sending = true
        message = nil
        Task {
            do {
                try await notifier.sendTest(via: discord)
                message = "ส่งแล้ว — ดูในช่อง Discord / มือถือ"
                messageIsError = false
            } catch {
                message = error.localizedDescription
                messageIsError = true
            }
            sending = false
        }
    }
}
