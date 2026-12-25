import SwiftUI

/// หน้า "จัดการเครื่องมือ": เปิด/ปิดเครื่องมือแต่ละตัว
/// ปิดแล้ว = หายจากรายการและหยุดทำงานทันที (ไม่ทำงานเบื้องหลัง ไม่กินแบต) เปิดคืนได้ตลอด
struct ToolManagerView: View {
    @EnvironmentObject var box: ToolBox

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("เลือกเครื่องมือที่จะแสดงในเมนู")
                .font(.caption).foregroundStyle(.secondary)

            VStack(spacing: 2) {
                ForEach(box.allTools) { tool in
                    ToolToggleRow(tool: tool, isOn: Binding(
                        get: { box.isOn(tool.id) },
                        set: { box.setTool(tool.id, on: $0) }))
                }
            }

            Divider()
            Label("ปิดแล้วเครื่องมือจะหยุดทำงานทันที ค่าที่ตั้งไว้ยังอยู่ครบ เปิดกลับมาเมื่อไหร่ก็ใช้ต่อได้เลย",
                  systemImage: "info.circle")
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ToolToggleRow: View {
    let tool: ToolEntry
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: tool.icon)
                .font(.title3)
                .frame(width: 28)
                .foregroundStyle(isOn ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(tool.name).font(.body.weight(.medium))
                Text(tool.about)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .onTapGesture { isOn.toggle() }
    }
}
