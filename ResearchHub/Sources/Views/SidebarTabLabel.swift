#if os(macOS)
import AppKit
import SwiftUI
import HubCore

/// Mac 側欄的分頁列：圖騰圖示＋名稱，左右置中。
/// 選到的那一列放大、換成漸層的綠並浮起來（不畫底色）；列高固定，切換時其他列不會跳。
/// 系統的選取底色關掉（見 SidebarListProbe）。
struct SidebarTabLabel: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    let item: AppTab
    let selected: Bool
    /// 側欄拉到很窄時只留圖示
    let compact: Bool

    private static let rowHeight: CGFloat = 30
    /// 從這一列的中心到清單中心的水平距離。清單裡有可展開的列時，系統會把每一列往右縮排
    /// 留位置給箭頭，只在列裡置中會整組偏右，所以量出來補回去。
    @State private var centerOffset: CGFloat = 0

    var body: some View {
        HStack(spacing: selected ? 12 : 10) {
            item.totemIcon
                .resizable()
                .scaledToFit()
                .frame(width: selected ? 26 : 21, height: selected ? 26 : 21)
            if !compact { title }
        }
        .foregroundStyle(ink)
        .shadow(color: .black.opacity(selected ? (colorScheme == .dark ? 0.7 : 0.25) : 0), radius: 1.5, y: 2)
        .offset(x: centerOffset)
        .frame(maxWidth: .infinity)
        .frame(height: Self.rowHeight)
        // 系統照文字基線擺「筆記」的展開箭頭；字樣是圖、沒有基線，不給的話箭頭不會畫出來。
        // 基線在中心下方 4 pt（約大寫字高的一半），箭頭就跟圖示、字對齊。
        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
        .contentShape(Rectangle())
        .background(SidebarListProbe(centerOffset: $centerOffset))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(item.title))
    }

    private var ink: AnyShapeStyle {
        if selected { return AnyShapeStyle(BrandPalette.raised(colorScheme)) }
        return colorScheme == .dark ? AnyShapeStyle(BrandPalette.cream) : AnyShapeStyle(.primary)
    }

    /// 中文介面用自己畫的圓篆字樣，其他語言用系統圓體
    @ViewBuilder
    private var title: some View {
        if locale.language.languageCode == .chinese {
            item.totemTitle
                .resizable()
                .scaledToFit()
                .frame(height: selected ? 20 : 16)
        } else {
            Text(item.title)
                .font(.system(size: selected ? 19 : 15, weight: selected ? .bold : .medium, design: .rounded))
                .lineLimit(1)
        }
    }
}

/// 放在列裡的隱形 view，往上找到清單底層的 NSTableView，做兩件 SwiftUI 沒有 API 的事：
/// 1. 關掉系統的選取底色（前景時是強調色、背景時是灰色）。只是不畫，點選、鍵盤 ↑↓ 都不受影響。
/// 2. 量這一列的中心離清單中心多遠，給 SidebarTabLabel 置中用。
/// 找不到 NSTableView 就維持系統的樣子。
private struct SidebarListProbe: NSViewRepresentable {
    @Binding var centerOffset: CGFloat

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.onMeasure = { centerOffset = $0 }
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) { probe.apply() }

    final class Probe: NSView {
        var onMeasure: (CGFloat) -> Void = { _ in }
        private var measured: CGFloat = 0

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        override func layout() {
            super.layout()
            apply()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func apply() {
            var view = superview
            while let current = view, !(current is NSTableView) { view = current.superview }
            guard let table = view as? NSTableView else { return }
            if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }

            guard bounds.width > 0 else { return }
            let offset = table.bounds.midX - convert(bounds, to: table).midX
            guard abs(offset - measured) > 0.1 else { return }
            measured = offset
            // 正在排版，不能當場改 SwiftUI 狀態
            DispatchQueue.main.async { [weak self] in self?.onMeasure(offset) }
        }
    }
}
#endif
