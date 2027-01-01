#if os(macOS)
import SwiftUI
import HubCore
import HubStore

/// 月／週檢視左邊的「要排的事」：一行一件、不用先估時間；排進行事曆的段加起來就是這件事要多久。
struct PlanItemListView: View {
    let rows: [PlanListRow]
    let actions: PlanBoardActions
    /// 「這一週」或「這個月」
    let periodLabel: String
    /// 點過、等著點右邊放下去的那件事
    @Binding var selection: UUID?
    /// 正在把一段拖回來
    let isDropTarget: Bool
    let onDrag: (PlanListRow, CGPoint) -> Void
    let onDrop: () -> Void

    @AppStorage(PlanBoardView.chunkKey) private var chunkMinutes = 120
    @State private var newItems = ""
    @State private var iconPicker: UUID?
    @State private var removing: Removal?

    private struct Removal: Identifiable {
        let row: PlanListRow
        let upcoming: [CalendarEvent]
        var id: UUID { row.id }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("要排的事").font(.title3.weight(.semibold))
                addField
                Picker("拖進去先給多長", selection: $chunkMinutes) {
                    ForEach([30, 60, 90, 120, 180], id: \.self) { Text(verbatim: JournalFormat.hours($0)).tag($0) }
                }
                .font(.caption)
                .help("放進行事曆後再拉色塊的底邊改長度")

                ForEach(rows.filter { $0.origin == .plan }) { itemRow($0) }
                let typed = rows.filter { $0.origin == .journal }
                if !typed.isEmpty {
                    Text("日記裡寫的").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
                        .help("在日記打的待辦會自動列在這裡；做完或刪掉就消失")
                    ForEach(typed) { itemRow($0) }
                }

                Text(hint).font(.caption).foregroundStyle(.secondary)
            }
            .padding(14)
        }
        .background(JournalPalette.side)
        .overlay { if isDropTarget { Rectangle().strokeBorder(Color.accentColor, lineWidth: 3) } }
        .confirmationDialog("從清單拿掉「\(TodoMeta.displayText(of: removing?.row.title ?? ""))」？",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { removal in
            Button("只從清單拿掉") { actions.removeItem(removal.row, upcoming: []) }
            Button("連還沒做的 \(removal.upcoming.count) 段一起刪掉", role: .destructive) {
                actions.removeItem(removal.row, upcoming: removal.upcoming)
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("做過的時段都會留在行事曆上。")
        }
    }

    private var hint: String {
        if rows.isEmpty { return L("清單是空的，在上面加一件。") }
        if let picked = rows.first(where: { $0.id == selection }) { return L("點右邊的位置，把「\(TodoMeta.displayText(of: picked.title))」放進去。") }
        return L("拖到右邊的某一天；也可以先點一下，再點要放的位置。")
    }

    // MARK: - 加進清單

    private var addField: some View {
        HStack(alignment: .bottom, spacing: 6) {
            TextField("一行一件，不用先估時間", text: $newItems, axis: .vertical)
                .lineLimit(1...6)
                .textFieldStyle(.roundedBorder)
                .onSubmit(add)
            Button(action: add) { Image(systemName: "plus") }
                .disabled(newItems.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("加進清單")
        }
    }

    private func add() {
        actions.addItems(newItems)
        newItems = ""
    }

    // MARK: - 一件事

    private func itemRow(_ row: PlanListRow) -> some View {
        let color = Color(hex: actions.color(of: row))
        let isSelected = selection == row.id
        let shape = JournalPalette.rounded(10)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                iconButton(row, color: color)
                Text(verbatim: TodoMeta.displayText(of: row.title))
                    .fontWeight(.semibold)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { remove(row) } label: {
                    Image(systemName: "xmark").font(.caption).padding(5).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(Text("從清單拿掉"))
            }
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if row.totalMinutes > 0 {
                    Text(verbatim: JournalFormat.hours(row.totalMinutes)).font(.title3.weight(.bold)).monospacedDigit()
                }
                Text(verbatim: summary(row)).font(.caption).foregroundStyle(.secondary)
            }
            if row.redo > 0 {
                Text("有 \(row.redo) 段沒做到，要重排").font(.caption).foregroundStyle(JournalPalette.missed)
            }
        }
        .padding(EdgeInsets(top: 7, leading: 9, bottom: 8, trailing: 5))
        .background(JournalPalette.grid.mix(with: color, by: 0.18), in: shape)
        .overlay { if isSelected { shape.strokeBorder(Color.accentColor, lineWidth: 2) } }
        .contentShape(shape)
        .onTapGesture { selection = isSelected ? nil : row.id }
        .gesture(DragGesture(minimumDistance: 5, coordinateSpace: .named(PlanBoardView.space))
            .onChanged { onDrag(row, $0.location) }
            .onEnded { _ in onDrop() })
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func iconButton(_ row: PlanListRow, color: Color) -> some View {
        Button { iconPicker = row.id } label: {
            PlanIconGlyph(icon: row.icon, name: row.title, size: 24)
                .frame(width: 24, height: 24)
                .background(JournalPalette.grid.mix(with: color, by: 0.45), in: JournalPalette.rounded(7))
        }
        .buttonStyle(.plain)
        .hoverTip(L("月曆上的圖示，點一下可以換"))
        .popover(isPresented: Binding(get: { iconPicker == row.id }, set: { if !$0 { iconPicker = nil } })) {
            PlanIconPicker(name: row.title, color: color, chosen: chosenIcon(row)) { icon in
                actions.setIcon(icon, for: row)
                iconPicker = nil
            }
        }
    }

    private func chosenIcon(_ row: PlanListRow) -> PlanIcon? {
        let file = actions.items.file
        return (file.item(row.id).map(\.icon) ?? file.icons[row.title]).flatMap(PlanIcon.init(rawValue:))
    }

    private func summary(_ row: PlanListRow) -> String {
        guard row.sessionCount > 0 else {
            return row.openTodoDay.map { L("還沒排，寫在 \(JournalFormat.monthDay($0))") } ?? L("還沒排")
        }
        var parts = [L("\(row.sessionCount) 段")]
        if row.shownMinutes != row.totalMinutes { parts.append(periodLabel + " " + JournalFormat.hours(row.shownMinutes)) }
        if row.doneMinutes > 0 { parts.append(L("做完 \(JournalFormat.hours(row.doneMinutes))")) }
        return parts.joined(separator: "，")
    }

    private func remove(_ row: PlanListRow) {
        let upcoming = actions.upcomingSessions(of: row)
        if upcoming.isEmpty { actions.removeItem(row, upcoming: []) } else { removing = Removal(row: row, upcoming: upcoming) }
    }
}
#endif
