import SwiftUI

/// แอปรวมเครื่องมือ — มีไอคอนเดียวบน menu bar
@main
struct MyToolsApp: App {
    @StateObject private var box = ToolBox()

    var body: some Scene {
        MenuBarExtra("MyTools", systemImage: "square.grid.2x2") {
            HubView()
                .environmentObject(box)
        }
        .menuBarExtraStyle(.window)
    }
}

/// หน้าหลัก: รายการเครื่องมือ → กดเข้าไปดูหน้าของเครื่องมือนั้น
struct HubView: View {
    @EnvironmentObject var box: ToolBox
    @State private var selectedID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let id = selectedID, let tool = box.tools.first(where: { $0.id == id }) {
                // หน้าของเครื่องมือ
                HStack {
                    Button {
                        selectedID = nil
                    } label: {
                        Label("กลับ", systemImage: "chevron.left")
                    }
                    .buttonStyle(.borderless)
                    Spacer()
                    Label(tool.name, systemImage: tool.icon)
                        .font(.headline)
                }
                Divider()
                tool.panel()
            } else {
                // รายการเครื่องมือ
                Text("เครื่องมือของฉัน").font(.headline)
                ForEach(box.tools) { tool in
                    Button {
                        selectedID = tool.id
                    } label: {
                        ToolRow(tool: tool)
                    }
                    .buttonStyle(.plain)
                }
                Divider()
                Button("ออกจากแอป") { NSApplication.shared.terminate(nil) }
            }
        }
        .padding()
        .frame(width: 320)
    }
}

/// แถวหนึ่งในรายการเครื่องมือ
struct ToolRow: View {
    let tool: ToolEntry
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: tool.icon)
                .font(.title2)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(tool.name).font(.body.weight(.medium))
                Text(tool.subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            tool.badge()
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .padding(8)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(hovering ? Color.primary.opacity(0.08) : Color.clear)
        )
        .onHover { hovering = $0 }
    }
}

/// จุดสีเขียวบอกว่าเครื่องมือกำลังทำงานอยู่
struct RunningBadge<Source: ObservableObject>: View {
    @ObservedObject var source: Source
    let isOn: (Source) -> Bool

    var body: some View {
        Circle()
            .fill(isOn(source) ? Color.green : Color.secondary.opacity(0.3))
            .frame(width: 8, height: 8)
    }
}
