import SwiftUI

/// แอปรวมเครื่องมือ — มีไอคอนเดียวบน menu bar
@main
struct MyToolsApp: App {
    @StateObject private var box = ToolBox()

    var body: some Scene {
        MenuBarExtra {
            HubView()
                .environmentObject(box)
        } label: {
            Image(nsImage: MenuBarIcon.image)   // รูปทรงเดียวกับไอคอนแอป แบบสีเดียว
                .accessibilityLabel("MyTools")
        }
        .menuBarExtraStyle(.window)
    }
}

/// หน้าหลัก: รายการเครื่องมือ → หน้าของเครื่องมือ → ⚙️ รายการหมวดตั้งค่า → หน้าหมวดนั้น
struct HubView: View {
    @EnvironmentObject var box: ToolBox
    @State private var selectedID: String?
    @State private var showingSettings = false
    @State private var pageID: String?
    @State private var showingEnergy = false
    @State private var showingManager = false
    @State private var confirmQuit = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showingManager {
                HStack {
                    Button { showingManager = false } label: { Label("กลับ", systemImage: "chevron.left") }
                        .buttonStyle(.borderless)
                    Spacer()
                    Label("จัดการเครื่องมือ", systemImage: "slider.horizontal.3").font(.headline)
                }
                Divider()
                ToolManagerView()
            } else if showingEnergy {
                HStack {
                    Button { showingEnergy = false } label: { Label("กลับ", systemImage: "chevron.left") }
                        .buttonStyle(.borderless)
                    Spacer()
                    Label("การใช้พลังงาน", systemImage: "bolt").font(.headline)
                }
                Divider()
                EnergyView(m: box.energy, box: box)
            } else if let id = selectedID, let tool = box.tools.first(where: { $0.id == id }) {
                header(tool)
                Divider()
                if showingSettings {
                    if let page = tool.settings.first(where: { $0.id == pageID }) {
                        page.content()
                    } else {
                        settingsList(tool)
                    }
                } else {
                    tool.panel()
                        .environment(\.openSettingsPage) { id in
                            showingSettings = true
                            pageID = id
                        }
                }
            } else {
                // รายการเครื่องมือ (เฉพาะที่เปิดอยู่)
                HStack {
                    Text("เครื่องมือของฉัน").font(.headline)
                    Spacer()
                    Button { showingManager = true } label: {
                        Label("จัดการ", systemImage: "slider.horizontal.3")
                    }
                    .buttonStyle(.borderless)
                    .help("เปิด/ปิดเครื่องมือ")
                }
                if box.tools.isEmpty {
                    VStack(spacing: 6) {
                        Text("ยังไม่ได้เปิดเครื่องมือไหน").foregroundStyle(.secondary)
                        Button("เลือกเครื่องมือ") { showingManager = true }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                ForEach(box.tools) { tool in
                    Button {
                        selectedID = tool.id
                    } label: {
                        ToolRow(tool: tool)
                    }
                    .buttonStyle(.plain)
                }
                Divider()
                if confirmQuit {
                    // ถามก่อน: แอปอยู่บน menu bar ไม่มีไอคอนใน Dock ออกแล้วผู้ใช้อาจหาทางเปิดคืนไม่เจอ
                    VStack(alignment: .leading, spacing: 6) {
                        Text("ออกจาก MyTools?").font(.callout.weight(.semibold))
                        Text("เครื่องมือทั้งหมดจะหยุดทำงาน" + (box.isOn("intruderdetect") ? " รวมถึง IntruderDetect ที่เฝ้าเครื่อง" : "")
                             + " เปิดคืนได้จาก Spotlight (⌘Space พิมพ์ MyTools) หรือโฟลเดอร์ Applications")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Spacer()
                            Button("ยกเลิก") { confirmQuit = false }
                            Button("ออกเลย", role: .destructive) { NSApplication.shared.terminate(nil) }
                                .keyboardShortcut(.defaultAction)
                        }
                        .controlSize(.small)
                    }
                } else {
                    HStack {
                        Button { showingEnergy = true } label: { Label("การใช้พลังงาน", systemImage: "bolt") }
                        Spacer()
                        Button("ออกจากแอป") { confirmQuit = true }
                    }
                }
            }
        }
        .padding()
        .frame(width: 320)
    }

    /// แถบบน: ปุ่มกลับ · ชื่อหน้า · ฟันเฟือง (เฉพาะหน้าหลักของเครื่องมือที่มีหมวดตั้งค่า)
    private func header(_ tool: ToolEntry) -> some View {
        let page = tool.settings.first(where: { $0.id == pageID })
        return HStack {
            Button(action: goBack) {
                Label("กลับ", systemImage: "chevron.left")
            }
            .buttonStyle(.borderless)
            Spacer()
            if showingSettings, let page {
                Label(page.title, systemImage: page.icon).font(.headline)
            } else if showingSettings {
                Label("ตั้งค่า \(tool.name)", systemImage: "gearshape").font(.headline)
            } else {
                Label(tool.name, systemImage: tool.icon).font(.headline)
                if !tool.settings.isEmpty {
                    Button {
                        showingSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .buttonStyle(.borderless)
                    .help("ตั้งค่า")
                }
            }
        }
    }

    /// รายการหมวดตั้งค่าของเครื่องมือ
    private func settingsList(_ tool: ToolEntry) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(tool.settings) { page in
                Button {
                    pageID = page.id
                } label: {
                    SettingsRow(page: page)
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// ย้อนกลับทีละชั้น: หน้าหมวด → รายการหมวด → หน้าเครื่องมือ → รายการเครื่องมือ
    private func goBack() {
        if pageID != nil {
            pageID = nil
        } else if showingSettings {
            showingSettings = false
        } else {
            selectedID = nil
        }
    }
}

/// แถวหนึ่งในรายการหมวดตั้งค่า
struct SettingsRow: View {
    let page: SettingsPage
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: page.icon)
                .frame(width: 24)
                .foregroundStyle(.secondary)
            Text(page.title)
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(hovering ? Color.primary.opacity(0.08) : Color.clear)
        )
        .onHover { hovering = $0 }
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
                Text(tool.subtitle()).font(.caption).foregroundStyle(.secondary)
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
