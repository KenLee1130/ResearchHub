#if os(macOS)
import AppKit
import SwiftUI
import HubCore

/// Mac 側欄的分頁列：圖騰圖示＋名稱，左右置中。
/// 選到的那一列放大、換成漸層的綠並浮起來（不畫底色）；列高固定，切換時其他列不會跳。
/// 系統的選取底色關掉（見 NativeSelectionHidden）。
struct SidebarTabLabel: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    let item: AppTab
    let selected: Bool
    /// 側欄拉到很窄時只留圖示
    let compact: Bool

    private static let rowHeight: CGFloat = 30

    var body: some View {
        HStack(spacing: selected ? 10 : 9) {
            item.totemIcon
                .resizable()
                .scaledToFit()
                .frame(width: selected ? 26 : 21, height: selected ? 26 : 21)
            if !compact { title }
        }
        .foregroundStyle(ink)
        .shadow(color: .black.opacity(selected ? (colorScheme == .dark ? 0.7 : 0.25) : 0), radius: 1.5, y: 2)
        .frame(maxWidth: .infinity)
        .frame(height: Self.rowHeight)
        .contentShape(Rectangle())
        .background(NativeSelectionHidden())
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

/// 關掉側欄清單的系統選取底色（前景時是強調色、背景時是灰色）。
/// 只是不畫，選取本身照舊：點選、鍵盤 ↑↓ 都不受影響。
/// SwiftUI 沒有對應的 API，只能從列裡往上找到底層的 NSTableView；找不到就維持系統的樣子。
private struct NativeSelectionHidden: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ probe: Probe, context: Context) { probe.apply() }

    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func apply() {
            var view = superview
            while let current = view, !(current is NSTableView) { view = current.superview }
            guard let table = view as? NSTableView, table.selectionHighlightStyle != .none else { return }
            table.selectionHighlightStyle = .none
        }
    }
}
#endif
