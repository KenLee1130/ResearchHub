import SwiftUI

/// 圖騰番茄：蒂頭是兩個捲鉤，果身刻一個漩渦（Assets.xcassets/Tomato，鏤空的地方透出底色）。
/// 日記裡的 🍅 都用這顆；編輯器的徽章在 editor.html 有同一份圖（TOMATO_SVG）。
struct TomatoMark: View {
    var size: CGFloat = 15
    var color = JournalPalette.ripeness(1)
    /// 排成一排時描一圈底色，疊在一起才分得出一顆一顆
    var isOutlined = false

    var body: some View {
        ZStack {
            if isOutlined { outline }
            Image("Tomato/body").resizable().foregroundStyle(color)
            Image("Tomato/calyx").resizable().foregroundStyle(JournalPalette.leaf)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var outline: some View {
        ZStack {
            // 果身：橢圓補滿鏤空的漩渦，不然會透出後面那顆
            Ellipse()
                .frame(width: size * 0.79 + 1.6, height: size * 0.5 + 1.6)
                .offset(y: size * 0.2)
            ForEach(0..<8, id: \.self) { i in
                let angle = Double(i) * .pi / 4
                Image("Tomato/calyx").resizable().offset(x: 0.8 * cos(angle), y: 0.8 * sin(angle))
            }
        }
        .foregroundStyle(JournalPalette.grid)
    }
}
