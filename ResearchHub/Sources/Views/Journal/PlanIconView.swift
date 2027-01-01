#if os(macOS)
import SwiftUI
import HubCore

extension PlanIcon.Symbol {
    /// 對應的 SF Symbol（`PlanIconTests` 確認系統真的有這些圖）
    var systemName: String {
        switch self {
        case .pen: "pencil"
        case .book: "book"
        case .slide: "display"
        case .check: "checkmark.rectangle.portrait"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .chart: "chart.line.uptrend.xyaxis"
        case .mail: "envelope"
        case .people: "person.2"
        case .run: "dumbbell"
        case .cart: "cart"
        case .cup: "cup.and.saucer"
        case .home: "house"
        }
    }

    var label: String {
        switch self {
        case .pen: L("寫作")
        case .book: L("閱讀")
        case .slide: L("簡報")
        case .check: L("作業")
        case .code: L("程式")
        case .chart: L("數據")
        case .mail: L("信件")
        case .people: L("討論")
        case .run: L("運動")
        case .cart: L("採買")
        case .cup: L("吃喝")
        case .home: L("家務")
        }
    }
}

/// 圖示方塊：月曆的一段、清單的一件事。
struct PlanIconTile: View {
    let style: SessionStyle
    var size: CGFloat = 24
    @State private var hovering = false

    var body: some View {
        let shape = JournalPalette.rounded(size * 0.3)
        PlanIconGlyph(icon: style.icon, name: style.name, size: size)
            .foregroundStyle(style.status == .done ? Color.secondary : Color.primary)
            .frame(width: size, height: size)
            .background(style.tileFill(), in: shape)
            .overlay {
                if style.status == .missed {
                    shape.strokeBorder(style.color, style: SessionStyle.missedStroke)
                } else if hovering {
                    shape.strokeBorder(style.color, lineWidth: 1.5)
                }
            }
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}

/// 只有圖案或那個字，沒有底
struct PlanIconGlyph: View {
    let icon: PlanIcon
    let name: String
    let size: CGFloat

    var body: some View {
        if case .symbol(let symbol) = icon {
            Image(systemName: symbol.systemName)
                .font(.system(size: size * 0.5, weight: .medium))
        } else {
            Text(verbatim: icon.text(for: name) ?? "?")
                .font(.system(size: size * 0.54, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
    }
}

/// 選圖示：自動、第一個字、十二個圖示，或自己打一個 emoji／字。
struct PlanIconPicker: View {
    let name: String
    let color: Color
    /// 目前自己挑的；nil = 自動
    let chosen: PlanIcon?
    let onChoose: (PlanIcon?) -> Void

    @State private var custom = ""

    private var typed: PlanIcon? { custom.trimmingCharacters(in: .whitespaces).first.map { .custom(String($0)) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("「\(name)」的圖示").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(58), spacing: 4), count: 5), spacing: 4) {
                option(nil, label: L("自動"))
                option(.firstCharacter, label: L("第一個字"))
                ForEach(PlanIcon.Symbol.allCases, id: \.self) { option(.symbol($0), label: $0.label) }
            }
            Text("或用任何 emoji、一個字（按 ⌃⌘空白鍵選 emoji）")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                TextField("emoji 或一個字", text: $custom)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(chooseTyped)
                Button("用這個", action: chooseTyped).disabled(typed == nil)
            }
        }
        .padding(14)
        .onAppear { if case .custom(let text) = chosen { custom = text } }
    }

    private func chooseTyped() { if let typed { onChoose(typed) } }

    private func option(_ icon: PlanIcon?, label: String) -> some View {
        let isChosen = icon == chosen
        return Button { onChoose(icon) } label: {
            VStack(spacing: 4) {
                PlanIconGlyph(icon: icon ?? .guess(from: name), name: name, size: 32)
                    .frame(width: 32, height: 32)
                    .background(JournalPalette.grid.mix(with: color, by: 0.45), in: JournalPalette.rounded(9))
                Text(verbatim: label).font(.caption2).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(isChosen ? Color.accentColor.opacity(0.18) : .clear, in: JournalPalette.rounded(9))
            .overlay { if isChosen { JournalPalette.rounded(9).strokeBorder(Color.accentColor, lineWidth: 1.5) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}
#endif
