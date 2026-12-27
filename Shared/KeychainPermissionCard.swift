import SwiftUI

/// การ์ดขออนุญาต Keychain — แสดงแทนหน้าทั้งหน้า เมื่อผู้ใช้กดปฏิเสธตอน macOS ขอรหัสผ่าน
/// ใช้งานส่วนอื่นของหน้านั้นไม่ได้จนกว่าจะกดอนุญาต
struct KeychainPermissionCard: View {
    let title: String
    let message: String
    /// สิ่งที่ใช้ไม่ได้ถ้ายังไม่อนุญาต
    let impacts: [String]
    let onAllow: () -> Void
    @State private var showWhy = false

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle().fill(Color.orange.opacity(0.15)).frame(width: 56, height: 56)
                Image(systemName: "lock.fill").font(.system(size: 24)).foregroundStyle(.orange)
            }
            .padding(.top, 4)

            VStack(spacing: 4) {
                Text(title).font(.headline).multilineTextAlignment(.center)
                Text(message)
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !impacts.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(impacts, id: \.self) { item in
                        Label(item, systemImage: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .symbolRenderingMode(.multicolor)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            }

            Button(action: onAllow) {
                Label("อนุญาต", systemImage: "key.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            Text("ใส่รหัสผ่านที่ใช้เข้าเครื่อง แล้วกด **อนุญาตเสมอ** จะได้ไม่ถามอีก")
                .font(.caption2).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            DisclosureGroup("ทำไมต้องใส่รหัสผ่าน?", isExpanded: $showWhy) {
                Text("ข้อมูลนี้เก็บแบบเข้ารหัสใน Keychain (พวงกุญแจ) ของเครื่องนี้ ทุกครั้งที่ติดตั้งหรืออัปเดต MyTools "
                     + "macOS จะขอให้ยืนยันด้วยรหัสผ่านเครื่องก่อนให้แอปเปิดอ่าน เพื่อกันแอปอื่นแอบอ่าน "
                     + "รหัสผ่านส่งตรงไปที่ macOS แอปไม่เห็นและไม่ได้เก็บไว้")
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
            .font(.caption)
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.orange.opacity(0.3)))
    }
}
