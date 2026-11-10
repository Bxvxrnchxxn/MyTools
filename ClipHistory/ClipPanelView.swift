import SwiftUI

/// หน้าต่างประวัติแบบ Win + V — พิมพ์ค้นหาได้ทันที, ↑↓ เลือก, ↩ วาง, Esc ปิด
struct ClipPanelView: View {
    @ObservedObject var history: ClipHistory
    @ObservedObject var state: ClipPanelState
    let controller: ClipPanelController
    @FocusState private var searchFocused: Bool

    var body: some View {
        let list = state.visible(history.ordered)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("ค้นหาประวัติคลิปบอร์ด", text: $state.query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($searchFocused)
                if history.paused {
                    Text("หยุดบันทึกอยู่")
                        .font(.caption2)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.yellow.opacity(0.25), in: Capsule())
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 14)
            .padding(.bottom, 10)

            if let notice = state.notice {
                Text(notice).font(.caption).foregroundStyle(.orange).padding(.bottom, 6)
            }
            Divider()

            if list.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    Image(systemName: "doc.on.clipboard").font(.largeTitle).foregroundStyle(.tertiary)
                    Text(history.items.isEmpty ? "ยังไม่มีประวัติ — ลองก็อปอะไรสักอย่าง" : "ไม่พบ \"\(state.query)\"")
                        .foregroundStyle(.secondary)
                    if !history.enabled {
                        Text("ClipHistory ปิดอยู่ — เปิดได้ในเมนู MyTools").font(.caption).foregroundStyle(.orange)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                                ClipRow(item: item, number: index < 9 ? index + 1 : nil,
                                        selected: item.id == state.selectedID,
                                        history: history, controller: controller)
                                    .id(item.id)
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: state.selectedID) { _, id in
                        guard let id else { return }
                        proxy.scrollTo(id)
                    }
                }
            }

            Divider()
            Text("↩ วาง · ⇧↩ ข้อความล้วน · ⌘1–9 วางทันที · ⌘P ปักหมุด · ⌘⌫ ลบ")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.vertical, 6)
        }
        .frame(width: ClipPanelController.size.width, height: ClipPanelController.size.height)
        .onAppear { searchFocused = true }
        .onChange(of: state.focusToken) { _, _ in searchFocused = true }
        .onChange(of: state.query) { _, _ in
            state.selectedID = state.visible(history.ordered).first?.id
        }
    }
}

/// แถวหนึ่งรายการ: เลขลัด · ไอคอน/รูปย่อ · ข้อความ · แอปและเวลา · ปุ่มปักหมุด/ลบ (ตอนชี้)
struct ClipRow: View {
    let item: ClipItem
    let number: Int?
    let selected: Bool
    let history: ClipHistory
    let controller: ClipPanelController
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Text(number.map(String.init) ?? "")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 12)

            ClipThumb(item: item, history: history)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.preview)
                    .lineLimit(2)
                    .truncationMode(.tail)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)

            if hovering || selected {
                Button { controller.togglePin(item) } label: {
                    Image(systemName: item.pinned ? "pin.slash" : "pin")
                }
                .buttonStyle(.borderless)
                .help(item.pinned ? "เลิกปักหมุด (⌘P)" : "ปักหมุด (⌘P)")
                Button { controller.delete(item) } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("ลบ (⌘⌫)")
            } else if item.pinned {
                Image(systemName: "pin.fill").font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(selected ? Color.accentColor.opacity(0.22) : (hovering ? Color.primary.opacity(0.06) : .clear))
        )
        .onHover { hovering = $0 }
        .onTapGesture { controller.paste(item, plain: false) }
    }

    private var subtitle: String {
        var parts: [String] = []
        if let app = item.appName { parts.append(app) }
        parts.append(item.date.formatted(.relative(presentation: .named)))
        if item.kind == .image || item.byteSize > 100_000 {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(item.byteSize), countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }
}

/// รูปย่อ (โหลดเมื่อแถวขึ้นจอ) หรือไอคอนตามชนิด
struct ClipThumb: View {
    let item: ClipItem
    let history: ClipHistory
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image = image ?? history.cachedThumbnail(item) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            } else {
                Image(systemName: icon)
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
            }
        }
        .task(id: item.id) {
            if item.hasThumbnail, image == nil { image = await history.loadThumbnail(item) }
        }
    }

    private var icon: String {
        switch item.kind {
        case .text: "text.alignleft"
        case .richText: "doc.richtext"
        case .image: "photo"
        case .files: "doc"
        case .url: "link"
        }
    }
}
