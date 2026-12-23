#if os(macOS)
import SwiftUI
import HubCore

/// Mac 側欄的分頁列：圖騰圖示＋名稱。
/// 選到的那一列底是 logo 綠，圖示和字用米白；沒選到時，深色模式的圖示用米白、淺色模式用 logo 綠。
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
    }
}
#endif
