#if os(macOS)
import AppKit
import SwiftUI
import HubCore

/// Mac 側欄的分頁列：圖騰圖示＋名稱。
/// 選到的那一列底是 logo 綠，圖示和字用米白；沒選到時，深色模式的圖示用米白、淺色模式用 logo 綠。
/// 底色自己畫（listRowBackground），系統的選取底色關掉（見 NativeSelectionHidden），
/// 所以視窗在不在前景都是同一個綠。
struct SidebarTabLabel: View {
    @Environment(\.colorScheme) private var colorScheme
    let item: AppTab
    let selected: Bool
    /// 側欄拉到很窄時只留圖示
    let compact: Bool

    var body: some View {
        Label {
            if !compact {
                Text(item.title).foregroundStyle(selected ? BrandPalette.cream : Color.primary)
            }
        } icon: {
            item.totemIcon
                .resizable()
                .scaledToFit()
                .frame(width: 20, height: 20)
                .foregroundStyle(selected || colorScheme == .dark ? BrandPalette.cream : BrandPalette.green)
        }
        .background(NativeSelectionHidden(selected: selected))
        .listRowBackground(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? BrandPalette.green : .clear)
                .padding(.horizontal, 10)
        )
    }
}

/// 關掉側欄清單的系統選取底色（前景時是強調色、背景時是灰色，會蓋在自己畫的底色上）。
/// 只是不畫，選取本身照舊：點選、鍵盤 ↑↓ 都不受影響。
/// SwiftUI 沒有對應的 API，只能從列裡往上找到底層的 NSTableView；找不到就維持系統的樣子。
/// 選到的那一列順便改用深色外觀：「筆記」的展開箭頭是系統畫的，淺色模式下在綠底上會看不見。
private struct NativeSelectionHidden: NSViewRepresentable {
    let selected: Bool

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.selected = selected
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) {
        probe.selected = selected
        probe.apply()
    }

    final class Probe: NSView {
        var selected = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func apply() {
            var view = superview
            while let current = view, !(current is NSTableView) {
                if let row = current as? NSTableRowView {
                    row.appearance = selected ? NSAppearance(named: .darkAqua) : nil
                }
                view = current.superview
            }
            guard let table = view as? NSTableView, table.selectionHighlightStyle != .none else { return }
            table.selectionHighlightStyle = .none
        }
    }
}
#endif
