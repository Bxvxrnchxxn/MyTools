import SwiftUI

/// แถบเตือนสีส้มสำหรับฟีเจอร์ทดลองที่ยังไม่เสถียร — ใช้ได้ทุกเครื่องมือ
struct BetaNotice: View {
    var title = "ฟีเจอร์ทดลอง (Beta) · ยังไม่เสถียร"
    let message: String
    var icon = "flask.fill"

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption.weight(.semibold))
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.35)))
    }
}

/// การ์ดเปิด/ปิดหลักของเครื่องมือ: ไอคอน · หัวข้อ · สถานะ · สวิตช์
struct ToolPowerCard: View {
    let icon: String
    let title: String
    let status: String
    let statusColor: Color
    @Binding var isOn: Bool
    var disabled = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(isOn ? Color.accentColor : .secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Circle().fill(statusColor).frame(width: 6, height: 6)
                    Text(status).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(disabled)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
    }
}
